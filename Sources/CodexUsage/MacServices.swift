import AppKit
import CodexUsageCore
import OSLog
import ServiceManagement
import UserNotifications

@MainActor
final class MacServices: NSObject, UNUserNotificationCenterDelegate {
    private let logger = Logger(subsystem: "com.codexusage.app", category: "MacServices")
    private lazy var notificationCenter: UNUserNotificationCenter = {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }()

    func loginStatus() -> (enabled: Bool, message: String?) {
        switch SMAppService.mainApp.status {
        case .enabled:
            return (true, nil)
        case .requiresApproval:
            return (false, "Allow Codex Usage in System Settings → General → Login Items.")
        case .notFound:
            return (false, "Move Codex Usage.app to Applications before enabling launch at login.")
        case .notRegistered:
            return (false, nil)
        @unknown default:
            return (false, "Check Codex Usage in System Settings → General → Login Items.")
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) -> (enabled: Bool, message: String?) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled && service.status != .requiresApproval {
                    try service.register()
                }
            } else if service.status != .notRegistered {
                try service.unregister()
            }
            return loginStatus()
        } catch {
            logger.error("Login registration failed: \(error.localizedDescription, privacy: .public)")
            return (
                service.status == .enabled,
                "Couldn’t change launch at login: \(error.localizedDescription) You can add Codex Usage.app manually in System Settings → General → Login Items."
            )
        }
    }

    func requestAlertsAuthorization() async -> (enabled: Bool, message: String?) {
        let settings = await notificationCenter.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return (true, nil)
        case .denied:
            return (false, "Notifications are disabled for Codex Usage. Allow them in System Settings to enable alerts.")
        case .notDetermined:
            do {
                let authorized = try await notificationCenter.requestAuthorization(options: [.alert, .sound])
                return authorized
                    ? (true, nil)
                    : (false, "Allow notifications in System Settings to enable low allowance alerts.")
            } catch {
                logger.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
                return (false, "Couldn’t enable notifications: \(error.localizedDescription)")
            }
        @unknown default:
            return (false, "Check notification permissions for Codex Usage in System Settings.")
        }
    }

    func postAlerts(_ alerts: [UsageAlert]) async {
        guard !alerts.isEmpty else { return }
        let settings = await notificationCenter.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return
        }

        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = "Codex allowance running low"
            content.body = "\(alert.windowLabel): \(alert.remainingPercent)% remaining."
            content.sound = .default
            content.threadIdentifier = "codex-allowance"
            let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
            do {
                try await notificationCenter.add(request)
            } catch {
                logger.error("Couldn’t deliver allowance alert: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static func openNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}
