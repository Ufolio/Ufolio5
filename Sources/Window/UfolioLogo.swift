// The beam, the logo tile, the little green man and the wordmark. The saucer is UfolioArt's; the tile is the app
// icon itself.
import SwiftUI

/// The tractor beam: a cone widening downwards.
struct BeamShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.3, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - r.width * 0.3, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// The full-colour saucer, as ufoliobrowser.com draws it: the sticker saucer (UfolioArt), its alien under the dome,
/// gold rim lights and, with `beam`, its green beam. Drawn once per size into a picture and reused: the start page
/// shows it on every new tab.
struct SaucerArt: View {
    var beam: CGFloat = 1
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            if let picture = SaucerPictures.picture(side: side, beam: beam, scale: scale) {
                Image(nsImage: picture).resizable().frame(width: geo.size.width, height: geo.size.height)
            } else {
                StickerSaucer(beam: beam)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// The saucers drawn so far, by size (a few dozen at most).
@MainActor
private enum SaucerPictures {
    private static var made: [String: NSImage] = [:]

    static func picture(side: CGFloat, beam: CGFloat, scale: CGFloat) -> NSImage? {
        guard side >= 4, side <= 600 else { return nil }
        let key = "\(Int((side * 2).rounded()))|\(beam)|\(scale)"
        if let picture = made[key] { return picture }
        let renderer = ImageRenderer(content: StickerSaucer(beam: beam).frame(width: side, height: side))
        renderer.scale = max(scale, 1)
        guard let picture = renderer.nsImage else { return nil }
        if made.count > 40 { made.removeAll() }
        made[key] = picture
        return picture
    }
}

/// One little green man, as he sits in the saucer's dome: a sticker head with big dark eyes and two antennae.
struct Alien: View {
    private static let scene = Sticker.Scene(frames: 1, layers: [Sticker.Layer(p: CGPoint(x: 50, y: 58), shapes: [
        Sticker.Shape(outline: Sticker.line(CGPoint(x: -12, y: -26), CGPoint(x: -20, y: -44)), fill: nil, line: 4, round: true),
        Sticker.Shape(outline: Sticker.line(CGPoint(x: 12, y: -26), CGPoint(x: 20, y: -44)), fill: nil, line: 4, round: true),
        Sticker.Shape(outline: Sticker.ellipse(-20, -46, 6), fill: .role(.ok)),
        Sticker.Shape(outline: Sticker.ellipse(20, -46, 6), fill: .role(.ok)),
        Sticker.Shape(outline: Sticker.ellipse(0, 0, 34, 32), fill: .role(.ok), depth: 0.3),
        Sticker.Shape(outline: Sticker.ellipse(-13, -2, 9, 12), fill: .role(.ink), line: 0),
        Sticker.Shape(outline: Sticker.ellipse(13, -2, 9, 12), fill: .role(.ink), line: 0),
        Sticker.Shape(outline: Sticker.ellipse(-10, -7, 3), fill: .role(.white), line: 0),
        Sticker.Shape(outline: Sticker.ellipse(16, -7, 3), fill: .role(.white), line: 0),
    ])])
    @Environment(\.displayScale) private var scale

    var body: some View {
        Canvas { ctx, size in
            let k = min(size.width, size.height) / 100
            var c = ctx
            c.translateBy(x: (size.width - 100 * k) / 2, y: (size.height - 100 * k) / 2)
            c.scaleBy(x: k, y: k)
            Sticker.draw(Self.scene, frame: 0, in: c, pixels: k * scale, colour: { UfolioArt.colour($0) })
        }
        .accessibilityHidden(true)
    }
}

/// The Ufolio logo: the app icon itself (the UFO with its alien and amber beam), so the start page and notices always
/// match the Dock. `size` is the tile's side; the icon's own clear margin round it is left outside that.
struct UfolioLogoTile: View {
    var size: CGFloat
    var eclipse: CGFloat = 1

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size * 1024 / 824, height: size * 1024 / 824)   // macOS's grid: an 824-point tile on 1024
            .frame(width: size, height: size)
            .accessibilityLabel("Ufolio")
            .shadow(color: .black.opacity(0.22), radius: size * 0.03, y: size * 0.02)
            .shadow(color: .black.opacity(0.22 * eclipse), radius: size * 0.16, y: size * 0.08)
    }
}

/// "Ufolio", as the website sets it: the system font, semibold and tight. `size` is the letters' point size.
struct AlienTitle: View {
    var text = "Ufolio"
    var size: CGFloat = 50

    var body: some View {
        Text(text)
            .font(.system(size: size * 0.82, weight: .semibold))
            .tracking(-0.025 * size * 0.82)
            .foregroundStyle(.primary)
    }
}
