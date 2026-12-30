import AppKit

/// The app icon choices. All artwork is drawn in code, both for the bundled `.icns` and at runtime.
enum AppIcon: String, CaseIterable, Identifiable {
    case classic, midnight, sunset, daylight, cinema, broadcast

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    /// Shows the icon in the Dock and stores it on the app bundle, so it stays after quitting.
    @MainActor func apply() {
        let image = completeImage()
        NSApp.applicationIconImage = image
        // Classic is the bundled icon, so removing the custom one restores it.
        // This fails harmlessly where the bundle isn't writable; the Dock icon still changes.
        NSWorkspace.shared.setIcon(self == .classic ? nil : image, forFile: Bundle.main.bundlePath)
    }

    /// Every size macOS stores for a file's icon. It reports a fault for each one it has to make up itself.
    func completeImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 512, height: 512))
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                guard let rep = bitmap(px: size * scale) else { continue }
                rep.size = NSSize(width: size, height: size)
                image.addRepresentation(rep)
            }
        }
        return image
    }

    func image(px: Int) -> NSImage? {
        guard let rep = bitmap(px: px) else { return nil }
        let image = NSImage(size: NSSize(width: px, height: px))
        image.addRepresentation(rep)
        return image
    }

    func bitmap(px: Int) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        // Everything is drawn in a 1024pt space.
        let scale = CGFloat(px) / 1024
        context.cgContext.scaleBy(x: scale, y: scale)
        draw(scale: scale)
        return rep
    }

    private struct Palette {
        let top, bottom, glyph, badgeTop, badgeBottom, plus: NSColor
    }

    private var palette: Palette {
        func rgb(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        switch self {
        case .classic:
            return Palette(top: rgb(0x46B8FF), bottom: rgb(0x1366F0), glyph: .white,
                           badgeTop: rgb(0x8A75FA), badgeBottom: rgb(0x5740D9), plus: .white)
        case .midnight:
            return Palette(top: rgb(0x2C3454), bottom: rgb(0x0B0E1C), glyph: .white,
                           badgeTop: rgb(0x4FE3F0), badgeBottom: rgb(0x16A9D4), plus: rgb(0x0B0E1C))
        case .sunset:
            return Palette(top: rgb(0xFFB340), bottom: rgb(0xEE3A6A), glyph: .white,
                           badgeTop: rgb(0x6B3A8C), badgeBottom: rgb(0x3D1D5C), plus: .white)
        case .daylight:
            return Palette(top: rgb(0xFFFFFF), bottom: rgb(0xDCE2EC), glyph: rgb(0x1B6FF2),
                           badgeTop: rgb(0x3A3F4B), badgeBottom: rgb(0x17191F), plus: .white)
        case .cinema:
            return Palette(top: rgb(0xD92F3F), bottom: rgb(0x6E0F1F), glyph: rgb(0xFFF4E0),
                           badgeTop: rgb(0xFFD466), badgeBottom: rgb(0xF0A020), plus: rgb(0x6E0F1F))
        case .broadcast:
            return Palette(top: rgb(0x23C9A4), bottom: rgb(0x086A78), glyph: .white,
                           badgeTop: rgb(0xFF8A65), badgeBottom: rgb(0xE9533C), plus: .white)
        }
    }

    private func draw(scale: CGFloat) {
        let colors = palette

        func withShadow(_ alpha: CGFloat, y: CGFloat, blur: CGFloat, _ body: () -> Void) {
            NSGraphicsContext.saveGraphicsState()
            // Shadows ignore the CTM, so scale them by hand.
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
            shadow.shadowOffset = NSSize(width: 0, height: y * scale)
            shadow.shadowBlurRadius = blur * scale
            shadow.set()
            body()
            NSGraphicsContext.restoreGraphicsState()
        }

        let squircle = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                                    xRadius: 188, yRadius: 188)
        withShadow(0.28, y: -18, blur: 36) {
            NSColor.black.setFill()
            squircle.fill()
        }
        NSGradient(colors: [colors.top, colors.bottom])!.draw(in: squircle, angle: -90)

        switch self {
        case .cinema: drawPlayScreen(colors)
        case .broadcast: drawWaves(colors)
        default: drawAirPlay(colors)
        }

        // Plus badge
        let badge = NSRect(x: 656, y: 86, width: 286, height: 286)
        let circle = NSBezierPath(ovalIn: badge)
        withShadow(0.32, y: -10, blur: 22) {
            colors.badgeBottom.setFill()
            circle.fill()
        }
        NSGradient(colors: [colors.badgeTop, colors.badgeBottom])!.draw(in: circle, angle: -90)
        colors.plus.setFill()
        for size in [NSSize(width: 148, height: 34), NSSize(width: 34, height: 148)] {
            NSBezierPath(roundedRect: NSRect(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2,
                                             width: size.width, height: size.height), xRadius: 17, yRadius: 17).fill()
        }
    }

    private func triangle(_ a: NSPoint, _ b: NSPoint, _ c: NSPoint) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: a)
        path.line(to: b)
        path.line(to: c)
        path.close()
        path.lineJoinStyle = .round
        return path
    }

    private func screen(_ rect: NSRect, _ colors: Palette) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 54, yRadius: 54)
        path.lineWidth = 48
        colors.glyph.setStroke()
        path.stroke()
    }

    /// A screen with an upward triangle overlapping its bottom edge.
    private func drawAirPlay(_ colors: Palette) {
        screen(NSRect(x: 252, y: 402, width: 520, height: 340), colors)
        let arrow = triangle(NSPoint(x: 512, y: 520), NSPoint(x: 688, y: 290), NSPoint(x: 336, y: 290))
        // A gap in the background colour separates the triangle from the screen.
        arrow.lineWidth = 76
        colors.top.blended(withFraction: 0.7, of: colors.bottom)!.setStroke()
        arrow.stroke()
        arrow.lineWidth = 24
        colors.glyph.set()
        arrow.stroke()
        arrow.fill()
    }

    /// A screen with a play triangle, on a stand.
    private func drawPlayScreen(_ colors: Palette) {
        screen(NSRect(x: 232, y: 390, width: 560, height: 380), colors)
        let play = triangle(NSPoint(x: 448, y: 690), NSPoint(x: 448, y: 470), NSPoint(x: 638, y: 580))
        play.lineWidth = 36
        colors.glyph.set()
        play.stroke()
        play.fill()
        NSBezierPath(roundedRect: NSRect(x: 382, y: 270, width: 260, height: 48), xRadius: 24, yRadius: 24).fill()
    }

    /// Signal arcs rising from a dot.
    private func drawWaves(_ colors: Palette) {
        let center = NSPoint(x: 512, y: 370)
        colors.glyph.set()
        NSBezierPath(ovalIn: NSRect(x: center.x - 62, y: center.y - 62, width: 124, height: 124)).fill()
        for radius: CGFloat in [160, 275, 390] {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: 40, endAngle: 140)
            arc.lineWidth = 58
            arc.lineCapStyle = .round
            arc.stroke()
        }
    }
}
