import Foundation
import Testing
@testable import CodexUsage

@MainActor
private struct StoreFixture {
    let directory: URL
    let executable: URL
    let defaults: UserDefaults
    let domain: String

    init(scenario: String) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("codex-store-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        executable = directory.appendingPathComponent("codex")
        domain = "CodexUsageStoreTests.\(UUID())"
        guard let defaults = UserDefaults(suiteName: domain) else {
            throw FixtureError.defaultsUnavailable
        }
        self.defaults = defaults
        defaults.register(defaults: [
            "codexExecutable": executable.path,
            "alertsEnabled": false,
        ])
        // A missing fixture override must never fall through to a real Codex account.
        guard defaults.string(forKey: "codexExecutable") == executable.path,
              !defaults.bool(forKey: "alertsEnabled") else {
            throw FixtureError.overrideUnavailable
        }

        let source = """
        #!/usr/bin/python3
        import json, pathlib, sys, time
        scenario = '\(scenario)'
        directory = pathlib.Path(__file__).parent
        account_reads = 0
        limit_reads = 0

        def emit(value):
            print(json.dumps(value), flush=True)

        def account(email):
            return {'account': {'type': 'chatgpt', 'email': email, 'planType': 'pro'}, 'requiresOpenaiAuth': True}

        def wait_for(name):
            deadline = time.monotonic() + 8
            while not (directory / name).exists():
                if time.monotonic() >= deadline:
                    raise RuntimeError('Test gate was not released: ' + name)
                time.sleep(0.005)

        for line in sys.stdin:
            message = json.loads(line)
            method = message.get('method')
            if 'id' not in message:
                continue
            if method == 'initialize':
                result = {}
            elif method == 'account/read':
                account_reads += 1
                if scenario == 'account-change' and account_reads > 1:
                    (directory / 'new-account-requested').touch()
                    wait_for('release-new-account')
                    result = account('new@example.invalid')
                elif scenario == 'logout' and account_reads > 1:
                    result = {'account': None, 'requiresOpenaiAuth': True}
                elif scenario == 'api-key':
                    result = {'account': {'type': 'apiKey'}, 'requiresOpenaiAuth': True}
                else:
                    result = account('original@example.invalid')
            elif method == 'account/rateLimits/read':
                limit_reads += 1
                (directory / 'limit-read-count').write_text(str(limit_reads))
                if scenario == 'stale' and limit_reads > 1:
                    emit({'id': message['id'], 'error': {'code': -32000, 'message': 'Fixture is offline'}})
                    continue
                if scenario == 'first-read-failure':
                    emit({'id': message['id'], 'error': {'code': -32000, 'message': 'Fixture is offline'}})
                    continue
                if scenario == 'auth-recovery':
                    failed_once = directory / 'authentication-failed-once'
                    if not failed_once.exists():
                        failed_once.touch()
                        emit({'id': message['id'], 'error': {'code': 401, 'message': 'Unauthorized: sign in again'}})
                        continue
                    (directory / 'recovery-limits-requested').touch()
                    wait_for('release-recovery-limits')
                if scenario == 'empty-limits':
                    emit({'id': message['id'], 'result': {'rateLimits': {'limitId': 'codex'}}})
                    continue
                if scenario == 'gated-usage' and limit_reads == 1:
                    (directory / 'limits-requested').touch()
                    wait_for('release-limits')
                if scenario == 'account-change' and limit_reads == 1:
                    emit({'method': 'account/updated', 'params': {'authMode': 'chatgpt', 'planType': 'pro'}})
                    (directory / 'account-change-sent').touch()
                    wait_for('release-old-limits')
                    used = 99
                else:
                    used = 40 if scenario == 'account-change' else 25
                result = {'rateLimits': {'limitId': 'codex', 'primary': {
                    'usedPercent': used, 'windowDurationMins': 300, 'resetsAt': int(time.time()) + 3600
                }}}
            else:
                result = {}
            emit({'id': message['id'], 'result': result})
        """
        try source.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }

    func release(_ name: String) -> Bool {
        FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: Data())
    }

    func remove() {
        defaults.removeVolatileDomain(forName: UserDefaults.registrationDomain)
        try? FileManager.default.removeItem(at: directory)
    }

    private enum FixtureError: Error {
        case defaultsUnavailable
        case overrideUnavailable
    }
}

@MainActor
private func waitForStore(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while ContinuousClock.now < deadline {
        if predicate() { return true }
        do { try await Task.sleep(for: .milliseconds(10)) }
        catch { return false }
    }
    return predicate()
}

@Suite("Usage store integration", .serialized)
@MainActor
struct UsageStoreTests {
    @Test func `a failed read preserves the previous allowance and marks it stale`() async throws {
        let fixture = try StoreFixture(scenario: "stale")
        defer { fixture.remove() }
        let store = UsageStore(defaults: fixture.defaults)
        store.start()
        let ready = await waitForStore { store.limits?.primary?.remainingPercent == 75 && !store.isRefreshing }
        #expect(ready)
        guard ready else { await store.shutdown(); return }
        let previousUpdate = store.lastUpdated
        #expect(previousUpdate != nil)
        #expect(!store.isStale)
        #expect(store.isUsageConnected)
        #expect(!store.needsSignIn)

        await store.refresh()

        #expect(store.limits?.primary?.remainingPercent == 75)
        #expect(store.lastUpdated == previousUpdate)
        #expect(store.isStale)
        #expect(!store.isUsageConnected)
        #expect(!store.needsSignIn)
        #expect(store.menuTitle == "5h 75% !")
        #expect(store.errorMessage?.contains("Fixture is offline") == true)
        await store.shutdown()
    }

    @Test func `an account change invalidates an old limits response before it can be published`() async throws {
        let fixture = try StoreFixture(scenario: "account-change")
        defer { fixture.remove() }
        let store = UsageStore(defaults: fixture.defaults)
        store.start()

        let changed = await waitForStore {
            fixture.exists("account-change-sent") && store.account == nil
        }
        #expect(changed)
        guard changed else { await store.shutdown(); return }
        #expect(store.account == nil)
        #expect(store.limits == nil)
        #expect(!store.isUsageConnected)
        #expect(!store.needsSignIn)

        // The old server response arrives only after the store has processed the auth event.
        #expect(fixture.release("release-old-limits"))
        let nextReadStarted = await waitForStore { fixture.exists("new-account-requested") }
        #expect(nextReadStarted)
        guard nextReadStarted else { await store.shutdown(); return }

        // Hold the new account response so an incorrectly committed old snapshot remains observable.
        #expect(store.account == nil)
        #expect(store.limits == nil)
        #expect(store.lastUpdated == nil)
        #expect(store.menuTitle == "Codex —")
        #expect(fixture.release("release-new-account"))

        let refreshed = await waitForStore {
            store.account?.email == "new@example.invalid" && store.limits?.primary?.remainingPercent == 60 && !store.isRefreshing
        }
        #expect(refreshed)
        #expect(!store.isStale)
        #expect(store.isUsageConnected)
        #expect(!store.needsSignIn)
        #expect(store.errorMessage == nil)
        await store.shutdown()
    }

    @Test func `a logged out account clears the previous account allowance and timestamp`() async throws {
        let fixture = try StoreFixture(scenario: "logout")
        defer { fixture.remove() }
        let store = UsageStore(defaults: fixture.defaults)
        store.start()
        let ready = await waitForStore { store.limits?.primary?.remainingPercent == 75 && !store.isRefreshing }
        #expect(ready)
        guard ready else { await store.shutdown(); return }

        await store.refresh()

        #expect(store.account == nil)
        #expect(store.limits == nil)
        #expect(store.lastUpdated == nil)
        #expect(!store.isStale)
        #expect(!store.isUsageConnected)
        #expect(store.needsSignIn)
        #expect(store.menuTitle == "Codex —")
        let limitReadCount = try? String(contentsOf: fixture.directory.appendingPathComponent("limit-read-count"), encoding: .utf8)
        #expect(limitReadCount == "1")
        await store.shutdown()
    }

    @Test func `an account alone cannot mark usage connected before the first allowance arrives`() async throws {
        let fixture = try StoreFixture(scenario: "gated-usage")
        defer { fixture.remove() }
        let store = UsageStore(defaults: fixture.defaults)
        #expect(!store.isUsageConnected)
        #expect(!store.needsSignIn)
        store.start()

        let waitingForUsage = await waitForStore { fixture.exists("limits-requested") }
        #expect(waitingForUsage)
        guard waitingForUsage else { await store.shutdown(); return }

        #expect(store.account?.type == "chatgpt")
        #expect(store.isRefreshing)
        #expect(store.lastUpdated == nil)
        #expect(!store.isUsageConnected)
        #expect(!store.needsSignIn)
        #expect(fixture.release("release-limits"))

        let ready = await waitForStore { store.limits?.primary?.remainingPercent == 75 && !store.isRefreshing }
        #expect(ready)
        #expect(store.isUsageConnected)
        #expect(!store.needsSignIn)
        await store.shutdown()
    }

    @Test func `an empty allowance response neither marks usage connected nor asks an authenticated user to sign in`() async throws {
        let fixture = try StoreFixture(scenario: "empty-limits")
        defer { fixture.remove() }
        let store = UsageStore(defaults: fixture.defaults)

        await store.refresh()

        #expect(store.account?.type == "chatgpt")
        #expect(store.lastUpdated != nil)
        #expect(store.limits?.primary == nil)
        #expect(store.limits?.secondary == nil)
        #expect(!store.isUsageConnected)
        #expect(!store.needsSignIn)
        #expect(!store.isStale)
        await store.shutdown()
    }

    @Test func `a failed first usage read cannot mark a valid account connected or show sign in`() async throws {
        let fixture = try StoreFixture(scenario: "first-read-failure")
        defer { fixture.remove() }
        let store = UsageStore(defaults: fixture.defaults)

        await store.refresh()

        #expect(store.account?.type == "chatgpt")
        #expect(store.lastUpdated == nil)
        #expect(!store.isUsageConnected)
        #expect(!store.needsSignIn)
        #expect(store.errorMessage?.contains("Fixture is offline") == true)
        await store.shutdown()
    }

    @Test func `an expired cached account keeps sign in available until an authenticated allowance read succeeds`() async throws {
        let fixture = try StoreFixture(scenario: "auth-recovery")
        defer { fixture.remove() }
        let store = UsageStore(defaults: fixture.defaults)

        await store.refresh()

        #expect(store.account?.type == "chatgpt")
        #expect(store.needsSignIn)
        #expect(!store.isUsageConnected)
        #expect(store.lastUpdated == nil)
        let cachedAccount = store.account

        let recovery = Task { await store.refresh() }
        let waitingForAuthenticatedUsage = await waitForStore { fixture.exists("recovery-limits-requested") }
        #expect(waitingForAuthenticatedUsage)
        guard waitingForAuthenticatedUsage else {
            await store.shutdown()
            await recovery.value
            return
        }

        // Re-reading the unchanged cached account does not prove its token is valid.
        #expect(store.account == cachedAccount)
        #expect(store.isRefreshing)
        #expect(store.needsSignIn)
        #expect(!store.isUsageConnected)
        #expect(fixture.release("release-recovery-limits"))
        await recovery.value

        #expect(store.account == cachedAccount)
        #expect(store.limits?.primary?.remainingPercent == 75)
        #expect(store.lastUpdated != nil)
        #expect(!store.needsSignIn)
        #expect(store.isUsageConnected)
        #expect(store.errorMessage == nil)
        await store.shutdown()
    }

    @Test func `an API key account requires ChatGPT sign in instead of showing a connected allowance`() async throws {
        let fixture = try StoreFixture(scenario: "api-key")
        defer { fixture.remove() }
        let store = UsageStore(defaults: fixture.defaults)

        await store.refresh()

        #expect(store.account?.type == "apiKey")
        #expect(store.needsSignIn)
        #expect(!store.isUsageConnected)
        #expect(store.lastUpdated == nil)
        #expect(!fixture.exists("limit-read-count"))
        await store.shutdown()
    }

    @Test func `unknown startup and a missing CLI do not offer sign in before the dependency is available`() async throws {
        let fixture = try StoreFixture(scenario: "unused")
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.executable)
        let store = UsageStore(defaults: fixture.defaults)
        #expect(!store.isUsageConnected)
        #expect(!store.needsSignIn)

        // The explicit missing override must fail discovery instead of finding a real CLI.
        await store.refresh()

        #expect(store.account == nil)
        #expect(store.errorMessage != nil)
        #expect(!store.isUsageConnected)
        #expect(!store.needsSignIn)
        await store.shutdown()
    }
}
