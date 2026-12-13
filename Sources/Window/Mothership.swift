import SwiftUI

/// The mothership from the top of ufoliobrowser.com, flown by Ufolio's own saucer (the app
/// icon's, with its two little green men): hovering, its teal beam lifting ads up off the page and
/// into the hull. The website's motion and timings, drawn natively from the clock at up to 60
/// frames a second. Still, mid-abduction, with Reduce Motion.
struct Mothership: View {
    /// The website's drawing is 400 × 520; this keeps its proportions at any size.
    static let canvas = CGSize(width: 400, height: 520)
    /// The saucer's picture, sized so its disc spans the website's hull (208 wide).
    private static let saucerSide: CGFloat = 300
    /// The middle of the website's hull, where the ads disappear.
    private static let hullY: CGFloat = 84

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: Motion.reduced)) { context in
            let t = Motion.reduced ? 3.1 : context.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                let scale = min(geo.size.width / Self.canvas.width, geo.size.height / Self.canvas.height)
                let side = Self.saucerSide * scale
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, size in
                        ctx.translateBy(x: (size.width - Self.canvas.width * scale) / 2, y: (size.height - Self.canvas.height * scale) / 2)
                        ctx.scaleBy(x: scale, y: scale)
                        Self.drawBeam(ctx, t: t)
                        Self.drawAds(ctx, t: t)
                    }
                    // The app's saucer, its own beam off (the website's teal one is drawn above),
                    // its hull where the website's is, bobbing 8 points over 6 seconds.
                    SaucerArt(beam: 0)
                        .frame(width: side, height: side)
                        .position(x: geo.size.width / 2,
                                  y: (geo.size.height - Self.canvas.height * scale) / 2
                                      + (Self.hullY - Self.saucerSide * 0.06 - 8 * Self.wave(t, period: 6)) * scale)
                }
            }
        }
        .aspectRatio(Self.canvas, contentMode: .fit)
        .accessibilityHidden(true)
    }

    // MARK: Timing (the website's CSS)

    /// CSS ease-in-out: 0 → 1 → 0 over `period`.
    private static func wave(_ t: Double, period: Double, delay: Double = 0) -> Double {
        let p = ((t - delay) / period).truncatingRemainder(dividingBy: 1)
        let phase = p < 0 ? p + 1 : p
        return (1 - cos(phase * 2 * .pi)) / 2
    }

    /// cubic-bezier(.45, 0, .55, 1), near enough: a smooth start and finish.
    private static func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }

    // MARK: Drawing

    private static let teal = Color(red: 0x36 / 255, green: 0xb3 / 255, blue: 0xa8 / 255)

    private static func drawBeam(_ ctx: GraphicsContext, t: Double) {
        var beam = Path()
        beam.move(to: CGPoint(x: 168, y: 96))
        beam.addLine(to: CGPoint(x: 232, y: 96))
        beam.addLine(to: CGPoint(x: 340, y: 520))
        beam.addLine(to: CGPoint(x: 60, y: 520))
        beam.closeSubpath()
        var c = ctx
        c.opacity = 0.16 + 0.10 * wave(t, period: 6)
        c.fill(beam, with: .linearGradient(Gradient(stops: [.init(color: teal, location: 0),
                                                            .init(color: teal.opacity(0.55), location: 0.55),
                                                            .init(color: teal.opacity(0), location: 1)]),
                                           startPoint: CGPoint(x: 0, y: 96), endPoint: CGPoint(x: 0, y: 520)))
    }

    private struct Ad {
        let word: String, width: CGFloat, height: CGFloat, x: CGFloat, turn: Double
        let fill: Color, ink: Color
    }

    private static let red = Color(red: 1, green: 0x5a / 255, blue: 0x5f / 255)
    private static let amber = Color(red: 1, green: 0xb3 / 255, blue: 0x40 / 255)
    private static let blue = Color(red: 0x0a / 255, green: 0x84 / 255, blue: 1)
    private static let darkInk = Color(red: 0x2a / 255, green: 0x1a / 255, blue: 0)
    private static let ads: [Ad] = [
        Ad(word: "AD", width: 44, height: 28, x: 170, turn: -14, fill: red, ink: .white),
        Ad(word: "PROMO", width: 58, height: 24, x: 232, turn: 10, fill: amber, ink: darkInk),
        Ad(word: "AD", width: 36, height: 24, x: 196, turn: 18, fill: blue, ink: .white),
        Ad(word: "ADS", width: 44, height: 26, x: 216, turn: -8, fill: Color(red: 1, green: 0x37 / 255, blue: 0x5f / 255), ink: .white),
        Ad(word: "AD", width: 32, height: 22, x: 150, turn: 22, fill: Color(red: 1, green: 0x9f / 255, blue: 0x0a / 255), ink: darkInk),
        Ad(word: "PROMO", width: 54, height: 22, x: 246, turn: -16, fill: Color(red: 0x9b / 255, green: 0x78 / 255, blue: 1), ink: .white),
        Ad(word: "AD", width: 40, height: 26, x: 184, turn: 6, fill: Color(red: 0xe8 / 255, green: 0x5a / 255, blue: 0xd8 / 255), ink: .white),
        Ad(word: "ADS", width: 40, height: 24, x: 224, turn: -20, fill: red, ink: .white),
        Ad(word: "AD", width: 30, height: 20, x: 206, turn: 12, fill: blue, ink: .white),
        Ad(word: "AD", width: 38, height: 24, x: 162, turn: -6, fill: amber, ink: darkInk),
    ]

    /// Each ad rises from the page into the hull over 7.2 s, one every 0.72 s.
    private static func drawAds(_ ctx: GraphicsContext, t: Double) {
        let period = 7.2
        for (i, ad) in ads.enumerated() {
            var p = ((t - Double(i) * 0.72) / period).truncatingRemainder(dividingBy: 1)
            if p < 0 { p += 1 }
            let k = ease(p)
            let opacity = p < 0.12 ? p / 0.12 : p > 0.8 ? (1 - p) / 0.2 : 1
            let x = ad.x + (200 - ad.x) * k
            let y = 470 + (104 - 470) * k
            let turn = ad.turn + (-2 * ad.turn - ad.turn) * k
            let scale = 1 - 0.8 * k
            var c = ctx
            c.opacity = opacity
            c.translateBy(x: x, y: y)
            c.rotate(by: .degrees(turn))
            c.scaleBy(x: scale * 1.4, y: scale * 1.4)   // larger than the website's, to read at window sizes
            let rect = CGRect(x: -ad.width / 2, y: -ad.height / 2, width: ad.width, height: ad.height)
            c.fill(Path(roundedRect: rect, cornerRadius: 6, style: .continuous), with: .color(ad.fill))
            c.draw(Text(ad.word).font(.system(size: 11, weight: .heavy)).tracking(0.44).foregroundStyle(ad.ink),
                   at: .zero, anchor: .center)
        }
    }
}
