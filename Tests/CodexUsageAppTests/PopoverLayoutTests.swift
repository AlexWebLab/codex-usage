import AppKit
import CodexUsageCore
import SwiftUI
import Testing
@testable import CodexUsage

@Suite("Popover sizing", .serialized)
@MainActor
struct PopoverLayoutTests {
    @Test func `both allowance windows remain visible under minimum size proposals`() {
        let controller = host(UsagePopover(store: .preview()))

        assertUsableSizes(controller, minimumHeight: 350)
    }

    @Test func `single allowance and signed out content cannot collapse to an empty strip`() {
        let singleWindow = RateLimitSnapshot(
            primary: RateLimitWindow(
                usedPercent: 50,
                windowDurationMins: 10_080,
                resetsAt: Date.now.addingTimeInterval(86_400).timeIntervalSince1970
            )
        )
        let singleController = host(UsagePopover(store: .preview(limits: singleWindow)))
        assertUsableSizes(singleController, minimumHeight: 200)

        let signedOutController = host(UsagePopover(store: UsageStore(isPreview: true)))
        assertUsableSizes(signedOutController, minimumHeight: 200)
    }

    @Test func `expanded settings retain content and stay within the popover height limit`() {
        let controller = host(UsagePopover(store: .preview(), settingsExpanded: true))

        assertUsableSizes(controller, minimumHeight: 400)
    }

    @Test func `advanced controls remain usable within the popover height limit`() {
        let controller = host(UsagePopover(store: .preview(), settingsExpanded: true, advancedExpanded: true))

        assertUsableSizes(controller, minimumHeight: 500)
    }

    private func host(_ content: UsagePopover) -> NSHostingController<UsagePopover> {
        _ = NSApplication.shared
        return NSHostingController(rootView: content)
    }

    private func assertUsableSizes(
        _ controller: NSHostingController<UsagePopover>,
        minimumHeight: CGFloat
    ) {
        // Include minimum-size proposals in the hosting size negotiation.
        // The original view returned 0/1/100 points for these proposals, which
        // let MenuBarExtra open as the observed empty 10-point-high window.
        let proposedHeights: [CGFloat] = [0, 1, 100, 660, 10_000]
        for proposedHeight in proposedHeights {
            let size = controller.sizeThatFits(in: CGSize(width: 340, height: proposedHeight))
            #expect(size.width.isFinite && abs(size.width - 340) < 0.5)
            #expect(size.height.isFinite)
            #expect(
                size.height >= minimumHeight,
                "Popover collapsed for proposed height \(proposedHeight): \(size.height)"
            )
            #expect(
                size.height <= 660.5,
                "Popover exceeded its height limit for proposed height \(proposedHeight): \(size.height)"
            )
        }
    }
}
