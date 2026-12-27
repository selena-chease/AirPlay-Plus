import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: make_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func png(_ px: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    // Everything below is drawn in a 1024pt space.
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let scale = CGFloat(px) / 1024

    func withShadow(_ alpha: CGFloat, y: CGFloat, blur: CGFloat, _ draw: () -> Void) {
        ctx.saveGState()
        // Shadows ignore the CTM, so scale them by hand.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
        shadow.shadowOffset = NSSize(width: 0, height: y * scale)
        shadow.shadowBlurRadius = blur * scale
        shadow.set()
        draw()
        ctx.restoreGState()
    }

    let iconRect = NSRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = NSBezierPath(roundedRect: iconRect, xRadius: 188, yRadius: 188)
    withShadow(0.28, y: -18, blur: 36) {
        NSColor.black.setFill()
        squircle.fill()
    }
    NSGradient(colors: [
        NSColor(srgbRed: 0.275, green: 0.720, blue: 1.000, alpha: 1),
        NSColor(srgbRed: 0.075, green: 0.400, blue: 0.940, alpha: 1),
    ])!.draw(in: squircle, angle: -90)

    // Screen outline
    let screen = NSBezierPath(roundedRect: NSRect(x: 252, y: 402, width: 520, height: 340), xRadius: 54, yRadius: 54)
    screen.lineWidth = 48
    NSColor.white.setStroke()
    screen.stroke()

    // Upward triangle that overlaps the bottom edge of the screen
    let triangle = NSBezierPath()
    triangle.move(to: NSPoint(x: 512, y: 520))
    triangle.line(to: NSPoint(x: 688, y: 290))
    triangle.line(to: NSPoint(x: 336, y: 290))
    triangle.close()
    triangle.lineJoinStyle = .round
    triangle.lineWidth = 76
    NSColor(srgbRed: 0.13, green: 0.49, blue: 0.96, alpha: 1).setStroke()
    triangle.stroke()
    triangle.lineWidth = 24
    NSColor.white.set()
    triangle.stroke()
    triangle.fill()

    // Plus badge
    let badge = NSRect(x: 656, y: 86, width: 286, height: 286)
    let circle = NSBezierPath(ovalIn: badge)
    withShadow(0.32, y: -10, blur: 22) {
        NSColor(srgbRed: 0.44, green: 0.36, blue: 0.94, alpha: 1).setFill()
        circle.fill()
    }
    NSGradient(colors: [
        NSColor(srgbRed: 0.54, green: 0.46, blue: 0.98, alpha: 1),
        NSColor(srgbRed: 0.34, green: 0.25, blue: 0.85, alpha: 1),
    ])!.draw(in: circle, angle: -90)
    NSColor.white.setFill()
    for size in [NSSize(width: 148, height: 34), NSSize(width: 34, height: 148)] {
        NSBezierPath(roundedRect: NSRect(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2,
                                         width: size.width, height: size.height), xRadius: 17, yRadius: 17).fill()
    }
    return rep.representation(using: .png, properties: [:])
}

for size in [16, 32, 128, 256, 512] {
    for (suffix, px) in [("", size), ("@2x", size * 2)] {
        guard let data = png(px) else {
            fputs("Failed to render \(size)\(suffix)\n", stderr)
            exit(1)
        }
        try data.write(to: iconsetURL.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
