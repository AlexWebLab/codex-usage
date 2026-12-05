import AppKit
import CodexUsageCore
import ServiceManagement
import SwiftUI

@main
enum EntryPoint {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--render-preview"), arguments.indices.contains(index + 1) {
            let application = NSApplication.shared
            application.setActivationPolicy(.accessory)
            let content = UsagePopover(store: UsageStore.preview())
                .background(Color(nsColor: .windowBackgroundColor))
            // Cache an actual AppKit-hosted view so native controls render too.
            let host = NSHostingView(rootView: content)
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                print("Could not render the preview.")
                exit(1)
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard
                  let data = bitmap.representation(using: .png, properties: [:]) else {
                print("Could not render the preview.")
                exit(1)
            }
            do { try data.write(to: URL(fileURLWithPath: arguments[index + 1])) }
            catch { print(error.localizedDescription); exit(1) }
        } else if arguments.contains("--enable-launch-at-login") {
            _ = NSApplication.shared
            let result = MacServices().setLaunchAtLogin(true)
            guard result.enabled else {
                print(result.message ?? "Launch at login could not be enabled.")
                exit(2)
            }
            print("Launch at login is enabled.")
        } else if arguments.contains("--check-login-item") {
            _ = NSApplication.shared
            let services = MacServices()
            let before = services.loginStatus()
            if before.enabled {
                print("Launch at login is already enabled; leaving it unchanged.")
            } else if SMAppService.mainApp.status == .requiresApproval {
                print("Login item status: \(before.message ?? "Approval is required in System Settings.")")
                exit(2)
            } else {
                let registered = services.setLaunchAtLogin(true)
                let restored = services.setLaunchAtLogin(false)
                print(registered.enabled ? "Login registration succeeded." : "Login registration: \(registered.message ?? "unavailable")")
                guard !restored.enabled, restored.message == nil else {
                    print("Could not restore disabled state: \(restored.message ?? "check Login Items in System Settings")")
                    exit(1)
                }
                print("Launch at login restored to disabled.")
                if !registered.enabled { exit(2) }
            }
        } else if arguments.contains("--diagnose") {
            Task {
                let result = await Diagnostics.run(arguments: arguments)
                exit(result)
            }
            RunLoop.main.run()
        } else {
            CodexUsageApp.main()
        }
    }
}

struct CodexUsageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let store = UsageStore.shared

    var body: some Scene {
        MenuBarExtra {
            #if DEBUG
            UsagePopover(store: store, settingsExpanded: PopoverProbe.settingsExpanded)
            #else
            UsagePopover(store: store)
            #endif
        } label: {
            UsageMenuLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct UsageMenuLabel: View {
    let store: UsageStore

    var body: some View {
        Group {
            if let image = labelImage {
                Image(nsImage: image)
                    .renderingMode(.template)
            } else {
                Text(store.menuTitle)
                    .monospacedDigit()
            }
        }
        .accessibilityLabel("Codex remaining allowance: \(store.menuTitle)")
        .help("Codex Usage — remaining allowance")
    }

    private var labelImage: NSImage? {
        // MenuBarExtra extracts separate image/title fields from an HStack,
        // discarding its alignment. Render one template so both glyphs retain
        // their shared layout and macOS still supplies the menu-bar tint.
        let content = HStack(spacing: 5) {
            Image(systemName: "gauge.with.needle")
                .symbolRenderingMode(.monochrome)
            Text(store.menuTitle)
                .monospacedDigit()
        }
        .font(.system(size: NSFont.menuBarFont(ofSize: 0).pointSize))
        .foregroundStyle(.black)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = renderer.nsImage
        image?.isTemplate = true
        image?.accessibilityDescription = "Codex remaining allowance: \(store.menuTitle)"
        return image
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        UsageStore.shared.start()
        #if DEBUG
        if CommandLine.arguments.contains("--probe-popover") {
            if CommandLine.arguments.contains("--probe-light") {
                NSApplication.shared.appearance = NSAppearance(named: .aqua)
            }
            Task { await PopoverProbe.run() }
        }
        #endif
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await UsageStore.shared.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

enum Diagnostics {
    static func run(arguments: [String]) async -> Int32 {
        let client = CodexClient()
        do {
            let overridePath: String?
            if let index = arguments.firstIndex(of: "--codex-path"), arguments.indices.contains(index + 1) {
                overridePath = arguments[index + 1]
            } else { overridePath = nil }
            let executable = try ExecutableLocator.discover(overridePath: overridePath)
            print("Codex executable: \(executable.entrypoint.path)")
            try await client.connect(executable: executable)
            let response = try await client.readAccount()
            guard let account = response.account else {
                print("No Codex account is signed in. Open the app and choose Sign in with ChatGPT.")
                await client.disconnect()
                return 2
            }
            print("Account type: \(account.type); plan: \(account.planType ?? "unknown")")
            guard account.type == "chatgpt" else {
                print("ChatGPT sign-in is required for plan allowance.")
                await client.disconnect()
                return 2
            }
            let limits = try await client.readRateLimits().codexLimits
            let windows: [(RateLimitWindow?, String)] = [(limits.primary, "Primary"), (limits.secondary, "Secondary")]
            for (window, fallback) in windows {
                guard let window else { continue }
                print("\(window.shortLabel(fallback: fallback)): \(window.remainingPercent)% remaining; \(UsageFormatting.countdown(to: window.resetDate))")
            }
            if limits.primary == nil && limits.secondary == nil { print("No usage windows reported.") }
            await client.disconnect()
            return 0
        } catch {
            print("Connection failed: \(error.localizedDescription)")
            await client.disconnect()
            return 1
        }
    }
}
