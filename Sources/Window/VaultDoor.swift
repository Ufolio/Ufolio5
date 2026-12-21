import SwiftUI

/// The Vault's door: a round dial with the app icon's saucer on it, embossed as on the start page's wallpaper and at
/// the head of Force Field's slide-out, in a thin ring of light that says how it's going. Still while you look at it;
/// it turns only as it unlocks.
struct VaultDoorArt: View {
    /// The dial's turn, in degrees.
    var wheel: Double = 0
    /// The ring: green while shut or open, amber while working, red after a wrong try.
    var light: VaultLight = .idle
    /// The dial's side.
    var size: CGFloat = 150

    var body: some View {
        let ring = size + 18
        ZStack {
            // The slide-outs' halo, brighter once it's open.
            Circle()
                .fill(SlideOut.aurora)
                .frame(width: size * 1.2, height: size * 1.2)
                .blur(radius: size * 0.26)
                .opacity(light == .open ? 0.5 : 0.2)
            Circle()
                .stroke(Color.white.opacity(0.08), lineWidth: 2.5)
                .frame(width: ring, height: ring)
            // Working: part of the way round, as a sign it's under way (it doesn't spin: nothing here runs by itself).
            Circle()
                .trim(from: 0, to: light == .working ? 0.62 : 1)
                .stroke(light.color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: ring, height: ring)
                .shadow(color: light.color.opacity(0.75), radius: 4)
            // The dial, raised: lit along its top edge, in shadow below.
            Circle()
                .fill(RadialGradient(colors: [Color(white: 0.23), Color(white: 0.07)], center: UnitPoint(x: 0.4, y: 0.3),
                                     startRadius: 0, endRadius: size * 0.62))
                .overlay(Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.02)],
                                                              startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: .black.opacity(0.8), radius: 4, y: 3)
                .frame(width: size, height: size)
            Circle()
                .stroke(Color.black.opacity(0.55), lineWidth: 1)
                .frame(width: size * 0.88, height: size * 0.88)
            ZStack {
                ForEach(0..<24, id: \.self) { i in
                    Capsule()
                        .fill(Color.black.opacity(0.5))
                        .frame(width: 1.6, height: size * 0.06)
                        .offset(y: -size * 0.47)
                        .rotationEffect(.degrees(Double(i) * 15))
                }
                // Lit silver once it's open, as Force Field's is when it's on.
                if let picture = light == .open ? EmbossedSaucer.darkLit : EmbossedSaucer.dark {
                    Image(decorative: picture, scale: 1).resizable().interpolation(.high)
                        .frame(width: size * 0.8, height: size * 0.8)
                }
            }
            .rotationEffect(.degrees(wheel))
        }
        .frame(width: ring, height: ring)
        .animation(Motion.contentSmooth, value: light)
        .accessibilityHidden(true)
    }
}

enum VaultLight { case idle, working, open, wrong
    var color: Color {
        switch self {
        case .idle: Color(red: 0.25, green: 1.0, blue: 0.55)
        case .working: Color(red: 1.0, green: 0.75, blue: 0.2)
        case .open: Color(red: 0.25, green: 1.0, blue: 0.55)
        case .wrong: Color(red: 1.0, green: 0.3, blue: 0.25)
        }
    }
}

/// Behind the door and everything inside: the start page's wallpaper, so The Vault is plainly Ufolio's.
struct VaultHallway: View {
    var body: some View {
        UfolioWallpaper(middle: false)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}
