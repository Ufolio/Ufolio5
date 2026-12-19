// The beam, the logo tile, the little green man and the wordmark. The saucer is the app icon's, and the tile is
// the icon itself.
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

/// The saucer in colour, exactly the app icon's: white, its green alien in the dome and, with `beam` (0 to 1, how
/// strong), its amber beam. For dark grounds, as the icon's is. Without the beam the saucer alone is centred.
struct SaucerArt: View {
    var beam: CGFloat = 1

    var body: some View {
        Canvas { context, size in
            let k = min(size.width, size.height) / 216
            var c = context
            c.translateBy(x: size.width / 2, y: size.height / 2)
            c.scaleBy(x: k, y: k)
            c.translateBy(x: -128, y: beam > 0 ? -129 : -95)
            if beam > 0 {
                var light = c
                light.opacity = Double(min(beam, 1))
                light.fill(IconSaucer.beam, with: .color(UfolioArt.color(0xffc23d)))
            }
            c.fill(IconSaucer.dome, with: .color(.white))
            c.fill(IconSaucer.disc, with: .color(.white))
            for part in [IconSaucer.head, IconSaucer.antennae] { c.fill(part, with: .color(UfolioArt.color(0x5fd95f))) }
            c.fill(IconSaucer.eyes, with: .color(UfolioArt.color(0x1c1c1e)))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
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
