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
            guard let picture = EmbossedMark.picture else { return }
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

/// The app icon's saucer as one raised shape. Drawn once, into a picture: its soft edges are blurs, too dear to work out
/// again for every frame as a window is resized.
@MainActor
enum EmbossedMark {
    static let picture: CGImage? = {
        let side: CGFloat = 270
        let renderer = ImageRenderer(content: Canvas { context, size in draw(in: context, size.width) }.frame(width: side, height: side))
        renderer.scale = 2
        return renderer.cgImage
    }()

    /// The icon's own shapes (Resources/AppIcon.svg), on its 256 unit square.
    private static let shape: Path = {
        func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
        }
        func band(_ points: [(CGFloat, CGFloat)]) -> Path {
            Path { p in p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) }); p.closeSubpath() }
        }
        func eye(_ x: CGFloat, _ tilt: Double) -> Path {
            oval(0, 0, 5.6, 4.6).applying(CGAffineTransform(translationX: x, y: 69.8).rotated(by: tilt * .pi / 180))
        }
        let head = Path { p in
            p.move(to: CGPoint(x: 106.04, y: 69.14))
            p.addCurve(to: CGPoint(x: 149.96, y: 69.14), control1: CGPoint(x: 106.04, y: 54.5), control2: CGPoint(x: 149.96, y: 54.5))
            p.addCurve(to: CGPoint(x: 128, y: 85), control1: CGPoint(x: 149.96, y: 77.68), control2: CGPoint(x: 136.54, y: 85))
            p.addCurve(to: CGPoint(x: 106.04, y: 69.14), control1: CGPoint(x: 119.46, y: 85), control2: CGPoint(x: 106.04, y: 77.68))
            p.closeSubpath()
        }
        var all = oval(128, 100, 56, 56).intersection(Path(CGRect(x: 60, y: 30, width: 136, height: 62)))
            .subtracting(oval(128, 120, 113, 35)).subtracting(head)
        all.addPath(eye(118.85, 12))
        all.addPath(eye(137.15, -12))
        all.addPath(oval(128, 120, 104, 26).subtracting(oval(84, 120, 9, 9)).subtracting(oval(128, 120, 9, 9)).subtracting(oval(172, 120, 9, 9)))
        all.addPath(band([(98, 160), (158, 160), (168.39, 178), (87.61, 178)]))
        all.addPath(band([(82.99, 186), (173.01, 186), (179.94, 198), (76.06, 198)]))
        all.addPath(band([(71.44, 206), (184.56, 206), (189.18, 214), (66.82, 214)]))
        return all
    }()

    private static func draw(in context: GraphicsContext, _ side: CGFloat) {
        var c = context
        c.scaleBy(x: side / 256, y: side / 256)
        /// The part of the shape that the same shape, moved down by `by`, leaves uncovered: its edges facing up or down.
        func edge(_ by: CGFloat, _ colour: Color, blur: CGFloat) {
            c.drawLayer { layer in
                layer.clip(to: shape)
                layer.addFilter(.blur(radius: blur))
                layer.drawLayer { inner in
                    inner.fill(Path(CGRect(x: -20, y: -20, width: 296, height: 296)), with: .color(colour))
                    inner.blendMode = .destinationOut
                    inner.fill(shape.offsetBy(dx: 0, dy: by), with: .color(.black))
                }
            }
        }
        // The face, a shade off black, fading towards its foot; light along the edges facing up; dark along those facing down.
        c.fill(shape, with: .linearGradient(Gradient(colors: [.white.opacity(0.115), .white.opacity(0.045)]),
                                            startPoint: CGPoint(x: 128, y: 44), endPoint: CGPoint(x: 128, y: 214)))
        edge(-2.6, .black.opacity(0.75), blur: 1.4)
        edge(1.1, .white.opacity(0.34), blur: 0.45)
        // The lip below, where the black it's pressed from catches the light.
        c.drawLayer { layer in
            layer.addFilter(.blur(radius: 0.5))
            layer.fill(shape.offsetBy(dx: 0, dy: 1.2), with: .color(.white.opacity(0.10)))
            layer.blendMode = .destinationOut
            layer.fill(shape, with: .color(.black))
        }
    }
}
