import AppKit
import SwiftUI

/// A site's look, shared by the start page and History & Bookmarks: its colour, taken from its
/// icon, and a letter tile for sites without one.
@MainActor
enum SiteArt {
    /// The site's colour, kept rich but dark enough for white text: (hue, saturation, brightness).
    static func tone(_ url: URL) -> (Double, Double, Double) {
        if let c = TileIcons.shared.icon(for: url).flatMap(averageColour) {
            var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
            // A grey icon gets deep graphite: white text stays easy to read on it.
            if sat < 0.12 { return (Double(h), Double(sat * 0.5), 0.34) }
            return (Double(h), Double(min(max(sat * 1.05, 0.38), 0.72)), Double(min(max(b, 0.46), 0.6)))
        }
        let hue = TileIcons.host(url).unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }
        return (Double(hue) / 360, 0.5, 0.52)
    }

    /// The tone as a card's background: lighter at the top left, deeper at the bottom right.
    static func gradient(_ url: URL) -> LinearGradient {
        let tone = tone(url)
        return LinearGradient(colors: [Color(hue: tone.0, saturation: tone.1 * 0.9, brightness: min(tone.2 + 0.1, 0.72)),
                                       Color(hue: tone.0, saturation: tone.1, brightness: tone.2 - 0.08)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// The same number for the same text on every launch (Swift's own hash changes each time).
    static func stableHash(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
    }

    /// An icon's main colour (kept per icon): the average of its most common hue, so a many-coloured
    /// icon such as Google's gives one of its own colours rather than a muddy mix of them all.
    /// See-through and near-white pixels are ignored; an icon with no real colour gives its grey.
    /// Held by the image itself (an address can be reused by another image once one is freed, and
    /// give its site the wrong colour), and trimmed by the system as memory gets short.
    private static let colours: NSCache<NSImage, NSColor> = {
        let cache = NSCache<NSImage, NSColor>()
        cache.countLimit = 256
        return cache
    }()
    static func averageColour(_ image: NSImage) -> NSColor? {
        if let known = colours.object(forKey: image) { return known }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 8, height: 8))
        NSGraphicsContext.restoreGraphicsState()
        // 12 hue buckets for coloured pixels, one more (12) for greys.
        var sums = [(r: CGFloat, g: CGFloat, b: CGFloat, n: CGFloat)](repeating: (0, 0, 0, 0), count: 13)
        for x in 0..<8 { for y in 0..<8 {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
            // Near-white pixels (an icon's background) say little about the brand's colour.
            if c.redComponent > 0.92 && c.greenComponent > 0.92 && c.blueComponent > 0.92 { continue }
            let bucket = c.saturationComponent < 0.25 || c.brightnessComponent < 0.15 ? 12 : min(Int(c.hueComponent * 12), 11)
            sums[bucket].r += c.redComponent; sums[bucket].g += c.greenComponent; sums[bucket].b += c.blueComponent; sums[bucket].n += 1
        } }
        // The most common colour wins; greys only when there's no colour to speak of.
        let coloured = sums[0..<12].max { $0.n < $1.n }
        let pick = if let coloured, coloured.n >= 3 { coloured } else { sums[12] }
        let colour = pick.n > 0 ? NSColor(deviceRed: pick.r / pick.n, green: pick.g / pick.n, blue: pick.b / pick.n, alpha: 1)
            // An RGB grey: a grey colour (NSColor(white:)) raised an exception in tone()'s getHue, crashing on an icon
            // of only white or see-through pixels.
            : NSColor(deviceRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        colours.setObject(colour, forKey: image)
        return colour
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
