// The saucer logo, its tile, the little green man and the wordmark. The saucer and tile are UfolioArt's.
import SwiftUI

/// The Ufolio mark: a flying saucer, drawn in code so it's sharp at every size and can animate.
///
/// - `eclipse` 0…1 animates the saucer's tractor beam fading in (1 is the resting state).
struct HushMark: View {
    var color: Color = .white
    var eclipse: CGFloat = 1
    var showStars = true
    /// Draws the saucer dimmed (used when Force Field is off).
    var outlined = false

    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width, geo.size.height)
            ZStack {
                // The tractor beam.
                BeamShape()
                    .fill(LinearGradient(colors: [color.opacity(outlined ? 0.15 : 0.5 * eclipse), color.opacity(0)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: d * 0.62, height: d * 0.36)
                    .offset(y: d * 0.26)
                // The saucer, as one clean silhouette.
                SaucerShape()
                    .fill(outlined ? color.opacity(0.4) : color)
                    .frame(width: d * 0.92, height: d * 0.5)
                    .offset(y: -d * 0.04)
                if showStars {
                    Circle().fill(color.opacity(0.85)).frame(width: d * 0.055, height: d * 0.055)
                        .offset(x: d * 0.34, y: -d * 0.36)
                    Circle().fill(color.opacity(0.65)).frame(width: d * 0.035, height: d * 0.035)
                        .offset(x: -d * 0.38, y: -d * 0.30)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Ufolio")
    }
}

/// A saucer silhouette: a glass dome on a wide disc, with a little skirt underneath.
struct SaucerShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        // Dome.
        p.addEllipse(in: CGRect(x: r.minX + r.width * 0.30, y: r.minY, width: r.width * 0.40, height: r.height * 0.78))
        // Disc.
        p.addEllipse(in: CGRect(x: r.minX, y: r.minY + r.height * 0.42, width: r.width, height: r.height * 0.40))
        // Skirt.
        p.addEllipse(in: CGRect(x: r.minX + r.width * 0.18, y: r.minY + r.height * 0.66, width: r.width * 0.64, height: r.height * 0.30))
        return p
    }
}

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

/// The Ufolio logo, as the app icon draws it: the sticker saucer beaming on a night sky with a violet glow
/// (UfolioTile), with a close shadow for depth and a violet glow under it.
struct HushLogoTile: View {
    var size: CGFloat
    var eclipse: CGFloat = 1

    var body: some View {
        UfolioTile(style: .night)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.28), radius: size * 0.03, y: size * 0.02)
            .shadow(color: Color(red: 0.42, green: 0.25, blue: 0.82).opacity(0.38 * eclipse), radius: size * 0.18, y: size * 0.07)
    }
}

/// "Ufolio" in sticker letters, as the website draws its pictures: heavy rounded letters in alien green, upright,
/// with an ink outline and the website's slab under them (StickerWordmark). `size` is the letters' point size.
struct AlienTitle: View {
    var text = "Ufolio"
    var size: CGFloat = 50

    var body: some View {
        StickerWordmark(text: text, size: size, lettering: .upright)
    }
}
