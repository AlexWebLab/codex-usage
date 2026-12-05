import Foundation
import Darwin
import Testing
@testable import CodexUsageCore

private struct WireValue: Decodable, Sendable {
    let value: Int
}

private struct ProcessFixture {
    let directory: URL
    let script: URL

    init(_ source: String) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("codex-transport-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        script = directory.appendingPathComponent("server.py")
        try source.write(to: script, atomically: true, encoding: .utf8)
    }

    func start(timeout: Duration = .seconds(3)) async throws -> JSONRPCConnection {
        let connection = JSONRPCConnection(requestTimeout: timeout)
        try await connection.start(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-u", script.path])
        return connection
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

@Suite("Codex JSONL transport")
struct TransportTests {
    @Test func `fragmented responses and adjacent notifications preserve framing`() async throws {
        let fixture = try ProcessFixture("""
        import sys,json,time
        for line in sys.stdin:
            message=json.loads(line)
            prefix='{"id":%d,"res' % message['id']
            sys.stdout.write(prefix)
            sys.stdout.flush()
            time.sleep(0.03)
            sys.stdout.write('ult":{"value":42}}\\n{"method":"account/updated","params":{}}\\n')
            sys.stdout.flush()
        """)
        defer { fixture.remove() }
        let connection = try await fixture.start()
        let event = Task {
            var iterator = connection.events.makeAsyncIterator()
            return await iterator.next()
        }
        let value: WireValue = try await connection.request(method: "example")
        #expect(value.value == 42)
        let received = await event.value
        if case .notification(let method, _) = received {
            #expect(method == "account/updated")
        } else { Issue.record("Expected a framed notification after the response") }
        await connection.stop()
    }

    @Test func `late replies after timeout do not complete a different request`() async throws {
        let fixture = try ProcessFixture("""
        import json, sys
        slow_request = json.loads(sys.stdin.readline())
        fast_request = json.loads(sys.stdin.readline())
        assert slow_request['method'] == 'slow'
        assert fast_request['method'] == 'fast'
        for request in (slow_request, fast_request):
            request_id = request['id']
            print(json.dumps({'id': request_id, 'result': {'value': request_id}}), flush=True)
        sys.stdin.read()
        """)
        defer { fixture.remove() }
        let connection = try await fixture.start(timeout: .seconds(2))
        do {
            let _: WireValue = try await connection.request(method: "slow")
            Issue.record("The slow request should time out")
        } catch {
            #expect(error as? CodexConnectionError == .timedOut("slow"))
        }
        let second: WireValue = try await connection.request(method: "fast")
        #expect(second.value == 2)
        await connection.stop()
    }

    @Test func `process exit releases pending callers`() async throws {
        let fixture = try ProcessFixture("""
        import sys
        sys.stdin.readline()
        sys.exit(7)
        """)
        defer { fixture.remove() }
        let connection = try await fixture.start()
        do {
            let _: WireValue = try await connection.request(method: "example")
            Issue.record("An exited process must fail its pending request")
        } catch {
            guard case .processExited = error as? CodexConnectionError else {
                Issue.record("Expected process failure, received \(error)")
                await connection.stop()
                return
            }
        }
        await connection.stop()
    }

    @Test func `cancelling a request releases its continuation`() async throws {
        let fixture = try ProcessFixture("""
        import sys,time
        sys.stdin.readline()
        time.sleep(60)
        """)
        defer { fixture.remove() }
        let connection = try await fixture.start()
        let request = Task { try await connection.request(method: "example", as: WireValue.self) }
        try await Task.sleep(for: .milliseconds(40))
        request.cancel()
        do {
            _ = try await request.value
            Issue.record("Cancelled request should throw")
        } catch { #expect(error is CancellationError) }
        await connection.stop()
    }

    @Test func `unsupported server requests receive a method-not-found reply`() async throws {
        let fixture = try ProcessFixture("""
        import sys,json
        request=json.loads(sys.stdin.readline())
        print(json.dumps({'id':'server-id','method':'tool/execute','params':{}}),flush=True)
        reply=json.loads(sys.stdin.readline())
        valid=reply['id']=='server-id' and reply['error']['code']==-32601
        print(json.dumps({'id':request['id'],'result':{'value':int(valid)}}),flush=True)
        sys.stdin.read()
        """)
        defer { fixture.remove() }
        let connection = try await fixture.start()
        let value: WireValue = try await connection.request(method: "example")
        #expect(value.value == 1)
        await connection.stop()
    }

    @Test func `client initializes before reading account and usage`() async throws {
        let fixture = try ProcessFixture("""
        import sys,json
        initialized=False
        for line in sys.stdin:
            message=json.loads(line)
            assert 'jsonrpc' not in message
            method=message['method']
            if method=='initialized':
                initialized=True
                continue
            if method=='initialize':
                assert message['params']['clientInfo']['name']=='codex_usage'
                result={}
            elif method=='account/read':
                assert initialized
                result={'account':{'type':'chatgpt','email':None,'planType':'pro'},'requiresOpenaiAuth':True}
            elif method=='account/rateLimits/read':
                assert initialized
                result={'rateLimits':{'primary':{'usedPercent':25,'windowDurationMins':300}}}
            else: result={}
            print(json.dumps({'id':message['id'],'result':result}),flush=True)
        """)
        defer { fixture.remove() }
        let client = CodexClient()
        try await client.connect(executable: CodexExecutable(
            entrypoint: fixture.script, executableURL: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-u", fixture.script.path]
        ))
        let account = try await client.readAccount()
        let limits = try await client.readRateLimits()
        #expect(account.account?.type == "chatgpt")
        #expect(limits.codexLimits.primary?.remainingPercent == 75)
        await client.disconnect()
    }

    @Test func `concurrent connect calls share one managed process`() async throws {
        let fixture = try ProcessFixture("""
        import sys,json,time
        with open(sys.argv[1],'a') as marker: marker.write('started\\n')
        for line in sys.stdin:
            message=json.loads(line)
            if message['method']=='initialize':
                time.sleep(0.03)
                print(json.dumps({'id':message['id'],'result':{}}),flush=True)
        """)
        defer { fixture.remove() }
        let marker = fixture.directory.appendingPathComponent("starts")
        let client = CodexClient()
        let executable = CodexExecutable(
            entrypoint: fixture.script, executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-u", fixture.script.path, marker.path]
        )
        async let first: Void = client.connect(executable: executable)
        async let second: Void = client.connect(executable: executable)
        try await first
        try await second
        let starts = try String(contentsOf: marker, encoding: .utf8).split(separator: "\n")
        #expect(starts.count == 1)
        await client.disconnect()
    }

    @Test func `stop reaps a child that ignores SIGTERM`() async throws {
        let fixture = try ProcessFixture("""
        import sys,json,signal,os
        signal.signal(signal.SIGTERM,signal.SIG_IGN)
        with open(sys.argv[1],'w') as marker: marker.write(str(os.getpid()))
        for line in sys.stdin:
            message=json.loads(line)
            print(json.dumps({'id':message['id'],'result':{'value':os.getpid()}}),flush=True)
        # Keep ignoring SIGTERM after the parent closes stdin.
        import time
        time.sleep(60)
        """)
        defer { fixture.remove() }
        let marker = fixture.directory.appendingPathComponent("pid")
        let connection = JSONRPCConnection(requestTimeout: .seconds(3))
        try await connection.start(
            executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-u", fixture.script.path, marker.path]
        )
        let value: WireValue = try await connection.request(method: "example")
        let markedPID = try String(contentsOf: marker, encoding: .utf8)
        #expect(markedPID == String(value.value))
        await connection.stop()
        let status = kill(pid_t(value.value), 0)
        #expect(status == -1)
        #expect(errno == ESRCH)
    }

    @Test func `managed login start cancel and completion notifications use the account protocol`() async throws {
        let fixture = try ProcessFixture("""
        import sys,json
        count=0
        def reply(message,result): print(json.dumps({'id':message['id'],'result':result}),flush=True)
        def notify(method,params): print(json.dumps({'method':method,'params':params}),flush=True)
        for line in sys.stdin:
            message=json.loads(line)
            method=message['method']
            if method=='initialized': continue
            if method=='initialize': reply(message,{})
            elif method=='account/login/start':
                assert message['params']['type']=='chatgpt'
                assert message['params']['useHostedLoginSuccessPage'] is True
                count+=1
                login_id='login-%d' % count
                reply(message,{'type':'chatgpt','loginId':login_id,'authUrl':'https://chatgpt.com/fixture-login'})
                if count==2:
                    notify('account/login/completed',{'loginId':login_id,'success':True,'error':None})
                    notify('account/updated',{'authMode':'chatgpt','planType':'pro'})
                    notify('account/rateLimits/updated',{'rateLimits':{'primary':{'usedPercent':20}}})
            elif method=='account/login/cancel':
                assert message['params']['loginId']=='login-1'
                reply(message,{})
                notify('account/login/completed',{'loginId':'login-1','success':False,'error':'Cancelled'})
        """)
        defer { fixture.remove() }
        let client = CodexClient()
        let events = Task { () -> [String] in
            var received: [String] = []
            for await event in client.events {
                switch event {
                case .loginCompleted(let id, let success, _): received.append("\(id ?? "nil"):\(success)")
                case .accountChanged: received.append("account")
                case .rateLimitsChanged: received.append("limits")
                case .disconnected: break
                }
                if received.count == 4 { return received }
            }
            return received
        }
        try await client.connect(executable: CodexExecutable(
            entrypoint: fixture.script, executableURL: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-u", fixture.script.path]
        ))
        let first = try await client.startLogin()
        #expect(first.loginId == "login-1")
        #expect(first.authUrl == "https://chatgpt.com/fixture-login")
        try await client.cancelLogin(id: "login-1")
        let second = try await client.startLogin()
        #expect(second.loginId == "login-2")
        let received = await events.value
        #expect(received == ["login-1:false", "login-2:true", "account", "limits"])
        await client.disconnect()
    }
}
