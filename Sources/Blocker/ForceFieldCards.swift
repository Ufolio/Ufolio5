import SwiftUI

enum GuardPalette {
    static let violet = Color(red: 0.55, green: 0.42, blue: 1.0)
}

/// At the top of the Force Field pop-up: the page's ads, trackers and companies, each a small glass tile.
struct PageCounts: View {
    @ObservedObject var page: PageBlockCount
    @ObservedObject var blocked: PageBlockedDomains
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let companies = Set(blocked.entries.map { TrackerCompanies.names[$0.domain] ?? $0.domain }).count
        // One strip, split by hairlines (three boxes side by side read as a kit of parts).
        HStack(spacing: 0) {
            tile(page.ads, page.ads == 1 ? "Ad" : "Ads", .orange)
            Divider().frame(height: 30)
            tile(max(0, page.count - page.ads), page.count - page.ads == 1 ? "Tracker" : "Trackers", scheme == .dark ? Color(red: 0.39, green: 0.82, blue: 1) : .blue)
            Divider().frame(height: 30)
            tile(companies, companies == 1 ? "Company" : "Companies", GuardPalette.violet)
        }
        .padding(.vertical, 10)
        .guardCard(radius: 12)
    }

    private func tile(_ n: Int, _ title: String, _ tint: Color) -> some View {
        VStack(spacing: 1) {
            Text(n.formatted())
                .font(.system(size: 18, weight: .semibold)).tracking(-0.3)
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText(value: Double(n)))
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The last few addresses stopped on this page, newest first.
struct JustNowList: View {
    @ObservedObject var blocked: PageBlockedDomains

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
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
        // Read once: each button worked out the site's settings again, several times over.
        let now = self.now
        HStack(spacing: 8) {
            button("shield.lefthalf.filled", "Strict", "Strict blocking", now.blocking == .strict) {
                // Off goes back to your default (as This site's switch does), not always to Standard.
                set(\.blocking, now.blocking == .strict ? (defaults.blocking == .strict ? .standard : defaults.blocking) : .strict)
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
                // On goes back to your default (Block All stayed weaker, at other companies' only).
                set(\.cookies, now.cookies != .allowAll ? .allowAll : (defaults.cookies == .allowAll ? .blockThirdParty : defaults.cookies))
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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    // On: a light disc with a dark symbol (dark with a light one in Light), as Control Centre's.
                    .foregroundStyle(on ? (scheme == .dark ? Color.black : Color.white) : Color.primary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(on ? Color.primary.opacity(0.92) : Color.primary.opacity(0.12)))
                    .contentTransition(.symbolEffect(.replace))
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(on ? Color.primary.opacity(0.07) : Color.clear))
            .modifier(PanelGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous), lit: hovering))
            .opacity(enabled ? 1 : 0.5)
            .animation(Motion.contentHover, value: on)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.press)
        .onHover { hovering = $0 }
    }
}
