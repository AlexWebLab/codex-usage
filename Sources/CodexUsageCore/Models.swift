import Foundation

/// Account information returned by Codex. Unknown account types remain decodable.
public struct CodexAccount: Codable, Equatable, Sendable {
    public let type: String
    public let email: String?
    public let planType: String?

    public init(type: String, email: String? = nil, planType: String? = nil) {
        self.type = type
        self.email = email
        self.planType = planType
    }
}

public struct AccountResponse: Codable, Equatable, Sendable {
    public let account: CodexAccount?
    public let requiresOpenaiAuth: Bool

    public init(account: CodexAccount?, requiresOpenaiAuth: Bool = true) {
        self.account = account
        self.requiresOpenaiAuth = requiresOpenaiAuth
    }

    private enum CodingKeys: String, CodingKey {
        case account, requiresOpenaiAuth
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        account = try values.decodeIfPresent(CodexAccount.self, forKey: .account)
        requiresOpenaiAuth = try values.decodeIfPresent(Bool.self, forKey: .requiresOpenaiAuth) ?? true
    }
}

public struct RateLimitWindow: Codable, Equatable, Sendable {
    public let usedPercent: Int
    public let windowDurationMins: Int?
    public let resetsAt: TimeInterval?

    public init(usedPercent: Int, windowDurationMins: Int? = nil, resetsAt: TimeInterval? = nil) {
        self.usedPercent = usedPercent
        self.windowDurationMins = windowDurationMins
        self.resetsAt = resetsAt
    }

    public var remainingPercent: Int {
        // Clamp the input before subtracting so even malformed extreme integers cannot overflow.
        100 - min(100, max(0, usedPercent))
    }

    public var resetDate: Date? {
        guard let resetsAt, resetsAt.isFinite else { return nil }
        return Date(timeIntervalSince1970: resetsAt)
    }

    public func shortLabel(fallback: String) -> String {
        guard let minutes = windowDurationMins, minutes > 0 else { return fallback }
        if minutes.isMultiple(of: 1_440) { return "\(minutes / 1_440)d" }
        if minutes.isMultiple(of: 60) { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }
}

public struct RateLimitSnapshot: Codable, Equatable, Sendable {
    public let limitId: String?
    public let limitName: String?
    public let primary: RateLimitWindow?
    public let secondary: RateLimitWindow?
    public let planType: String?

    public init(
        limitId: String? = nil,
        limitName: String? = nil,
        primary: RateLimitWindow? = nil,
        secondary: RateLimitWindow? = nil,
        planType: String? = nil
    ) {
        self.limitId = limitId
        self.limitName = limitName
        self.primary = primary
        self.secondary = secondary
        self.planType = planType
    }
}

public struct RateLimitsResponse: Codable, Equatable, Sendable {
    public let rateLimits: RateLimitSnapshot
    public let rateLimitsByLimitId: [String: RateLimitSnapshot]?

    public init(rateLimits: RateLimitSnapshot, rateLimitsByLimitId: [String: RateLimitSnapshot]? = nil) {
        self.rateLimits = rateLimits
        self.rateLimitsByLimitId = rateLimitsByLimitId
    }

    public var codexLimits: RateLimitSnapshot {
        rateLimitsByLimitId?["codex"] ?? rateLimits
    }
}

public struct LoginResponse: Codable, Equatable, Sendable {
    public let type: String
    public let loginId: String?
    public let authUrl: String?

    public init(type: String, loginId: String? = nil, authUrl: String? = nil) {
        self.type = type
        self.loginId = loginId
        self.authUrl = authUrl
    }
}

public enum CodexEvent: Sendable {
    case rateLimitsChanged
    case accountChanged
    case loginCompleted(loginId: String?, success: Bool, error: String?)
    case disconnected(String)
}

public enum UsageFormatting {
    /// A full display phrase, including unavailable and elapsed reset states.
    public static func countdown(to resetDate: Date?, now: Date = .now) -> String {
        guard let resetDate else { return "Reset time unavailable" }
        let remaining = resetDate.timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0 else { return "Refreshing…" }
        guard remaining >= 60 else { return "Resets in <1m" }

        // Avoid an overflowing Int conversion if a malformed timestamp is far in the future.
        let minutes = Int(min(remaining / 60, Double(Int.max / 2)))
        let days = minutes / 1_440
        let hours = (minutes % 1_440) / 60
        let minuteRemainder = minutes % 60
        if days > 0 {
            return hours > 0 ? "Resets in \(days)d \(hours)h" : "Resets in \(days)d"
        }
        if hours > 0 {
            return minuteRemainder > 0 ? "Resets in \(hours)h \(minuteRemainder)m" : "Resets in \(hours)h"
        }
        return "Resets in \(minutes)m"
    }
}
