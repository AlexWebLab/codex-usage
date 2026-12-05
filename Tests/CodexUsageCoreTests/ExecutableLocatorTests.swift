import Foundation
import Testing
@testable import CodexUsageCore

@Suite("CLI executable discovery")
struct ExecutableLocatorTests {
    @Test func `manual override rejects missing executables and directories`() throws {
        #expect(throws: ExecutableLocator.DiscoveryError.self) {
            try ExecutableLocator.discover(overridePath: "/nonexistent/codex-\(UUID())")
        }
        #expect(throws: ExecutableLocator.DiscoveryError.self) {
            try ExecutableLocator.discover(overridePath: FileManager.default.temporaryDirectory.path)
        }
    }

    @Test func `direct native executables do not require a shell PATH`() throws {
        let executable = try ExecutableLocator.discover(overridePath: "/bin/echo")
        #expect(executable.executableURL == URL(fileURLWithPath: "/bin/echo").resolvingSymlinksInPath())
        #expect(executable.arguments.isEmpty)
    }

    @Test func `npm entrypoint resolves the native platform package each launch`() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("codex-locator-\(UUID())")
        defer { try? manager.removeItem(at: directory) }
        let package = directory.appendingPathComponent("lib/node_modules/@openai/codex")
        let script = package.appendingPathComponent("bin/codex.js")
        let entrypoint = directory.appendingPathComponent("bin/codex")
        #if arch(arm64)
        let native = package.appendingPathComponent("node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex")
        #else
        let native = package.appendingPathComponent("node_modules/@openai/codex-darwin-x64/vendor/x86_64-apple-darwin/bin/codex")
        #endif
        for parent in [script.deletingLastPathComponent(), entrypoint.deletingLastPathComponent(), native.deletingLastPathComponent()] {
            try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try #"{"name":"@openai/codex"}"#.write(to: package.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "#!/usr/bin/env node\n".write(to: script, atomically: true, encoding: .utf8)
        try "#!/bin/sh\n".write(to: native, atomically: true, encoding: .utf8)
        for url in [script, native] { try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        try manager.createSymbolicLink(at: entrypoint, withDestinationURL: script)
        let result = try ExecutableLocator.resolve(entrypoint: entrypoint)
        #expect(result.entrypoint == entrypoint)
        #expect(result.executableURL == native)
        #expect(result.arguments.isEmpty)
    }

    @Test func `npm shim fallback uses its absolute sibling Node executable`() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("codex-node-\(UUID())")
        defer { try? manager.removeItem(at: directory) }
        let entrypoint = directory.appendingPathComponent("bin/codex")
        let node = directory.appendingPathComponent("bin/node")
        try manager.createDirectory(at: entrypoint.deletingLastPathComponent(), withIntermediateDirectories: true)
        for url in [entrypoint, node] {
            try "#!/usr/bin/env node\n".write(to: url, atomically: true, encoding: .utf8)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let result = try ExecutableLocator.resolve(entrypoint: entrypoint)
        #expect(result.executableURL == node)
        #expect(result.arguments == [entrypoint.path])
    }
}
