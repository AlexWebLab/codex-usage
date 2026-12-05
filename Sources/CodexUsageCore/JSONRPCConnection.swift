import Foundation
import Darwin

enum RPCValue: Encodable, Sendable {
    case string(String)
    case bool(Bool)
    case integer(Int)
    case object([String: RPCValue])

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

public enum CodexConnectionError: LocalizedError, Sendable, Equatable {
    case notConnected
    case timedOut(String)
    case processExited(Int32?)
    case invalidMessage
    case outputTooLarge
    case server(code: Int, message: String)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: "Codex is not connected. Try reconnecting."
        case .timedOut(let method): "Codex did not respond to \(method). Check your connection and try again."
        case .processExited(let status): "Codex stopped unexpectedly\(status.map { " (exit \($0))" } ?? ""). Try reconnecting."
        case .invalidMessage: "Codex returned an unreadable response. Update the Codex CLI and reconnect."
        case .outputTooLarge: "Codex returned an unexpectedly large response. Update the CLI and reconnect."
        case .server(let code, let message):
            if code == -32601 { "This Codex CLI does not support the required account methods. Update the CLI and reconnect." }
            else { message }
        case .launchFailed(let reason): "Codex could not start: \(reason)"
        }
    }
}

enum RPCEvent: Sendable {
    case notification(method: String, params: Data)
    case disconnected(String)
}

/// Foundation's read(upToCount:) buffers persistent pipes on this runtime;
/// availableData instead can raise an ObjC exception during concurrent close.
/// A nonblocking POSIX read avoids both. The lock protects descriptor lifetime
/// so close cannot recycle the descriptor while a callback is using it.
private final class PipeReader: @unchecked Sendable {
    enum Chunk { case bytes(Data), end, retry }

    private let handle: FileHandle
    private let descriptor: Int32
    private let lock = NSLock()
    private var isClosed = false

    init(_ handle: FileHandle) throws {
        self.handle = handle
        descriptor = handle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func start(_ consume: @escaping @Sendable (Result<Chunk, any Error>) -> Void) {
        handle.readabilityHandler = { [weak self] _ in
            guard let self else { return }
            do { consume(.success(try readChunk())) }
            catch { consume(.failure(error)) }
        }
    }

    private func readChunk() throws -> Chunk {
        try lock.withLock {
            guard !isClosed else { return .end }
            var bytes = [UInt8](repeating: 0, count: 64 * 1_024)
            let count = bytes.withUnsafeMutableBytes { buffer in
                Darwin.read(descriptor, buffer.baseAddress, buffer.count)
            }
            if count > 0 { return .bytes(Data(bytes.prefix(count))) }
            if count == 0 { return .end }
            if errno == EAGAIN || errno == EINTR { return .retry }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func close() {
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            handle.readabilityHandler = nil
            try? handle.close()
        }
    }
}

/// Owns one subprocess. All wire parsing and pending-request mutations are actor isolated.
actor JSONRPCConnection {
    nonisolated let events: AsyncStream<RPCEvent>
    private let eventContinuation: AsyncStream<RPCEvent>.Continuation
    private let requestTimeout: Duration
    private var process: Process?
    private var input: FileHandle?
    private var output: PipeReader?
    private var errorOutput: PipeReader?
    private var readerTask: Task<Void, Never>?
    private var terminationTask: Task<Void, Never>?
    private var nextID = 1
    private var generation = UUID()
    private var pending: [Int: Pending] = [:]
    private var isClosed = false

    private struct Pending {
        let continuation: CheckedContinuation<Data, any Error>
        let timeout: Task<Void, Never>
    }

    init(requestTimeout: Duration = .seconds(15)) {
        let stream = AsyncStream<RPCEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        events = stream.stream
        eventContinuation = stream.continuation
        self.requestTimeout = requestTimeout
    }

    func start(executable: URL, arguments: [String], extraPath: [String] = []) throws {
        try Task.checkCancellation()
        guard !isClosed else { throw CodexConnectionError.notConnected }
        guard process == nil else { return }
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (extraPath + [environment["PATH"] ?? "", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]).joined(separator: ":")
        child.environment = environment
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = stderr
        let outputReader = try PipeReader(stdout.fileHandleForReading)
        let errorReader = try PipeReader(stderr.fileHandleForReading)
        do { try child.run() }
        catch { throw CodexConnectionError.launchFailed(error.localizedDescription) }

        process = child
        input = stdin.fileHandleForWriting
        output = outputReader
        errorOutput = errorReader
        let currentGeneration = generation
        let chunks = AsyncThrowingStream<Data, any Error>.makeStream(bufferingPolicy: .bufferingOldest(64))
        // AsyncBytes can buffer a persistent pipe indefinitely under the CLT
        // Foundation runtime. Yield available chunks synchronously, then consume
        // one ordered stream rather than enqueueing an actor task per callback.
        outputReader.start { result in
            switch result {
            case .success(.bytes(let data)):
                if case .dropped = chunks.continuation.yield(data) {
                    chunks.continuation.finish(throwing: CodexConnectionError.outputTooLarge)
                }
            case .success(.end):
                chunks.continuation.finish()
                outputReader.close()
            case .success(.retry): break
            case .failure(let error):
                chunks.continuation.finish(throwing: error)
                outputReader.close()
            }
        }
        readerTask = Task { [weak self] in
            var buffer = Data()
            do {
                for try await chunk in chunks.stream {
                    try Task.checkCancellation()
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of: 10) {
                        let line = Data(buffer[..<newline])
                        buffer.removeSubrange(buffer.startIndex...newline)
                        guard line.count <= 1_048_576 else {
                            await self?.fail(.outputTooLarge, generation: currentGeneration)
                            return
                        }
                        if !line.isEmpty { await self?.receive(line, generation: currentGeneration) }
                    }
                    if buffer.count > 1_048_576 {
                        await self?.fail(.outputTooLarge, generation: currentGeneration)
                        return
                    }
                }
                if !buffer.isEmpty { await self?.receive(buffer, generation: currentGeneration) }
            } catch let error as CodexConnectionError {
                await self?.fail(error, generation: currentGeneration)
                return
            } catch {
                // Intentional close/cancellation is filtered by generation below.
            }
            await self?.outputEnded(generation: currentGeneration)
        }
        // Drain stderr without persisting it: CLI diagnostics may contain account details.
        errorReader.start { result in
            switch result {
            case .success(.end), .failure: errorReader.close()
            case .success(.bytes), .success(.retry): break
            }
        }
    }

    func request<Result: Decodable & Sendable>(
        method: String, params: RPCValue = .object([:]), as type: Result.Type = Result.self
    ) async throws -> Result {
        let data = try await requestData(method: method, params: params)
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw CodexConnectionError.invalidMessage }
    }

    private func requestData(method: String, params: RPCValue) async throws -> Data {
        guard process != nil, input != nil else { throw CodexConnectionError.notConnected }
        let id = nextID
        nextID += 1
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self, requestTimeout] in
                    do { try await Task.sleep(for: requestTimeout) }
                    catch { return }
                    await self?.expire(id: id, method: method)
                }
                pending[id] = Pending(continuation: continuation, timeout: timeout)
                do {
                    try write(.object(["id": .integer(id), "method": .string(method), "params": params]))
                } catch {
                    complete(id: id, result: .failure(error))
                }
            }
        } onCancel: {
            Task { await self.cancel(id: id) }
        }
    }

    func notify(method: String, params: RPCValue = .object([:])) throws {
        try write(.object(["method": .string(method), "params": params]))
    }

    func stop() async {
        close(error: CodexConnectionError.notConnected, notify: false)
        eventContinuation.finish()
        // Await bounded cleanup so an application termination callback can safely
        // return after disconnecting, including when the child ignores SIGTERM.
        await terminationTask?.value
    }

    private func write(_ value: RPCValue) throws {
        guard let input, process?.isRunning == true else { throw CodexConnectionError.notConnected }
        var data = try JSONEncoder().encode(value)
        data.append(10)
        try input.write(contentsOf: data)
    }

    private func receive(_ data: Data, generation: UUID) {
        guard self.generation == generation, process != nil else { return }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            fail(.invalidMessage, generation: generation)
            return
        }
        if let method = object["method"] as? String {
            if let id = object["id"] {
                // Account-only clients never approve server-initiated tool requests.
                if let input, let response = try? JSONSerialization.data(withJSONObject: [
                    "id": id, "error": ["code": -32601, "message": "Method not supported by Codex Usage"]
                ]) {
                    try? input.write(contentsOf: response + Data([10]))
                }
            } else {
                let params = object["params"] ?? [:]
                if let encoded = try? JSONSerialization.data(withJSONObject: params, options: .fragmentsAllowed) {
                    eventContinuation.yield(.notification(method: method, params: encoded))
                }
            }
            return
        }
        guard let number = object["id"] as? NSNumber else { return }
        let id = number.intValue
        if let error = object["error"] as? [String: Any] {
            complete(id: id, result: .failure(CodexConnectionError.server(
                code: error["code"] as? Int ?? -1,
                message: String((error["message"] as? String ?? "Codex could not complete the request.").prefix(600))
            )))
        } else if let result = object["result"],
                  let encoded = try? JSONSerialization.data(withJSONObject: result, options: .fragmentsAllowed) {
            complete(id: id, result: .success(encoded))
        } else {
            complete(id: id, result: .failure(CodexConnectionError.invalidMessage))
        }
    }

    private func complete(id: Int, result: Result<Data, any Error>) {
        guard let item = pending.removeValue(forKey: id) else { return }
        item.timeout.cancel()
        item.continuation.resume(with: result)
    }

    private func cancel(id: Int) { complete(id: id, result: .failure(CancellationError())) }

    private func expire(id: Int, method: String) {
        complete(id: id, result: .failure(CodexConnectionError.timedOut(method)))
    }

    private func fail(_ error: CodexConnectionError, generation: UUID) {
        guard self.generation == generation else { return }
        close(error: error, notify: true)
    }

    private func outputEnded(generation: UUID) {
        guard self.generation == generation, let process else { return }
        let status = process.isRunning ? nil : process.terminationStatus
        close(error: CodexConnectionError.processExited(status), notify: true)
    }

    private func close(error: any Error, notify: Bool) {
        isClosed = true
        generation = UUID()
        let child = process
        process = nil
        readerTask?.cancel()
        readerTask = nil
        try? input?.close()
        output?.close()
        errorOutput?.close()
        input = nil
        output = nil
        errorOutput = nil
        for id in Array(pending.keys) { complete(id: id, result: .failure(error)) }
        if let child, child.isRunning {
            child.terminate()
            // This unstructured cleanup task intentionally survives cancellation
            // of a request or the event consumer that initiated disconnect.
            terminationTask = Task {
                let clock = ContinuousClock()
                let gracefulDeadline = clock.now.advanced(by: .milliseconds(500))
                while child.isRunning, clock.now < gracefulDeadline {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                let reapDeadline = clock.now.advanced(by: .milliseconds(250))
                while child.isRunning, clock.now < reapDeadline {
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }
        if notify { eventContinuation.yield(.disconnected(error.localizedDescription)) }
    }
}
