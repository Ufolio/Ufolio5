import AppKit
import SwiftUI

/// The saucer that brings your downloads down: its alien under the glass dome, a ring of lights,
/// and the file lowered in its beam as it comes in. The toolbar's Downloads button shows it while
/// anything downloads, and the downloads pop-up shows it bigger, above the list.
struct DownloadSaucerArt: View {
    struct Parts: OptionSet {
        let rawValue: Int
        static let saucer = Parts(rawValue: 1), beam = Parts(rawValue: 2), file = Parts(rawValue: 4)
        static let all: Parts = [.saucer, .beam, .file]
    }

    var parts: Parts = .all
    /// How far the file has come down the beam, 0 (just under the saucer) to 1 (at its foot).
    var progress: CGFloat = 0

    /// The drawing's own size, scaled to whatever frame it's given.
    static let canvas = CGSize(width: 40, height: 34)
    /// How far the file travels down the beam.
    static let fileTravel: CGFloat = 11.5

    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / Self.canvas.width, y: size.height / Self.canvas.height)
            if parts.contains(.beam) { Self.drawBeam(ctx) }
            if parts.contains(.file) { Self.drawFile(ctx, drop: progress * Self.fileTravel) }
            if parts.contains(.saucer) { Self.drawSaucer(ctx) }
        }
        .accessibilityHidden(true)
    }

    private static let laser = Color(red: 0.62, green: 0.94, blue: 0.48)

    private static func drawBeam(_ ctx: GraphicsContext) {
        var beam = Path()
        beam.move(to: CGPoint(x: 14.5, y: 13)); beam.addLine(to: CGPoint(x: 25.5, y: 13))
        beam.addLine(to: CGPoint(x: 31.5, y: 33.5)); beam.addLine(to: CGPoint(x: 8.5, y: 33.5)); beam.closeSubpath()
        ctx.fill(beam, with: .linearGradient(Gradient(colors: [laser.opacity(0.55), laser.opacity(0)]),
                                             startPoint: CGPoint(x: 20, y: 13), endPoint: CGPoint(x: 20, y: 33.5)))
    }

    private static func drawFile(_ ctx: GraphicsContext, drop: CGFloat) {
        var file = ctx
        file.translateBy(x: 16.5, y: 13.5 + drop)
        var sheet = Path()
        sheet.move(to: .zero); sheet.addLine(to: CGPoint(x: 4.8, y: 0)); sheet.addLine(to: CGPoint(x: 7, y: 2.2))
        sheet.addLine(to: CGPoint(x: 7, y: 8.6)); sheet.addLine(to: CGPoint(x: 0, y: 8.6)); sheet.closeSubpath()
        file.fill(sheet, with: .linearGradient(Gradient(colors: [Color(white: 0.98), Color(white: 0.86)]),
                                               startPoint: .zero, endPoint: CGPoint(x: 0, y: 8.6)))
        var fold = Path()
        fold.move(to: CGPoint(x: 4.8, y: 0)); fold.addLine(to: CGPoint(x: 4.8, y: 2.2)); fold.addLine(to: CGPoint(x: 7, y: 2.2)); fold.closeSubpath()
        file.fill(fold, with: .color(Color(white: 0.72)))
        for (y, w) in [(4.2, 4.4), (6.0, 3.2)] as [(CGFloat, CGFloat)] {
            file.fill(Path(roundedRect: CGRect(x: 1.3, y: y, width: w, height: 0.85), cornerRadius: 0.42), with: .color(Color(white: 0.62)))
        }
    }

    private static func drawSaucer(_ ctx: GraphicsContext) {
        // The dome, with the pilot inside.
        let dome = CGRect(x: 13, y: 2, width: 14, height: 12)
        ctx.fill(Path(ellipseIn: dome), with: .linearGradient(Gradient(colors: [Color(red: 0.80, green: 0.93, blue: 1).opacity(0.75),
                                                                                Color(red: 0.55, green: 0.72, blue: 0.95).opacity(0.45)]),
                                                              startPoint: CGPoint(x: 20, y: dome.minY), endPoint: CGPoint(x: 20, y: dome.maxY)))
        ctx.fill(Path(ellipseIn: CGRect(x: 17, y: 5.6, width: 6, height: 6)),
                 with: .linearGradient(Gradient(colors: [Color(red: 0.62, green: 1, blue: 0.55), Color(red: 0.20, green: 0.70, blue: 0.40)]),
                                       startPoint: CGPoint(x: 20, y: 5.6), endPoint: CGPoint(x: 20, y: 11.6)))
        for side: CGFloat in [-1, 1] {
            ctx.fill(Path(ellipseIn: CGRect(x: 20 + side * 1.25 - 0.85, y: 7.6, width: 1.7, height: 1.4)), with: .color(Color(red: 0.04, green: 0.06, blue: 0.08)))
        }
        ctx.stroke(Path(ellipseIn: dome), with: .color(.white.opacity(0.55)), lineWidth: 0.5)
        ctx.fill(Path(ellipseIn: CGRect(x: 15.5, y: 3.4, width: 5, height: 2.2)), with: .color(.white.opacity(0.5)))
        // The disc, lit from above, and its lights.
        let disc = CGRect(x: 3, y: 8.4, width: 34, height: 9.4)
        ctx.fill(Path(ellipseIn: disc), with: .linearGradient(Gradient(colors: [Color(red: 0.88, green: 0.85, blue: 1), Color(red: 0.55, green: 0.50, blue: 0.85)]),
                                                              startPoint: CGPoint(x: 20, y: disc.minY), endPoint: CGPoint(x: 20, y: disc.maxY)))
        ctx.stroke(Path(ellipseIn: disc.insetBy(dx: 0.25, dy: 0.25)), with: .color(.white.opacity(0.35)), lineWidth: 0.5)
        let lights: [(CGFloat, CGFloat, Color)] = [(9, 13.2, .init(red: 1, green: 0.83, blue: 0.42)), (14.5, 14.6, .init(red: 1, green: 0.48, blue: 0.61)),
                                                   (20, 15.1, .init(red: 0.48, green: 0.88, blue: 1)), (25.5, 14.6, .init(red: 1, green: 0.83, blue: 0.42)),
                                                   (31, 13.2, .init(red: 0.62, green: 0.94, blue: 0.48))]
        for (x, y, colour) in lights {
            ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(colour))
        }
    }

    /// One part, drawn once at the screen's scale, for a Core Animation layer.
    @MainActor static func image(_ parts: Parts, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: DownloadSaucerArt(parts: parts).frame(width: canvas.width, height: canvas.height))
        renderer.scale = scale
        return renderer.cgImage
    }
}

/// The top of the downloads pop-up while files come in: the saucer, bigger, lowering the file as
/// it downloads, and what it's bringing down.
struct BeamingHeader: View {
    @ObservedObject var center = DownloadCenter.shared
    let name: String
    @State private var bob = false

    var body: some View {
        VStack(spacing: 8) {
            DownloadSaucerArt(progress: CGFloat(center.progress ?? 0))
                .frame(width: 80, height: 68)
                .offset(y: bob ? -2 : 1)
                .animation(Motion.reduced ? nil : .easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: bob)
                .animation(Motion.smooth, value: center.progress)
                .onAppear { bob = true }
            Text("Beaming down \(name)")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}
