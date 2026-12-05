import SwiftUI
import CodexUsageCore

// Select the property wrapper explicitly: the macOS 27 SDK also exports a State
// macro whose plug-in is not included with the standalone Command Line Tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

struct UsagePopover: View {
    @Bindable var store: UsageStore
    @ViewState private var settingsExpanded = false
    @ViewState private var advancedExpanded = false

    init(store: UsageStore, settingsExpanded: Bool = false, advancedExpanded: Bool = false) {
        self.store = store
        _settingsExpanded = ViewState(initialValue: settingsExpanded)
        _advancedExpanded = ViewState(initialValue: advancedExpanded)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            ViewThatFits(in: .vertical) {
                content(now: context.date)
                ScrollView(.vertical) {
                    content(now: context.date)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(width: 340)
            .frame(maxHeight: 660)
            // Preserve the content's ideal height during menu-window sizing;
            // otherwise the flexible scroll fallback can collapse to zero.
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            Task { await store.refresh() }
        }
    }

    private func content(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            allowanceContent(now: now)

            if let error = store.errorMessage {
                Label {
                    Text(error)
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                }
                .font(.caption)
                .foregroundStyle(store.isStale ? Color.orange : Color.secondary)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
                .help(error)
                .accessibilityLabel("Connection message: \(error)")
            }

            if store.pendingLoginID != nil {
                pendingSignIn
            } else if store.needsSignIn && !store.isCodexMissing {
                Button {
                    Task { await store.signIn() }
                } label: {
                    Label("Sign in with ChatGPT", systemImage: "person.crop.circle.badge.checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.isRefreshing)
            }

            Divider()
            settings
            footer
        }
        .padding(20)
        .frame(width: 340)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Codex Usage")
                    .font(.headline)
                    .lineLimit(1)
                if let email = store.account?.email, !email.isEmpty {
                    Text(email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if let plan = store.account?.planType, !plan.isEmpty {
                    Text("Plan: \(planName(plan))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help("Account plan reported by Codex: \(planName(plan))")
                }
                if !store.isUsageConnected {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(connectionColor)
                            .frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                        Text(store.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 0)
        }
    }

    private var connectionColor: Color {
        if store.isStale { return .orange }
        return .secondary
    }

    private func planName(_ rawValue: String) -> String {
        switch rawValue.lowercased() {
        case "prolite", "pro_lite": "Pro Lite"
        default: rawValue.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    @ViewBuilder
    private func allowanceContent(now: Date) -> some View {
        if let limits = store.limits, limits.primary != nil || limits.secondary != nil {
            VStack(spacing: 18) {
                if let primary = limits.primary {
                    UsageWindowRow(window: primary, fallbackLabel: "Primary", now: now, isStale: store.isStale)
                }
                if let secondary = limits.secondary {
                    UsageWindowRow(window: secondary, fallbackLabel: "Secondary", now: now, isStale: store.isStale)
                }
            }
        } else {
            VStack(spacing: 7) {
                Image(systemName: store.isRefreshing ? "arrow.triangle.2.circlepath" : "gauge.with.needle")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text(emptyTitle)
                    .font(.subheadline.weight(.medium))
                Text(emptyExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    private var emptyTitle: String {
        if store.isRefreshing { return "Checking your allowance…" }
        if store.isCodexMissing { return "Codex CLI required" }
        if store.pendingLoginID != nil { return "Sign-in in progress" }
        if store.needsSignIn { return "Sign in to see your allowance" }
        if store.errorMessage != nil { return "Codex connection unavailable" }
        if store.account?.type == "chatgpt" { return "Allowance unavailable" }
        return "Your allowance, at a glance"
    }

    private var emptyExplanation: String {
        if store.isRefreshing { return "Reading your account and allowance." }
        if store.isCodexMissing {
            return "Install Codex CLI with Homebrew or npm, then refresh. If it’s already installed, choose it in Settings → Advanced."
        }
        if store.pendingLoginID != nil { return "Your allowance will appear after sign-in." }
        if store.needsSignIn {
            return "Sign in with your ChatGPT account to view its Codex allowance."
        }
        if store.errorMessage != nil {
            return "Try refreshing to reconnect. Connection controls are in Settings → Advanced."
        }
        if store.account?.type == "chatgpt" { return "Codex hasn’t reported a usage window yet. Try refreshing." }
        return "Your existing Codex CLI sign-in is detected automatically."
    }

    private var pendingSignIn: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Complete sign-in in your browser")
                .font(.caption)
            Spacer(minLength: 2)
            Button("Cancel") {
                Task { await store.cancelSignIn() }
            }
            .controlSize(.small)
            .accessibilityLabel("Cancel sign-in")
        }
    }

    private var settings: some View {
        DisclosureGroup(isExpanded: $settingsExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Launch at login", isOn: Binding(
                    get: { store.launchAtLoginEnabled },
                    set: { store.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                if let message = store.launchAtLoginMessage {
                    settingHelp(message, buttonTitle: "Open Login Items", action: MacServices.openLoginItemsSettings)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Low allowance alerts", isOn: Binding(
                        get: { store.alertsEnabled },
                        set: { enabled in Task { await store.setAlertsEnabled(enabled) } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    Text("At 20%, 10%, and 5% remaining")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let message = store.notificationMessage {
                    settingHelp(message, buttonTitle: "Notification Settings", action: MacServices.openNotificationSettings)
                }

                advancedSettings
            }
            .padding(.top, 10)
        } label: {
            Label("Settings", systemImage: "gearshape")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var advancedSettings: some View {
        DisclosureGroup(isExpanded: $advancedExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Usage is read through your installed Codex CLI. Its ChatGPT sign-in is shared with this app.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Codex executable")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button("Choose…", action: store.chooseExecutable)
                            .controlSize(.small)
                            .disabled(store.isRefreshing || store.pendingLoginID != nil)
                    }
                    Text(store.cliPath ?? "Automatically find an installed Codex CLI")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button("Use automatic discovery", action: store.useAutomaticExecutable)
                        .buttonStyle(.link)
                        .font(.caption2)
                        .disabled(store.isRefreshing || store.pendingLoginID != nil)
                }

                Button("Reconnect") {
                    Task { await store.reconnect() }
                }
                .controlSize(.small)
                .disabled(store.isRefreshing || store.pendingLoginID != nil)
            }
            .padding(.top, 8)
        } label: {
            Text("Advanced")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func settingHelp(_ message: String, buttonTitle: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
                .help(message)
            Button(buttonTitle, action: action)
                .buttonStyle(.link)
                .font(.caption2)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                Task { await store.refresh() }
            } label: {
                if store.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .keyboardShortcut("r", modifiers: .command)
            .help("Refresh allowance (⌘R)")
            .accessibilityLabel("Refresh allowance")

            if let lastUpdated = store.lastUpdated {
                Text("Updated \(lastUpdated.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("Refreshes every minute")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button("Quit", action: store.quit)
                .font(.caption)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .keyboardShortcut("q", modifiers: .command)
        }
    }
}

private struct UsageWindowRow: View {
    let window: RateLimitWindow
    let fallbackLabel: String
    let now: Date
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(window.shortLabel(fallback: fallbackLabel)) allowance")
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 4)
                Text("\(window.remainingPercent)%")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isStale ? Color.secondary : allowanceColor)
                Text("left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: Double(window.remainingPercent), total: 100)
                .tint(isStale ? .secondary : allowanceColor)
                .accessibilityLabel("\(window.shortLabel(fallback: fallbackLabel)) remaining allowance")
                .accessibilityValue("\(window.remainingPercent) percent\(isStale ? ", last known reading" : "")")

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(UsageFormatting.countdown(to: window.resetDate, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 0)
                if isStale {
                    Text("Last known")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            if let resetDate = window.resetDate {
                Text(resetDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("Exact reset time in your local time zone")
                    .accessibilityLabel("Reset time: \(resetDate.formatted(date: .complete, time: .shortened))")
            }
        }
    }

    private var allowanceColor: Color {
        if window.remainingPercent <= 10 { return .red }
        if window.remainingPercent <= 20 { return .orange }
        return .accentColor
    }
}
