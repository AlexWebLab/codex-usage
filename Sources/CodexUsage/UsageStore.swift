import AppKit
import CodexUsageCore
import Foundation
import Observation

@Observable
@MainActor
final class UsageStore {
    #if DEBUG
    static let shared: UsageStore = {
        guard CommandLine.arguments.contains("--probe-popover") else { return UsageStore() }
        if CommandLine.arguments.contains("--probe-single-window") {
            return preview(limits: RateLimitSnapshot(primary: RateLimitWindow(usedPercent: 57, windowDurationMins: 10_080)))
        }
        return preview()
    }()
    #else
    static let shared = UsageStore()
    #endif

    private(set) var account: CodexAccount?
    private(set) var limits: RateLimitSnapshot?
    private(set) var lastUpdated: Date?
    private(set) var isRefreshing = false
    private(set) var isStale = false
    private(set) var statusText = "Checking usage…"
    private(set) var errorMessage: String?
    private(set) var pendingLoginID: String?
    private(set) var cliPath: String?
    private(set) var isCodexMissing = false
    private(set) var launchAtLoginEnabled = false
    private(set) var alertsEnabled: Bool
    private(set) var notificationMessage: String?
    private(set) var launchAtLoginMessage: String?

    @ObservationIgnored private let client = CodexClient()
    @ObservationIgnored private let services = MacServices()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isPreview: Bool
    @ObservationIgnored private var alertTracker = AlertTracker()
    private var isConnected = false
    private var hasReadAccount = false
    private var authenticationRequired = false
    @ObservationIgnored private var isSleeping = false
    @ObservationIgnored private var isStopping = false
    private var isStartingLogin = false
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var authRevision = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var resetTask: Task<Void, Never>?
    @ObservationIgnored private var notificationTask: Task<Void, Never>?
    @ObservationIgnored private var loginTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard, isPreview: Bool = false) {
        self.defaults = defaults
        self.isPreview = isPreview
        alertsEnabled = defaults.bool(forKey: "alertsEnabled")
        cliPath = defaults.string(forKey: "codexExecutable")
    }

    static func preview(limits: RateLimitSnapshot? = nil) -> UsageStore {
        let store = UsageStore(isPreview: true)
        store.account = CodexAccount(type: "chatgpt", email: "you@example.com", planType: "pro")
        store.limits = limits ?? RateLimitSnapshot(
            primary: RateLimitWindow(usedPercent: 25, windowDurationMins: 300, resetsAt: Date.now.addingTimeInterval(9_300).timeIntervalSince1970),
            secondary: RateLimitWindow(usedPercent: 58, windowDurationMins: 10_080, resetsAt: Date.now.addingTimeInterval(388_800).timeIntervalSince1970)
        )
        store.lastUpdated = .now
        store.hasReadAccount = true
        store.isConnected = true
        store.statusText = "Last usage check succeeded"
        store.alertsEnabled = false
        return store
    }

    var hasUsageData: Bool {
        limits?.primary != nil || limits?.secondary != nil
    }

    var isUsageConnected: Bool {
        isConnected && account?.type == "chatgpt" && hasUsageData && lastUpdated != nil
            && !isStale && !authenticationRequired && errorMessage == nil && pendingLoginID == nil && !isStartingLogin
    }

    var needsSignIn: Bool {
        (authenticationRequired || (hasReadAccount && account?.type != "chatgpt")) && !isCodexMissing
            && pendingLoginID == nil && !isStartingLogin
    }

    var menuTitle: String {
        let windows: [(RateLimitWindow?, String)] = [(limits?.primary, "Primary"), (limits?.secondary, "Secondary")]
        let labels = windows.compactMap { window, fallback -> String? in
            guard let window else { return nil }
            return "\(window.shortLabel(fallback: fallback)) \(window.remainingPercent)%"
        }
        let title = labels.isEmpty ? "Codex —" : labels.joined(separator: " · ")
        return isStale ? "\(title) !" : title
    }

    func start() {
        guard pollTask == nil, !isStopping, !isPreview else { return }
        syncLoginStatus()
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.willSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isSleeping = false
                    self.syncLoginStatus()
                    await self.refresh()
                }
            },
        ]
        eventsTask = Task { [weak self, client] in
            for await event in client.events {
                guard !Task.isCancelled else { return }
                await self?.handle(event)
            }
        }
        pollTask = Task { [weak self] in
            guard let self else { return }
            if alertsEnabled {
                let authorization = await services.requestAlertsAuthorization()
                alertsEnabled = authorization.enabled
                notificationMessage = authorization.message
                defaults.set(alertsEnabled, forKey: "alertsEnabled")
            }
            await refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
                syncLoginStatus()
                await refresh()
            }
        }
    }

    func refresh() async {
        guard !isStopping, !isSleeping, !isPreview, pendingLoginID == nil, !isStartingLogin else { return }
        if isRefreshing {
            refreshAgain = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshAgain = false
            let revision = authRevision
            do {
                try await connectIfNeeded()
                let response = try await client.readAccount()
                guard !isStopping, !isSleeping, !Task.isCancelled else { return }
                guard authRevision == revision else { refreshAgain = true; continue }
                hasReadAccount = true
                if response.account != account {
                    authenticationRequired = false
                    limits = nil
                    lastUpdated = nil
                    alertTracker.reset()
                    resetTask?.cancel()
                }
                account = response.account
                guard let account else {
                    statusText = "Sign in to ChatGPT"
                    errorMessage = nil
                    isStale = false
                    return
                }
                guard account.type == "chatgpt" else {
                    statusText = "ChatGPT sign-in required"
                    errorMessage = "The current Codex login uses \(account.type). Sign in with ChatGPT to view your plan allowance."
                    isStale = false
                    return
                }
                if !hasUsageData { statusText = "Checking your allowance…" }
                let snapshot = try await client.readRateLimits().codexLimits
                guard !isStopping, !isSleeping, !Task.isCancelled else { return }
                guard authRevision == revision else { refreshAgain = true; continue }
                limits = snapshot
                lastUpdated = .now
                authenticationRequired = false
                isStale = false
                errorMessage = nil
                statusText = hasUsageData ? "Last usage check succeeded" : "No usage windows reported"
                let alerts = alertTracker.evaluate(snapshot: snapshot, accountKey: account.email ?? "shared-codex-account", now: .now)
                if alertsEnabled { await services.postAlerts(alerts) }
                scheduleResetRefresh(snapshot)
            } catch {
                guard !isStopping, !Task.isCancelled else { return }
                isStale = hasUsageData
                if Self.requiresAuthentication(error) {
                    authenticationRequired = true
                    statusText = "Sign in to ChatGPT"
                } else {
                    statusText = isStale ? "Last reading · connection unavailable" : "Connection unavailable"
                }
                errorMessage = error.localizedDescription
                // A fresh process also reloads a login changed by another Codex client.
                isConnected = false
                await client.disconnect()
            }
        } while refreshAgain && !isSleeping && !isStopping && !Task.isCancelled
    }

    func reconnect() async {
        guard !isRefreshing, !isStartingLogin, !isStopping else { return }
        await cancelSignIn()
        isConnected = false
        await client.disconnect()
        await refresh()
    }

    func signIn() async {
        guard pendingLoginID == nil, !isStartingLogin, !isRefreshing, !isStopping else { return }
        isStartingLogin = true
        errorMessage = nil
        statusText = "Starting sign-in…"
        defer { isStartingLogin = false }
        do {
            try await connectIfNeeded()
            let login = try await client.startLogin()
            guard let id = login.loginId, let rawURL = login.authUrl,
                  let url = URL(string: rawURL), url.scheme == "https" else {
                throw UsageError.invalidLoginResponse
            }
            pendingLoginID = id
            statusText = "Waiting for browser sign-in"
            guard NSWorkspace.shared.open(url) else {
                await cancelSignIn()
                throw UsageError.browserUnavailable
            }
            loginTimeoutTask?.cancel()
            loginTimeoutTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
                guard let self, pendingLoginID == id else { return }
                await cancelSignIn()
                errorMessage = "Sign-in timed out. Try signing in again."
            }
        } catch {
            errorMessage = error.localizedDescription
            statusText = "Sign-in unavailable"
        }
    }

    func cancelSignIn() async {
        loginTimeoutTask?.cancel()
        loginTimeoutTask = nil
        guard let id = pendingLoginID else { return }
        pendingLoginID = nil
        do { try await client.cancelLogin(id: id) }
        catch { errorMessage = "Couldn’t cancel sign-in: \(error.localizedDescription)" }
        if isUsageConnected { statusText = "Last usage check succeeded" }
        else if needsSignIn { statusText = "Sign in to ChatGPT" }
        else { statusText = "Connection unavailable" }
    }

    func setAlertsEnabled(_ enabled: Bool) async {
        if enabled {
            let authorization = await services.requestAlertsAuthorization()
            alertsEnabled = authorization.enabled
            notificationMessage = authorization.message
        } else {
            alertsEnabled = false
            notificationMessage = nil
        }
        defaults.set(alertsEnabled, forKey: "alertsEnabled")
        // Turning alerts on establishes a fresh baseline instead of reporting old usage.
        alertTracker.reset()
        await refresh()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let result = services.setLaunchAtLogin(enabled)
        launchAtLoginEnabled = result.enabled
        launchAtLoginMessage = result.message
    }

    func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose the Codex executable"
        panel.message = "Choose an installed codex executable. npm and Homebrew entrypoints are supported."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.begin { [weak self] result in
            guard result == .OK, let path = panel.url?.path, let self else { return }
            do {
                _ = try ExecutableLocator.discover(overridePath: path)
                self.defaults.set(path, forKey: "codexExecutable")
                self.cliPath = path
                Task { await self.reconnect() }
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func useAutomaticExecutable() {
        defaults.removeObject(forKey: "codexExecutable")
        cliPath = nil
        Task { await reconnect() }
    }

    func quit() { NSApplication.shared.terminate(nil) }

    func shutdown() async {
        isStopping = true
        pollTask?.cancel()
        eventsTask?.cancel()
        resetTask?.cancel()
        notificationTask?.cancel()
        loginTimeoutTask?.cancel()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers.removeAll()
        if let id = pendingLoginID { try? await client.cancelLogin(id: id) }
        await client.disconnect()
    }

    private func connectIfNeeded() async throws {
        guard !isConnected else { return }
        statusText = "Checking usage…"
        let executable: CodexExecutable
        do {
            executable = try ExecutableLocator.discover(overridePath: defaults.string(forKey: "codexExecutable"))
            isCodexMissing = false
        } catch {
            isCodexMissing = true
            throw error
        }
        cliPath = executable.entrypoint.path
        try await client.connect(executable: executable)
        isConnected = true
    }

    private func handle(_ event: CodexEvent) async {
        guard !isStopping else { return }
        switch event {
        case .rateLimitsChanged:
            // An in-flight full read supersedes sparse updates from that same read.
            if !isRefreshing { scheduleNotificationRefresh() }
        case .accountChanged:
            authRevision += 1
            hasReadAccount = false
            authenticationRequired = false
            account = nil
            limits = nil
            lastUpdated = nil
            isStale = false
            resetTask?.cancel()
            alertTracker.reset()
            statusText = pendingLoginID == nil ? "Account changed · refreshing…" : "Waiting for browser sign-in"
            if pendingLoginID == nil, !isStartingLogin {
                if isRefreshing { refreshAgain = true }
                else { scheduleNotificationRefresh() }
            }
        case let .loginCompleted(id, success, error):
            guard let pendingLoginID, id == nil || id == pendingLoginID else { return }
            self.pendingLoginID = nil
            loginTimeoutTask?.cancel()
            loginTimeoutTask = nil
            if success {
                authRevision += 1
                hasReadAccount = false
                authenticationRequired = false
                account = nil
                limits = nil
                lastUpdated = nil
                alertTracker.reset()
                await refresh()
            } else {
                statusText = "Sign-in unsuccessful"
                errorMessage = error ?? "Sign-in was not completed. Try again."
            }
        case .disconnected(let message):
            isConnected = false
            pendingLoginID = nil
            loginTimeoutTask?.cancel()
            isStale = hasUsageData
            statusText = isStale ? "Last reading · disconnected" : "Disconnected"
            errorMessage = message
        }
    }

    private func scheduleNotificationRefresh() {
        guard notificationTask == nil else { return }
        notificationTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self else { return }
            notificationTask = nil
            await refresh()
        }
    }

    private func scheduleResetRefresh(_ snapshot: RateLimitSnapshot) {
        resetTask?.cancel()
        let nextReset = [snapshot.primary?.resetDate, snapshot.secondary?.resetDate]
            .compactMap { $0 }.filter { $0 > .now }.min()
        guard let nextReset else { return }
        let delay = min(nextReset.timeIntervalSinceNow + 1, 604_801)
        resetTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(1, delay))) } catch { return }
            await self?.refresh()
        }
    }

    private func willSleep() {
        isSleeping = true
        resetTask?.cancel()
        notificationTask?.cancel()
        notificationTask = nil
    }

    private func syncLoginStatus() {
        let result = services.loginStatus()
        launchAtLoginEnabled = result.enabled
        launchAtLoginMessage = result.message
    }

    private static func requiresAuthentication(_ error: any Error) -> Bool {
        guard let error = error as? CodexConnectionError,
              case let .server(code, message) = error else { return false }
        if code == 401 { return true }
        // Some CLI versions wrap upstream HTTP failures in a generic RPC error.
        // Match explicit authentication failures, never general network errors.
        let normalizedMessage = message.lowercased()
        return ["unauthorized", "not logged in", "not authenticated", "authentication required", "http 401", "http status 401"]
            .contains { normalizedMessage.contains($0) }
    }
}

private enum UsageError: LocalizedError {
    case invalidLoginResponse
    case browserUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidLoginResponse: "Codex didn’t return a valid browser sign-in URL. Update the Codex CLI and try again."
        case .browserUnavailable: "Couldn’t open your browser. Check your default browser and try signing in again."
        }
    }
}
