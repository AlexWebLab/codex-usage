import AppKit
import Foundation

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

func icon(size: Int) -> Data? {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let scale = CGFloat(size) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    let background = NSBezierPath(roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 210, yRadius: 210)
    NSGradient(starting: NSColor(srgbRed: 0.15, green: 0.22, blue: 0.28, alpha: 1), ending: NSColor(srgbRed: 0.07, green: 0.11, blue: 0.16, alpha: 1))?.draw(in: background, angle: -90)

    let ring = NSBezierPath()
    ring.appendArc(withCenter: NSPoint(x: 512, y: 520), radius: 265, startAngle: -40, endAngle: 220, clockwise: false)
    ring.lineWidth = 66
    ring.lineCapStyle = .round
    NSColor(srgbRed: 0.27, green: 0.34, blue: 0.39, alpha: 1).setStroke()
    ring.stroke()

    let remaining = NSBezierPath()
    remaining.appendArc(withCenter: NSPoint(x: 512, y: 520), radius: 265, startAngle: 220, endAngle: 20, clockwise: true)
    remaining.lineWidth = 66
    remaining.lineCapStyle = .round
    NSColor(srgbRed: 0.34, green: 0.87, blue: 0.72, alpha: 1).setStroke()
    remaining.stroke()

    let needle = NSBezierPath()
    needle.move(to: NSPoint(x: 512, y: 520))
    needle.line(to: NSPoint(x: 665, y: 675))
    needle.lineWidth = 35
    needle.lineCapStyle = .round
    NSColor.white.setStroke()
    needle.stroke()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: 477, y: 485, width: 70, height: 70)).fill()

    let bars = NSBezierPath(roundedRect: NSRect(x: 395, y: 288, width: 234, height: 32), xRadius: 16, yRadius: 16)
    NSColor.white.withAlphaComponent(0.85).setFill()
    bars.fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let suffix = factor == 2 ? "@2x" : ""
        guard let data = icon(size: points * factor) else { fatalError("Could not render icon") }
        try data.write(to: destination.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
