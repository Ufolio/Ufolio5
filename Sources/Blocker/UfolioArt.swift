import AppKit
import SwiftUI

// Ufolio's saucer, as ufoliobrowser.com draws it (illustrations/common.js): the sticker saucer every picture of Ufolio
// is made from, from the setup guide to the Force Field pop-up's mothership. Everything here is in the website's units,
// and draws through Sticker. Needs nothing but SwiftUI.

enum UfolioArt {
    /// Ufolio's colours (the website's UFOLIO palette).
    static func hex(_ role: Sticker.Role) -> UInt32 {
        switch role {
        case .main: 0x6c3fd1
        case .gold: 0xffd23f
        case .tint: 0xe9e2ff
        case .ok: 0x6bdb5c
        case .hot: 0xff5a5f
        case .deep: 0x36b3a8
        case .white: 0xffffff
        case .grey: 0xd9d6e6
        case .paper: 0xf5f3ff
        case .ink: 0x120d2b
        }
    }

    static func color(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }

    /// A paint's colour; `grey` turns each into a grey of its own lightness (Force Field off), keeping the ink.
    static func colour(_ paint: Sticker.Paint, grey: Bool = false) -> Color {
        let v: UInt32 = switch paint {
        case .role(let role): hex(role)
        case .hex(let v): v
        }
        if !grey { return color(v) }
        if case .role(.ink) = paint { return color(v) }
        let (r, g, b) = (Double(v >> 16 & 0xff) / 255, Double(v >> 8 & 0xff) / 255, Double(v & 0xff) / 255)
        return Color(white: 0.2 + 0.75 * (0.2126 * r + 0.7152 * g + 0.0722 * b))
    }

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    // MARK: The saucer (common.js)

    /// The saucer, about 0, 0 with its hull's rim at y 22: glass dome, the alien, the violet hull, its white top and deck.
    static let saucerBody: [Sticker.Shape] = [
        Sticker.Shape(outline: Sticker.ellipse(0, -26, 66, 58), fill: .role(.tint), depth: 0.25),
        Sticker.Shape(outline: Sticker.ellipse(0, -36, 26, 30), fill: .role(.ok), depth: 0.3),
        Sticker.Shape(outline: Sticker.ellipse(-10, -38, 7, 10), fill: .role(.ink), line: 0),
        Sticker.Shape(outline: Sticker.ellipse(10, -38, 7, 10), fill: .role(.ink), line: 0),
        Sticker.Shape(outline: Sticker.ellipse(0, 22, 172, 38), fill: .role(.main), depth: 0.9),
        Sticker.Shape(outline: Sticker.ellipse(0, 4, 172, 36), fill: .role(.white), depth: 0.2),
        Sticker.Shape(outline: Sticker.ellipse(0, 0, 118, 20), fill: .role(.paper), line: 3.5),
    ]

    /// The five rim lights, on `parent`; `chasing`, each dims in turn on a 60 frame loop, as the website's do.
    static func lights(on parent: String, chasing: Bool) -> [Sticker.Layer] {
        (0..<5).map { i in
            let t = (0.2 + 0.6 * Double(i) / 4) * .pi
            let pace = 12.0, at = Double(i) * pace
            let chase = Sticker.Motion(loop: 5 * pace, o: Sticker.Track<Double>([
                .init(t: 0, v: 100, curve: .hold), .init(t: at, v: 35, curve: .hold), .init(t: at + pace, v: 100, curve: .hold), .init(t: 5 * pace, v: 100),
            ]))
            return Sticker.Layer(parent: parent, motions: chasing ? [chase] : [], shapes: [
                Sticker.Shape(outline: Sticker.ellipse(CGFloat(-cos(t) * 158), CGFloat(16 + sin(t) * 34), 9, 6), fill: .role(.gold), line: 3.5),
            ])
        }
    }

    /// The beam: a green cone with a pale core, hanging from under the hull, `h` long.
    static func beam(_ w0: CGFloat = 52, _ w1: CGFloat = 170, _ h: CGFloat = 290, top: CGFloat = 40) -> [Sticker.Shape] {
        [
            Sticker.Shape(outline: Sticker.poly([pt(-w0, top), pt(w0, top), pt(w1, top + h), pt(-w1, top + h)], 6), fill: .role(.ok), line: 0),
            Sticker.Shape(outline: Sticker.poly([pt(-w0 / 2, top), pt(w0 / 2, top), pt(w1 / 2, top + h), pt(-w1 / 2, top + h)], 6), fill: .role(.tint), line: 0),
        ]
    }

    /// A white four point sparkle.
    static func sparkle(_ p: CGPoint, _ r: CGFloat) -> Sticker.Shape {
        Sticker.Shape(outline: Sticker.spark(p.x, p.y, r), fill: .role(.white))
    }

    // MARK: Still pictures

    /// The saucer on its own in a 400 unit square, centred, or with `beam` higher up, its beam reaching to the foot:
    /// the beam and the saucer, apart, so the beam can fade.
    static func saucer(beam: Bool) -> (beam: Sticker.Scene?, art: Sticker.Scene) { beam ? beaming : alone }
    /// Made once each: StickerSaucer built its scene afresh every time it drew.
    private static let beaming = makeSaucer(beam: true), alone = makeSaucer(beam: false)

    private static func makeSaucer(beam: Bool) -> (beam: Sticker.Scene?, art: Sticker.Scene) {
        let craft = Sticker.Layer(id: "craft", p: pt(200, beam ? 140 : 203))
        let art = Sticker.Scene(frames: 1, layers: [craft, Sticker.Layer(parent: "craft", shapes: saucerBody)] + lights(on: "craft", chasing: false))
        let beamed = beam ? Sticker.Scene(frames: 1, layers: [craft, Sticker.Layer(parent: "craft", shapes: Self.beam(52, 150, 250))]) : nil
        return (beamed, art)
    }
}

/// The saucer on its own, still: the start page, Private Browsing, notices and the setup guide draw it. `beam`, 0 to 1,
/// is how strongly it beams (0: no beam, the saucer centred); the beam fades out before its foot.
struct StickerSaucer: View {
    var beam: CGFloat = 0
    var grey = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        Canvas { ctx, size in
            let k = min(size.width, size.height) / 400
            var c = ctx
            c.translateBy(x: (size.width - 400 * k) / 2, y: (size.height - 400 * k) / 2)
            c.scaleBy(x: k, y: k)
            let parts = UfolioArt.saucer(beam: beam > 0)
            let colour = { (paint: Sticker.Paint) in UfolioArt.colour(paint, grey: grey) }
            if let lit = parts.beam {
                c.drawLayer { layer in
                    layer.opacity = Double(min(beam, 1))
                    Sticker.draw(lit, frame: 0, in: layer, pixels: k * scale, colour: colour)
                    layer.blendMode = .destinationIn
                    layer.fill(Path(CGRect(x: 0, y: 0, width: 400, height: 400)),
                               with: .linearGradient(MothershipScene.melt,
                                                     startPoint: CGPoint(x: 0, y: 236), endPoint: CGPoint(x: 0, y: 392)))
                }
            }
            Sticker.draw(parts.art, frame: 0, in: c, pixels: k * scale, colour: colour)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
