import AppKit

/// Visual state of the bear.
enum BearState: Hashable, CaseIterable {
    case off          // outline, template
    case attention    // outline + "!" badge, template (helper missing / not set up)
    case connecting   // amber, pulsing
    case connected    // green
    case degraded     // green + amber dot
    case error        // red, x-eyes

    var isTemplate: Bool { self == .off || self == .attention }
}

/// Programmatically drawn bear head. Geometry lives in a 20×18 pt canvas
/// (flipped: y grows downward) and scales cleanly to any size.
enum BearIcon {
    static let canvas = CGSize(width: 20, height: 18)

    // The mascot's palette (forest / honey / berry).
    static let green = NSColor(hex: 0x3FA66B)
    static let amber = NSColor(hex: 0xF2A93B)
    static let red = NSColor(hex: 0xD9455F)
    static let ink = NSColor(srgbRed: 0.11, green: 0.09, blue: 0.08, alpha: 1)

    // Geometry
    static let head = circle(10, 10.6, 6.9)
    static let earL = circle(4.6, 4.7, 3.05)
    static let earR = circle(15.4, 4.7, 3.05)
    static let innerL = circle(4.75, 4.85, 1.45)
    static let innerR = circle(15.25, 4.85, 1.45)
    static let eyeL = CGPoint(x: 7.35, y: 9.7)
    static let eyeR = CGPoint(x: 12.65, y: 9.7)
    static let snout = CGRect(x: 10 - 2.95, y: 13.25 - 2.15, width: 5.9, height: 4.3)
    static let nose = CGRect(x: 10 - 1.2, y: 12.35 - 0.8, width: 2.4, height: 1.6)

    static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect {
        CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    /// Menu bar image (18 pt tall). `pulse` in 0...1 dims the connecting state.
    @MainActor static func menuBar(_ state: BearState, pulse: CGFloat = 1) -> NSImage {
        let key = "mb-\(state)-\(Int(pulse * 100))"
        if let img = cache[key] { return img }
        let img = image(state, height: 18, pulse: pulse)
        cache[key] = img
        return img
    }

    /// Arbitrary-size image; resolution independent (redrawn for each backing scale).
    static func image(_ state: BearState, height: CGFloat, pulse: CGFloat = 1) -> NSImage {
        let scale = height / canvas.height
        let size = NSSize(width: canvas.width * scale, height: height)
        let img = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            ctx.scaleBy(x: rect.width / canvas.width, y: rect.height / canvas.height)
            draw(state, in: ctx, pulse: pulse)
            ctx.restoreGState()
            return true
        }
        img.isTemplate = state.isTemplate
        img.accessibilityDescription = "rbear"
        return img
    }

    static func draw(_ state: BearState, in ctx: CGContext, pulse: CGFloat) {
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        switch state {
        case .off, .attention:
            drawOutline(ctx)
            if state == .attention { drawAlertBadge(ctx) }
        case .connecting:
            ctx.setAlpha(0.45 + 0.55 * max(0, min(1, pulse)))
            drawFilled(ctx, color: amber, xEyes: false)
        case .connected:
            drawFilled(ctx, color: green, xEyes: false)
        case .degraded:
            drawFilled(ctx, color: green, xEyes: false)
            drawDot(ctx, color: amber)
        case .error:
            drawFilled(ctx, color: red, xEyes: true)
        }
        ctx.endTransparencyLayer()
    }

    // MARK: - Outline (template)

    private static func drawOutline(_ ctx: CGContext) {
        let black = NSColor.black.cgColor
        ctx.setStrokeColor(black)
        ctx.setFillColor(black)
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: earL.insetBy(dx: 0.2, dy: 0.2))
        ctx.strokeEllipse(in: earR.insetBy(dx: 0.2, dy: 0.2))
        // Erase the parts of the ears that fall inside the head.
        clear(ctx) { $0.fillEllipse(in: head) }
        ctx.setStrokeColor(black)
        ctx.setFillColor(black)
        ctx.strokeEllipse(in: head.insetBy(dx: 0.2, dy: 0.2))
        // Inner ears
        ctx.fillEllipse(in: circle(innerL.midX, innerL.midY, 0.95))
        ctx.fillEllipse(in: circle(innerR.midX, innerR.midY, 0.95))
        // Face
        ctx.fillEllipse(in: circle(eyeL.x, eyeL.y + 0.1, 1.0))
        ctx.fillEllipse(in: circle(eyeR.x, eyeR.y + 0.1, 1.0))
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: snout.insetBy(dx: 0.35, dy: 0.35))
        ctx.fillEllipse(in: nose)
    }

    private static func drawAlertBadge(_ ctx: CGContext) {
        let c = CGPoint(x: 16.4, y: 14.3), r: CGFloat = 3.5
        clear(ctx) { $0.fillEllipse(in: circle(c.x, c.y, r + 1.1)) }
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillEllipse(in: circle(c.x, c.y, r))
        clear(ctx) { g in
            let bar = CGRect(x: c.x - 0.62, y: c.y - 2.35, width: 1.24, height: 2.85)
            g.addPath(CGPath(roundedRect: bar, cornerWidth: 0.6, cornerHeight: 0.6, transform: nil))
            g.fillPath()
            g.fillEllipse(in: circle(c.x, c.y + 1.62, 0.68))
        }
    }

    // MARK: - Filled (colored)

    private static func silhouette() -> CGPath {
        let p = CGMutablePath()
        p.addEllipse(in: head)
        p.addEllipse(in: earL)
        p.addEllipse(in: earR)
        return p
    }

    private static func drawFilled(_ ctx: CGContext, color: NSColor, xEyes: Bool) {
        let base = color.usingColorSpace(.sRGB) ?? color
        let light = base.blended(withFraction: 0.22, of: .white) ?? base
        let dark = base.blended(withFraction: 0.18, of: .black) ?? base

        // Body with a soft top-to-bottom gradient.
        ctx.saveGState()
        ctx.addPath(silhouette())
        ctx.clip()
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        if let g = CGGradient(colorsSpace: cs, colors: [light.cgColor, dark.cgColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 10, y: 1.5), end: CGPoint(x: 10, y: 17.5), options: [])
        }
        ctx.restoreGState()

        // Inner ears
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.42).cgColor)
        ctx.fillEllipse(in: innerL)
        ctx.fillEllipse(in: innerR)

        // Snout
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.93).cgColor)
        ctx.fillEllipse(in: snout)

        // Eyes
        ctx.setFillColor(ink.cgColor)
        ctx.setStrokeColor(ink.cgColor)
        if xEyes {
            ctx.setLineWidth(1.05)
            ctx.setLineCap(.round)
            for e in [eyeL, eyeR] {
                let d: CGFloat = 0.95
                ctx.move(to: CGPoint(x: e.x - d, y: e.y - d)); ctx.addLine(to: CGPoint(x: e.x + d, y: e.y + d))
                ctx.move(to: CGPoint(x: e.x + d, y: e.y - d)); ctx.addLine(to: CGPoint(x: e.x - d, y: e.y + d))
            }
            ctx.strokePath()
        } else {
            ctx.fillEllipse(in: circle(eyeL.x, eyeL.y, 1.05))
            ctx.fillEllipse(in: circle(eyeR.x, eyeR.y, 1.05))
        }
        // Nose
        ctx.fillEllipse(in: nose)
    }

    private static func drawDot(_ ctx: CGContext, color: NSColor) {
        let c = CGPoint(x: 16.9, y: 14.9), r: CGFloat = 2.7
        clear(ctx) { $0.fillEllipse(in: circle(c.x, c.y, r + 1.0)) }
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: circle(c.x, c.y, r))
    }

    /// Runs `body` with a destination-out blend so whatever it fills becomes transparent.
    private static func clear(_ ctx: CGContext, _ body: (CGContext) -> Void) {
        ctx.saveGState()
        ctx.setBlendMode(.destinationOut)
        ctx.setFillColor(NSColor.black.cgColor)
        body(ctx)
        ctx.restoreGState()
    }

#if DEBUG
    // MARK: - Debug rendering

    /// `RBear --render-icons <dir>`: writes every state at 1x/2x/8x, on light and dark bars.
    static func renderDebug(to dir: String) {
        let url = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for state in BearState.allCases {
            for scale in [1, 2, 8] {
                if let data = png(state, scale: CGFloat(scale), background: nil) {
                    try? data.write(to: url.appendingPathComponent("bear-\(state)@\(scale)x.png"))
                }
            }
        }
        // Contact sheet: all states on a light and a dark menu bar at 2x and 6x.
        for (name, bg, tint) in [("light", NSColor(white: 0.93, alpha: 1), NSColor.black),
                                 ("dark", NSColor(white: 0.16, alpha: 1), NSColor.white)] {
            for scale in [2, 6] as [CGFloat] {
                if let data = sheet(bg: bg, tint: tint, scale: scale) {
                    try? data.write(to: url.appendingPathComponent("sheet-\(name)@\(Int(scale))x.png"))
                }
            }
        }
    }

    private static func png(_ state: BearState, scale: CGFloat, background: NSColor?) -> Data? {
        let w = Int(canvas.width * scale), h = Int(canvas.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image(state, height: canvas.height * scale).draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private static func sheet(bg: NSColor, tint: NSColor, scale: CGFloat) -> Data? {
        let states = BearState.allCases
        let cell: CGFloat = 30
        let w = Int(CGFloat(states.count) * cell * scale), h = Int(24 * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        bg.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        for (i, s) in states.enumerated() {
            var img = image(s, height: canvas.height * scale)
            if s.isTemplate { img = tinted(img, tint) }
            let x = (CGFloat(i) * cell + (cell - canvas.width) / 2) * scale
            img.draw(in: NSRect(x: x, y: 3 * scale, width: canvas.width * scale, height: canvas.height * scale))
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    static func tinted(_ img: NSImage, _ color: NSColor) -> NSImage {
        let out = NSImage(size: img.size, flipped: false) { rect in
            img.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return out
    }
#endif
}
