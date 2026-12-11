import SwiftUI

/// What the shield button shows: the Force Field scene, this page's count, the switch for this
/// site, and this site's own settings.
struct ForceFieldPanel: View {
    let host: String?
    @ObservedObject var page: PageBlockCount
    let onToggle: (Bool) -> Void
    var onSiteChange: () -> Void = {}
    @State private var shieldsUp: Bool
    @Environment(\.colorScheme) private var scheme

    init(host: String?, page: PageBlockCount, onToggle: @escaping (Bool) -> Void, onSiteChange: @escaping () -> Void = {}) {
        self.host = host
        self.page = page
        self.onToggle = onToggle
        self.onSiteChange = onSiteChange
        _shieldsUp = State(initialValue: !(host.map(ContentBlocker.shared.isShieldsDown) ?? false))
    }

    var body: some View {
        VStack(spacing: 12) {
            GuardIllustration(on: shieldsUp, blocked: page.count)
                .frame(height: 170)
                .background {
                    let haze = scheme == .dark ? GuardPalette.night : Color(red: 0.42, green: 0.38, blue: 0.70)
                    let depth = scheme == .dark ? (0.92, 0.6) : (0.62, 0.30)
                    ZStack {
                        EllipticalGradient(stops: [.init(color: haze.opacity(depth.0), location: 0),
                                                   .init(color: haze.opacity(depth.1), location: 0.45),
                                                   .init(color: haze.opacity(0), location: 1)],
                                           center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                        EllipticalGradient(colors: [GuardPalette.violet.opacity(shieldsUp ? 0.22 : 0.06), .clear],
                                           center: .init(x: 0.5, y: 0.38), startRadiusFraction: 0, endRadiusFraction: 0.42)
                    }
                    .padding(.horizontal, -20).padding(.vertical, -20)
                    .allowsHitTesting(false)
                }
                .accessibilityLabel(shieldsUp ? "Force Field on" : "Force Field off")

            VStack(spacing: 2) {
                Text(shieldsUp ? page.count.formatted() : "Off")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(shieldsUp ? (page.count == 1 ? "ad or tracker blocked on this page" : "ads and trackers blocked on this page")
                               : "Blocking is off for this site")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let host {
                Toggle(isOn: $shieldsUp) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Force Field")
                        Text(Domains.site(host)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .onChange(of: shieldsUp) { _, up in onToggle(up) }
                .padding(.horizontal, 4)
                if shieldsUp {
                    SiteSwitches(host: host, onChange: onSiteChange)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .padding(16)
        .frame(width: 320)
        .animation(.smooth(duration: 0.26), value: shieldsUp)
    }
}

/// A tab's blocked count for the page it shows, gathered and shown at most four times a second.
@MainActor
final class PageBlockCount: ObservableObject {
    @Published private(set) var count = 0
    private var pending = 0
    private var flushScheduled = false

    func reset() { pending = 0; if count != 0 { count = 0 } }

    /// Returns the running total, counting the one just noted.
    @discardableResult
    func note() -> Int {
        pending += 1
        if !flushScheduled {
            flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                self.flushScheduled = false
                self.count += self.pending
                self.pending = 0
            }
        }
        return count + pending
    }
}

/// This site's own settings, each a switch: changing one keeps it for this site only (switching it
/// back to match Settings forgets the change, so the site follows Settings again).
struct SiteSwitches: View {
    let host: String
    let onChange: () -> Void
    @ObservedObject private var store = ShieldSettings.shared

    private var now: Shields { store.effective(for: host) }
    private var defaults: Shields { ShieldSettings.defaults }
    private var site: String { Domains.site(host) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On \(site)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                row("Strict blocking", "Also social widgets and tracking pings", binding(\.blocking, on: .strict, off: .standard) { $0 == .strict })
                Divider().padding(.leading, 12)
                row("Block other companies’ scripts", nil, scriptsFromOthers)
                    .disabled(now.scripts == .blockAll)
                Divider().padding(.leading, 12)
                row("Turn off JavaScript", "Fast and private; many sites won’t work", javaScriptOff)
                Divider().padding(.leading, 12)
                row("Fingerprint protection", nil,
                    binding(\.fingerprinting, on: defaults.fingerprinting == .off ? .standard : defaults.fingerprinting, off: .off) { $0 != .off })
                Divider().padding(.leading, 12)
                row("Block other companies’ cookies", nil,
                    binding(\.cookies, on: .blockThirdParty, off: .allowAll) { $0 != .allowAll })
                Divider().padding(.leading, 12)
                row("Forget when closed", "Signs you out once its last tab closes", forget)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if !store.overrides(for: host).isEmpty {
                Button("Use Settings for This Site") { store.reset(host); onChange() }
                    .buttonStyle(.link)
                    .font(.callout)
                    .padding(.leading, 4)
            }
        }
    }

    private func row(_ title: String, _ detail: String?, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    /// A switch for one setting: on and off mean these values; matching Settings clears the change.
    private func binding<T: RawRepresentable & Equatable>(_ path: KeyPath<Shields, T>, on: T, off: T,
                                                          isOn: @escaping (T) -> Bool) -> Binding<Bool> where T.RawValue == String {
        Binding(get: { isOn(now[keyPath: path]) }, set: { value in set(path, value ? on : off) })
    }

    private func set<T: RawRepresentable & Equatable>(_ path: KeyPath<Shields, T>, _ value: T) where T.RawValue == String {
        let raw = value == defaults[keyPath: path] ? nil : value.rawValue
        store.update(host) { o in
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

    private var scriptsFromOthers: Binding<Bool> {
        Binding(get: { now.scripts != .allow }, set: { set(\.scripts, $0 ? ScriptPolicy.blockThirdParty : .allow) })
    }
    private var javaScriptOff: Binding<Bool> {
        Binding(get: { now.scripts == .blockAll },
                set: { set(\.scripts, $0 ? ScriptPolicy.blockAll : (defaults.scripts == .blockAll ? .allow : defaults.scripts)) })
    }
    private var forget: Binding<Bool> {
        Binding(get: { now.forgetOnClose }, set: { value in
            store.update(host) { $0.forgetOnClose = value == defaults.forgetOnClose ? nil : (value ? "on" : "off") }
            onChange()
        })
    }
}
