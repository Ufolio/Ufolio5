// Ufolio's logo, as ufoliobrowser.com draws it: a white saucer (a dome over a hull with three windows) with a soft
// beam, on a near-black tile (LogoTile: the app icon and the start page's logo), and the saucer alone (SaucerGlyph).
// Drawn in code from the same numbers as the website's SVG, so both match exactly.
import SwiftUI

/// The saucer on its own, in a 100-unit square: a half-disc dome over a capsule hull with three window cut-outs, and
/// with `beam` a soft beam fading out below it. Drawn in `color`.
enum UfolioMark {
    static func draw(in c: GraphicsContext, color: Color, beam: Bool) {
        if beam {
            var b = Path()
            b.addLines([CGPoint(x: 40, y: 65), CGPoint(x: 60, y: 65), CGPoint(x: 74, y: 92), CGPoint(x: 26, y: 92)])
            b.closeSubpath()
            c.fill(b, with: .linearGradient(Gradient(colors: [color.opacity(0.5), color.opacity(0)]),
                                            startPoint: CGPoint(x: 0, y: 65), endPoint: CGPoint(x: 0, y: 92)))
        }
        var dome = Path()
        dome.addArc(center: CGPoint(x: 50, y: 46), radius: 19, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        dome.closeSubpath()
        c.fill(dome, with: .color(color))
        var hull = Path(roundedRect: CGRect(x: 10, y: 49, width: 80, height: 13), cornerRadius: 6.5)
        for x in [31.0, 50, 69] { hull.addEllipse(in: CGRect(x: x - 2.6, y: 55 - 2.6, width: 5.2, height: 5.2)) }
        c.fill(hull, with: .color(color), style: FillStyle(eoFill: true))
    }
}

/// Ufolio's icon in its rounded tile. At 32 points and under the saucer is drawn without its beam, so it still reads.
struct LogoTile: View {
    /// Draw the tile's rounded square (the app icon's grid sizes it; the shape is always the same).
    var rounded = true

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let k = side / 100
            var c = ctx
            c.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            c.scaleBy(x: k, y: k)
            let square = CGRect(x: 0, y: 0, width: 100, height: 100)
            let tile = rounded ? Path(roundedRect: square, cornerRadius: 22.4, style: .continuous) : Path(square)
            c.fill(tile, with: .linearGradient(Gradient(colors: [Color(white: 0.175), Color(white: 0.04)]),
                                               startPoint: .zero, endPoint: CGPoint(x: 0, y: 100)))
            c.fill(tile, with: .radialGradient(Gradient(colors: [.white.opacity(0.09), .white.opacity(0)]),
                                               center: CGPoint(x: 50, y: 70), startRadius: 0, endRadius: 45))
            if rounded {
                let rim = Path(roundedRect: square.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 21.9, style: .continuous)
                c.stroke(rim, with: .color(.white.opacity(0.12)), lineWidth: max(0.5, 1 / k))
            }
            let small = side <= 32
            var m = c
            m.translateBy(x: 10, y: small ? 10 : 6)
            m.scaleBy(x: 0.8, y: 0.8)
            UfolioMark.draw(in: m, color: .white, beam: !small)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Ufolio")
    }
}

/// The saucer alone, beamless, in the text's colour: for beside the wordmark.
struct SaucerGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { ctx, size in
            // Just the saucer's own box (10…90 across, 27…62 down) fills the frame.
            let k = min(size.width / 80, size.height / 35)
            var c = ctx
            c.translateBy(x: (size.width - 80 * k) / 2 - 10 * k, y: (size.height - 35 * k) / 2 - 27 * k)
            c.scaleBy(x: k, y: k)
            UfolioMark.draw(in: c, color: color, beam: false)
        }
        .aspectRatio(80 / 35, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
