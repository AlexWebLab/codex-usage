import Foundation

public actor CodexClient {
    public nonisolated let events: AsyncStream<CodexEvent>
    private let eventContinuation: AsyncStream<CodexEvent>.Continuation
    private var connection: JSONRPCConnection?
    private var configuredExecutable: CodexExecutable?
    private var startupTask: Task<Void, any Error>?
    private var eventTask: Task<Void, Never>?
    private var generation = UUID()

    public init() {
        let stream = AsyncStream<CodexEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        events = stream.stream
        eventContinuation = stream.continuation
    }

    public func connect(executable: CodexExecutable) async throws {
        if connection != nil, configuredExecutable == executable {
            if let startupTask { try await startupTask.value }
            return
        }
        await disconnect()
        // Another caller can finish connecting while the previous process is
        // being stopped. Join that connection rather than orphaning its child.
        if connection != nil {
            try await connect(executable: executable)
            return
        }
        let connection = JSONRPCConnection()
        self.connection = connection
        configuredExecutable = executable
        let currentGeneration = generation
        eventTask = Task { [weak self] in
            for await event in connection.events {
                guard !Task.isCancelled else { break }
                await self?.handle(event, generation: currentGeneration)
            }
        }
        let startup = Task {
            try await connection.start(
                executable: executable.executableURL,
                arguments: executable.arguments + ["app-server"],
                extraPath: [executable.entrypoint.deletingLastPathComponent().path]
            )
            let _: EmptyResponse = try await connection.request(method: "initialize", params: .object([
                "clientInfo": .object([
                    "name": .string("codex_usage"), "title": .string("Codex Usage"), "version": .string("0.1.0")
                ])
            ]))
            try await connection.notify(method: "initialized")
        }
        startupTask = startup
        do {
            try await startup.value
            guard generation == currentGeneration else { throw CancellationError() }
            startupTask = nil
        } catch {
            if generation == currentGeneration { await disconnect() }
            throw error
        }
    }

    public func readAccount() async throws -> AccountResponse {
        let connection = try await readyConnection()
        return try await connection.request(method: "account/read", params: .object(["refreshToken": .bool(false)]))
    }

    public func readRateLimits() async throws -> RateLimitsResponse {
        let connection = try await readyConnection()
        return try await connection.request(method: "account/rateLimits/read", params: .object(["excludeResetCreditDetails": .bool(true)]))
    }

    public func startLogin() async throws -> LoginResponse {
        let connection = try await readyConnection()
        return try await connection.request(method: "account/login/start", params: .object([
            "type": .string("chatgpt"), "useHostedLoginSuccessPage": .bool(true), "appBrand": .string("codex")
        ]))
    }

    public func cancelLogin(id: String) async throws {
        let connection = try await readyConnection()
        let _: EmptyResponse = try await connection.request(method: "account/login/cancel", params: .object(["loginId": .string(id)]))
    }

    public func disconnect() async {
        generation = UUID()
        let previous = connection
        connection = nil
        configuredExecutable = nil
        startupTask?.cancel()
        startupTask = nil
        eventTask?.cancel()
        eventTask = nil
        await previous?.stop()
    }

    private func readyConnection() async throws -> JSONRPCConnection {
        if let startupTask { try await startupTask.value }
        guard let connection else { throw CodexConnectionError.notConnected }
        return connection
    }

    private func handle(_ event: RPCEvent, generation: UUID) async {
        guard self.generation == generation else { return }
        switch event {
        case .notification(let method, let params):
            switch method {
            case "account/rateLimits/updated": eventContinuation.yield(.rateLimitsChanged)
            case "account/updated": eventContinuation.yield(.accountChanged)
            case "account/login/completed":
                if let login = try? JSONDecoder().decode(LoginCompletion.self, from: params) {
                    eventContinuation.yield(.loginCompleted(loginId: login.loginId, success: login.success, error: login.error))
                }
            default: break
            }
        case .disconnected(let message):
            eventContinuation.yield(.disconnected(message))
            await disconnect()
        }
    }

    private struct EmptyResponse: Decodable, Sendable { }
    private struct LoginCompletion: Decodable, Sendable {
        let loginId: String?
        let success: Bool
        let error: String?
    }
}
