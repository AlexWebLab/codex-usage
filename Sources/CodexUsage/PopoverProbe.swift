#if DEBUG
import AppKit
import Foundation
import ObjectiveC
import SwiftUI

/// Debug-only smoke check of the real MenuBarExtra window, with sample data.
/// Never connects to Codex, changes settings, or clicks another application's UI.
@MainActor
enum PopoverProbe {
    static var settingsExpanded: Bool {
        let arguments = CommandLine.arguments
        return arguments.contains("--probe-popover") && arguments.contains("--probe-settings")
    }

    static func run() async {
        try? await Task.sleep(for: .milliseconds(300))
        let arguments = CommandLine.arguments
        let output: URL
        if let index = arguments.firstIndex(of: "--probe-output"), arguments.indices.contains(index + 1) {
            output = URL(fileURLWithPath: arguments[index + 1])
        } else {
            output = FileManager.default.temporaryDirectory.appendingPathComponent("codex-usage-popover-probe.json")
        }
        var report: [String: Any] = ["passed": false, "settingsExpanded": settingsExpanded]
        let windows = NSApplication.shared.windows
        let statusWindows = windows.sorted { $0.screen != nil && $1.screen == nil }
        guard let button = statusWindows.compactMap({ $0.contentView.flatMap(statusButton(in:)) }).first else {
            report["error"] = "No status bar button found in the app's windows."
            finish(report, output: output)
        }
        report["labelTitle"] = button.title
        report["labelAccessibilityLabel"] = button.accessibilityLabel()
        report["labelFontSize"] = button.font?.pointSize
        report["labelImageWidth"] = button.image?.size.width
        report["labelImageDescription"] = button.image?.accessibilityDescription
        var labelAligned = false
        if let view = button.window?.contentView,
           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let alignment = labelAlignment(in: bitmap) {
                report["labelAlignment"] = alignment
                labelAligned = alignment["centerDifferencePixels", default: .infinity] <= 1
                    && alignment["gaugeAspectDifferencePixels", default: .infinity] <= 2
            }
            if let png = bitmap.representation(using: .png, properties: [:]) {
                let labelURL = output.deletingPathExtension().appendingPathExtension("label.png")
                try? png.write(to: labelURL)
                report["labelImage"] = labelURL.path
            }
        }
        let visibleBefore = Set(windows.filter(\.isVisible).map(\.windowNumber))
        if #available(macOS 27.0, *), let window = button.window,
           let variable = class_getInstanceVariable(type(of: window), "_statusItem"),
           let item = object_getIvar(window, variable) as? NSStatusItem,
           let delegate = item.expandedInterfaceDelegate {
            // SwiftUI exposes no presentation binding or owning status item.
            // This debug-only lookup reaches our own item, then invokes the
            // public callback used by the system's expanded-interface session.
            let session = NSStatusItemExpandedInterfaceSession()
            delegate.statusItem(item, didBegin: session)
            try? await Task.sleep(for: .milliseconds(300))
            withExtendedLifetime(session) {}
        } else {
            button.performClick(nil)
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard let popup = NSApplication.shared.windows.first(where: {
            $0.isVisible && !visibleBefore.contains($0.windowNumber) && $0.frame.width >= 300
        }) else {
            report["error"] = "Could not open the menu popup on this macOS version."
            finish(report, output: output)
        }
        let contentHeight = popup.contentView?.bounds.height ?? 0
        report["popupClass"] = String(describing: type(of: popup))
        report["width"] = popup.frame.width
        report["height"] = popup.frame.height
        report["contentHeight"] = contentHeight
        report["passed"] = contentHeight >= 120 && contentHeight <= 670 && labelAligned
        if contentHeight < 120 { report["error"] = "Menu popover collapsed to \(contentHeight) points high." }
        else if !labelAligned { report["error"] = "Gauge and usage text are missing or vertically misaligned." }
        if let view = popup.contentView, !view.bounds.isEmpty,
           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                let imageURL = output.deletingPathExtension().appendingPathExtension("png")
                try? png.write(to: imageURL)
                report["image"] = imageURL.path
            }
        }
        finish(report, output: output)
    }

    private static func statusButton(in view: NSView) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        for child in view.subviews {
            if let button = statusButton(in: child) { return button }
        }
        return nil
    }

    private static func labelAlignment(in bitmap: NSBitmapImageRep) -> [String: Double]? {
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        guard width > 3, height > 0 else { return nil }
        func isInk(_ x: Int, _ y: Int) -> Bool {
            (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5
        }
        let columns = (0..<width).map { x in (0..<height).contains { isInk(x, $0) } }
        guard let first = columns.firstIndex(of: true),
              let gap = (first..<(width - 3)).first(where: { !columns[$0] && !columns[$0 + 1] && !columns[$0 + 2] }),
              let text = ((gap + 3)..<width).first(where: { columns[$0] }) else { return nil }
        func inkRows(_ range: Range<Int>) -> [Int] {
            (0..<height).filter { y in range.contains { isInk($0, y) } }
        }
        let gaugeRows = inkRows(first..<gap)
        let textRows = inkRows(text..<width)
        guard let gaugeTop = gaugeRows.first, let gaugeBottom = gaugeRows.last,
              let textTop = textRows.first, let textBottom = textRows.last else { return nil }
        return [
            "centerDifferencePixels": abs(Double(gaugeTop + gaugeBottom - textTop - textBottom)) / 2,
            "gaugeAspectDifferencePixels": Double(abs((gap - first) - (gaugeBottom - gaugeTop + 1))),
        ]
    }

    private static func finish(_ report: [String: Any], output: URL) -> Never {
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: output)
            print(String(decoding: data, as: UTF8.self))
        } catch {
            print("Could not save popover probe: \(error.localizedDescription)")
            exit(2)
        }
        exit(report["passed"] as? Bool == true ? 0 : 1)
    }
}
#endif
