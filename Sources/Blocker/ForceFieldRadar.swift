import SwiftUI

/// The top of the Force Field pop-up while it's guarding: a radar over the page. A sweep passes over a half-dome of
/// rings, and the companies stopped on this page sit on it as blips (the most-stopped highest), lighting up as the
/// sweep crosses them, with the page's count glowing under them. Still with Reduce Motion: no sweep, no pulse.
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
            Blip(name: c.name, count: c.count, ad: c.ads > c.count / 2, angle: Self.slots[i].angle, reach: Self.slots[i].reach)
        }
        ZStack(alignment: .bottom) {
            if Motion.reduced {
                RadarDrawing(blips: blips, sweep: nil, pulse: 0, dark: scheme == .dark)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    RadarDrawing(blips: blips, sweep: 180 - 180 * (t.truncatingRemainder(dividingBy: 3.6) / 3.6),
                                 pulse: t.truncatingRemainder(dividingBy: 1.8) / 1.8, dark: scheme == .dark)
                }
            }
            VStack(spacing: 1) {
                Text(page.count.formatted())
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(page.count)))
                    .animation(Motion.smooth, value: page.count)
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
        .overlay(alignment: .topLeading) { LiveBadge().padding(10) }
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

/// Under the radar: the page's ads, trackers and companies, each a small glass tile.
struct PageCounts: View {
    @ObservedObject var page: PageBlockCount
    @ObservedObject var blocked: PageBlockedDomains
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let companies = Set(blocked.entries.map { TrackerCompanies.names[$0.domain] ?? $0.domain }).count
        HStack(spacing: 8) {
            tile(page.ads, "Ads", .orange)
            tile(max(0, page.count - page.ads), "Trackers", scheme == .dark ? Color(red: 0.39, green: 0.82, blue: 1) : .blue)
            tile(companies, companies == 1 ? "Company" : "Companies", GuardPalette.violet)
        }
    }

    private func tile(_ n: Int, _ title: String, _ tint: Color) -> some View {
        VStack(spacing: 1) {
            Text(n.formatted())
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText(value: Double(n)))
                .animation(Motion.smooth, value: n)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .guardCard(radius: 12)
        .accessibilityElement(children: .combine)
    }
}

/// The last few addresses stopped on this page, newest first.
struct JustNowList: View {
    @ObservedObject var blocked: PageBlockedDomains

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("JUST NOW").font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
            if blocked.recent.isEmpty {
                Text("Nothing stopped yet. Each ad or tracker this page tries to load shows up here.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(blocked.recent) { item in
                    HStack(spacing: 8) {
                        Circle().fill(item.ad ? Color.orange : Color.blue).frame(width: 6, height: 6)
                        Text(item.host).font(.callout).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(item.ad ? "ad" : "tracker").font(.caption).foregroundStyle(.secondary)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .guardCard()
        .animation(Motion.smooth, value: blocked.recent)
    }
}

/// This site's four main settings as round buttons, Control Center's way: lit green when on. The rest are under
/// This Site. A change is for this site only, exactly as the switches there make it.
struct QuickSwitches: View {
    let host: String
    var isPrivate = false
    let onChange: () -> Void
    @ObservedObject private var store = ShieldSettings.shared

    private var now: Shields { store.effective(for: host, privately: isPrivate) }
    private var defaults: Shields { ShieldSettings.defaults }

    var body: some View {
        HStack(spacing: 8) {
            button("shield.lefthalf.filled", "Strict", "Strict blocking", now.blocking == .strict) {
                set(\.blocking, now.blocking == .strict ? .standard : .strict)
            }
            button("curlybraces", "Scripts", "Block other companies’ scripts", now.scripts != .allow) {
                set(\.scripts, now.scripts != .allow ? ScriptPolicy.allow : .blockThirdParty)
            }
            .disabled(now.scripts == .blockAll)
            button("touchid", "Fingerprint", "Fingerprint protection", now.fingerprinting != .off) {
                set(\.fingerprinting, now.fingerprinting != .off ? .off
                    : (defaults.fingerprinting == .off ? .standard : defaults.fingerprinting))
            }
            button("hand.raised.fill", "Cookies", "Block other companies’ cookies", now.cookies != .allowAll) {
                set(\.cookies, now.cookies != .allowAll ? .allowAll : .blockThirdParty)
            }
        }
    }

    private func button(_ symbol: String, _ title: String, _ help: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        QuickSwitch(symbol: symbol, title: title, on: on, action: action)
            .help(help)
            .accessibilityLabel(help)
            .accessibilityValue(on ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)
    }

    private func set<T: RawRepresentable & Equatable>(_ path: KeyPath<Shields, T>, _ value: T) where T.RawValue == String {
        let raw = value == defaults[keyPath: path] ? nil : value.rawValue
        store.update(host, privately: isPrivate) { o in
            switch path {
            case \Shields.blocking: o.blocking = raw
            case \Shields.scripts: o.scripts = raw
            case \Shields.fingerprinting: o.fingerprinting = raw
            case \Shields.cookies: o.cookies = raw
            default: break
            }
        }
        onChange()
    }
}

private struct QuickSwitch: View {
    let symbol: String
    let title: String
    let on: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(on ? Color.white : Color.primary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(on ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(Color.primary.opacity(0.12))))
                    .shadow(color: on ? Color.green.opacity(0.4) : .clear, radius: 6, y: 1)
                    .contentTransition(.symbolEffect(.replace))
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(on ? Color.green.opacity(0.14) : Color.clear))
            .modifier(PanelGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous), lit: hovering))
            .opacity(enabled ? 1 : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.pop)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .animation(Motion.smooth, value: on)
    }
}
