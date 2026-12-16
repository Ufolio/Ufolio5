import SwiftUI

// The Force Field pop-up's scene: ufoliobrowser.com's hero, the mothership (illustrations/mothership.js and common.js on
// the website), drawn here from the same shapes, colours and timings with Sticker, so the two are one animation. The
// saucer hovers and its beam lifts ADS, a cookie, CRYPTO, a bell, SCAMS and a pop-up off the page; each drifts up,
// wobbling and turning, shrinks as it nears the hull and is gone with a ripple. The lights chase round the rim.

enum Mothership {
    /// The website's loop: 180 frames, 3 seconds.
    static let frames = 180.0
    /// The frame Reduce Motion shows, as the website does.
    static let still = 60.0

    // MARK: The scene (mothership.js)

    private static let craft = CGPoint(x: 0, y: -118)
    /// Where the things in the beam end, and start, and how many frames the trip takes.
    private static let top: CGFloat = -78, bottom: CGFloat = 196, trip = 112.0

    private enum Cargo { case word(String, Sticker.Role), cookie, bell, popup }

    /// What the beam lifts, in turn: when each sets off, from where, how far it turns, and what it is.
    private static let riders: [(at: Double, x: CGFloat, spin: Double, kind: Cargo)] = [
        (0, -30, -40, .word("ADS", .hot)),
        (30, 34, 160, .cookie),
        (60, -22, 34, .word("CRYPTO", .gold)),
        (90, 30, -50, .bell),
        (120, -26, 44, .word("SCAMS", .deep)),
        (150, 30, -30, .popup),
    ]

    /// The whole scene with Force Field on; with it off, the saucer alone, its beam gone and its lights still.
    static let on = scene(beaming: true)
    static let off = scene(beaming: false)

    private static func scene(beaming: Bool) -> Sticker.Scene {
        var layers: [Sticker.Layer] = [Sticker.Layer(id: "root", p: CGPoint(x: 250, y: 250))]
        layers += [star(CGPoint(x: -170, y: -170), 16, 10), star(CGPoint(x: 176, y: -60), 12, 70), star(CGPoint(x: 150, y: -196), 18, 120)]
        layers.append(Sticker.Layer(id: "craft", parent: "root", p: craft, motions: [float]))
        if beaming {
            let breathe = Sticker.Track<Double>([.init(t: 0, v: 55, curve: .ease(.easy)), .init(t: 90, v: 80, curve: .ease(.easy)), .init(t: 180, v: 55)])
            layers.append(Sticker.Layer(id: "beam", parent: "craft", motions: [Sticker.Motion(o: breathe)], shapes: UfolioArt.beam(52, 170, 290)))
            layers += riders.map(lift)
            layers += riders.map { wave(CGPoint(x: 0, y: top + 6), 46, ($0.at + trip - 4).truncatingRemainder(dividingBy: frames)) }
        }
        layers.append(Sticker.Layer(id: "body", parent: "craft", shapes: UfolioArt.saucerBody))
        layers += UfolioArt.lights(on: "craft", chasing: beaming)
        return Sticker.Scene(frames: frames, layers: layers)
    }

    /// One trip up the beam: rising (slowly, then faster), swaying less as it goes, turning, shrinking to the hull,
    /// fading in and out at the ends. Gone between trips.
    private static func lift(_ r: (at: Double, x: CGFloat, spin: Double, kind: Cargo)) -> Sticker.Layer {
        let journey = Sticker.Motion(at: r.at, loop: frames, custom: { g in
            guard g <= trip else { return Sticker.Delta(o: 0) }
            let k = g / trip
            let e = k * k * (3 - 2 * k)
            let y = bottom + (top - bottom) * CGFloat(0.15 * k + 0.85 * e)
            let sway = CGFloat(sin(k * .pi * 2.2) * 16 * (1 - k))
            let sc = 100 - 62 * pow(k, 1.6)
            return Sticker.Delta(p: CGPoint(x: r.x * CGFloat(1 - k) + sway, y: y),
                                 r: r.spin * pow(k, 1.8) + sin(k * 9) * 8 * (1 - k),
                                 s: CGPoint(x: sc, y: sc),
                                 o: k < 0.08 ? k / 0.08 * 100 : k > 0.9 ? (1 - k) / 0.1 * 100 : 100)
        })
        let shapes: [Sticker.Shape] = switch r.kind {
        case .word(let text, let fill): wordCard(text, fill)
        case .cookie: cookie
        case .bell: bell
        case .popup: popup
        }
        return Sticker.Layer(parent: "root", motions: [journey], shapes: shapes)
    }

    // MARK: Motions (wobli's presets)

    /// 10 down and back over the loop.
    private static let float = Sticker.Motion(loop: 180, p: Sticker.Track<CGPoint>([
        .init(t: 0, v: .zero, curve: .ease(.easy)), .init(t: 90, v: CGPoint(x: 0, y: 10), curve: .ease(.easy)), .init(t: 180, v: .zero),
    ]))

    /// A star popping in to 110 and settling, or (out) the reverse, from frame `start`.
    private static func twinkle(_ start: Double, out: Bool = false) -> Sticker.Motion {
        let (a, c) = out ? (CGPoint(x: 100, y: 100), CGPoint.zero) : (CGPoint.zero, CGPoint(x: 100, y: 100))
        return Sticker.Motion(s: Sticker.Track<CGPoint>([
            .init(t: 0, v: a, curve: .ease(.pop)), .init(t: 10, v: CGPoint(x: 110, y: 110), curve: .ease(.pop)), .init(t: 30, v: c),
        ]).shifted(start))
    }

    /// Glare: swells out of nothing, eases to 80%, shrinks away, drifting up and right. 71 frames from `start`.
    private static func glint(_ start: Double) -> Sticker.Motion {
        Sticker.Motion(
            p: Sticker.Track<CGPoint>([.init(t: 0, v: .zero, curve: .ease(.init(0.9, 0, 0.83, 0.83))), .init(t: 30, v: CGPoint(x: 7.5, y: -4.8))]).shifted(start),
            s: Sticker.Track<CGPoint>([
                .init(t: 0, v: .zero, curve: .ease(.init(1, 0, 0.76, 1))),
                .init(t: 30, v: CGPoint(x: 100, y: 100), curve: .ease(.init(0.31, 0, 0.23, 1))),
                .init(t: 54, v: CGPoint(x: 80, y: 80), curve: .ease(.init(0.17, 0, 0.83, 1))),
                .init(t: 71, v: .zero),
            ]).shifted(start))
    }

    private static func star(_ p: CGPoint, _ r: CGFloat, _ t: Double) -> Sticker.Layer {
        Sticker.Layer(parent: "root", p: p, a: p, motions: [twinkle(t), twinkle(t + 70, out: true)],
                      shapes: [UfolioArt.sparkle(p, r)])
    }

    /// A ring wave swelling out where a rider vanished into the hull.
    private static func wave(_ c: CGPoint, _ r: CGFloat, _ start: Double) -> Sticker.Layer {
        Sticker.Layer(parent: "root", p: c, a: c, motions: [glint(start)], shapes: [
            Sticker.Shape(outline: Sticker.arc(c.x, c.y, r, -40, 40), round: true),
            Sticker.Shape(outline: Sticker.arc(c.x, c.y, r, 140, 220), round: true),
        ])
    }

    // MARK: Shapes (common.js)

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    /// Capitals drawn as strokes in a unit box, so a card can carry a word.
    private static let glyphs: [Character: (w: CGFloat, d: [String])] = [
        "A": (0.66, ["M0 1L0.5 0L1 1", "M0.2 0.64L0.8 0.64"]),
        "C": (0.62, ["M0.98 0.2C0.82 -0.05 0 -0.06 0 0.5C0 1.06 0.82 1.05 0.98 0.8"]),
        "D": (0.62, ["M0 0L0.42 0C1.06 0 1.06 1 0.42 1L0 1Z"]),
        "M": (0.8, ["M0 1L0 0L0.5 0.62L1 0L1 1"]),
        "O": (0.7, ["M0.5 0C1.12 0 1.12 1 0.5 1C-0.12 1 -0.12 0 0.5 0Z"]),
        "P": (0.58, ["M0 1L0 0L0.52 0C1.02 0 1.02 0.56 0.52 0.56L0 0.56"]),
        "R": (0.6, ["M0 1L0 0L0.52 0C1.02 0 1.02 0.54 0.52 0.54L0 0.54", "M0.46 0.54L0.98 1"]),
        "S": (0.58, ["M0.94 0.16C0.76 -0.06 0.04 -0.04 0.06 0.27C0.1 0.56 0.96 0.42 0.96 0.74C0.96 1.06 0.2 1.06 0.03 0.82"]),
        "T": (0.62, ["M0 0L1 0", "M0.5 0L0.5 1"]),
        "Y": (0.66, ["M0 0L0.5 0.52L1 0", "M0.5 0.52L0.5 1"]),
    ]
    private static let gap: CGFloat = 0.3

    static func wordWidth(_ text: String, _ h: CGFloat) -> CGFloat {
        text.enumerated().reduce(0) { s, e in s + (glyphs[e.element]?.w ?? 0.6) * h + (e.offset > 0 ? gap * h : 0) }
    }

    private static func word(_ text: String, _ cx: CGFloat, _ cy: CGFloat, _ h: CGFloat, stroke: CGFloat = 4.5) -> [Sticker.Shape] {
        var x = cx - wordWidth(text, h) / 2
        var out: [Sticker.Shape] = []
        for c in text {
            guard let g = glyphs[c] else { continue }
            let place = CGAffineTransform(scaleX: g.w * h, y: h).concatenating(CGAffineTransform(translationX: x, y: cy - h / 2))
            out += g.d.map { Sticker.Shape(outline: Sticker.svg($0, place), line: stroke, round: true) }
            x += g.w * h + gap * h
        }
        return out
    }

    private static func wordCard(_ text: String, _ fill: Sticker.Role, h: CGFloat = 20) -> [Sticker.Shape] {
        let (w, H) = (wordWidth(text, h) + 30, h + 28)
        return [Sticker.Shape(outline: Sticker.rect(-w / 2, -H / 2, w, H, 12), fill: .role(fill), depth: 0.55)] + word(text, 0, 0, h)
    }

    /// A cookie with a bite out of its top right.
    private static let cookie: [Sticker.Shape] = {
        let r: CGFloat = 28
        let bite = pt(r * 0.78, -r * 0.78)
        let pts = (0..<48).map { i -> CGPoint in
            let t = CGFloat(i) / 48 * .pi * 2
            let p = pt(cos(t) * r, sin(t) * r)
            let (dx, dy) = (p.x - bite.x, p.y - bite.y)
            let dist = hypot(dx, dy), R = r * 0.62
            return dist < R ? pt(bite.x + dx / dist * R, bite.y + dy / dist * R) : p
        }
        let chips: [(CGFloat, CGFloat, CGFloat)] = [(-10, -8, 4.5), (6, 8, 4), (-6, 12, 3.5), (12, -4, 3), (-16, 6, 3)]
        return [Sticker.Shape(outline: Sticker.poly(pts, 2), fill: .hex(0xe0a45e), depth: 0.6)]
            + chips.map { Sticker.Shape(outline: Sticker.ellipse($0.0, $0.1, $0.2), fill: .hex(0x5b3a1f), line: 0) }
    }()

    /// A notification bell with a red dot.
    private static let bell: [Sticker.Shape] = [
        Sticker.Shape(outline: Sticker.svg("M-22 14C-22 -10 -16 -26 0 -26C16 -26 22 -10 22 14L28 22L-28 22Z"), fill: .role(.gold), depth: 0.55),
        Sticker.Shape(outline: Sticker.ellipse(0, 28, 7), fill: .role(.gold), line: 4),
        Sticker.Shape(outline: Sticker.ellipse(20, -20, 9), fill: .role(.hot), line: 4),
    ]

    /// A pop-up window with a close button.
    private static let popup: [Sticker.Shape] = {
        let (w, h): (CGFloat, CGFloat) = (84, 60)
        let bar = "M\(-w / 2) \(-h / 2 + 18)L\(-w / 2) \(-h / 2 + 10)Q\(-w / 2) \(-h / 2) \(-w / 2 + 10) \(-h / 2)L\(w / 2 - 10) \(-h / 2)Q\(w / 2) \(-h / 2) \(w / 2) \(-h / 2 + 10)L\(w / 2) \(-h / 2 + 18)Z"
        return [
            Sticker.Shape(outline: Sticker.rect(-w / 2, -h / 2, w, h, 10), fill: .role(.white), depth: 0.55),
            Sticker.Shape(outline: Sticker.svg(bar), fill: .role(.tint), line: 3.5),
            Sticker.Shape(outline: Sticker.line(pt(w / 2 - 15, -h / 2 + 5), pt(w / 2 - 7, -h / 2 + 13)), line: 3.5, round: true),
            Sticker.Shape(outline: Sticker.line(pt(w / 2 - 7, -h / 2 + 5), pt(w / 2 - 15, -h / 2 + 13)), line: 3.5, round: true),
            Sticker.Shape(outline: Sticker.line(pt(-w / 2 + 12, 2), pt(w / 2 - 16, 2)), line: 4.5, round: true),
            Sticker.Shape(outline: Sticker.line(pt(-w / 2 + 12, 16), pt(w / 2 - 34, 16)), line: 4.5, round: true),
        ]
    }()
}

/// The mothership in the pop-up. `t`: seconds since the scene started, or nil for Reduce Motion's still. With Force
/// Field off for the site it's grey, beamless and still-lit. `flight` lays the broken-site report's flight over the saucer.
struct MothershipScene: View {
    let on: Bool
    let t: Double?
    let light: Bool
    var flight = SaucerFlight()
    @Environment(\.displayScale) private var displayScale

    /// The part of the website's 500 unit square the pop-up shows: the stars, the saucer and its beam.
    private static let view = CGRect(x: 60, y: 32, width: 384, height: 448)
    /// The beam melts into what's under it. Gone before its foot (at 462 to 472 as the saucer bobs, and the pop-up
    /// shows down to 480), so it never ends in an edge; eased at both ends, so there's no line where the fade starts.
    private static let fade: (from: CGFloat, to: CGFloat) = (322, 460)
    /// Smoothstep: full, easing out, easing in to nothing. Every saucer's beam fades by it.
    static let melt = Gradient(stops: [0, 0.2, 0.4, 0.6, 0.8, 1].map { x in
        Gradient.Stop(color: .black.opacity(1 - x * x * (3 - 2 * x)), location: x)
    })

    var body: some View {
        Canvas { ctx, size in
            let k = min(size.height / Self.view.height, size.width / Self.view.width)
            let dx = size.width / 2 - Self.view.midX * k
            let dy = (size.height - Self.view.height * k) / 2 - Self.view.minY * k
            let frame = t.map { $0 * Sticker.fps } ?? Mothership.still
            let scene = on ? Mothership.on : Mothership.off

            // The report flight, in the saucer's own space: smaller and leaning as it goes, its beam letting go.
            let away = CGAffineTransform(scaleX: flight.scale, y: flight.scale)
                .concatenating(CGAffineTransform(rotationAngle: flight.tilt * .pi / 180))
                .concatenating(CGAffineTransform(translationX: flight.dx / k, y: flight.dy / k))
            let attached = max(0, 1 - Double(abs(flight.dx) + abs(flight.dy)) / 24)
            var overrides = ["craft": Sticker.Override(transform: away, opacity: flight.opacity),
                             "beam": Sticker.Override(opacity: attached)]
            // On whole screen pixels as it bobs: drawn afresh each frame at a fraction of a pixel, its near-flat outlines
            // (the hull's top, the rim) came out with a different edge each frame, and the steps crawled along them.
            if away.isIdentity {
                let at = Sticker.origin(of: "craft", in: scene, frame: frame, overrides: overrides)
                let device = CGPoint(x: (dx + at.x * k) * displayScale, y: (dy + at.y * k) * displayScale)
                let unit = k * displayScale
                overrides["craft"]?.transform = CGAffineTransform(translationX: (device.x.rounded() - device.x) / unit,
                                                                  y: (device.y.rounded() - device.y) / unit)
            }

            ctx.drawLayer { layer in
                layer.translateBy(x: dx, y: dy)
                layer.scaleBy(x: k, y: k)
                Sticker.draw(scene, frame: frame, in: layer, pixels: k * displayScale,
                             colour: { paint in colour(paint) }, overrides: overrides)
                layer.blendMode = .destinationIn
                layer.fill(Path(CGRect(x: -2000, y: -2000, width: 4500, height: 4500)),
                           with: .linearGradient(Self.melt,
                                                 startPoint: CGPoint(x: 0, y: Self.fade.from), endPoint: CGPoint(x: 0, y: Self.fade.to)))
            }

            // The envelope hangs under the saucer, wherever the flight takes it.
            let c = Sticker.origin(of: "craft", in: scene, frame: frame, overrides: overrides)
            let at = CGPoint(x: dx + c.x * k, y: dy + c.y * k)
            var craft = ctx
            craft.opacity = flight.opacity
            craft.translateBy(x: at.x, y: at.y)
            craft.scaleBy(x: flight.scale, y: flight.scale)
            craft.rotate(by: .degrees(flight.tilt))
            SaucerFlight.drawEnvelope(craft, belly: 62 * k, swing: flight.swing, alpha: flight.envelope, light: light)
            SaucerFlight.drawReceipt(ctx, at: CGPoint(x: at.x + 180 * k + 18, y: at.y), alpha: flight.receipt, light: light)
        }
        .allowsHitTesting(false)
    }

    private func colour(_ paint: Sticker.Paint) -> Color { UfolioArt.colour(paint, grey: !on) }
}
