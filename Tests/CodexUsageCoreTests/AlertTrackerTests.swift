import Foundation
import Testing
@testable import CodexUsageCore

private let alertTestNow = Date(timeIntervalSince1970: 1_000)

private func limits(remaining: Int, reset: TimeInterval? = 2_000, secondary: RateLimitWindow? = nil) -> RateLimitSnapshot {
    RateLimitSnapshot(
        primary: RateLimitWindow(usedPercent: 100 - remaining, windowDurationMins: 300, resetsAt: reset),
        secondary: secondary
    )
}

@Test func initialLowReadingDoesNotNotify() {
    var tracker = AlertTracker()
    #expect(tracker.evaluate(snapshot: limits(remaining: 4), accountKey: "account", now: alertTestNow).isEmpty)
    #expect(tracker.evaluate(snapshot: limits(remaining: 3), accountKey: "account", now: alertTestNow).isEmpty)
}

@Test func thresholdCrossingsUseRemainingAllowanceAndDeduplicate() throws {
    var tracker = AlertTracker()
    #expect(tracker.evaluate(snapshot: limits(remaining: 25), accountKey: "account", now: alertTestNow).isEmpty)
    let first = try #require(tracker.evaluate(snapshot: limits(remaining: 20), accountKey: "account", now: alertTestNow).first)
    #expect(first.threshold == 20)
    #expect(first.remainingPercent == 20)
    #expect(first.windowLabel == "5h")
    #expect(tracker.evaluate(snapshot: limits(remaining: 19), accountKey: "account", now: alertTestNow).isEmpty)
    #expect(tracker.evaluate(snapshot: limits(remaining: 30), accountKey: "account", now: alertTestNow).isEmpty)
    #expect(tracker.evaluate(snapshot: limits(remaining: 19), accountKey: "account", now: alertTestNow).isEmpty)
    #expect(tracker.evaluate(snapshot: limits(remaining: 10), accountKey: "account", now: alertTestNow).map(\.threshold) == [10])
    #expect(tracker.evaluate(snapshot: limits(remaining: 5), accountKey: "account", now: alertTestNow).map(\.threshold) == [5])
}

@Test func aLargeDropProducesOneUrgentAlert() throws {
    var tracker = AlertTracker()
    _ = tracker.evaluate(snapshot: limits(remaining: 25), accountKey: "account", now: alertTestNow)
    let alerts = tracker.evaluate(snapshot: limits(remaining: 4), accountKey: "account", now: alertTestNow)
    #expect(alerts.count == 1)
    #expect(alerts.first?.threshold == 5)
    #expect(tracker.evaluate(snapshot: limits(remaining: 3), accountKey: "account", now: alertTestNow).isEmpty)
}

@Test func resetWindowsAndAccountsEstablishNewBaselines() {
    var tracker = AlertTracker()
    _ = tracker.evaluate(snapshot: limits(remaining: 25), accountKey: "first", now: alertTestNow)
    #expect(tracker.evaluate(snapshot: limits(remaining: 19), accountKey: "first", now: alertTestNow).count == 1)
    #expect(tracker.evaluate(snapshot: limits(remaining: 80, reset: 3_000), accountKey: "first", now: alertTestNow).isEmpty)
    #expect(tracker.evaluate(snapshot: limits(remaining: 19, reset: 3_000), accountKey: "first", now: alertTestNow).count == 1)
    #expect(tracker.evaluate(snapshot: limits(remaining: 4, reset: 3_000), accountKey: "second", now: alertTestNow).isEmpty)
    tracker.reset()
    #expect(tracker.evaluate(snapshot: limits(remaining: 3, reset: 3_000), accountKey: "second", now: alertTestNow).isEmpty)
}

@Test func elapsedReadingsNeverNotifyOrInferReplenishment() {
    var tracker = AlertTracker()
    _ = tracker.evaluate(snapshot: limits(remaining: 25), accountKey: "account", now: alertTestNow)
    #expect(tracker.evaluate(snapshot: limits(remaining: 4), accountKey: "account", now: Date(timeIntervalSince1970: 2_001)).isEmpty)
    #expect(tracker.evaluate(snapshot: limits(remaining: 4, reset: 3_000), accountKey: "account", now: Date(timeIntervalSince1970: 2_001)).isEmpty)
}

@Test func windowsTrackTheirThresholdsIndependently() {
    var tracker = AlertTracker()
    let weeklyHigh = RateLimitWindow(usedPercent: 70, windowDurationMins: 10_080, resetsAt: 8_000)
    let weeklyLow = RateLimitWindow(usedPercent: 91, windowDurationMins: 10_080, resetsAt: 8_000)
    _ = tracker.evaluate(snapshot: limits(remaining: 25, secondary: weeklyHigh), accountKey: "account", now: alertTestNow)
    let alerts = tracker.evaluate(snapshot: limits(remaining: 19, secondary: weeklyLow), accountKey: "account", now: alertTestNow)
    #expect(alerts.count == 2)
    #expect(alerts.map(\.windowLabel) == ["5h", "7d"])
    #expect(alerts.map(\.threshold) == [20, 10])
}

@Test func absentWindowsAndUnknownResetTimesRemainSafe() {
    var tracker = AlertTracker()
    _ = tracker.evaluate(snapshot: limits(remaining: 25, reset: nil), accountKey: "account", now: alertTestNow)
    #expect(tracker.evaluate(snapshot: limits(remaining: 19, reset: nil), accountKey: "account", now: alertTestNow).count == 1)
    // Without a reset timestamp, a confirmed increase establishes a fresh baseline.
    #expect(tracker.evaluate(snapshot: limits(remaining: 80, reset: nil), accountKey: "account", now: alertTestNow).isEmpty)
    #expect(tracker.evaluate(snapshot: limits(remaining: 19, reset: nil), accountKey: "account", now: alertTestNow).count == 1)
    #expect(tracker.evaluate(snapshot: RateLimitSnapshot(), accountKey: "account", now: alertTestNow).isEmpty)
    #expect(tracker.evaluate(snapshot: limits(remaining: 4), accountKey: "account", now: alertTestNow).isEmpty)
}
