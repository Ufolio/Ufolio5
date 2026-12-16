import SwiftUI

/// An illustration drawn once into a picture and kept: Ufolio's art stays still, so there's no need to
/// draw its paths again each time it's shown. Drawn at the size it's given, for the screen's pixels and
/// the Mac's Light or Dark, so it's as sharp as drawing it live; another size or look is drawn and kept too.
///
///     StillArt("setup.mothership") { MothershipScene(on: true, t: nil, light: false) }
struct StillArt<Content: View>: View {
    private let key: String
    private let content: () -> Content
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    init(_ key: String, @ViewBuilder content: @escaping () -> Content) {
        self.key = key
        self.content = content
    }

    var body: some View {
        GeometryReader { g in
            if let image = StillArtCache.image(key, size: g.size, scale: scale, scheme: scheme, content) {
                Image(decorative: image, scale: scale)
                    .resizable()
                    .frame(width: g.size.width, height: g.size.height)
            }
        }
        .accessibilityHidden(true)
    }
}

@MainActor
enum StillArtCache {
    private static var images: [String: CGImage] = [:]

    static func image<C: View>(_ key: String, size: CGSize, scale: CGFloat, scheme: ColorScheme,
                               _ content: () -> C) -> CGImage? {
        guard size.width >= 1, size.height >= 1, scale > 0 else { return nil }
        let id = "\(key)|\(Int((size.width * scale).rounded()))x\(Int((size.height * scale).rounded()))|\(scheme == .dark ? "dark" : "light")"
        if let kept = images[id] { return kept }
        let renderer = ImageRenderer(content: content()
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, scheme)
            .environment(\.displayScale, scale))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        if images.count > 64 { images.removeAll() }   // a handful of pictures in practice; never grows without end
        images[id] = image
        return image
    }

    /// Testing only: how many pictures are kept.
    static var count: Int { images.count }
}
