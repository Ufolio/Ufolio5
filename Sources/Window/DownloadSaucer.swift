import AppKit
import SwiftUI
import WebKit

/// The saucer that brings your downloads down: its alien under the glass dome, a ring of lights,
/// and the file lowered in its beam as it comes in. The toolbar's Downloads button shows it while
/// anything downloads, and the downloads pop-up shows it bigger, above the list.
struct DownloadSaucerArt: View, Animatable {
    struct Parts: OptionSet {
        let rawValue: Int
        static let saucer = Parts(rawValue: 1), beam = Parts(rawValue: 2), file = Parts(rawValue: 4)
        static let all: Parts = [.saucer, .beam, .file]
    }

    var parts: Parts = .all
    /// How far the file has come down the beam, 0 (just under the saucer) to 1 (at its foot).
    var progress: CGFloat = 0
    /// So the file glides down between steps: a Canvas can't animate by itself, and the pop-up's
    /// animation did nothing (the file jumped).
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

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

    private static let green = UfolioArt.color(UfolioArt.hex(.ok))
    private static let core = UfolioArt.color(UfolioArt.hex(.tint))

    /// The website's beam: green with a pale core, fading out at its foot.
    private static func drawBeam(_ ctx: GraphicsContext) {
        func cone(_ top: CGFloat, _ foot: CGFloat) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 20 - top, y: 14)); p.addLine(to: CGPoint(x: 20 + top, y: 14))
            p.addLine(to: CGPoint(x: 20 + foot, y: 33.5)); p.addLine(to: CGPoint(x: 20 - foot, y: 33.5)); p.closeSubpath()
            return p
        }
        let fade = { (c: Color) in GraphicsContext.Shading.linearGradient(Gradient(colors: [c.opacity(0.85), c.opacity(0)]),
                                                                          startPoint: CGPoint(x: 20, y: 14), endPoint: CGPoint(x: 20, y: 33.5)) }
        ctx.fill(cone(5.2, 12), with: fade(green))
        ctx.fill(cone(2.6, 6), with: fade(core))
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

    /// The sticker saucer (UfolioArt), its hull where the old one's was.
    private static let saucer = Sticker.Scene(frames: 1, layers: [Sticker.Layer(id: "craft", p: CGPoint(x: 200, y: 102))]
        + [Sticker.Layer(parent: "craft", shapes: UfolioArt.saucerBody)] + UfolioArt.lights(on: "craft", chasing: false))

    private static func drawSaucer(_ ctx: GraphicsContext) {
        var c = ctx
        c.scaleBy(x: 0.1, y: 0.1)
        Sticker.draw(saucer, frame: 0, in: c, pixels: 0.2, colour: { UfolioArt.colour($0) })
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
    /// The window's own downloads (its profile's, or its private window's), as the list beneath shows: it filled
    /// with every profile's and every private window's downloads together.
    let data: WKWebsiteDataStore

    var body: some View {
        VStack(spacing: 8) {
            DownloadSaucerArt(progress: CGFloat(center.progress(in: data).progress ?? 0))
                .frame(width: 80, height: 68)
                // Still (Ufolio's art doesn't move): only the file comes down, as it downloads.
                .animation(Motion.smooth, value: center.progress)
            Text("Beaming down \(name)")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}
