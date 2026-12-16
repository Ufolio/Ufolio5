import AppKit
import SwiftUI

// Ufolio's saucer, as ufoliobrowser.com draws it (illustrations/common.js): the sticker saucer every picture of Ufolio
// is made from, from the app icon and the start page's logo to the Force Field pop-up's mothership. Everything here is
// in the website's units, and draws through Sticker. Needs nothing but SwiftUI, so scripts/make-icon.swift draws the app
// icon from this same file.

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
    static func saucer(beam: Bool) -> (beam: Sticker.Scene?, art: Sticker.Scene) {
        let craft = Sticker.Layer(id: "craft", p: pt(200, beam ? 140 : 203))
        let art = Sticker.Scene(frames: 1, layers: [craft, Sticker.Layer(parent: "craft", shapes: saucerBody)] + lights(on: "craft", chasing: false))
        let beamed = beam ? Sticker.Scene(frames: 1, layers: [craft, Sticker.Layer(parent: "craft", shapes: Self.beam(52, 150, 250))]) : nil
        return (beamed, art)
    }

    /// How the app icon and logo tile look: their sky, and whether the saucer beams.
    enum TileStyle: CaseIterable {
        /// The website's violet sky, the saucer beaming.
        case violet
        /// The website hero's night sky, a violet glow behind the saucer.
        case night
        /// The violet sky, no beam: just the saucer, bigger.
        case badge
    }

    /// The app icon's picture in a 500 unit square, in two parts so the beam can fade out before the tile's foot.
    /// `compact`, for sizes too small for detail (32 points and under): the saucer alone, bigger, nothing else.
    static func tile(_ style: TileStyle, compact: Bool = false) -> (beam: Sticker.Scene?, art: Sticker.Scene) {
        let alone = compact || style == .badge
        let size: CGFloat = compact ? 125 : alone ? 104 : 90
        let grow = Sticker.Motion(s: Sticker.Track<CGPoint>([.init(t: 0, v: CGPoint(x: size, y: size))]))
        let craft = Sticker.Layer(id: "craft", p: alone ? pt(250, compact ? 268 : 262) : pt(250, 200), motions: [grow])
        var art = [craft, Sticker.Layer(parent: "craft", shapes: saucerBody)] + lights(on: "craft", chasing: false)
        if !compact {
            art.append(Sticker.Layer(shapes: alone
                ? [sparkle(pt(100, 108), 30), sparkle(pt(396, 118), 20), sparkle(pt(404, 396), 16)]
                : [sparkle(pt(98, 100), 28), sparkle(pt(404, 92), 18), sparkle(pt(416, 296), 14)]))
        }
        let beamed = alone ? nil : Sticker.Scene(frames: 1, layers: [craft, Sticker.Layer(parent: "craft", shapes: beam(50, 170, 340))])
        return (beamed, Sticker.Scene(frames: 1, layers: art))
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
                               with: .linearGradient(Gradient(colors: [.black, .black.opacity(0)]),
                                                     startPoint: CGPoint(x: 0, y: 230), endPoint: CGPoint(x: 0, y: 395)))
                }
            }
            Sticker.draw(parts.art, frame: 0, in: c, pixels: k * scale, colour: colour)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Ufolio's icon: the saucer on its sky in a rounded tile, as the app icon and the start page's logo show it. At 32
/// points and under it's the saucer alone, bigger, so it still reads.
struct UfolioTile: View {
    var style: UfolioArt.TileStyle = .violet
    /// Draw the tile's rounded square (the app icon's grid draws its own).
    var rounded = true
    @Environment(\.displayScale) private var scale

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let k = side / 500
            var c = ctx
            c.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            c.scaleBy(x: k, y: k)
            let square = CGRect(x: 0, y: 0, width: 500, height: 500)
            let tile = rounded ? Path(roundedRect: square, cornerRadius: 112, style: .continuous) : Path(square)
            c.clip(to: tile)
            let centre = CGPoint(x: 250, y: style == .badge || side <= 32 ? 250 : 205)
            switch style {
            case .violet, .badge:
                // Deep violet, and a pale glow behind the saucer so its violet hull stands off the sky.
                c.fill(tile, with: .linearGradient(Gradient(colors: [UfolioArt.color(0x5b35c8), UfolioArt.color(0x3f1fa0), UfolioArt.color(0x26126a)]),
                                                   startPoint: .zero, endPoint: CGPoint(x: 0, y: 500)))
                c.fill(tile, with: .radialGradient(Gradient(colors: [UfolioArt.color(0xb79cff).opacity(0.55), UfolioArt.color(0xb79cff).opacity(0)]),
                                                   center: centre, startRadius: 0, endRadius: 250))
            case .night:
                c.fill(tile, with: .color(UfolioArt.color(0x14112a)))
                c.fill(tile, with: .radialGradient(Gradient(colors: [UfolioArt.color(0x6c3fd1).opacity(0.8), UfolioArt.color(0x6c3fd1).opacity(0)]),
                                                   center: centre, startRadius: 0, endRadius: 240))
                if side > 32 {
                    for (x, y, r) in [(150.0, 60.0, 3.0), (330, 150, 2.5), (60, 250, 2.5), (440, 210, 3), (200, 150, 2)] {
                        c.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.7)))
                    }
                }
            }
            let parts = UfolioArt.tile(style, compact: side <= 32)
            if let beam = parts.beam {
                // The beam fades out before the foot, as on the website.
                c.drawLayer { layer in
                    Sticker.draw(beam, frame: 0, in: layer, pixels: k * scale, colour: { UfolioArt.colour($0) })
                    layer.blendMode = .destinationIn
                    layer.fill(Path(square), with: .linearGradient(Gradient(colors: [.black, .black.opacity(0)]),
                                                                    startPoint: CGPoint(x: 0, y: 330), endPoint: CGPoint(x: 0, y: 500)))
                }
            }
            Sticker.draw(parts.art, frame: 0, in: c, pixels: k * scale, colour: { UfolioArt.colour($0) })
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Ufolio")
    }
}

// MARK: The wordmark

extension UfolioArt {
    /// How the wordmark's letters stand.
    enum Lettering: CaseIterable {
        /// Rounded heavy letters, each tipped and bobbing a little, like stickers slapped on.
        case bouncy
        /// Rounded heavy letters, upright.
        case upright
        /// The website's own type (SF Pro, heavy, tight), upright.
        case website
    }

    /// "Ufolio" as sticker shapes, in units where the letters are `size` tall-ish: real glyph outlines, alien green with
    /// an ink outline and the website's slab under them. Its bounds start at 0, 0.
    static func wordmark(_ text: String = "Ufolio", size: CGFloat = 100, lettering: Lettering = .bouncy) -> (scene: Sticker.Scene, bounds: CGRect) {
        var font = NSFont.systemFont(ofSize: size, weight: .black)
        if lettering != .website, let rounded = font.fontDescriptor.withDesign(.rounded) { font = NSFont(descriptor: rounded, size: size) ?? font }
        let ct = font as CTFont
        let tracking: CGFloat = lettering == .website ? 0.01 * size : 0.05 * size
        let tilts: [CGFloat] = [-7, 5, -4, 8, -6, 4], bobs: [CGFloat] = [2, -4, 3, -2, 4, -3]
        var x: CGFloat = 0
        var shapes: [Sticker.Shape] = []
        var bounds = CGRect.null
        for (i, ch) in text.utf16.enumerated() {
            var c = ch
            var g: CGGlyph = 0
            CTFontGetGlyphsForCharacters(ct, &c, &g, 1)
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(ct, .horizontal, &g, &advance, 1)
            guard let glyph = CTFontCreatePathForGlyph(ct, g, nil) else { x += advance.width + tracking; continue }
            let box = glyph.boundingBoxOfPath
            let depth = 0.4 * size / 100
            // Flip to y-down, about the letter's middle, then tip and bob it.
            var t = CGAffineTransform(translationX: x + box.midX, y: -box.midY).scaledBy(x: 1, y: -1)
            if lettering == .bouncy {
                t = CGAffineTransform(translationX: x + box.midX, y: -box.midY + bobs[i % 6] * size / 50)
                    .rotated(by: tilts[i % 6] * .pi / 180).scaledBy(x: 1, y: -1)
            }
            t = t.translatedBy(x: -box.midX, y: -box.midY)
            let path = Path(glyph).applying(t)
            bounds = bounds.union(path.boundingRect)
            shapes.append(Sticker.Shape(outline: Sticker.Outline(path: path, creases: []), fill: .role(.ok),
                                        line: size * 0.04, depth: depth))
            x += advance.width + tracking
        }
        // Room for the outline and the slab (which falls down and to the left).
        let pad = size * 0.06
        bounds = bounds.insetBy(dx: -pad, dy: -pad)
        bounds.origin.x -= 4 * 0.4 * size / 100
        bounds.size.width += 4 * 0.4 * size / 100
        bounds.size.height += 18 * 0.4 * size / 100
        let layer = Sticker.Layer(p: CGPoint(x: -bounds.minX, y: -bounds.minY), shapes: shapes)
        return (Sticker.Scene(frames: 1, layers: [layer]), CGRect(origin: .zero, size: bounds.size))
    }
}

/// "Ufolio" in sticker letters: the start page's and setup guide's wordmark, drawn as the website draws its pictures.
struct StickerWordmark: View {
    var text = "Ufolio"
    /// About how tall the letters are, in points.
    var size: CGFloat = 50
    var lettering: UfolioArt.Lettering = .bouncy
    @Environment(\.displayScale) private var scale

    var body: some View {
        let mark = UfolioArt.wordmark(text, size: 100, lettering: lettering)
        let k = size / 100
        Canvas { ctx, _ in
            var c = ctx
            c.scaleBy(x: k, y: k)
            Sticker.draw(mark.scene, frame: 0, in: c, pixels: k * scale, colour: { UfolioArt.colour($0) })
        }
        .frame(width: mark.bounds.width * k, height: mark.bounds.height * k)
        .accessibilityElement()
        .accessibilityLabel(text)
    }
}
