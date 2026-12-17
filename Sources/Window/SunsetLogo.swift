// Ufolio's logo, as ufoliobrowser.com draws it: a cream saucer beaming down over a sliced 70s sun, a palm on the
// hills (SunsetTile, the app icon and the start page's logo), and "Ufolio" in groovy 60s letters with a U of three
// sunset stripes (GroovyWordmark). Drawn in code from the same numbers as the website's SVG, so both match exactly.
import SwiftUI

/// The logo's colours: a screen-printed LA sunset.
enum Sunset {
    static let night = c(0x1b0b33), grape = c(0x2e0e47), violet = c(0x541759), berry = c(0x8e1f5f)
    static let rose = c(0xc9365a), coral = c(0xef5a48), tangerine = c(0xff8a3d), sun = c(0xffd27a)
    static let magenta = c(0xc2185b), cream = c(0xfff1d6), paper = c(0xfff6e4), apricot = c(0xffb25a)

    static func c(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

/// Ufolio's icon in its rounded tile. At 32 points and under it draws a bolder picture (the saucer across a big sun),
/// so the smallest Dock, Finder and tab icons still read.
struct SunsetTile: View {
    /// Draw the tile's rounded square (the app icon's grid draws its own size; the shape is always the same).
    var rounded = true

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            var c = ctx
            c.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            c.scaleBy(x: side / 500, y: side / 500)
            let square = CGRect(x: 0, y: 0, width: 500, height: 500)
            c.clip(to: rounded ? Path(roundedRect: square, cornerRadius: 112, style: .continuous) : Path(square))
            if side <= 32 { SunsetLogo.drawTiny(in: c) } else { SunsetLogo.drawTile(in: c) }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Ufolio")
    }
}

/// "Ufolio" in groovy letters: cream on a 24-unit pen with a plum outline and a magenta drop, and a U of three sunset
/// stripes. `size` is about the letters' point size, as for a font.
struct GroovyWordmark: View {
    var text = "Ufolio"
    var size: CGFloat = 50

    var body: some View {
        // The letters are drawn 100 units tall; a font's capitals are about 0.72 of its size.
        let k = size * 0.72 / 100
        Canvas { ctx, _ in
            var c = ctx
            c.scaleBy(x: k, y: k)
            c.translateBy(x: -SunsetLogo.wordmarkBounds.minX, y: -SunsetLogo.wordmarkBounds.minY)
            SunsetLogo.drawWordmark(in: c)
        }
        .frame(width: SunsetLogo.wordmarkBounds.width * k, height: SunsetLogo.wordmarkBounds.height * k)
        .accessibilityElement()
        .accessibilityLabel(text)
    }
}

/// The drawings, in the website's units: the tile is 500 square; the wordmark's letters are 100 tall on a baseline at 100.
enum SunsetLogo {
    private static func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Path { Path(CGRect(x: x, y: y, width: w, height: h)) }
    private static func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
    }
    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    // MARK: The tile

    /// The sky's screen-printed bands, from the top: where each starts.
    private static let sky: [(CGFloat, Color)] = [(0, Sunset.night), (150, Sunset.grape), (196, Sunset.violet), (232, Sunset.berry),
                                                   (262, Sunset.rose), (288, Sunset.coral), (310, Sunset.tangerine)]

    static func drawTile(in c: GraphicsContext) {
        for (i, band) in sky.enumerated() {
            let end = i + 1 < sky.count ? sky[i + 1].0 : 500
            c.fill(rect(0, band.0, 500, end - band.0), with: .color(band.1))
        }
        for (x, y, r) in [(70.0, 60.0, 4.0), (150, 104, 3), (420, 70, 4), (352, 40, 3), (460, 150, 3), (40, 150, 3)] {
            c.fill(ellipse(x, y, r, r), with: .color(Sunset.cream))
        }
        // The sliced sun: its gaps widen towards the horizon.
        c.drawLayer { sun in
            sun.clip(to: ellipse(250, 300, 132, 132))
            sun.fill(rect(100, 160, 300, 300), with: .linearGradient(
                Gradient(stops: [.init(color: Sunset.c(0xffe08a), location: 0), .init(color: Sunset.apricot, location: 0.55),
                                 .init(color: Sunset.c(0xff7a3d), location: 1)]),
                startPoint: p(0, 160), endPoint: p(0, 460)))
            for (y, h) in [(300.0, 6.0), (322, 9), (346, 12), (374, 16)] { sun.fill(rect(100, y, 300, h), with: .color(Sunset.rose)) }
        }
        // The hills, with a palm between them.
        var back = Path()
        back.move(to: p(0, 392))
        back.addCurve(to: p(250, 376), control1: p(90, 360), control2: p(170, 384))
        back.addCurve(to: p(500, 372), control1: p(340, 366), control2: p(420, 352))
        back.addLine(to: p(500, 500)); back.addLine(to: p(0, 500)); back.closeSubpath()
        c.fill(back, with: .color(Sunset.violet))
        c.fill(palm, with: .color(Sunset.night))
        var front = Path()
        front.move(to: p(0, 430))
        front.addCurve(to: p(290, 420), control1: p(110, 404), control2: p(200, 424))
        front.addCurve(to: p(500, 414), control1: p(380, 416), control2: p(440, 404))
        front.addLine(to: p(500, 500)); front.addLine(to: p(0, 500)); front.closeSubpath()
        c.fill(front, with: .color(Sunset.grape))
        // The beam, fading before it reaches the ground, and its glow there.
        var beam = Path()
        beam.addLines([p(208, 200), p(292, 200), p(362, 424), p(138, 424)]); beam.closeSubpath()
        c.fill(beam, with: .linearGradient(Gradient(colors: [Sunset.paper.opacity(0.95 * 0.8), Sunset.paper.opacity(0)]),
                                           startPoint: p(0, 200), endPoint: p(0, 424)))
        c.fill(ellipse(250, 424, 104, 10), with: .color(Sunset.c(0xffe7c2).opacity(0.8)))
        // The saucer: a dark dome with lit slats, a cream hull with a magenta band and five tangerine lights.
        var dome = Path()
        dome.move(to: p(178, 160)); dome.addLine(to: p(190, 104))
        dome.addQuadCurve(to: p(310, 104), control: p(250, 82))
        dome.addLine(to: p(322, 160)); dome.closeSubpath()
        c.fill(dome, with: .color(Sunset.grape))
        c.stroke(dome, with: .color(Sunset.cream), style: StrokeStyle(lineWidth: 6, lineJoin: .round))
        for i in 0..<8 {
            let end = i == 0 || i == 7
            c.fill(Path(roundedRect: CGRect(x: 200 + CGFloat(i) * 14, y: end ? 118 : 110, width: 7, height: end ? 26 : 34), cornerRadius: 3.5),
                   with: .color(Sunset.apricot))
        }
        c.fill(ellipse(250, 176, 182, 40), with: .color(Sunset.night))
        c.fill(ellipse(250, 168, 178, 34), with: .color(Sunset.cream))
        var band = Path()
        band.move(to: p(74, 172))
        band.addQuadCurve(to: p(426, 172), control: p(250, 218))
        band.addQuadCurve(to: p(400, 194), control: p(420, 186))
        band.addQuadCurve(to: p(100, 194), control: p(250, 226))
        band.addQuadCurve(to: p(74, 172), control: p(80, 186))
        band.closeSubpath()
        c.fill(band, with: .color(Sunset.magenta))
        let emitter = ellipse(250, 206, 58, 11)
        c.fill(emitter, with: .color(Sunset.paper))
        c.stroke(emitter, with: .color(Sunset.night), lineWidth: 4)
        for (x, y) in [(122.0, 166.0), (186, 176), (250, 180), (314, 176), (378, 166)] {
            let light = ellipse(x, y, 13, 6)
            c.fill(light, with: .color(Sunset.tangerine))
            c.stroke(light, with: .color(Sunset.night), lineWidth: 3)
        }
    }

    /// A palm on the right-hand hill: its trunk and five fronds.
    private static let palm: Path = {
        var t = Path()
        t.move(to: p(402, 372)); t.addCurve(to: p(418, 268), control1: p(404, 330), control2: p(408, 300))
        t.addLine(to: p(424, 270)); t.addCurve(to: p(412, 372), control1: p(416, 300), control2: p(412, 332)); t.closeSubpath()
        // Each frond: out from the crown along one curve, back along another.
        let fronds: [(CGPoint, CGPoint, CGPoint, CGPoint, CGPoint, CGPoint, CGPoint)] = [
            (p(400, 252), p(372, 254), p(354, 266), p(376, 258), p(398, 262), p(418, 274), p(420, 268)),
            (p(406, 240), p(384, 232), p(362, 236), p(384, 242), p(402, 254), p(416, 272), p(420, 268)),
            (p(430, 240), p(452, 230), p(474, 236), p(452, 242), p(436, 254), p(424, 272), p(420, 268)),
            (p(442, 254), p(468, 256), p(486, 270), p(464, 262), p(442, 264), p(424, 274), p(420, 268)),
            (p(418, 246), p(424, 230), p(438, 220), p(430, 236), p(428, 252), p(424, 270), p(420, 268)),
        ]
        for f in fronds {
            t.move(to: f.6)
            t.addCurve(to: f.2, control1: f.0, control2: f.1)
            t.addCurve(to: f.5, control1: f.3, control2: f.4)
            t.closeSubpath()
        }
        return t
    }()

    /// For 32 points and under: plain sky, a big sliced sun and the saucer's hull across it.
    static func drawTiny(in c: GraphicsContext) {
        c.fill(rect(0, 0, 500, 500), with: .color(Sunset.grape))
        c.fill(rect(0, 300, 500, 200), with: .color(Sunset.violet))
        c.drawLayer { sun in
            sun.clip(to: ellipse(250, 330, 170, 170))
            sun.fill(rect(60, 150, 380, 360), with: .linearGradient(Gradient(colors: [Sunset.c(0xffe08a), Sunset.c(0xff7a3d)]),
                                                                    startPoint: p(0, 150), endPoint: p(0, 510)))
            sun.fill(rect(60, 340, 380, 22), with: .color(Sunset.magenta))
            sun.fill(rect(60, 392, 380, 30), with: .color(Sunset.magenta))
        }
        c.fill(rect(0, 440, 500, 60), with: .color(Sunset.grape))
        var dome = Path()
        dome.move(to: p(160, 190)); dome.addLine(to: p(176, 110))
        dome.addQuadCurve(to: p(324, 110), control: p(250, 82))
        dome.addLine(to: p(340, 190)); dome.closeSubpath()
        c.fill(dome, with: .color(Sunset.night))
        c.fill(ellipse(250, 214, 226, 58), with: .color(Sunset.night))
        c.fill(ellipse(250, 200, 214, 46), with: .color(Sunset.cream))
        var band = Path()
        band.move(to: p(38, 204)); band.addQuadCurve(to: p(462, 204), control: p(250, 270))
        band.addLine(to: p(452, 228)); band.addQuadCurve(to: p(48, 228), control: p(250, 290)); band.closeSubpath()
        c.fill(band, with: .color(Sunset.magenta))
    }

    // MARK: The wordmark

    /// The 24-unit pen the letters are drawn with.
    private static let pen: CGFloat = 24
    /// Everything the wordmark draws, its outline and drop included.
    static let wordmarkBounds = CGRect(x: -16, y: -28, width: 460, height: 154)

    /// The U's centre line: down, round the bottom, and up, `r` from its middle.
    private static func u(_ r: CGFloat) -> Path {
        var u = Path()
        u.move(to: p(50 - r, 4)); u.addLine(to: p(50 - r, 56))
        u.addRelativeArc(center: p(50, 56), radius: r, startAngle: .degrees(180), delta: .degrees(-180))
        u.addLine(to: p(50 + r, 4))
        return u
    }

    /// "folio"'s strokes, and the i's dot (centre and radius).
    private static let strokes: Path = {
        var s = Path()
        s.move(to: p(130, 100)); s.addLine(to: p(130, 34)); s.addCurve(to: p(166, 8), control1: p(130, 10), control2: p(144, 4))
        s.move(to: p(112, 46)); s.addLine(to: p(154, 46))
        s.addEllipse(in: CGRect(x: 178, y: 38, width: 62, height: 62))
        s.move(to: p(276, 2)); s.addLine(to: p(276, 76)); s.addCurve(to: p(300, 96), control1: p(276, 94), control2: p(284, 100))
        s.move(to: p(328, 46)); s.addLine(to: p(328, 100))
        s.addEllipse(in: CGRect(x: 356, y: 38, width: 62, height: 62))
        return s
    }()
    private static let dot = (centre: p(328, 14), radius: CGFloat(14))

    static func drawWordmark(in c: GraphicsContext) {
        // The magenta drop, the plum outline, the cream letters, then the U's stripes.
        func letters(_ colour: Color, extra: CGFloat, dx: CGFloat = 0, dy: CGFloat = 0) {
            var l = c
            l.translateBy(x: dx, y: dy)
            l.stroke(u(34), with: .color(colour), style: StrokeStyle(lineWidth: pen + 24 + extra, lineCap: .round, lineJoin: .round))
            l.stroke(strokes, with: .color(colour), style: StrokeStyle(lineWidth: pen + extra, lineCap: .round, lineJoin: .round))
            let r = dot.radius + extra / 2
            l.fill(ellipse(dot.centre.x, dot.centre.y, r, r), with: .color(colour))
        }
        letters(Sunset.magenta, extra: 10, dx: 6, dy: 6)
        letters(Sunset.night, extra: 10)
        letters(Sunset.cream, extra: 0)
        for (r, colour) in [(46.0, Sunset.sun), (34, Sunset.tangerine), (22, Sunset.magenta)] {
            c.stroke(u(r), with: .color(colour), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
        }
    }
}
