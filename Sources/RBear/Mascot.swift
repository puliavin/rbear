import SwiftUI

/// The bear's expression.
enum MascotMood: CaseIterable {
    case sleeping   // VPN off
    case looking    // connecting
    case happy      // connected
    case worried    // degraded
    case dizzy      // error
    case curious    // not set up / helper problem

    init(_ s: BearState) {
        switch s {
        case .off: self = .sleeping
        case .connecting: self = .looking
        case .connected: self = .happy
        case .degraded: self = .worried
        case .error: self = .dizzy
        case .attention: self = .curious
        }
    }
}

private struct MascotActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False while the hosting popover/window is hidden: the mascot stops animating.
    var mascotActive: Bool {
        get { self[MascotActiveKey.self] }
        set { self[MascotActiveKey.self] = newValue }
    }
}

/// Expressive vector bear. Animates gently (≈20 fps) only while visible
/// and when Reduce Motion is off.
struct BearMascot: View {
    var mood: MascotMood
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mascotActive) private var active

    var body: some View {
        let run = active && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !run)) { tl in
            let t = run ? tl.date.timeIntervalSinceReferenceDate : 0
            Canvas { ctx, sz in
                MascotPainter.draw(&ctx, size: sz, mood: mood, t: t, still: !run)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Draws the bear in a 100×100 unit canvas (y grows downward).
enum MascotPainter {
    private static func c(_ hex: UInt32, _ a: Double = 1) -> Color { Color(hex: hex).opacity(a) }

    static func fur(_ m: MascotMood) -> (base: UInt32, light: UInt32, ear: UInt32) {
        switch m {
        case .sleeping: return (0xA97C5C, 0xC49B7C, 0x8A6246)
        case .looking: return (0xD48F3A, 0xEDB25F, 0xB0712A)
        case .dizzy: return (0xBC6A5A, 0xD48C7C, 0x9A4F43)
        default: return (0xB97B45, 0xD49C66, 0x996235)
        }
    }

    /// 1 = open, 0 = closed. A quick blink once per `period`, never at t = 0.
    private static func blink(_ t: Double, period: Double) -> Double {
        let p = (t.truncatingRemainder(dividingBy: period)) / period
        let d = abs(p - 0.93) / 0.025
        return min(1, max(0.08, d))
    }

    private static func frac(_ x: Double) -> Double { x - floor(x) }

    static func draw(_ ctx: inout GraphicsContext, size: CGSize, mood: MascotMood, t: Double, still: Bool) {
        let s = min(size.width, size.height) / 100
        ctx.scaleBy(x: s, y: s)

        let f = fur(mood)
        let ink = Color(hex: 0x3B2A20)

        // Whole-body motion.
        var tilt = 0.0, lookX = 0.0, lookY = 0.0, bob = 0.0, breathe = 0.0
        switch mood {
        case .sleeping:
            breathe = sin(t * 2 * .pi / 4.2)
            tilt = -4
        case .looking:
            lookX = sin(t * 1.7) * 3.2
            lookY = cos(t * 0.9) * 0.8
            tilt = sin(t * 1.7) * 3
            bob = sin(t * 3.4) * 0.6
        case .happy:
            tilt = sin(t * 2 * .pi / 5) * 3
            bob = sin(t * 2 * .pi / 2.5) * 0.9
        case .worried:
            lookX = sin(t * 0.7) * 1.2
            bob = sin(t * 2 * .pi / 3) * 0.5
        case .dizzy:
            tilt = sin(t * 2.6) * 5
            lookX = 0
        case .curious:
            tilt = 7 + sin(t * 2 * .pi / 4) * 2
            bob = sin(t * 2 * .pi / 3) * 0.6
        }

        // The bear fills the lower ~80 % of the canvas; extras live in the top-right corner.
        var g = ctx
        g.translateBy(x: 50, y: 98)
        g.scaleBy(x: 0.88, y: 0.88)
        g.translateBy(x: -50, y: -98)
        g.translateBy(x: 50, y: 92 + bob)
        g.rotate(by: .degrees(tilt))
        g.scaleBy(x: 1 - 0.012 * breathe, y: 1 + 0.028 * breathe)
        g.translateBy(x: -50, y: -92)

        // Ears
        for x in [23.0, 77.0] {
            let ear = Path(ellipseIn: CGRect(x: x - 14.5, y: 27 - 14.5, width: 29, height: 29))
            g.fill(ear, with: .color(c(f.ear)))
            let inner = Path(ellipseIn: CGRect(x: x + (x < 50 ? 1 : -1) - 7.5, y: 28.5 - 7.5, width: 15, height: 15))
            g.fill(inner, with: .color(c(0xF2B396)))
        }

        // Head with a soft top-left light.
        let headRect = CGRect(x: 12, y: 24, width: 76, height: 66)
        let head = Path(roundedRect: headRect, cornerRadius: 33, style: .continuous)
        g.fill(head, with: .radialGradient(Gradient(colors: [c(f.light), c(f.base)]),
                                           center: CGPoint(x: 38, y: 36), startRadius: 2, endRadius: 62))
        g.stroke(head, with: .color(c(0x4A2E1A, 0.16)), lineWidth: 1)

        // Cheeks
        if mood == .happy || mood == .sleeping || mood == .curious || mood == .looking {
            let a = mood == .happy ? 0.55 : 0.35
            for x in [29.0, 71.0] {
                g.fill(Path(ellipseIn: CGRect(x: x - 5.5, y: 62.5, width: 11, height: 6.5)), with: .color(c(0xF59A8E, a)))
            }
        }

        // Muzzle
        g.fill(Path(ellipseIn: CGRect(x: 32, y: 58.5, width: 36, height: 25.5)), with: .color(c(0xF8E5C9)))

        // Eyes
        let eyeL = CGPoint(x: 36.5 + lookX, y: 50 + lookY)
        let eyeR = CGPoint(x: 63.5 + lookX, y: 50 + lookY)
        let eyeColor = c(0x2B1D15)
        let line = StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round)
        switch mood {
        case .sleeping:
            for e in [eyeL, eyeR] {
                var p = Path()
                p.move(to: CGPoint(x: e.x - 4.5, y: e.y + 0.5))
                p.addQuadCurve(to: CGPoint(x: e.x + 4.5, y: e.y + 0.5), control: CGPoint(x: e.x, y: e.y + 4.5))
                g.stroke(p, with: .color(eyeColor), style: line)
            }
        case .dizzy:
            for e in [eyeL, eyeR] {
                var p = Path()
                let d = 3.4
                p.move(to: CGPoint(x: e.x - d, y: e.y - d)); p.addLine(to: CGPoint(x: e.x + d, y: e.y + d))
                p.move(to: CGPoint(x: e.x + d, y: e.y - d)); p.addLine(to: CGPoint(x: e.x - d, y: e.y + d))
                g.stroke(p, with: .color(eyeColor), style: line)
            }
        default:
            let period: Double = mood == .looking ? 2.6 : (mood == .happy ? 4.5 : 3.6)
            let open = still ? 1 : blink(t + (mood == .happy ? 1.3 : 0), period: period)
            let w = mood == .worried ? 7.0 : 7.6
            let h = (mood == .worried ? 8.6 : 9.6) * open
            for e in [eyeL, eyeR] {
                g.fill(Path(ellipseIn: CGRect(x: e.x - w / 2, y: e.y - h / 2, width: w, height: h)), with: .color(eyeColor))
                if open > 0.5 {
                    g.fill(Path(ellipseIn: CGRect(x: e.x + 0.2, y: e.y - h / 2 + 1.2, width: 2.8, height: 2.8)),
                           with: .color(.white.opacity(0.95)))
                    if mood == .happy {
                        g.fill(Path(ellipseIn: CGRect(x: e.x - 2.4, y: e.y + 1.2, width: 1.5, height: 1.5)),
                               with: .color(.white.opacity(0.7)))
                    }
                }
            }
        }

        // Brows
        let brow = StrokeStyle(lineWidth: 1.9, lineCap: .round)
        if mood == .worried {
            var p = Path()
            p.move(to: CGPoint(x: 31, y: 42.5)); p.addLine(to: CGPoint(x: 40.5, y: 39.5))
            p.move(to: CGPoint(x: 59.5, y: 39.5)); p.addLine(to: CGPoint(x: 69, y: 42.5))
            g.stroke(p, with: .color(c(f.ear)), style: brow)
        } else if mood == .curious {
            var p = Path()
            p.move(to: CGPoint(x: 58.5, y: 40)); p.addQuadCurve(to: CGPoint(x: 69, y: 39), control: CGPoint(x: 63.5, y: 35))
            g.stroke(p, with: .color(c(f.ear)), style: brow)
        }

        // Nose
        let nose = Path(roundedRect: CGRect(x: 44.2, y: 61, width: 11.6, height: 8), cornerRadius: 4, style: .continuous)
        g.fill(nose, with: .color(ink))
        g.fill(Path(ellipseIn: CGRect(x: 46.6, y: 62.2, width: 3.4, height: 1.8)), with: .color(.white.opacity(0.5)))

        // Mouth
        let mouth = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
        var m = Path()
        switch mood {
        case .happy:
            var open = Path()
            open.move(to: CGPoint(x: 44.5, y: 72.5))
            open.addQuadCurve(to: CGPoint(x: 55.5, y: 72.5), control: CGPoint(x: 50, y: 83))
            open.closeSubpath()
            g.fill(open, with: .color(c(0x6B2E2A)))
            g.fill(Path(ellipseIn: CGRect(x: 46.8, y: 75.4, width: 6.4, height: 3.4)), with: .color(c(0xF07F86)))
            m.move(to: CGPoint(x: 50, y: 69)); m.addLine(to: CGPoint(x: 50, y: 72.5))
            m.move(to: CGPoint(x: 44.5, y: 72.5)); m.addLine(to: CGPoint(x: 55.5, y: 72.5))
        case .sleeping, .looking, .curious:
            let depth = mood == .sleeping ? 2.6 : 3.6
            m.move(to: CGPoint(x: 50, y: 69)); m.addLine(to: CGPoint(x: 50, y: 72))
            m.move(to: CGPoint(x: 44.5, y: 71.2)); m.addQuadCurve(to: CGPoint(x: 50, y: 72), control: CGPoint(x: 46.5, y: 72 + depth))
            m.addQuadCurve(to: CGPoint(x: 55.5, y: 71.2), control: CGPoint(x: 53.5, y: 72 + depth))
        case .worried:
            m.move(to: CGPoint(x: 50, y: 69)); m.addLine(to: CGPoint(x: 50, y: 72))
            m.move(to: CGPoint(x: 44.5, y: 76.5)); m.addQuadCurve(to: CGPoint(x: 55.5, y: 76.5), control: CGPoint(x: 50, y: 72.5))
        case .dizzy:
            m.move(to: CGPoint(x: 50, y: 69)); m.addLine(to: CGPoint(x: 50, y: 71.5))
            m.addEllipse(in: CGRect(x: 47, y: 72, width: 6, height: 6.5))
        }
        g.stroke(m, with: .color(ink), style: mouth)

        // Extras, drawn upright (not tilted).
        switch mood {
        case .sleeping:
            for i in 0..<3 {
                let p = still ? [0.2, 0.5, 0.8][i] : frac(t / 3.8 + Double(i) / 3)
                let x = 84 + p * 10
                let y = 24 - p * 20
                let fs = 8 + p * 7
                let alpha = sin(p * .pi)
                ctx.draw(Text("z").font(.r(fs, .semibold)).foregroundColor(Color(hex: 0x8E7CC3).opacity(alpha)),
                         at: CGPoint(x: x, y: y))
            }
        case .worried:
            drop(&ctx, at: CGPoint(x: 86, y: 44 + (still ? 0 : sin(t * 1.4) * 1.2)), scale: 1)
        case .dizzy:
            drop(&ctx, at: CGPoint(x: 87, y: 46), scale: 1.1)
            for i in 0..<3 {
                let a = (still ? 0.6 : t * 2.2) + Double(i) * 2 * .pi / 3
                let p = CGPoint(x: 50 + cos(a) * 24, y: 14 + sin(a) * 5)
                star(&ctx, at: p, r: 3.6, color: i == 1 ? Color(hex: 0xD9455F) : Color(hex: 0xF2A93B))
            }
        case .curious:
            let y = 12 + (still ? 0 : sin(t * 2.4) * 1.6)
            ctx.draw(Text("?").font(.r(20, .bold)).foregroundColor(Color(hex: 0xE89A25)), at: CGPoint(x: 91, y: y))
        case .looking:
            // Three little dots: thinking / searching.
            for i in 0..<3 {
                let ph = still ? 1 : 0.5 + 0.5 * sin(t * 4 - Double(i) * 0.9)
                let r = 2.0 + ph * 0.6
                ctx.fill(Path(ellipseIn: CGRect(x: 80 + Double(i) * 6.5 - r, y: 8 - r, width: 2 * r, height: 2 * r)),
                         with: .color(Color(hex: 0xF2A93B).opacity(0.45 + 0.55 * ph)))
            }
        case .happy:
            // Twinkle.
            let ph = still ? 1 : max(0, sin(t * 1.6))
            if ph > 0.05 { star(&ctx, at: CGPoint(x: 91, y: 11), r: 2.5 + 2.2 * ph, color: Color(hex: 0xF2A93B).opacity(ph)) }
        }
    }

    private static func drop(_ ctx: inout GraphicsContext, at p: CGPoint, scale k: Double) {
        var d = Path()
        d.move(to: CGPoint(x: p.x, y: p.y - 7 * k))
        d.addQuadCurve(to: CGPoint(x: p.x + 4 * k, y: p.y + 1.5 * k), control: CGPoint(x: p.x + 4.2 * k, y: p.y - 2 * k))
        d.addArc(center: CGPoint(x: p.x, y: p.y + 1.5 * k), radius: 4 * k, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        d.addQuadCurve(to: CGPoint(x: p.x, y: p.y - 7 * k), control: CGPoint(x: p.x - 4.2 * k, y: p.y - 2 * k))
        ctx.fill(d, with: .color(Color(hex: 0x6DB8EE)))
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2.2 * k, y: p.y - 0.5 * k, width: 1.6 * k, height: 2.4 * k)), with: .color(.white.opacity(0.7)))
    }

    private static func star(_ ctx: inout GraphicsContext, at p: CGPoint, r: Double, color: Color) {
        var s = Path()
        for i in 0..<8 {
            let a = Double(i) * .pi / 4 - .pi / 2
            let rr = i % 2 == 0 ? r : r * 0.38
            let pt = CGPoint(x: p.x + cos(a) * rr, y: p.y + sin(a) * rr)
            if i == 0 { s.move(to: pt) } else { s.addLine(to: pt) }
        }
        s.closeSubpath()
        ctx.fill(s, with: .color(color))
    }
}

/// Mascot on a soft tinted disc.
struct MascotBadge: View {
    var state: BearState
    var size: CGFloat
    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [state.tint.opacity(0.30), state.tint.opacity(0.10)],
                                     center: .center, startRadius: 0, endRadius: size * 0.62))
            BearMascot(mood: MascotMood(state), size: size * 0.92)
                .offset(y: -size * 0.03)
        }
        .frame(width: size, height: size)
    }
}
