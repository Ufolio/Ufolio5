import SwiftUI

// The Force Field pop-up's scene: the website's mothership (ufoliobrowser.com's hero), drawn here
// from the same shapes, colours and timings, slowly lifting ADS, CRYPTO and SCAMS tags up its beam. No sky of its own: it sits straight on the pop-up's frosted glass, in Day and Night.

/// The ads rising up the beam: an endless, slow procession, always running (whatever the page),
/// each one a beat after the last. Kept apart from drawing so it can be tested.
enum AbductionLoop {
    /// One trip up the beam: slower than the website's 7.2 seconds, so each tag can be read.
    static let lift: TimeInterval = 10
    /// A new tag sets off this often, so about five are in the beam at once.
    static let stagger: TimeInterval = 2
    /// What the tags say, in turn.
    static let words = ["ADS", "CRYPTO", "SCAMS"]

    /// The ads in the beam at `now` (seconds since the scene appeared): which ad and how far up, 0 to 1.
    static func flying(at now: TimeInterval) -> [(ad: Int, progress: Double)] {
        guard now >= 0 else { return [] }
        let newest = Int(now / stagger)
        let oldest = max(0, newest - Int(ceil(lift / stagger)))
        return (oldest...newest).compactMap { n in
            let k = (now - Double(n) * stagger) / lift
            return k >= 0 && k < 1 ? (n, k) : nil
        }
    }
}

/// CSS's timing curves, so the motion eases exactly as the website's does.
enum CSSCurve {
    static let easeInOut = (0.42, 0.0, 0.58, 1.0)
    /// The ads' lift: cubic-bezier(.45, 0, .55, 1).
    static let abduct = (0.45, 0.0, 0.55, 1.0)

    /// The curve's progress at `x` (0 to 1) along it.
    static func value(_ curve: (Double, Double, Double, Double), _ x: Double) -> Double {
        let x = min(1, max(0, x))
        let (x1, y1, x2, y2) = curve
        func bez(_ u: Double, _ a: Double, _ b: Double) -> Double { 3 * a * u * (1 - u) * (1 - u) + 3 * b * u * u * (1 - u) + u * u * u }
        var lo = 0.0, hi = 1.0, u = x
        for _ in 0..<24 {   // halving: plenty for a frame, and never strays
            if bez(u, x1, x2) < x { lo = u } else { hi = u }
            u = (lo + hi) / 2
        }
        return bez(u, y1, y2)
    }

    /// A CSS loop that goes from 0 to 1 and back over `period`, easing each half: the website's
    /// `0%,100% { a } 50% { b }`. `t` in seconds.
    static func swing(_ t: Double, period: Double) -> Double {
        let p = (t / period).truncatingRemainder(dividingBy: 1)
        let half = p < 0.5 ? p * 2 : (1 - p) * 2
        return value(easeInOut, half)
    }
}

/// The mothership and its beam, drawn in one pass. `t`: seconds since the scene started, or nil
/// for the still picture (Reduce Motion). `ads`: the ads in the beam and how far up each is.
struct MothershipScene: View {
    let on: Bool
    let t: Double?
    let ads: [(ad: Int, progress: Double)]
    let light: Bool
    var flight = SaucerFlight()

    // The website's colours.
    private static let green = Color(red: 0x6b / 255, green: 0xdb / 255, blue: 0x5c / 255)
    private static let teal = Color(red: 0x36 / 255, green: 0xb3 / 255, blue: 0xa8 / 255)
    private static let lightOn = (r: 0xea / 255.0, g: 0xff / 255.0, b: 0xf0 / 255.0)
    private static let lightOff = (r: 0x6b / 255.0, g: 0xdb / 255.0, b: 0x5c / 255.0)
    private static let dome = Color(red: 0x9f / 255, green: 0xf0 / 255, blue: 0xe2 / 255)
    private static let eye = Color(red: 0x0b / 255, green: 0x08 / 255, blue: 0x20 / 255)
    private static let hullUnder = Color(red: 0x5b / 255, green: 0x53 / 255, blue: 0x90 / 255)
    private static let hull = Color(red: 0xd9 / 255, green: 0xd4 / 255, blue: 0xf2 / 255)
    private static let hullBand = Color(red: 0xa4 / 255, green: 0x9c / 255, blue: 0xd0 / 255)
    /// The ads' tag colours, as Force Field's scene always had them.
    private static let adColors = [Color(red: 1.0, green: 0.42, blue: 0.36), Color(red: 1.0, green: 0.62, blue: 0.25), Color(red: 0.95, green: 0.35, blue: 0.6)]
    /// Where each ad rises from and its tilt, the website's ten in turn: (x, degrees).
    private static let lanes: [(x: CGFloat, r: Double)] = [(170, -14), (232, 10), (196, 18), (216, -8), (150, 22),
                                                           (246, -16), (184, 6), (224, -20), (206, 12), (162, -6)]

    /// The website draws in a 400-wide box; here it's shrunk to fit the pop-up, its top a little
    /// way down so the craft has room to hover.
    private static let scale: CGFloat = 0.62
    private static let top: CGFloat = 16, siteTop: CGFloat = 28
    /// The beam, shortened from the website's (which reaches down to a browser window): it ends here
    /// and fades into the panel in a pool of light. Its top is the website's, its sides keep its slope.
    private static let beamTop: CGFloat = 96, beamFoot: CGFloat = 263
    /// Where the ads set off, just above the beam's foot (the website's starts 50 above its own).
    private static let liftFrom: CGFloat = 240

    var body: some View {
        Canvas { ctx, size in
            let s = Self.scale
            let w = size.width
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w / 2 + (x - 200) * s, y: Self.top + (y - Self.siteTop) * s) }

            // The beam goes with the craft: as it moves off on a flight, the beam lets go.
            let attached = max(0, 1 - Double(abs(flight.dx) + abs(flight.dy)) / 24) * flight.opacity
            if on {
                drawBeam(ctx, p: p, attached: attached)
                drawAds(ctx, p: p)
            }

            // The craft hovers 8 points (website pixels) up and back every 6 seconds.
            let hover = t.map { -8 * CGFloat(CSSCurve.swing($0, period: 6)) } ?? 0
            let c = p(200, 80 + hover)
            var craft = ctx
            craft.opacity = flight.opacity * (on ? 1 : 0.8)
            craft.translateBy(x: c.x + flight.dx, y: c.y + flight.dy)
            craft.scaleBy(x: flight.scale, y: flight.scale)
            craft.rotate(by: .degrees(flight.tilt))
            SaucerFlight.drawEnvelope(craft, belly: 30 * s, swing: flight.swing, alpha: flight.envelope, light: light)
            craft.scaleBy(x: s, y: s)
            craft.translateBy(x: -200, y: -80)
            drawCraft(craft)
            SaucerFlight.drawReceipt(ctx, at: CGPoint(x: c.x + 104 * s + 26, y: c.y - 6), alpha: flight.receipt, light: light)
        }
        .allowsHitTesting(false)
    }

    // MARK: The beam

    private func drawBeam(_ ctx: GraphicsContext, p: (CGFloat, CGFloat) -> CGPoint, attached: Double) {
        guard attached > 0.001 else { return }
        // Breathing .16 → .26 → .16 over 6 seconds; still, halfway.
        let breathe = t.map { 0.16 + 0.10 * CSSCurve.swing($0, period: 6) } ?? 0.21
        // The website's sides, followed down only as far as the shorter beam goes.
        let spread = (Self.beamFoot - Self.beamTop) / (520 - Self.beamTop) * 108
        let foot = (left: 168 - spread, right: 232 + spread)
        var beam = Path()
        beam.move(to: p(168, Self.beamTop)); beam.addLine(to: p(232, Self.beamTop))
        beam.addLine(to: p(foot.right, Self.beamFoot)); beam.addLine(to: p(foot.left, Self.beamFoot)); beam.closeSubpath()
        ctx.drawLayer { layer in
            layer.opacity = breathe * attached
            layer.addFilter(.blur(radius: 5 * Self.scale))
            // The website's beam-fade, its last stop clear so the beam melts into the glass.
            layer.fill(beam, with: .linearGradient(Gradient(stops: [.init(color: Self.green, location: 0),
                                                                    .init(color: Self.green.opacity(0.55), location: 0.55),
                                                                    .init(color: Self.teal.opacity(0), location: 1)]),
                                                   startPoint: p(200, Self.beamTop), endPoint: p(200, Self.beamFoot)))
        }
        // Where it lands, a soft pool of light (the website's beam-land), breathing with it.
        let pool = t.map { 0.65 + 0.35 * CSSCurve.swing($0, period: 6) } ?? 0.8
        let centre = p(200, Self.beamFoot - 6)
        let rx = (foot.right - foot.left) * Self.scale * 0.8
        var land = ctx
        land.opacity = pool * attached
        land.translateBy(x: centre.x, y: centre.y)
        land.scaleBy(x: 1, y: 0.16)
        land.fill(Path(ellipseIn: CGRect(x: -rx, y: -rx, width: rx * 2, height: rx * 2)),
                  with: .radialGradient(Gradient(stops: [.init(color: Self.green.opacity(0.28), location: 0),
                                                         .init(color: Self.teal.opacity(0.10), location: 0.55),
                                                         .init(color: .clear, location: 0.8)]),
                                        center: .zero, startRadius: 0, endRadius: rx))
    }

    // MARK: The ads

    /// Each ad rises from its lane, tilted, to the craft's belly, turning back the other way and
    /// shrinking to a fifth: the website's `abduct` keyframes. The move eases once over the whole
    /// trip; the fade in and out eases in each of its steps, as CSS does.
    private func drawAds(_ ctx: GraphicsContext, p: (CGFloat, CGFloat) -> CGPoint) {
        for (ad, progress) in ads {
            let lane = Self.lanes[ad % Self.lanes.count]
            let k = CSSCurve.value(CSSCurve.abduct, progress)
            let from = p(lane.x, Self.liftFrom), to = p(200, 104)
            let at = CGPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)
            let alpha: Double = switch progress {
            case ..<0.12: CSSCurve.value(CSSCurve.abduct, progress / 0.12)
            case ..<0.80: 1
            default: 1 - CSSCurve.value(CSSCurve.abduct, (progress - 0.8) / 0.2)
            }
            var tag = ctx
            tag.translateBy(x: at.x, y: at.y)
            tag.rotate(by: .degrees(lane.r + (-2 * lane.r - lane.r) * k))
            tag.scaleBy(x: 1 - 0.8 * k, y: 1 - 0.8 * k)
            let word = AbductionLoop.words[ad % AbductionLoop.words.count]
            let width = 14 + 7.2 * CGFloat(word.count)   // the tag fits its word
            Self.drawAd(tag, CGRect(x: -width / 2, y: -8.5, width: width, height: 17), word: word,
                        color: Self.adColors[ad % Self.adColors.count], alpha: alpha)
        }
    }

    /// A glossy tag (Force Field's own look), with its word.
    private static func drawAd(_ ctx: GraphicsContext, _ rect: CGRect, word: String, color: Color, alpha: Double) {
        let path = Path(roundedRect: rect, cornerRadius: 5)
        ctx.fill(path, with: .linearGradient(Gradient(colors: [color.opacity(alpha), color.opacity(alpha * 0.75)]),
                                             startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        ctx.stroke(path, with: .color(.white.opacity(0.35 * alpha)), lineWidth: 0.8)
        var shine = Path()
        shine.move(to: CGPoint(x: rect.minX + 4, y: rect.minY + 2.5)); shine.addLine(to: CGPoint(x: rect.maxX - 4, y: rect.minY + 2.5))
        ctx.stroke(shine, with: .color(.white.opacity(0.35 * alpha)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
        ctx.draw(Text(word).font(.system(size: 8.5, weight: .heavy, design: .rounded)).foregroundStyle(.white.opacity(alpha)),
                 at: CGPoint(x: rect.midX, y: rect.midY + 0.5))
    }

    // MARK: The craft

    /// The website's craft, shape for shape, in its own 400-wide coordinates. With Force Field
    /// off for the site it greys, its lights unlit. On a light panel a hairline edge keeps the pale
    /// hull and glass from washing out (the website's sits on deep space).
    private func drawCraft(_ ctx: GraphicsContext) {
        func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
        }
        func grey(_ color: Color, _ white: Double) -> Color { on ? color : Color(white: white) }
        let edge = Color.black.opacity(light ? 0.14 : 0)

        let dome = ellipse(200, 62, 40, 34)
        ctx.fill(dome, with: .color(grey(Self.dome, 0.85).opacity(0.35)))
        if light { ctx.stroke(dome, with: .color(edge), lineWidth: 1) }
        ctx.fill(ellipse(200, 58, 13, 15), with: .color(grey(Self.green, 0.62)))
        for (x, angle) in [(194.0, -18.0), (206.0, 18.0)] {
            var eye = ctx
            eye.translateBy(x: x, y: 56)
            eye.rotate(by: .degrees(angle))
            eye.fill(ellipse(0, 0, 4, 5.5), with: .color(Self.eye))
        }
        let under = ellipse(200, 88, 104, 22)
        ctx.fill(under, with: .color(grey(Self.hullUnder, 0.42)))
        let hull = ellipse(200, 80, 104, 20)
        ctx.fill(hull, with: .color(grey(Self.hull, 0.86)))
        if light { ctx.stroke(under, with: .color(edge), lineWidth: 1) }
        ctx.fill(ellipse(200, 84, 92, 9), with: .color(grey(Self.hullBand, 0.66)))

        // Five lights, each brightening and fading over 1.8 seconds, 0.3 seconds after the last.
        for (i, (x, y)) in [(132.0, 85.0), (166, 88), (200, 89), (234, 88), (268, 85)].enumerated() {
            let glow = on ? t.map { max(0, $0 - 0.3 * Double(i)) }.map { CSSCurve.swing($0, period: 1.8) } ?? 0 : 0
            let off = Self.lightOff, lit = Self.lightOn
            let color = on ? Color(red: off.r + (lit.r - off.r) * glow, green: off.g + (lit.g - off.g) * glow, blue: off.b + (lit.b - off.b) * glow)
                           : Color(white: 0.72)
            ctx.fill(ellipse(x, y, 4, 4), with: .color(color))
        }
    }
}
