import SwiftUI

/// At the foot of Force Field's card: a radar over the page. The companies stopped on this page sit on a half-dome
/// of rings as blips (the most-stopped highest), with the page's count under them. Still: the sweep is drawn where it
/// is, one wedge that never turns (Ufolio has no animations), so it reads as a radar without moving.
struct RadarCard: View {
    @ObservedObject var page: PageBlockCount
    @ObservedObject var blocked: PageBlockedDomains
    @Environment(\.colorScheme) private var scheme

    static let height: CGFloat = 206
    /// Where the blips go, rank by rank: degrees from the right, and how far out (a share of the radius). Spaced so no
    /// two names meet and none reach the count at the bottom.
    private static let slots: [(angle: Double, reach: Double)] = [(90, 0.84), (124, 0.6), (56, 0.6), (154, 0.8), (26, 0.8)]

    private var companies: [BlockedCompany] {
        BlockedCompany.rows(blocked.entries, allowed: []).filter { $0.count > 0 }.sorted { $0.count > $1.count }
    }

    var body: some View {
        let all = companies
        let shown = Array(all.prefix(Self.slots.count))
        let blips = shown.enumerated().map { i, c in
            // Ads when at least half are, as Blocked on This Page decides (one ad in two used to show as a tracker here).
            Blip(name: c.name, count: c.count, ad: c.ads * 2 >= c.count, angle: Self.slots[i].angle, reach: Self.slots[i].reach)
        }
        ZStack(alignment: .bottom) {
            // A still sweep, and the leader's ring part way out: drawn once, never moving.
            RadarDrawing(blips: blips, sweep: 128, pulse: 0.4, dark: scheme == .dark)
            VStack(spacing: 1) {
                Text(page.count.formatted())
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                                        .shadow(color: Color.green.opacity(scheme == .dark ? 0.55 : 0.25), radius: 12)
                Text(page.count == 0 ? "Watching this page" : "stopped on this page")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.bottom, 12)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(RadialGradient(colors: [Color.green.opacity(scheme == .dark ? 0.16 : 0.12), .clear],
                                   center: .bottom, startRadius: 0, endRadius: Self.height * 1.1))
        .guardCard(radius: 18)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if all.count > shown.count {
                Text("+\((all.count - shown.count).formatted()) more")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(12)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(all))
    }

    private func accessibilityText(_ all: [BlockedCompany]) -> String {
        let names = all.prefix(5).map { "\($0.name), \($0.count)" }.joined(separator: "; ")
        return "\(page.count) blocked on this page" + (names.isEmpty ? "" : ". \(names)")
    }
}

struct Blip: Equatable {
    let name: String
    let count: Int
    let ad: Bool
    let angle: Double
    let reach: Double
}

/// The rings, spokes, sweep and blips, drawn in one pass (cheap enough for every frame of the sweep).
private struct RadarDrawing: View {
    let blips: [Blip]
    /// Where the sweep is, in degrees from the right (180 to 0); nil: none (Reduce Motion).
    let sweep: Double?
    /// 0 to 1: the most-stopped company's pulse.
    let pulse: Double
    let dark: Bool

    private static let trail = 44.0

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width / 2, y: size.height)
            let radius = size.height - 14
            let green = Color.green
            func point(_ degrees: Double, _ r: CGFloat) -> CGPoint {
                let a = degrees * .pi / 180
                return CGPoint(x: centre.x + r * cos(a), y: centre.y - r * sin(a))
            }

            // Rings and spokes: faint, dashed, fading outwards.
            for (i, share) in [0.36, 0.68, 1.0].enumerated() {
                let r = radius * share
                let ring = Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2))
                context.stroke(ring, with: .color(green.opacity((dark ? 0.26 : 0.34) - Double(i) * 0.06)),
                               style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
            }
            for degrees in stride(from: 30.0, through: 150, by: 30) {
                var spoke = Path()
                spoke.move(to: centre)
                spoke.addLine(to: point(degrees, radius * 1.1))
                context.stroke(spoke, with: .color(green.opacity(dark ? 0.08 : 0.12)), lineWidth: 1)
            }

            // The sweep: a bright leading edge and a trail fading behind it.
            if let sweep {
                let slices = 22
                for i in 0..<slices {
                    let from = sweep + Self.trail * Double(i) / Double(slices)
                    let to = sweep + Self.trail * Double(i + 1) / Double(slices)
                    var wedge = Path()
                    wedge.move(to: centre)
                    wedge.addLine(to: point(from, radius * 1.2))
                    wedge.addLine(to: point(to, radius * 1.2))
                    wedge.closeSubpath()
                    context.fill(wedge, with: .color(green.opacity((dark ? 0.22 : 0.16) * (1 - Double(i) / Double(slices)))))
                }
                var edge = Path()
                edge.move(to: centre)
                edge.addLine(to: point(sweep, radius * 1.2))
                context.stroke(edge, with: .color(green.opacity(dark ? 0.55 : 0.45)), lineWidth: 1.2)
            }

            // The blips, each lit as the sweep crosses it, with its name and count beside it.
            let peak = Double(max(1, blips.first?.count ?? 1))
            for (rank, blip) in blips.enumerated() {
                let at = point(blip.angle, radius * blip.reach)
                let colour = blip.ad ? Color.orange : (dark ? Color(red: 0.39, green: 0.82, blue: 1) : Color.blue)
                let dot = 5 + 4 * Double(blip.count) / peak
                var lit = 0.0
                if let sweep {
                    let behind = blip.angle - sweep
                    if behind >= 0, behind < Self.trail { lit = 1 - behind / Self.trail }
                }
                if lit > 0 {
                    let glow = dot + 8 * lit
                    context.fill(Path(ellipseIn: CGRect(x: at.x - glow / 2, y: at.y - glow / 2, width: glow, height: glow)),
                                 with: .color(colour.opacity(0.35 * lit)))
                }
                if rank == 0, sweep != nil {
                    let ring = dot * (1 + 1.6 * pulse)
                    context.stroke(Path(ellipseIn: CGRect(x: at.x - ring / 2, y: at.y - ring / 2, width: ring, height: ring)),
                                   with: .color(colour.opacity(0.6 * (1 - pulse))), lineWidth: 1.2)
                }
                context.fill(Path(ellipseIn: CGRect(x: at.x - dot / 2, y: at.y - dot / 2, width: dot, height: dot)),
                             with: .color(colour.opacity(0.8 + 0.2 * lit)))

                let name = blip.name.count > 16 ? String(blip.name.prefix(15)) + "…" : blip.name
                let label = context.resolve(Text("\(name) · \(blip.count.formatted())")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.75 + 0.25 * lit)))
                let width = label.measure(in: size).width
                // Away from the middle, unless that would run off the card.
                var leading = blip.angle > 90
                if leading, at.x - dot - width < 8 { leading = false }
                if !leading, at.x + dot + width > size.width - 8 { leading = true }
                if blip.angle == 90 { leading = false }
                let x = leading ? at.x - dot / 2 - 5 : at.x + dot / 2 + 5
                context.draw(label, at: CGPoint(x: x, y: at.y), anchor: leading ? .trailing : .leading)
            }
        }
        .accessibilityHidden(true)
    }
}
