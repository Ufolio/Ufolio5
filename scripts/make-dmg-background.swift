// Draws the background of the installer window (the "drag Ufolio into Applications" box) as the website's hero:
// black, with the website's own wallpaper (Resources/Wallpaper.svg, laid out as the site lays it), "Meet Ufolio,
// the coolest browser yet." in its heavy white with "Ufolio" in its frosted green, and two panes of glass for the
// icons, joined by a trail.
// Usage: swift scripts/make-dmg-background.swift <output-folder>
// Writes background.png (640×420) and background@2x.png; build-app.sh combines them.
import AppKit

let width: CGFloat = 640
let height: CGFloat = 420
// Icon centres, measured from the top-left like Finder does (must match scripts/dmg-settings.py).
let appCenter = CGPoint(x: 170, y: 250)
let applicationsCenter = CGPoint(x: 470, y: 250)
/// How far below an icon's centre Finder writes its name (128-point icons, 13-point names).
let labelDrop: CGFloat = 83
/// The website's wallpaper, bundled with Ufolio for its start page.
/// Run from the repository (as build-app.sh does), or found beside this script.
let wallpaper = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Wallpaper.svg"),
                 URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("../Resources/Wallpaper.svg")]
    .lazy.compactMap { NSImage(contentsOf: $0.standardized) }.first

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}
func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    rgb(CGFloat((v >> 16) & 0xff) / 255, CGFloat((v >> 8) & 0xff) / 255, CGFloat(v & 0xff) / 255, a)
}

/// From the top-left (as Finder measures) to AppKit's bottom-left.
func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: height - p.y) }

func render(scale: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height) // points, so @2x is treated as Retina
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let cg = NSGraphicsContext.current!.cgContext
    let canvas = NSRect(x: 0, y: 0, width: width, height: height)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // Black, and the website's wallpaper over it as the site lays it: 1600-point tiles, centred, from the top.
    NSColor.black.setFill()
    canvas.fill()
    if let wallpaper {
        let tile: CGFloat = 1600
        var x = width / 2 - tile / 2
        while x > 0 { x -= tile }
        while x < width {
            wallpaper.draw(in: NSRect(x: x, y: height - tile, width: tile, height: tile))
            x += tile
        }
    } else {
        FileHandle.standardError.write("make-dmg-background: Resources/Wallpaper.svg not found\n".data(using: .utf8)!)
    }

    // Two panes of glass for the icons and their names, as the website's cards: barely there, with a fine rim.
    func pane(around center: CGPoint) {
        let rect = NSRect(x: center.x - 92, y: height - (center.y + 104), width: 184, height: 194)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 26, yRadius: 26)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0, 0, 0, 0.6).cgColor)
        rgb(0.06, 0.06, 0.07, 0.82).setFill()
        shape.fill()
        cg.restoreGState()
        NSGradient(colors: [rgb(1, 1, 1, 0.07), rgb(1, 1, 1, 0.02)])!.draw(in: shape, angle: -90)
        cg.saveGState()
        shape.addClip()
        let rim = CGGradient(colorsSpace: space, colors: [rgb(1, 1, 1, 0.26).cgColor, rgb(1, 1, 1, 0.07).cgColor, rgb(1, 1, 1, 0.1).cgColor] as CFArray,
                             locations: [0, 0.6, 1])!
        cg.addPath(shape.cgPathCompat); cg.setLineWidth(1.5); cg.replacePathWithStrokedPath(); cg.clip()
        cg.drawLinearGradient(rim, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
        cg.restoreGState()
    }
    pane(around: appCenter)
    pane(around: applicationsCenter)

    // A white tag behind each name, as the website's white button: Finder writes the names in black over a picture.
    func nameTag(under center: CGPoint, width: CGFloat) {
        let rect = NSRect(x: center.x - width / 2, y: height - (center.y + labelDrop + 10), width: width, height: 20)
        let tag = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        rgb(1, 1, 1, 0.96).setFill()
        tag.fill()
    }
    nameTag(under: appCenter, width: 106)
    nameTag(under: applicationsCenter, width: 92)

    // The trail from Ufolio to Applications: dots along a gentle arc in the alien green, growing as they go,
    // then an arrowhead.
    let start = CGPoint(x: appCenter.x + 102, y: appCenter.y), end = CGPoint(x: applicationsCenter.x - 108, y: applicationsCenter.y)
    func point(_ t: CGFloat) -> CGPoint {
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 24)
        let a = 1 - t
        return CGPoint(x: a * a * start.x + 2 * a * t * mid.x + t * t * end.x,
                       y: a * a * start.y + 2 * a * t * mid.y + t * t * end.y)
    }
    let dots = 12
    for i in 0..<dots {
        let t = CGFloat(i) / CGFloat(dots)
        let p = flip(point(t))
        let size = 2 + 2.4 * t
        let colour = hex(0x6fe36a, 0.3 + 0.65 * t)
        let halo = CGGradient(colorsSpace: space, colors: [hex(0x5fd95f, 0.3 * t + 0.05).cgColor, hex(0x5fd95f, 0).cgColor] as CFArray,
                              locations: [0, 1])!
        cg.drawRadialGradient(halo, startCenter: p, startRadius: 0, endCenter: p, endRadius: size * 2.6, options: [])
        colour.setFill()
        NSBezierPath(ovalIn: NSRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)).fill()
    }
    do {
        let tip = flip(point(1)), back = flip(point(0.9))
        let angle = atan2(tip.y - back.y, tip.x - back.x)
        let head = NSBezierPath()
        let wing: CGFloat = 10, spread: CGFloat = 0.62
        head.move(to: CGPoint(x: tip.x - wing * cos(angle - spread), y: tip.y - wing * sin(angle - spread)))
        head.line(to: tip)
        head.line(to: CGPoint(x: tip.x - wing * cos(angle + spread), y: tip.y - wing * sin(angle + spread)))
        head.lineWidth = 3
        head.lineCapStyle = .round
        head.lineJoinStyle = .round
        cg.saveGState()
        cg.setShadow(offset: .zero, blur: 8, color: hex(0x5fd95f, 0.8).cgColor)
        hex(0x9dfc95).setStroke()
        head.stroke()
        cg.restoreGState()
    }

    // The headline, as the website's h1: 700 weight, tracked in by 0.045em, filled with a gradient.
    let size: CGFloat = 46
    let font = NSFont.systemFont(ofSize: size, weight: .bold)
    let kern = -0.045 * size
    func words(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font, .kern: kern, .foregroundColor: NSColor.white])
    }
    /// Draws `string` with its top-left at `origin` (AppKit space), its letters filled with `colors` from top to bottom.
    func gradientText(_ string: String, at origin: CGPoint, colors: [NSColor], locations: [CGFloat], glow: NSColor? = nil) {
        let line = CTLineCreateWithAttributedString(words(string))
        let bounds = CTLineGetBoundsWithOptions(line, [])
        if let glow {
            // The soft green glow breathing behind "Ufolio" on the site: the word, blurred, under itself.
            cg.saveGState()
            cg.setShadow(offset: .zero, blur: 22, color: glow.cgColor)
            cg.textPosition = origin
            cg.setTextDrawingMode(.fill)
            cg.setFillColor(glow.withAlphaComponent(0.45).cgColor)
            let glowLine = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font, .kern: kern, .foregroundColor: glow.withAlphaComponent(0.45)]))
            CTLineDraw(glowLine, cg)
            cg.restoreGState()
        }
        cg.saveGState()
        cg.textPosition = origin
        cg.setTextDrawingMode(.clip)
        CTLineDraw(line, cg)
        let gradient = CGGradient(colorsSpace: space, colors: colors.map(\.cgColor) as CFArray, locations: locations)!
        let top = origin.y + bounds.maxY, bottom = origin.y + bounds.minY
        cg.drawLinearGradient(gradient, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom), options: [])
        cg.restoreGState()
    }
    func advance(_ string: String) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(words(string)), nil, nil, nil))
    }
    let white = [rgb(1, 1, 1), rgb(1, 1, 1), rgb(1, 1, 1, 0.72)]
    let whiteStops: [CGFloat] = [0, 0.3, 1]
    let green = [hex(0xb9ffb0), hex(0x6fe36a), hex(0x3fbf55)]
    let greenStops: [CGFloat] = [0, 0.45, 1]
    // Line one: "Meet " white, "Ufolio" green, "," white, centred together.
    let one = advance("Meet ") + advance("Ufolio") + advance(",")
    var x = (width - one) / 2
    let baseline1 = height - 76, baseline2 = height - 126
    gradientText("Meet ", at: CGPoint(x: x, y: baseline1), colors: white, locations: whiteStops)
    x += advance("Meet ")
    gradientText("Ufolio", at: CGPoint(x: x, y: baseline1), colors: green, locations: greenStops, glow: hex(0x5fd95f))
    x += advance("Ufolio")
    gradientText(",", at: CGPoint(x: x, y: baseline1), colors: white, locations: whiteStops)
    let two = "the coolest browser yet."
    gradientText(two, at: CGPoint(x: (width - advance(two)) / 2, y: baseline2), colors: white, locations: whiteStops)

    // The instruction, in the website's secondary white.
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let note = NSAttributedString(string: "Drag Ufolio into Applications to install.", attributes: [
        .font: NSFont.systemFont(ofSize: 13.5, weight: .regular), .foregroundColor: rgb(1, 1, 1, 0.62),
        .paragraphStyle: style, .kern: -0.2,
    ])
    note.draw(in: NSRect(x: 0, y: 22, width: width, height: 20))

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

extension NSBezierPath {
    /// The path as Core Graphics draws it (NSBezierPath.cgPath is macOS 14 and later only).
    var cgPathCompat: CGPath {
        let path = CGMutablePath()
        var points = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<elementCount {
            switch element(at: i, associatedPoints: &points) {
            case .moveTo: path.move(to: points[0])
            case .lineTo: path.addLine(to: points[0])
            case .curveTo, .cubicCurveTo: path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .quadraticCurveTo: path.addQuadCurve(to: points[1], control: points[0])
            case .closePath: path.closeSubpath()
            @unknown default: break
            }
        }
        return path
    }
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
try! render(scale: 1).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("background.png"))
try! render(scale: 2).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("background@2x.png"))
print("Wrote installer background to \(out.path)")
