import SwiftUI

/// The Vault's door: a round, bolted steel door in a dark agency hallway, its wheel behind the
/// login panel, the Bureau's seal above it and the encryption stamped in its corner. Drawn, not an
/// image, so it's sharp at any size; and still (nothing moves unless the door is opening), so it
/// costs the graphics nothing while you look at it.
struct VaultDoorArt: View {
    /// The wheel's turn, in degrees (it spins as the door unlocks).
    var wheel: Double = 0
    /// The status light: green when open, amber while working, red after a wrong try.
    var light: VaultLight = .idle

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let d = side * 0.92
            ZStack {
                // The frame set in the wall.
                Circle()
                    .fill(LinearGradient(colors: [Color(white: 0.30), Color(white: 0.10)], startPoint: .top, endPoint: .bottom))
                    .frame(width: d * 1.06, height: d * 1.06)
                    .shadow(color: .black.opacity(0.8), radius: d * 0.04, y: d * 0.02)
                Circle()
                    .strokeBorder(Color.black.opacity(0.6), lineWidth: d * 0.012)
                    .frame(width: d * 1.0, height: d * 1.0)
                // The door.
                Circle()
                    .fill(RadialGradient(colors: [Color(white: 0.36), Color(white: 0.20), Color(white: 0.13)],
                                         center: UnitPoint(x: 0.4, y: 0.3), startRadius: 0, endRadius: d * 0.62))
                    .frame(width: d * 0.97, height: d * 0.97)
                // Machined rings.
                ForEach([0.90, 0.80, 0.62], id: \.self) { r in
                    Circle()
                        .stroke(LinearGradient(colors: [.white.opacity(0.22), .black.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: d * 0.006)
                        .frame(width: d * r, height: d * r)
                }
                // Bolts round the edge.
                ForEach(0..<16, id: \.self) { i in
                    Bolt(size: d * 0.034)
                        .offset(y: -d * 0.445)
                        .rotationEffect(.degrees(Double(i) * 22.5))
                }
                // The wheel, behind the panel.
                VaultWheel(size: d * 0.72)
                    .rotationEffect(.degrees(wheel))
                // The Bureau's seal, above the panel.
                BureauSeal(size: d * 0.13, light: light)
                    .offset(y: -d * 0.335)
                Text("CLASSIFIED · LEVEL 5 CLEARANCE")
                    .font(.system(size: max(7, d * 0.018), weight: .heavy, design: .monospaced))
                    .tracking(d * 0.004)
                    .foregroundStyle(Color(red: 0.85, green: 0.25, blue: 0.2).opacity(0.85))
                    .offset(y: d * 0.355)
                Text("UFOLIO BUREAU OF UNIDENTIFIED FILES")
                    .font(.system(size: max(6.5, d * 0.015), weight: .semibold, design: .monospaced))
                    .tracking(d * 0.003)
                    .foregroundStyle(Color.white.opacity(0.35))
                    .offset(y: d * 0.385)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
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

private struct Bolt: View {
    let size: CGFloat
    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [Color(white: 0.85), Color(white: 0.45), Color(white: 0.2)],
                                 center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.6))
            .frame(width: size, height: size)
            .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.6), radius: size * 0.12, y: size * 0.08)
    }
}

/// The door's wheel: a hub and three spokes with grips.
private struct VaultWheel: View {
    let size: CGFloat
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                ZStack {
                    Capsule()
                        .fill(LinearGradient(colors: [Color(white: 0.72), Color(white: 0.34)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: size * 0.05, height: size * 0.5)
                        .offset(y: -size * 0.25)
                    Capsule()
                        .fill(LinearGradient(colors: [Color(white: 0.9), Color(white: 0.45)], startPoint: .top, endPoint: .bottom))
                        .frame(width: size * 0.15, height: size * 0.07)
                        .offset(y: -size * 0.5)
                        .shadow(color: .black.opacity(0.6), radius: 3, y: 2)
                }
                .rotationEffect(.degrees(Double(i) * 120))
            }
            Circle()
                .fill(RadialGradient(colors: [Color(white: 0.8), Color(white: 0.35)], center: UnitPoint(x: 0.4, y: 0.35),
                                     startRadius: 0, endRadius: size * 0.14))
                .frame(width: size * 0.2, height: size * 0.2)
                .shadow(color: .black.opacity(0.6), radius: 4, y: 2)
        }
        .frame(width: size, height: size)
    }
}

/// The Bureau's seal: a visitor's head in a ring, its eyes the door's status light.
private struct BureauSeal: View {
    let size: CGFloat
    let light: VaultLight

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.75))
            Circle()
                .strokeBorder(LinearGradient(colors: [Color(white: 0.85), Color(white: 0.35)], startPoint: .top, endPoint: .bottom),
                              lineWidth: size * 0.06)
            // The head: wide at the top, narrow at the chin.
            AlienHead()
                .fill(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.28)], startPoint: .top, endPoint: .bottom))
                .frame(width: size * 0.5, height: size * 0.62)
                .offset(y: size * 0.02)
            HStack(spacing: size * 0.07) {
                Eye(mirrored: false).fill(light.color)
                Eye(mirrored: true).fill(light.color)
            }
            .frame(width: size * 0.36, height: size * 0.14)
            .offset(y: -size * 0.01)
            .shadow(color: light.color.opacity(0.9), radius: size * 0.08)
        }
        .frame(width: size, height: size)
        .animation(.easeInOut(duration: 0.25), value: light)
    }

    private struct AlienHead: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.midX, y: r.maxY))
            p.addCurve(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.38),
                       control1: CGPoint(x: r.minX + r.width * 0.28, y: r.maxY),
                       control2: CGPoint(x: r.minX, y: r.minY + r.height * 0.7))
            p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.38),
                       control1: CGPoint(x: r.minX, y: r.minY - r.height * 0.08),
                       control2: CGPoint(x: r.maxX, y: r.minY - r.height * 0.08))
            p.addCurve(to: CGPoint(x: r.midX, y: r.maxY),
                       control1: CGPoint(x: r.maxX, y: r.minY + r.height * 0.7),
                       control2: CGPoint(x: r.maxX - r.width * 0.28, y: r.maxY))
            return p
        }
    }

    /// An almond eye, slanting up towards the outside.
    private struct Eye: Shape {
        let mirrored: Bool
        func path(in r: CGRect) -> Path {
            var p = Path(ellipseIn: CGRect(x: 0, y: r.height * 0.15, width: r.width, height: r.height * 0.7))
            p = p.applying(CGAffineTransform(translationX: -r.width / 2, y: -r.height / 2)
                .concatenating(CGAffineTransform(rotationAngle: mirrored ? -0.42 : 0.42))
                .concatenating(CGAffineTransform(translationX: r.midX, y: r.midY)))
            return p
        }
    }
}

/// The agency hallway behind the door: near-black, a few faint stars through a slit window, a
/// soft light from above. Drawn once.
struct VaultHallway: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(Gradient(colors: [Color(white: 0.09), Color(white: 0.02)]),
                                               startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.fill(Path(ellipseIn: CGRect(x: size.width * 0.15, y: -size.height * 0.35, width: size.width * 0.7, height: size.height * 0.7)),
                         with: .radialGradient(Gradient(colors: [Color.white.opacity(0.07), .clear]),
                                               center: CGPoint(x: size.width / 2, y: 0), startRadius: 0, endRadius: size.width * 0.45))
            // A few stars, always in the same places.
            var seed: UInt64 = 0x5EED_F11E
            for _ in 0..<70 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let x = CGFloat((seed >> 33) % 10_000) / 10_000 * size.width
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let y = CGFloat((seed >> 33) % 10_000) / 10_000 * size.height
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let s = 0.6 + CGFloat((seed >> 33) % 100) / 100 * 1.2
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: s, height: s)), with: .color(.white.opacity(0.18 + Double(s) * 0.12)))
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
