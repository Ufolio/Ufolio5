import SwiftUI

/// The app icon's saucer, in parts, on the icon's own 256 unit square (Resources/AppIcon.svg): the colour one
/// (`SaucerArt`) and the one embossed in the wallpaper are both made from these.
enum IconSaucer {
    static let dome = oval(128, 100, 56, 56).intersection(Path(CGRect(x: 60, y: 30, width: 136, height: 62))).subtracting(oval(128, 120, 113, 35))
    static let disc = oval(128, 120, 104, 26).subtracting(oval(84, 120, 9, 9)).subtracting(oval(128, 120, 9, 9)).subtracting(oval(172, 120, 9, 9))
    static let beam = shape([(98, 160), (158, 160), (168.39, 178), (87.61, 178)], [(82.99, 186), (173.01, 186), (179.94, 198), (76.06, 198)],
                            [(71.44, 206), (184.56, 206), (189.18, 214), (66.82, 214)])
    static let head = Path { p in
        p.move(to: CGPoint(x: 106.04, y: 69.14))
        p.addCurve(to: CGPoint(x: 149.96, y: 69.14), control1: CGPoint(x: 106.04, y: 54.5), control2: CGPoint(x: 149.96, y: 54.5))
        p.addCurve(to: CGPoint(x: 128, y: 85), control1: CGPoint(x: 149.96, y: 77.68), control2: CGPoint(x: 136.54, y: 85))
        p.addCurve(to: CGPoint(x: 106.04, y: 69.14), control1: CGPoint(x: 119.46, y: 85), control2: CGPoint(x: 106.04, y: 77.68))
        p.closeSubpath()
    }
    static let antennae: Path = {
        var p = shape([(121.16, 58.83), (118.09, 53.04), (115.36, 54.66), (118.43, 59.33)], [(137.57, 59.33), (140.64, 54.66), (137.91, 53.04), (134.84, 58.83)])
        p.addPath(oval(114.58, 50.23, 4.39, 4.39))
        p.addPath(oval(141.42, 50.23, 4.39, 4.39))
        return p
    }()
    static let eyes: Path = {
        var p = eye(118.85, 12)
        p.addPath(eye(137.15, -12))
        return p
    }()

    private static func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
    }
    private static func eye(_ x: CGFloat, _ tilt: Double) -> Path {
        oval(0, 0, 5.61, 4.64).applying(CGAffineTransform(translationX: x, y: 69.75).rotated(by: tilt * .pi / 180))
    }
    private static func shape(_ outlines: [(CGFloat, CGFloat)]...) -> Path {
        Path { p in
            for points in outlines { p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) }); p.closeSubpath() }
        }
    }
}

/// The app icon's saucer as one raised shape, the alien's face pressed into its dome: in the wallpaper, and at the head
/// of Force Field's slide-out. Each is drawn once, into a picture: its soft edges are blurs, too dear to work out again
/// for every frame as a window is resized or a count changes.
@MainActor
enum EmbossedSaucer {
    /// On the wallpaper's black: barely there.
    static let wallpaper = picture(Finish(face: (.white.opacity(0.115), .white.opacity(0.045)), light: .white.opacity(0.34), shade: .black.opacity(0.75), lip: .white.opacity(0.10)))
    /// On a slide-out's glass, in the dark and in the light: the same shape, standing a little prouder.
    static let dark = picture(Finish(face: (Color(white: 0.30), Color(white: 0.15)), light: .white.opacity(0.62), shade: .black.opacity(0.7), lip: .white.opacity(0.14)))
    /// In the dark with Force Field on: bright silver, so on and off are told apart at a glance.
    static let darkLit = picture(Finish(face: (Color(white: 0.97), Color(white: 0.62)), light: .white, shade: .black.opacity(0.5), lip: .white.opacity(0.14)))
    static let light = picture(Finish(face: (Color(white: 0.99), Color(white: 0.86)), light: .white, shade: .black.opacity(0.30), lip: .black.opacity(0.22)))

    private struct Finish {
        /// Its face, from the top of the dome to the foot of the beam.
        let face: (top: Color, foot: Color)
        /// Along the edges facing up, along those facing down, and on what it's pressed from, just below it.
        let light: Color, shade: Color, lip: Color
    }

    private static let shape: Path = {
        var all = IconSaucer.dome.subtracting(IconSaucer.head)
        for part in [IconSaucer.eyes, IconSaucer.disc, IconSaucer.beam] { all.addPath(part) }
        return all
    }()

    private static func picture(_ finish: Finish) -> CGImage? {
        let side: CGFloat = 270
        let renderer = ImageRenderer(content: Canvas { context, size in draw(finish, in: context, size.width) }.frame(width: side, height: side))
        renderer.scale = 2
        return renderer.cgImage
    }

    private static func draw(_ finish: Finish, in context: GraphicsContext, _ side: CGFloat) {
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
        c.fill(shape, with: .linearGradient(Gradient(colors: [finish.face.top, finish.face.foot]),
                                            startPoint: CGPoint(x: 128, y: 44), endPoint: CGPoint(x: 128, y: 214)))
        edge(-2.6, finish.shade, blur: 1.4)
        edge(1.1, finish.light, blur: 0.45)
        c.drawLayer { layer in
            layer.addFilter(.blur(radius: 0.5))
            layer.fill(shape.offsetBy(dx: 0, dy: 1.2), with: .color(finish.lip))
            layer.blendMode = .destinationOut
            layer.fill(shape, with: .color(.black))
        }
    }
}
