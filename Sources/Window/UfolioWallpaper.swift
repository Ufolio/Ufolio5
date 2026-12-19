import SwiftUI

/// Behind the start page and the setup guide: black, with Ufolio's mark (the app icon's saucer, without its colours)
/// pressed into it here and there, lit softly from above.
struct UfolioWallpaper: View {
    /// Marks behind the middle too, to show through the page's glass (not the setup guide's: one peeped out from behind
    /// its picture).
    var middle = true

    /// Where each mark sits (its centre, as a share of the window), how wide it is in points (in a large window), its tilt, and how much
    /// light it catches. Faint enough that words over one read as on plain black.
    private static let marks: [(x: CGFloat, y: CGFloat, width: CGFloat, tilt: Double, light: Double)] = [
        (0.08, 0.20, 190, -10, 0.80),
        (0.91, 0.15, 136, 9, 0.62),
        (0.28, 0.09, 78, 7, 0.45),
        (0.97, 0.54, 230, -8, 0.80),
        (0.05, 0.60, 112, 9, 0.55),
        (0.14, 0.87, 220, 7, 0.75),
        (0.85, 0.89, 124, 10, 0.55),
    ]
    private static let middleMarks: [(x: CGFloat, y: CGFloat, width: CGFloat, tilt: Double, light: Double)] = [
        (0.38, 0.30, 200, 8, 0.70),
        (0.66, 0.40, 150, -9, 0.60),
        (0.45, 0.70, 230, -7, 0.75),
        (0.68, 0.83, 210, 9, 0.75),
    ]

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            guard let picture = EmbossedSaucer.wallpaper else { return }
            let image = context.resolve(Image(decorative: picture, scale: 1))
            // Drawn for a large window: smaller in a small one (the setup guide's), so they don't crowd it.
            let scale = min(1.15, max(0.5, size.width / 1300))
            for mark in middle ? Self.marks + Self.middleMarks : Self.marks {
                let width = mark.width * scale
                var c = context
                c.opacity = mark.light
                c.translateBy(x: mark.x * size.width, y: mark.y * size.height)
                c.rotate(by: .degrees(mark.tilt))
                c.draw(image, in: CGRect(x: -width / 2, y: -width / 2, width: width, height: width))
            }
        }
        .accessibilityHidden(true)
    }
}
