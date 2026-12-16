// Draws the Ufolio app icon and writes build/AppIcon.iconset (build-app.sh turns it into Resources/AppIcon.icns).
// The icon is the website's sticker saucer beaming on a night sky with a violet glow: UfolioTile, from
// Sources/Blocker/UfolioArt.swift, the same drawing as the start page's logo. So it's compiled with that:
//   swiftc -parse-as-library scripts/make-icon.swift Sources/Blocker/Sticker.swift Sources/Blocker/UfolioArt.swift -o build/make-icon
//   build/make-icon "$PWD"
// (build-app.sh does this when Resources/AppIcon.icns is missing.) At 32 pixels and under, the tile draws the saucer
// alone, bigger, so the Dock's and Finder's smallest icons still read.
import AppKit
import SwiftUI

/// The macOS icon grid: an 824 point tile centred on a 1024 canvas, with a soft shadow under it.
struct Icon: View {
    /// The canvas's side, in pixels.
    let px: CGFloat
    var body: some View {
        let s = px / 1024
        UfolioTile(style: .night)
            .frame(width: 824 * s, height: 824 * s)
            .shadow(color: .black.opacity(px > 64 ? 0.28 : 0), radius: 12 * s, y: 10 * s)
            .frame(width: px, height: px)
    }
}

@main
struct MakeIcon {
    @MainActor static func main() {
        let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
        let iconset = root.appendingPathComponent("build/AppIcon.iconset")
        try? FileManager.default.removeItem(at: iconset)
        try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                // Drawn at the icon's own pixel size (displayScale 1), so the tile picks its small-size drawing by pixels.
                let renderer = ImageRenderer(content: Icon(px: CGFloat(px)).environment(\.displayScale, 1))
                renderer.scale = 1
                let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
                try! png.write(to: iconset.appendingPathComponent(name))
            }
        }
        print("Wrote \(iconset.path)")
    }
}
