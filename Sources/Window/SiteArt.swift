import AppKit
import SwiftUI

enum SiteArt {
    /// The same number for the same text on every launch (Swift's own hash changes each time).
    static func stableHash(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
    }
}

/// A site's big icon, or its first letter on a colour of its own when it has none.
struct SiteArtwork: View {
    let url: URL
    let title: String
    /// Goes up as the icon arrives from disk: read off the main thread (the start page read each tile's PNG as it drew).
    @State private var arrived = 0

    var body: some View {
        let _ = arrived
        ZStack {
            if let image = TileIcons.shared.icon(for: url, then: { arrived += 1 }) {
                Image(nsImage: image).resizable().interpolation(.high).background(Color.white)
                    .transition(.opacity)
            } else {
                LetterTile(url: url, title: title)
            }
        }
        .animation(Motion.contentSmooth, value: arrived)
        // Fetched from the site (not read from disk): nothing else tells this tile, as its parent passes the same url.
        .onReceive(NotificationCenter.default.publisher(for: TileIcons.arrived)) { note in
            if note.object as? String == TileIcons.host(url) { arrived += 1 }
        }
    }
}

struct LetterTile: View {
    let url: URL
    let title: String
    private static let colours: [Color] = [.blue, .green, .orange, .pink, .purple, .teal, .indigo, .red, .mint, .cyan]

    var body: some View {
        let host = TileIcons.host(url)
        let name = title.first(where: \.isLetter) ?? host.first ?? "•"
        let colour = Self.colours[SiteArt.stableHash(host) % Self.colours.count]
        GeometryReader { box in
            ZStack {
                Rectangle().fill(colour.gradient.opacity(0.85))
                Text(String(name).uppercased())
                    .font(.system(size: box.size.width * 0.45, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
    }
}
