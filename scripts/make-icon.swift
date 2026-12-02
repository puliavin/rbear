#!/usr/bin/env swift
// Draws the rbear app icon (bear head on a macOS rounded-square tile) at every
// iconset size and packs it with iconutil.
//
//   swift scripts/make-icon.swift <out.icns>
import AppKit

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: swift scripts/make-icon.swift <out.icns>\n".data(using: .utf8)!)
    exit(2)
}
let outURL = URL(fileURLWithPath: args[1])

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func gradient(_ colors: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
}
func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect { CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r) }

/// Draws into a 1024×1024 coordinate space (origin bottom-left).
func drawIcon(_ ctx: CGContext) {
    // Tile: Big Sur grid — 824pt square with ~185pt continuous corners, centred.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0x000000, 0.30))
    ctx.addPath(tilePath); ctx.setFillColor(rgb(0x1E3A8A)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x3FC3F7), rgb(0x3B6EF0), rgb(0x4B2FC0)], [0, 0.55, 1]),
                           start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // Soft glow behind the head
    ctx.drawRadialGradient(gradient([rgb(0xFFFFFF, 0.35), rgb(0xFFFFFF, 0)], [0, 1]),
                           startCenter: CGPoint(x: 512, y: 560), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 560), endRadius: 420, options: [])
    // Subtle top sheen
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.18), rgb(0xFFFFFF, 0)], [0, 1]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])
    ctx.restoreGState()

    // Bear
    let head = circle(512, 470, 270)
    let earL = circle(300, 700, 112), earR = circle(724, 700, 112)
    let body = CGMutablePath()
    body.addEllipse(in: head); body.addEllipse(in: earL); body.addEllipse(in: earR)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x0B1446, 0.45))
    ctx.addPath(body); ctx.setFillColor(rgb(0x8A5A36)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(body); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xC48A5A), rgb(0x9A653D), rgb(0x734726)], [0, 0.55, 1]),
                           start: CGPoint(x: 512, y: 820), end: CGPoint(x: 512, y: 200),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // Inner ears
    ctx.setFillColor(rgb(0xF0B79A))
    ctx.fillEllipse(in: circle(306, 694, 58))
    ctx.fillEllipse(in: circle(718, 694, 58))

    // Cheeks
    ctx.setFillColor(rgb(0xFF8FA3, 0.45))
    ctx.fillEllipse(in: CGRect(x: 318, y: 372, width: 92, height: 56))
    ctx.fillEllipse(in: CGRect(x: 614, y: 372, width: 92, height: 56))

    // Snout
    let snout = CGRect(x: 512 - 128, y: 290, width: 256, height: 190)
    ctx.saveGState()
    ctx.addEllipse(in: snout); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFF3E4), rgb(0xF2D6B8)], [0, 1]),
                           start: CGPoint(x: 512, y: 480), end: CGPoint(x: 512, y: 290), options: [])
    ctx.restoreGState()

    // Eyes with glints
    for x in [CGFloat(408), 616] {
        ctx.setFillColor(rgb(0x24160E)); ctx.fillEllipse(in: circle(x, 520, 34))
        ctx.setFillColor(rgb(0xFFFFFF, 0.95)); ctx.fillEllipse(in: circle(x + 11, 533, 11))
    }

    // Nose
    let nose = CGRect(x: 512 - 56, y: 400, width: 112, height: 70)
    ctx.addPath(CGPath(roundedRect: nose, cornerWidth: 35, cornerHeight: 35, transform: nil))
    ctx.setFillColor(rgb(0x2A1A10)); ctx.fillPath()
    ctx.setFillColor(rgb(0xFFFFFF, 0.35)); ctx.fillEllipse(in: CGRect(x: 488, y: 448, width: 36, height: 14))

    // Mouth
    ctx.setStrokeColor(rgb(0x2A1A10)); ctx.setLineWidth(12); ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: 512, y: 402)); ctx.addLine(to: CGPoint(x: 512, y: 366))
    ctx.move(to: CGPoint(x: 466, y: 350))
    ctx.addQuadCurve(to: CGPoint(x: 512, y: 366), control: CGPoint(x: 490, y: 340))
    ctx.addQuadCurve(to: CGPoint(x: 558, y: 350), control: CGPoint(x: 534, y: 340))
    ctx.strokePath()

    // Green "connected" shield badge, bottom right
    let c = CGPoint(x: 752, y: 262)
    let shield = CGMutablePath()
    shield.move(to: CGPoint(x: c.x, y: c.y + 120))
    shield.addCurve(to: CGPoint(x: c.x + 100, y: c.y + 84), control1: CGPoint(x: c.x + 40, y: c.y + 100), control2: CGPoint(x: c.x + 76, y: c.y + 92))
    shield.addCurve(to: CGPoint(x: c.x, y: c.y - 120), control1: CGPoint(x: c.x + 104, y: c.y - 10), control2: CGPoint(x: c.x + 70, y: c.y - 86))
    shield.addCurve(to: CGPoint(x: c.x - 100, y: c.y + 84), control1: CGPoint(x: c.x - 70, y: c.y - 86), control2: CGPoint(x: c.x - 104, y: c.y - 10))
    shield.addCurve(to: CGPoint(x: c.x, y: c.y + 120), control1: CGPoint(x: c.x - 76, y: c.y + 92), control2: CGPoint(x: c.x - 40, y: c.y + 100))
    shield.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(0x0B1446, 0.45))
    ctx.addPath(shield); ctx.setFillColor(rgb(0x22B455)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(shield); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x5BE38A), rgb(0x1E9E4A)], [0, 1]),
                           start: CGPoint(x: c.x, y: c.y + 120), end: CGPoint(x: c.x, y: c.y - 120), options: [])
    ctx.restoreGState()
    ctx.addPath(shield); ctx.setStrokeColor(rgb(0xFFFFFF, 0.9)); ctx.setLineWidth(10); ctx.strokePath()
    ctx.setStrokeColor(rgb(0xFFFFFF)); ctx.setLineWidth(22); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: c.x - 44, y: c.y + 6))
    ctx.addLine(to: CGPoint(x: c.x - 10, y: c.y - 30))
    ctx.addLine(to: CGPoint(x: c.x + 48, y: c.y + 40))
    ctx.strokePath()
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = g
    let ctx = g.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    drawIcon(ctx)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("rbear-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconset) }

for size in [16, 32, 128, 256, 512] {
    try png(pixels: size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(pixels: size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
// Handy preview next to the .icns
try png(pixels: 1024).write(to: outURL.deletingPathExtension().appendingPathExtension("png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", "-o", outURL.path, iconset.path]
try p.run()
p.waitUntilExit()
guard p.terminationStatus == 0 else {
    FileHandle.standardError.write("iconutil failed (\(p.terminationStatus))\n".data(using: .utf8)!)
    exit(1)
}
print("wrote \(outURL.path)")
