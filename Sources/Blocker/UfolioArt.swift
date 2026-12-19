import AppKit
import SwiftUI

// Ufolio's saucer, as ufoliobrowser.com draws it (illustrations/common.js): the sticker saucer every picture of Ufolio
// is made from, from the setup guide to the Force Field pop-up's mothership. Everything here is in the website's units,
// and draws through Sticker. Needs nothing but SwiftUI.

enum UfolioArt {
    /// Ufolio's colours: the app icon's white, green, amber and graphite, with a silver hull (it was violet).
    static func hex(_ role: Sticker.Role) -> UInt32 {
        switch role {
        case .main: 0xc3c7cf
        case .gold: 0xffc23d
        case .tint: 0xe8eef2
        case .ok: 0x5fd95f
        case .hot: 0xff5a5f
        case .deep: 0x36b3a8
        case .white: 0xffffff
        case .grey: 0xd6d8dd
        case .paper: 0xf5f5f7
        case .ink: 0x1c1c1e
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

    /// The saucer, about 0, 0 with its hull's rim at y 22: glass dome, the alien, the silver hull, its white top and deck.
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
}
