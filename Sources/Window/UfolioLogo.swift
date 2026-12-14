// Ported from Ufolio2 (Sources/HushLogo.swift): the saucer logo, its tile, the setup scene and the wordmark.
import SwiftUI

/// The Ufolio mark: a flying saucer, drawn in code so it's sharp at every size and can animate.
///
/// - `eclipse` 0…1 animates the saucer's tractor beam fading in (1 is the resting state).
struct HushMark: View {
    var color: Color = .white
    var eclipse: CGFloat = 1
    var showStars = true
    /// Draws the saucer dimmed (used when Force Field is off).
    var outlined = false

    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width, geo.size.height)
            ZStack {
                // The tractor beam.
                BeamShape()
                    .fill(LinearGradient(colors: [color.opacity(outlined ? 0.15 : 0.5 * eclipse), color.opacity(0)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: d * 0.62, height: d * 0.36)
                    .offset(y: d * 0.26)
                // The saucer, as one clean silhouette.
                SaucerShape()
                    .fill(outlined ? color.opacity(0.4) : color)
                    .frame(width: d * 0.92, height: d * 0.5)
                    .offset(y: -d * 0.04)
                if showStars {
                    Circle().fill(color.opacity(0.85)).frame(width: d * 0.055, height: d * 0.055)
                        .offset(x: d * 0.34, y: -d * 0.36)
                    Circle().fill(color.opacity(0.65)).frame(width: d * 0.035, height: d * 0.035)
                        .offset(x: -d * 0.38, y: -d * 0.30)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Ufolio")
    }
}

/// A saucer silhouette: a glass dome on a wide disc, with a little skirt underneath.
struct SaucerShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        // Dome.
        p.addEllipse(in: CGRect(x: r.minX + r.width * 0.30, y: r.minY, width: r.width * 0.40, height: r.height * 0.78))
        // Disc.
        p.addEllipse(in: CGRect(x: r.minX, y: r.minY + r.height * 0.42, width: r.width, height: r.height * 0.40))
        // Skirt.
        p.addEllipse(in: CGRect(x: r.minX + r.width * 0.18, y: r.minY + r.height * 0.66, width: r.width * 0.64, height: r.height * 0.30))
        return p
    }
}

/// The tractor beam: a cone widening downwards.
struct BeamShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.3, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - r.width * 0.3, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// The full-colour saucer: silver disc, glass dome with two little green men, rim lights and a
/// green beam, as in the app icon. Drawn once per size into a picture and reused: it's made of
/// dozens of shapes, and the start page (with two of them) used to rebuild them all every time you
/// switched to a new tab.
struct SaucerArt: View {
    var beam: CGFloat = 1
    var discColors: [Color] = [Color(white: 0.98), Color(white: 0.72), Color(white: 0.50)]
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            if let picture = SaucerPictures.picture(side: side, beam: beam, colors: discColors, scale: scale) {
                Image(nsImage: picture).resizable().frame(width: geo.size.width, height: geo.size.height)
            } else {
                SaucerDrawing(beam: beam, discColors: discColors)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// The saucers drawn so far, by size (a few dozen at most).
@MainActor
private enum SaucerPictures {
    private static var made: [String: NSImage] = [:]

    static func picture(side: CGFloat, beam: CGFloat, colors: [Color], scale: CGFloat) -> NSImage? {
        guard side >= 4, side <= 600 else { return nil }
        let key = "\(Int((side * 2).rounded()))|\(beam)|\(colors)|\(scale)"
        if let picture = made[key] { return picture }
        let renderer = ImageRenderer(content: SaucerDrawing(beam: beam, discColors: colors).frame(width: side, height: side))
        renderer.scale = max(scale, 1)
        guard let picture = renderer.nsImage else { return nil }
        if made.count > 40 { made.removeAll() }
        made[key] = picture
        return picture
    }
}

/// The saucer itself, shape by shape.
private struct SaucerDrawing: View {
    var beam: CGFloat
    var discColors: [Color]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                BeamShape()
                    .fill(LinearGradient(colors: [Color(red: 0.55, green: 1.0, blue: 0.55).opacity(0.55 * beam), .clear],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: w * 0.62, height: h * 0.34)
                    .offset(y: h * 0.30)
                // Dome with its crew.
                ZStack {
                    Ellipse().fill(LinearGradient(colors: [Color(red: 0.75, green: 0.95, blue: 1.0).opacity(0.6),
                                                           Color(red: 0.35, green: 0.70, blue: 0.95).opacity(0.4)],
                                                  startPoint: .top, endPoint: .bottom))
                    HStack(spacing: w * 0.01) {
                        Alien().frame(width: w * 0.12, height: h * 0.16)
                        Alien().frame(width: w * 0.105, height: h * 0.14).offset(y: h * 0.012)
                    }
                    .offset(y: h * 0.05)
                    Ellipse().fill(Color.white.opacity(0.45)).frame(width: w * 0.07, height: h * 0.045).offset(x: -w * 0.07, y: -h * 0.09)
                }
                .clipShape(Ellipse())
                .frame(width: w * 0.30, height: h * 0.32)
                .offset(y: -h * 0.10)
                // Disc, rim and lights.
                Ellipse().fill(LinearGradient(colors: discColors, startPoint: .top, endPoint: .bottom))
                    .frame(width: w * 0.70, height: h * 0.19).offset(y: h * 0.06)
                Ellipse().fill(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.32)], startPoint: .top, endPoint: .bottom))
                    .frame(width: w * 0.56, height: h * 0.10).offset(y: h * 0.10)
                HStack(spacing: w * 0.055) {
                    ForEach(0..<5, id: \.self) { i in
                        Circle().fill([Color.yellow, Color.green, Color.cyan][i % 3]).frame(width: w * 0.032, height: w * 0.032)
                    }
                }
                .offset(y: h * 0.10)
            }
            .frame(width: w, height: h)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// One little green man: a head, two antennae and big black eyes.
struct Alien: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let green = Color(red: 0.42, green: 0.86, blue: 0.36)
            ZStack {
                ForEach([-1.0, 1.0], id: \.self) { side in
                    Capsule().fill(green).frame(width: w * 0.08, height: h * 0.32)
                        .rotationEffect(.degrees(side * 22)).offset(x: side * w * 0.2, y: -h * 0.36)
                    Circle().fill(green).frame(width: w * 0.16).offset(x: side * w * 0.27, y: -h * 0.5)
                }
                Ellipse().fill(green).frame(width: w * 0.9, height: h * 0.72).offset(y: h * 0.06)
                ForEach([-1.0, 1.0], id: \.self) { side in
                    Ellipse().fill(Color(white: 0.05)).frame(width: w * 0.26, height: h * 0.28).offset(x: side * w * 0.2, y: h * 0.02)
                }
            }
            .frame(width: w, height: h)
        }
    }
}

/// The Ufolio logo on its deep-space tile, as in the app icon: a deep violet sky with a faint
/// nebula, a few stars, a fine gloss along the top and a hairline edge lit from above, as an
/// iPhone app icon catches the light.
struct HushLogoTile: View {
    var size: CGFloat
    var eclipse: CGFloat = 1

    /// Stars: where (as a share of the tile from its centre), how big, how bright.
    private static let stars: [(x: CGFloat, y: CGFloat, r: CGFloat, a: Double)] = [
        (0.30, -0.32, 0.034, 0.95), (-0.33, -0.22, 0.024, 0.7), (0.36, 0.06, 0.018, 0.5), (-0.20, -0.38, 0.014, 0.45),
    ]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(red: 0.47, green: 0.29, blue: 0.86),
                                               Color(red: 0.24, green: 0.13, blue: 0.52),
                                               Color(red: 0.08, green: 0.06, blue: 0.24),
                                               Color(red: 0.03, green: 0.03, blue: 0.13)],
                                      startPoint: .topTrailing, endPoint: .bottomLeading))
            // A faint nebula behind the saucer.
            shape.fill(RadialGradient(colors: [Color(red: 0.85, green: 0.45, blue: 1).opacity(0.30), .clear],
                                      center: UnitPoint(x: 0.72, y: 0.22), startRadius: 0, endRadius: size * 0.6))
            if size >= 30 {
                ForEach(Self.stars.indices, id: \.self) { i in
                    let star = Self.stars[i]
                    Circle().fill(.white.opacity(star.a))
                        .frame(width: size * star.r, height: size * star.r)
                        .shadow(color: .white.opacity(star.a * 0.8), radius: size * star.r * 0.8)
                        .offset(x: size * star.x, y: size * star.y)
                }
                SaucerArt(beam: eclipse).padding(size * 0.02)
            } else {
                HushMark(eclipse: eclipse, showStars: false).padding(size * 0.14)   // tiny: the simple silhouette
            }
            // The gloss: light on the top of the glass, fading out before the middle.
            shape.fill(LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.04), .clear],
                                      startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.5)))
                .allowsHitTesting(false)
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.08), .white.opacity(0.16)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: max(0.5, size * 0.012))
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        // A close shadow for depth and a wide violet glow under it.
        .shadow(color: .black.opacity(0.28), radius: size * 0.03, y: size * 0.02)
        .shadow(color: Color(red: 0.35, green: 0.15, blue: 0.75).opacity(0.38), radius: size * 0.18, y: size * 0.07)
    }
}

/// "Ufolio" in goofy alien lettering: chunky rounded letters in alien green, each tilted and
/// bobbing at its own angle, with a soft glow. On a light background the green is deeper and the
/// glow a faint shadow, or the pale letters washed out into it.
struct AlienTitle: View {
    var text = "Ufolio"
    var size: CGFloat = 50
    @Environment(\.colorScheme) private var scheme

    /// Lit from the top: a pale highlight, the alien green, then a deeper green at the foot.
    private var colors: [Color] {
        scheme == .dark ? [Color(red: 0.86, green: 1.0, blue: 0.66), Color(red: 0.62, green: 0.98, blue: 0.42), Color(red: 0.22, green: 0.76, blue: 0.44)]
                        : [Color(red: 0.50, green: 0.86, blue: 0.32), Color(red: 0.30, green: 0.74, blue: 0.20), Color(red: 0.08, green: 0.54, blue: 0.28)]
    }

    var body: some View {
        HStack(spacing: size * 0.02) {
            ForEach(Array(text.enumerated()), id: \.offset) { i, letter in
                Text(String(letter))
                    .font(.system(size: size, weight: .black, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
                    .rotationEffect(.degrees([-8.0, 6, -5, 9, -7, 5][i % 6]))
                    .offset(y: CGFloat([2.0, -4, 3, -2, 4, -3][i % 6]) * size / 50)
                    .scaleEffect([1.0, 0.92, 1.06, 0.95, 1.04, 0.97][i % 6])
            }
        }
        // A close shade under the letters for depth, then a soft glow (a faint shadow in Day).
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: size * 0.02, y: size * 0.025)
        .shadow(color: scheme == .dark ? Color(red: 0.4, green: 1.0, blue: 0.5).opacity(0.38) : Color(red: 0.05, green: 0.35, blue: 0.15).opacity(0.14),
                radius: scheme == .dark ? size * 0.16 : size * 0.07, y: scheme == .dark ? 0 : size * 0.03)
        .accessibilityLabel(text)
    }
}


