import Foundation

public struct UsageAlert: Identifiable, Equatable, Sendable {
    public let id: String
    public let windowLabel: String
    public let remainingPercent: Int
    public let threshold: Int

    public init(id: String, windowLabel: String, remainingPercent: Int, threshold: Int) {
        self.id = id
        self.windowLabel = windowLabel
        self.remainingPercent = remainingPercent
        self.threshold = threshold
    }
}

/// Tracks confirmed readings only. The caller excludes stale or failed reads.
public struct AlertTracker: Sendable {
    private enum WindowKind: String, CaseIterable {
        case primary, secondary

        var fallbackLabel: String { self == .primary ? "Primary" : "Secondary" }
    }

    private struct Reading: Sendable {
        let remainingPercent: Int
        let resetsAt: TimeInterval?
        var delivered: Set<Int>
    }

    private static let thresholds = [20, 10, 5]
    private var accountKey: String?
    private var readings: [WindowKind: Reading] = [:]

    public init() {}

    public mutating func reset() {
        accountKey = nil
        readings.removeAll()
    }

    public mutating func evaluate(
        snapshot: RateLimitSnapshot,
        accountKey: String,
        now: Date = .now
    ) -> [UsageAlert] {
        if self.accountKey != accountKey {
            reset()
            self.accountKey = accountKey
        }

        var alerts: [UsageAlert] = []
        for kind in WindowKind.allCases {
            let window = kind == .primary ? snapshot.primary : snapshot.secondary
            guard let window else {
                readings.removeValue(forKey: kind)
                continue
            }

            // A reading whose reset deadline has elapsed is awaiting confirmation of replenishment.
            if let date = window.resetDate, date <= now {
                readings.removeValue(forKey: kind)
                continue
            }

            let remaining = window.remainingPercent
            let previous = readings[kind]
            let changedWindow = previous?.resetsAt != window.resetsAt
            let unreportedReset = window.resetsAt == nil && previous.map { remaining > $0.remainingPercent } == true
            guard let previous, !changedWindow, !unreportedReset else {
                readings[kind] = Reading(
                    remainingPercent: remaining,
                    resetsAt: window.resetsAt,
                    delivered: Set(Self.thresholds.filter { remaining <= $0 })
                )
                continue
            }

            let crossed = Self.thresholds.filter {
                previous.remainingPercent > $0 && remaining <= $0 && !previous.delivered.contains($0)
            }
            readings[kind] = Reading(
                remainingPercent: remaining,
                resetsAt: window.resetsAt,
                delivered: previous.delivered.union(crossed)
            )

            // A large jump produces one notification at the most urgent crossed threshold.
            if let threshold = crossed.min() {
                alerts.append(UsageAlert(
                    id: UUID().uuidString,
                    windowLabel: window.shortLabel(fallback: kind.fallbackLabel),
                    remainingPercent: remaining,
                    threshold: threshold
                ))
            }
        }
        return alerts
    }
}
