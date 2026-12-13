// Draws the Twofold app icon and writes an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset>
//        iconutil -c icns <output.iconset> -o Resources/AppIcon.icns
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(pixels)
    let inset = s * 0.1
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let background = NSBezierPath(roundedRect: body, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(
        starting: NSColor(calibratedRed: 0.20, green: 0.62, blue: 0.98, alpha: 1),
        ending: NSColor(calibratedRed: 0.14, green: 0.30, blue: 0.80, alpha: 1)
    )!.draw(in: background, angle: -90)

    // Two panes side by side, each with a few rows.
    let gap = s * 0.04
    let side = s * 0.2
    let paneWidth = (s - 2 * side - gap) / 2
    let ink = NSColor(calibratedRed: 0.14, green: 0.36, blue: 0.84, alpha: 1)
    for index in 0..<2 {
        let pane = NSRect(x: side + CGFloat(index) * (paneWidth + gap), y: s * 0.25, width: paneWidth, height: s * 0.5)
        NSColor.white.withAlphaComponent(index == 0 ? 1 : 0.82).setFill()
        NSBezierPath(roundedRect: pane, xRadius: s * 0.04, yRadius: s * 0.04).fill()
        for row in 0..<4 {
            let shorten = row % 2 == 0 ? 0 : s * 0.07
            let line = NSRect(
                x: pane.minX + s * 0.035,
                y: pane.maxY - s * 0.1 - CGFloat(row) * s * 0.105,
                width: pane.width - s * 0.07 - shorten,
                height: s * 0.04
            )
            ink.withAlphaComponent(index == 0 && row == 1 ? 0.95 : 0.3).setFill()
            NSBezierPath(roundedRect: line, xRadius: s * 0.02, yRadius: s * 0.02).fill()
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
    try render(points * scale).write(to: output.appendingPathComponent(name))
}
