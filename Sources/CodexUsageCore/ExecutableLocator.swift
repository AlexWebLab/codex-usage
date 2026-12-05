import Foundation

public struct CodexExecutable: Sendable, Equatable {
    public let entrypoint: URL
    public let executableURL: URL
    public let arguments: [String]

    public init(entrypoint: URL, executableURL: URL, arguments: [String] = []) {
        self.entrypoint = entrypoint
        self.executableURL = executableURL
        self.arguments = arguments
    }
}

public enum ExecutableLocator {
    public enum DiscoveryError: LocalizedError, Sendable {
        case missing
        case invalidPath(String)
        case nodeMissing(String)

        public var errorDescription: String? {
            switch self {
            case .missing:
                "Codex CLI was not found. Install it with Homebrew or npm, or choose its executable in Settings."
            case .invalidPath(let path):
                "The selected Codex executable is unavailable: \(path)"
            case .nodeMissing(let path):
                "This Codex installation needs Node.js, but its Node executable could not be found near \(path). Choose a native Codex executable or reinstall the CLI."
            }
        }
    }

    public static func discover(overridePath: String? = nil) throws -> CodexExecutable {
        let manager = FileManager.default
        if let path = overridePath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            return try resolve(entrypoint: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }

        let home = manager.homeDirectoryForCurrentUser
        var candidates = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        candidates += (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map { String($0) + "/codex" }
        candidates += [".local/bin/codex", ".npm-global/bin/codex", "bin/codex"]
            .map { home.appendingPathComponent($0).path }

        let versions = home.appendingPathComponent(".nvm/versions/node")
        if let entries = try? manager.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil) {
            candidates += entries.sorted {
                $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending
            }.map { $0.appendingPathComponent("bin/codex").path }
        }

        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted && manager.isExecutableFile(atPath: path) {
            if let result = try? resolve(entrypoint: URL(fileURLWithPath: path)) { return result }
        }
        throw DiscoveryError.missing
    }

    // Resolve each launch rather than persisting npm's version-specific vendor path.
    static func resolve(entrypoint: URL) throws -> CodexExecutable {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: entrypoint.path, isDirectory: &isDirectory),
              !isDirectory.boolValue, manager.isExecutableFile(atPath: entrypoint.path) else {
            throw DiscoveryError.invalidPath(entrypoint.path)
        }
        let resolved = entrypoint.resolvingSymlinksInPath()
        let package = resolved.deletingLastPathComponent().deletingLastPathComponent()
        if isCodexPackage(package) {
            #if arch(arm64)
            let platform = "codex-darwin-arm64"
            let target = "aarch64-apple-darwin"
            #else
            let platform = "codex-darwin-x64"
            let target = "x86_64-apple-darwin"
            #endif
            let nativeCandidates = [
                package.appendingPathComponent("node_modules/@openai/\(platform)/vendor/\(target)/bin/codex"),
                package.deletingLastPathComponent().appendingPathComponent("\(platform)/vendor/\(target)/bin/codex"),
                package.appendingPathComponent("vendor/\(target)/bin/codex")
            ]
            for native in nativeCandidates where manager.isExecutableFile(atPath: native.path) {
                return CodexExecutable(entrypoint: entrypoint, executableURL: native.resolvingSymlinksInPath())
            }
        }

        let handle = try? FileHandle(forReadingFrom: resolved)
        let prefix = (try? handle?.read(upToCount: 256)) ?? Data()
        try? handle?.close()
        let header = String(decoding: prefix, as: UTF8.self)
        if resolved.pathExtension == "js" || header.hasPrefix("#!/usr/bin/env node") {
            var nodeCandidates = [entrypoint.deletingLastPathComponent().appendingPathComponent("node")]
            var ancestor = resolved.deletingLastPathComponent()
            for _ in 0..<8 {
                nodeCandidates.append(ancestor.appendingPathComponent("bin/node"))
                ancestor.deleteLastPathComponent()
            }
            nodeCandidates += [URL(fileURLWithPath: "/opt/homebrew/bin/node"), URL(fileURLWithPath: "/usr/local/bin/node")]
            if let node = nodeCandidates.first(where: { manager.isExecutableFile(atPath: $0.path) }) {
                return CodexExecutable(entrypoint: entrypoint, executableURL: node, arguments: [resolved.path])
            }
            throw DiscoveryError.nodeMissing(entrypoint.path)
        }
        return CodexExecutable(entrypoint: entrypoint, executableURL: resolved)
    }

    private static func isCodexPackage(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("package.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object["name"] as? String == "@openai/codex"
    }
}
