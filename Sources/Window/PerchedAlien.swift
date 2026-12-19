import SwiftUI

/// The little alien who sits on the edge of a start-page card, legs over the side: drawn as the
/// Force Field pilot is (the same skin, almond eyes and glowing antennae), so it's one character.
/// Still, a picture drawn once and kept (see StillArt), but it waves when you click it (not with
/// Reduce Motion). Its leg swing and blink are kept in draw(_:t:wave:), should it ever move again.
struct PerchedAlien: View {
    static let size = CGSize(width: 44, height: 60)
    /// How far down the drawing its seat is: this line sits on the card's top edge.
    static let seat: CGFloat = 43

    @State private var waveStart: Date?

    var body: some View {
        Group {
            if let waveStart, !Motion.contentStill {
                // Only while it waves (you clicked it) does it move, and only its arm.
                TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                    Canvas { ctx, _ in
                        let wave = timeline.date.timeIntervalSince(waveStart)
                        Self.draw(ctx, t: 0, wave: wave < Self.waveLength ? wave : nil)
                    }
                }
            } else {
                StillArt("start.perchedAlien") { Canvas { ctx, _ in Self.draw(ctx, t: 0, wave: nil) } }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .contentShape(Rectangle())
        .onTapGesture {
            let start = Date()
            waveStart = start
            // Only this wave's end: an earlier tap's would cut a later wave short.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.waveLength) { if waveStart == start { waveStart = nil } }
        }
        .accessibilityHidden(true)
    }

    private static let waveLength: TimeInterval = 1.4
    private static let skinTop = Color(red: 0.62, green: 1.0, blue: 0.55)
    private static let skinBottom = Color(red: 0.20, green: 0.70, blue: 0.40)
    private static let shade = Color(red: 0.13, green: 0.50, blue: 0.29)
    private static let glow = Color(red: 0.55, green: 1.0, blue: 0.55)

    private static func draw(_ ctx: GraphicsContext, t: Double, wave: TimeInterval?) {
        let cx: CGFloat = 22
        let skin = Gradient(colors: [skinTop, skinBottom])

        // A soft shadow where it sits, so it's on the card rather than floating in front of it.
        var shadow = ctx
        shadow.addFilter(.blur(radius: 2.5))
        shadow.fill(Path(ellipseIn: CGRect(x: cx - 14, y: seat - 2.5, width: 28, height: 6)), with: .color(.black.opacity(0.4)))

        // Legs over the edge, swinging out of step: slow, like someone waiting for a bus.
        for (i, side) in [CGFloat(-1), 1].enumerated() {
            let swing = Angle.degrees(sin(t * 1.6 + Double(i) * .pi) * 10)
            var leg = ctx
            leg.translateBy(x: cx + side * 4.5, y: seat - 1.5)
            leg.rotate(by: swing)
            // Thigh coming forward over the edge (short, seen end on), then the shin hanging down.
            leg.fill(Path(ellipseIn: CGRect(x: -3, y: -1.5, width: 6, height: 5)), with: .color(skinBottom))
            leg.fill(Path(roundedRect: CGRect(x: -1.9, y: 1.5, width: 3.8, height: 9.5), cornerRadius: 1.9),
                     with: .linearGradient(Gradient(colors: [skinBottom, shade]), startPoint: CGPoint(x: 0, y: 1.5), endPoint: CGPoint(x: 0, y: 11)))
            leg.fill(Path(ellipseIn: CGRect(x: -2.6, y: 9.6, width: 5.2, height: 3.4)), with: .color(shade))
        }

        // The body, sitting.
        let torso = CGRect(x: cx - 9, y: 29, width: 18, height: 15)
        ctx.fill(Path(roundedRect: torso, cornerRadius: 7.5),
                 with: .linearGradient(skin, startPoint: CGPoint(x: cx, y: torso.minY - 6), endPoint: CGPoint(x: cx, y: torso.maxY)))

        // Arms: hands resting on the edge beside it, or one waving hello.
        for side: CGFloat in [-1, 1] {
            var arm = ctx
            arm.translateBy(x: cx + side * 8, y: 32)
            let waving = side == 1 && wave != nil
            // Hanging down and out to the edge; waving, up and out, rocking side to side.
            let angle: Double = waving ? -143 + sin((wave ?? 0) * 14) * 18 : -Double(side) * 22
            arm.rotate(by: .degrees(angle))
            arm.fill(Path(roundedRect: CGRect(x: -1.8, y: 0, width: 3.6, height: 10), cornerRadius: 1.8), with: .color(skinBottom))
            arm.fill(Path(ellipseIn: CGRect(x: -2.5, y: 8.4, width: 5, height: 4)), with: .color(skinBottom))
        }

        // The head, lit from above, with a sheen.
        let head = CGRect(x: cx - 14, y: 7, width: 28, height: 25)
        ctx.fill(Path(ellipseIn: head), with: .linearGradient(skin, startPoint: CGPoint(x: cx, y: head.minY), endPoint: CGPoint(x: cx, y: head.maxY)))
        ctx.fill(Path(ellipseIn: CGRect(x: head.minX + 6, y: head.minY + 2.5, width: 11, height: 5)), with: .color(.white.opacity(0.22)))
        ctx.stroke(Path(ellipseIn: head.insetBy(dx: 0.3, dy: 0.3)), with: .color(shade.opacity(0.35)), lineWidth: 0.6)

        // Antennae, their tips glowing softly.
        for side: CGFloat in [-1, 1] {
            var stalk = Path()
            stalk.move(to: CGPoint(x: cx + side * 5, y: head.minY + 3))
            stalk.addQuadCurve(to: CGPoint(x: cx + side * 11, y: 1.8), control: CGPoint(x: cx + side * 6, y: 2))
            ctx.stroke(stalk, with: .color(skinBottom), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            let tip = CGPoint(x: cx + side * 11, y: 1.8)
            let pulse = 0.65 + 0.35 * sin(t * 2.2 + Double(side))
            ctx.fill(Path(ellipseIn: CGRect(x: tip.x - 4.5, y: tip.y - 4.5, width: 9, height: 9)),
                     with: .radialGradient(Gradient(colors: [glow.opacity(0.75 * pulse), .clear]), center: tip, startRadius: 0, endRadius: 4.5))
            ctx.fill(Path(ellipseIn: CGRect(x: tip.x - 1.8, y: tip.y - 1.8, width: 3.6, height: 3.6)), with: .color(Color(red: 0.88, green: 1, blue: 0.84)))
        }

        // Big almond eyes, with a glint each; a blink every few seconds.
        let blink = t > 0 && t.truncatingRemainder(dividingBy: 5.1) < 0.13
        for side: CGFloat in [-1, 1] {
            var eye = ctx
            eye.translateBy(x: cx + side * 6.2, y: head.minY + 13)
            eye.rotate(by: .degrees(-Double(side) * 26))   // outer corners up
            let h: CGFloat = blink ? 0.9 : 7.6
            eye.fill(Path(ellipseIn: CGRect(x: -5.4, y: -h / 2, width: 10.8, height: h)), with: .color(Color(red: 0.04, green: 0.06, blue: 0.08)))
            if !blink {
                eye.fill(Path(ellipseIn: CGRect(x: -3, y: -2.8, width: 2.8, height: 2)), with: .color(.white.opacity(0.92)))
                eye.fill(Path(ellipseIn: CGRect(x: 1.4, y: 1, width: 1.3, height: 1)), with: .color(.white.opacity(0.4)))
            }
        }

        // A small smile.
        var mouth = Path()
        mouth.addArc(center: CGPoint(x: cx, y: head.minY + 19.5), radius: 2.6, startAngle: .degrees(25), endAngle: .degrees(155), clockwise: false)
        ctx.stroke(mouth, with: .color(.black.opacity(0.38)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
    }
}

extension View {
    /// The alien sitting on this card's top edge, `inset` from its trailing end.
    func perchedAlien(_ on: Bool, inset: CGFloat = 96) -> some View {
        overlay(alignment: .topTrailing) {
            if on {
                PerchedAlien()
                    .offset(x: -inset, y: -PerchedAlien.seat)
                    .transition(.opacity)
            }
        }
    }
}
