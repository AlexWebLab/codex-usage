import Foundation
import Testing
@testable import CodexUsageCore

@Test func sparseRateLimitResponsePreservesUnknownValues() throws {
    let response = try JSONDecoder().decode(
        RateLimitsResponse.self,
        from: Data(#"{"rateLimits":{"primary":{"usedPercent":31},"secondary":null,"futureField":"ignored"}}"#.utf8)
    )
    #expect(response.codexLimits.primary?.remainingPercent == 69)
    #expect(response.codexLimits.primary?.windowDurationMins == nil)
    #expect(response.codexLimits.primary?.resetDate == nil)
    #expect(response.codexLimits.primary?.shortLabel(fallback: "Primary") == "Primary")
    #expect(response.codexLimits.secondary == nil)
    #expect(response.codexLimits.limitId == nil)
}

@Test func codexBucketWinsAndLegacyResponseRemainsAFallback() throws {
    let legacy = RateLimitSnapshot(primary: RateLimitWindow(usedPercent: 90))
    let codex = RateLimitSnapshot(limitId: "codex", primary: RateLimitWindow(usedPercent: 25))
    let response = RateLimitsResponse(rateLimits: legacy, rateLimitsByLimitId: ["codex": codex, "other": legacy])
    #expect(response.codexLimits == codex)
    #expect(RateLimitsResponse(rateLimits: legacy, rateLimitsByLimitId: ["other": codex]).codexLimits == legacy)
    #expect(RateLimitsResponse(rateLimits: legacy).codexLimits == legacy)

    let empty = try JSONDecoder().decode(RateLimitsResponse.self, from: Data(#"{"rateLimits":{},"rateLimitsByLimitId":null}"#.utf8))
    #expect(empty.codexLimits.primary == nil)
    #expect(empty.codexLimits.secondary == nil)
}

@Test(arguments: [Int.min, -1, 0, 25, 100, 101, Int.max])
func remainingPercentageIsBounded(used: Int) {
    let remaining = RateLimitWindow(usedPercent: used).remainingPercent
    #expect((0...100).contains(remaining))
    if used <= 0 { #expect(remaining == 100) }
    if used >= 100 { #expect(remaining == 0) }
    if used == 25 { #expect(remaining == 75) }
}

@Test func durationLabelsComeFromTheServer() {
    #expect(RateLimitWindow(usedPercent: 0, windowDurationMins: 300).shortLabel(fallback: "Primary") == "5h")
    #expect(RateLimitWindow(usedPercent: 0, windowDurationMins: 10_080).shortLabel(fallback: "Secondary") == "7d")
    #expect(RateLimitWindow(usedPercent: 0, windowDurationMins: 90).shortLabel(fallback: "Primary") == "90m")
    #expect(RateLimitWindow(usedPercent: 0, windowDurationMins: 15).shortLabel(fallback: "Primary") == "15m")
    #expect(RateLimitWindow(usedPercent: 0, windowDurationMins: 0).shortLabel(fallback: "Primary") == "Primary")
    #expect(RateLimitWindow(usedPercent: 0).shortLabel(fallback: "Secondary") == "Secondary")
}

@Test func accountDecodingToleratesMissingMetadataAndFutureTypes() throws {
    let account = try JSONDecoder().decode(AccountResponse.self, from: Data(#"{"account":{"type":"chatgpt","email":null,"planType":"pro"}}"#.utf8))
    #expect(account.account?.type == "chatgpt")
    #expect(account.account?.email == nil)
    #expect(account.account?.planType == "pro")
    #expect(account.requiresOpenaiAuth)

    let loggedOut = try JSONDecoder().decode(AccountResponse.self, from: Data(#"{"requiresOpenaiAuth":false}"#.utf8))
    #expect(loggedOut.account == nil)
    #expect(!loggedOut.requiresOpenaiAuth)

    let futureAccount = try JSONDecoder().decode(AccountResponse.self, from: Data(#"{"account":{"type":"futureProvider"},"requiresOpenaiAuth":null}"#.utf8))
    #expect(futureAccount.account?.type == "futureProvider")
    #expect(futureAccount.requiresOpenaiAuth)
}

@Test func missingUsageCannotBeDisplayedAsZero() {
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(RateLimitWindow.self, from: Data(#"{"windowDurationMins":300}"#.utf8))
    }
}

@Test func countdownDistinguishesFutureMissingAndElapsedResets() {
    let now = Date(timeIntervalSince1970: 1_000)
    #expect(UsageFormatting.countdown(to: nil, now: now) == "Reset time unavailable")
    #expect(UsageFormatting.countdown(to: now, now: now) == "Refreshing…")
    #expect(UsageFormatting.countdown(to: now.addingTimeInterval(-1), now: now) == "Refreshing…")
    #expect(UsageFormatting.countdown(to: now.addingTimeInterval(15), now: now) == "Resets in <1m")
    #expect(UsageFormatting.countdown(to: now.addingTimeInterval(9_300), now: now) == "Resets in 2h 35m")
    #expect(UsageFormatting.countdown(to: now.addingTimeInterval(388_800), now: now) == "Resets in 4d 12h")
    #expect(UsageFormatting.countdown(to: now.addingTimeInterval(86_400), now: now) == "Resets in 1d")
}
