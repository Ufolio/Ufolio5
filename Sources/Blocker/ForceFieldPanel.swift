import AppKit
import SwiftUI

/// What the shield button shows, laid out like a dashboard: the site and its switch, the Force
/// Field scene, three readings, the last 24 hours, this site's own settings, then the totals.
struct ForceFieldPanel: View {
    let host: String?
    var icon: NSImage? = nil
    @ObservedObject var page: PageBlockCount
    let onToggle: (Bool) -> Void
    /// Opened from a private window: what you change here lasts until Ufolio quits, never saved.
    var isPrivate = false
    var onSiteChange: () -> Void = {}
    /// The gear: Settings › Force Field (opened by the window; Settings isn't part of the blocker).
    var onSettings: () -> Void = {}
    /// Hide an Element and Shred, done by the window (they reach into its pages).
    var tools = SiteTools()
    /// Lowering for this visit and reporting a broken site (see `visiting`).
    var visit = VisitControls()
    @State private var shieldsUp: Bool
    /// Lowered or raised here, ahead of the window's next look at the tab.
    @State private var loweredChoice: Bool?
    @State private var showSite = false
    /// Broken-site reports sent from here: each one sends the saucer off with it.
    @State private var reportsSent = 0
    @ObservedObject private var stats = BlockStats.shared
    @ObservedObject private var siteShields = ShieldSettings.shared

    init(host: String?, icon: NSImage? = nil, page: PageBlockCount, isPrivate: Bool = false, onToggle: @escaping (Bool) -> Void,
         onSiteChange: @escaping () -> Void = {}, onSettings: @escaping () -> Void = {}, tools: SiteTools = SiteTools()) {
        self.onSettings = onSettings
        self.tools = tools
        self.host = host
        self.icon = icon
        self.page = page
        self.onToggle = onToggle
        self.isPrivate = isPrivate
        self.onSiteChange = onSiteChange
        _shieldsUp = State(initialValue: !(host.map { ContentBlocker.shared.isShieldsDown($0, privately: isPrivate) } ?? false))
    }

    private var everywhereOff: Bool { !Prefs.bool(Prefs.adBlockEnabled) && !Prefs.bool(Prefs.trackerBlockEnabled) }
    private var lowered: Bool { loweredChoice ?? visit.lowered }
    /// Force Field is working on this page: on for the site, and not lowered for this visit.
    private var guarding: Bool { shieldsUp && !lowered }

    var body: some View {
        VStack(spacing: 10) {
            siteRow
            hero
            if guarding { tiles }
            dayChart
            if let host { BlockedHereDisclosure(host: host, page: page.blocked, isPrivate: isPrivate, onChange: onSiteChange) }
            if host != nil { siteDisclosure }
            footer
        }
        .padding(14)
        .frame(width: 372)
        .animation(Motion.smooth, value: shieldsUp)
        .animation(Motion.smooth, value: showSite)
        .animation(Motion.smooth, value: lowered)
        .onAppear { stats.rollHours() }
    }

    // MARK: The site and its switch

    private var siteRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Group {
                    if let icon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 22, height: 22) }
                    else { Image(systemName: host == nil ? "safari" : "globe").font(.system(size: 17)).foregroundStyle(.secondary) }
                }
                .frame(width: 36, height: 36)
                .modifier(PanelGlass(shape: RoundedRectangle(cornerRadius: 10, style: .continuous), lit: true))
                VStack(alignment: .leading, spacing: 1) {
                    Text(host.map(Domains.site) ?? "Start Page").font(.headline).lineLimit(1)
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if host != nil {
                    Toggle("", isOn: $shieldsUp)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .onChange(of: shieldsUp) { _, up in onToggle(up) }
                        .accessibilityLabel("Force Field on this site")
                        .help("Turn Force Field off if this site doesn’t work properly")
                }
            }
            if host != nil, shieldsUp, !everywhereOff {
                LowerForVisitButton(lowered: lowered) {
                    let lower = !lowered
                    withAnimation(Motion.smooth) { loweredChoice = lower }
                    visit.setLowered(lower)
                }
                .padding(.leading, 46)   // under the site's name
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .guardCard(radius: 16)
    }

    private var status: String {
        if everywhereOff { return "Blocking is off everywhere" }
        if shieldsUp && lowered { return "Lowered until you leave" }
        return shieldsUp ? "Protected" : "Off for this site"
    }

    // MARK: The scene

    /// The saucer straight on the pop-up's frosted glass (no sky of its own), with how things
    /// stand on a frosted pill.
    private var hero: some View {
        GuardIllustration(on: guarding, reportsSent: reportsSent)
            .frame(height: 176)
            .padding(.top, 4)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { statusPill.padding(.bottom, 10) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(guarding ? "Force Field on" : lowered && shieldsUp ? "Force Field lowered for this visit" : "Force Field off")
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle().fill(guarding ? Color(red: 0.42, green: 0.86, blue: 0.36) : Color.orange)
                .frame(width: 7, height: 7)
                .shadow(color: guarding ? .green.opacity(0.8) : .clear, radius: 3)
            Text(guarding ? "Force Field Active" : shieldsUp ? "Force Field Lowered for This Visit" : "Force Field Off for This Site")
                .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 13)
        .frame(height: 26)
        .modifier(PanelGlass(shape: Capsule(), lit: true))
        .contentTransition(.opacity)
    }

    // MARK: Readings

    /// "0 KB", not "Zero KB" (the formatter's word for nothing).
    private static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    /// The start of an hour as this Mac writes times: "21:00", or "9 pm".
    private static func hour(_ date: Date) -> String {
        let start = Calendar.current.dateInterval(of: .hour, for: date)?.start ?? date
        let twelveHour = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") ?? false
        return twelveHour ? start.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated)))
                          : start.formatted(date: .omitted, time: .shortened)
    }

    private var tiles: some View {
        // About 20 KB per blocked ad or tracker, over today (one page's alone was usually nothing).
        let saved = Double(stats.today) * 20_000
        return HStack(spacing: 8) {
            StatTile(title: "This page", badge: "Live", value: page.count.formatted(),
                     detail: "\(counted(page.ads, "ad")) · \(counted(page.trackers, "tracker"))")
            StatTile(title: "Today", symbol: "calendar", value: stats.today.formatted(), sparkline: Array(stats.hourly.suffix(12)))
            StatTile(title: "Saved", symbol: "arrow.down.circle.fill", value: Self.bytes.string(fromByteCount: Int64(saved)),
                     meter: min(1, saved / 20_000_000))
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var dayChart: some View {
        let hours = stats.hourly
        let peak = max(1, hours.max() ?? 1)
        let total = hours.reduce(0, +)
        let start = Calendar.current.date(byAdding: .hour, value: -23, to: Date()) ?? Date()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Last 24 hours").font(.headline)
                Spacer()
                Text("\(total.formatted()) blocked").font(.subheadline.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(hours.indices, id: \.self) { i in
                    UnevenRoundedRectangle(topLeadingRadius: 2.5, topTrailingRadius: 2.5, style: .continuous)
                        .fill(i >= 21 ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(Color.primary.opacity(0.18)))
                        .frame(height: max(3, 54 * CGFloat(hours[i]) / CGFloat(peak)))
                        .frame(maxWidth: .infinity)
                        .help("\(hours[i]) blocked")
                }
            }
            .frame(height: 54, alignment: .bottom)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 0.5) }   // the baseline
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(total) blocked in the last 24 hours")
            HStack {
                // "Yesterday, 21:00" or "Yesterday, 9 pm", as the Mac tells the time (a bare "21" read as a date).
                Text(Calendar.current.isDateInToday(start) ? Self.hour(start) : "Yesterday, \(Self.hour(start))")
                Spacer()
                Text("Now")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .guardCard()
    }

    // MARK: This site

    private var siteDisclosure: some View {
        VStack(spacing: 8) {
            Button { showSite.toggle() } label: {
                HStack(spacing: 10) {
                    SymbolTile(symbol: "slider.horizontal.3", tint: GuardPalette.violet)
                    Text("This site").font(.headline)
                    Spacer()
                    if let host, !siteShields.overrides(for: host, privately: isPrivate).isEmpty {
                        Text("Custom").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showSite ? 90 : 0))
                }
                .padding(.horizontal, 10)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .guardCard()
            .accessibilityHint(showSite ? "Hides this site’s settings" : "Shows this site’s settings")
            if showSite, let host {
                if shieldsUp {
                    SiteSwitches(host: host, isPrivate: isPrivate, onChange: onSiteChange)
                    SiteToolsRow(host: host, tools: tools, onChange: onSiteChange)
                } else {
                    Text("Turn Force Field back on to change this site’s settings.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                }
            }
        }
    }

    // MARK: Totals

    private var footer: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(stats.total.formatted()) blocked in total").font(.subheadline.weight(.semibold)).monospacedDigit()
                Text("\(stats.week.formatted()) this week").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            if host != nil, let page = visit.pageURL {
                PanelIconButton(symbol: "exclamationmark.bubble", help: "Report a Broken Site") {
                    // The saucer carries it off first, and the browser opens as it gets home: opened
                    // straight away, the browser comes to the front, this pop-up closes and the
                    // flight is never seen.
                    guard BrokenSiteReport.url(for: page, version: BrokenSiteReport.appVersion) != nil else { NSSound.beep(); return }
                    reportsSent += 1
                    let landing = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.9 : 1.35
                    DispatchQueue.main.asyncAfter(deadline: .now() + landing) {
                        if BrokenSiteReport.open(page) { BrokenSiteReport.announceOpened() } else { NSSound.beep() }
                    }
                }
            }
            PanelIconButton(symbol: "gearshape.fill", help: "Force Field Settings", action: onSettings)
        }
        .padding(.horizontal, 4)
    }

    private func counted(_ n: Int, _ word: String) -> String { "\(n.formatted()) \(word)\(n == 1 ? "" : "s")" }
}

/// A reading: a title, a big number, and a detail, sparkline or meter.
private struct StatTile: View {
    let title: String
    var badge: String? = nil
    var symbol: String? = nil
    let value: String
    var detail: String? = nil
    var sparkline: [Int]? = nil
    var meter: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if let badge { LiveDot(label: badge) }
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.green) }
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(value)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            if let sparkline {
                let peak = max(1, sparkline.max() ?? 1)
                HStack(alignment: .bottom, spacing: 1.5) {
                    ForEach(sparkline.indices, id: \.self) { i in
                        Capsule().fill(i == sparkline.count - 1 ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(Color.primary.opacity(0.2)))
                            .frame(width: 2.5, height: max(2, 12 * CGFloat(sparkline[i]) / CGFloat(peak)))
                    }
                }
                .frame(height: 12, alignment: .bottom)
            } else if let meter {
                Capsule().fill(Color.primary.opacity(0.1)).frame(height: 4)
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in Capsule().fill(Color.green.gradient).frame(width: max(4, geo.size.width * meter)) }
                    }
                    .padding(.vertical, 4)
            } else if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        .guardCard()
        .accessibilityElement(children: .combine)
    }
}

/// A green dot that breathes while a count is live (steady with Reduce Motion).
private struct LiveDot: View {
    let label: String
    @State private var on = false

    var body: some View {
        // Starts breathing once its pop-up has opened, not during the opening (see PopoverSettle).
        WhenSettled { settled, _ in
            Circle().fill(Color.green)
                .frame(width: 7, height: 7)
                .opacity(on ? 1 : 0.35)
                .help(label)
                .accessibilityLabel(label)
                .onChange(of: settled, initial: true) { _, settled in
                    guard !Motion.reduced else { on = true; return }
                    guard settled else {
                        // Still, at its first frame (dim), until the pop-up is open again.
                        var still = Transaction(); still.disablesAnimations = true
                        withTransaction(still) { on = false }
                        return
                    }
                    withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { on = true }
                }
        }
    }
}

extension View {
    /// The panel's groups (Force Field's and Sync's): flat frosted glass, never Liquid Glass.
    func guardCard(radius: CGFloat = 14) -> some View { modifier(PanelGlass(shape: RoundedRectangle(cornerRadius: radius, style: .continuous))) }
}

/// Flat frosted glass in a pop-up: a pale wash over the pop-up's own frost, and a hairline lit
/// from above (brighter along the top edge, as light catches glass). `lit` is a touch brighter.
struct PanelGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var lit = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .background(shape.fill(dark ? Color.white.opacity(lit ? 0.12 : 0.055) : Color.white.opacity(lit ? 0.85 : 0.55)))
            .overlay(shape.strokeBorder(LinearGradient(colors: dark ? [.white.opacity(0.16), .white.opacity(0.05)]
                                                                    : [.black.opacity(0.06), .black.opacity(0.10)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
    }
}

/// A button of flat frosted glass, as the rest of Ufolio's: `prominent` for the one to go on
/// (bolder and a little brighter), `destructive` in red for one that clears something.
struct PanelButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false
    var height: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View { Frosted(configuration: configuration, style: self) }

    private struct Frosted: View {
        let configuration: Configuration
        let style: PanelButtonStyle
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.height * 0.3, style: .continuous)
            configuration.label
                .font(.system(size: style.height >= 34 ? 13 : 12, weight: style.prominent ? .semibold : .medium))
                .foregroundStyle(style.destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
                .padding(.horizontal, 12)
                .frame(height: style.height)
                .modifier(PanelGlass(shape: shape, lit: style.prominent || (hovering && enabled)))
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.5)
                .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.97 : 1)
                .animation(Motion.hover, value: configuration.isPressed)
                .animation(Motion.hover, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// A small round button of frosted glass, for a symbol alone (Settings, Sync Now).
struct PanelIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)   // the HIG's smallest pointer target
                .modifier(PanelGlass(shape: Circle(), lit: hovering))
                .contentShape(Circle())
        }
        .buttonStyle(.pop)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A symbol on a small coloured tile, as System Settings marks its rows: a soft top-lit gradient
/// with a fine highlight along the top edge.
struct SymbolTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 26

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(shape.fill(LinearGradient(colors: [tint.mix(with: .white, by: 0.18), tint], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                                        lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// A tab's blocked count for the page it shows, gathered and shown at most four times a second.
@MainActor
final class PageBlockCount: ObservableObject {
    @Published private(set) var count = 0
    @Published private(set) var ads = 0
    private(set) var trackers = 0
    private var pending = 0, pendingAds = 0
    private var flushScheduled = false
    /// Which companies, for Blocked on This Page (forgotten with the count).
    let blocked = PageBlockedDomains()

    func reset() { pending = 0; pendingAds = 0; trackers = 0; if count != 0 { count = 0 }; if ads != 0 { ads = 0 }; blocked.reset() }

    /// Returns the running total, counting the one just noted.
    @discardableResult
    func note(ad: Bool = false) -> Int {
        pending += 1
        if ad { pendingAds += 1 }
        if !flushScheduled {
            flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                self.flushScheduled = false
                self.trackers += self.pending - self.pendingAds
                if self.pendingAds > 0 { self.ads += self.pendingAds }
                self.count += self.pending
                self.pending = 0
                self.pendingAds = 0
            }
        }
        return count + pending
    }
}

/// This site's own settings, each a switch: changing one keeps it for this site only (switching it
/// back to match Settings forgets the change, so the site follows Settings again).
struct SiteSwitches: View {
    let host: String
    var isPrivate = false
    let onChange: () -> Void
    @ObservedObject private var store = ShieldSettings.shared

    private var now: Shields { store.effective(for: host, privately: isPrivate) }
    private var defaults: Shields { ShieldSettings.defaults }
    private var site: String { Domains.site(host) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On \(site)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                row("shield.lefthalf.filled", .red, "Strict blocking", "Also social widgets and tracking pings",
                    binding(\.blocking, on: .strict, off: .standard) { $0 == .strict })
                Divider().padding(.leading, 48)
                row("curlybraces", .orange, "Block other companies’ scripts", nil, scriptsFromOthers)
                    .disabled(now.scripts == .blockAll)
                Divider().padding(.leading, 48)
                row("bolt.slash.fill", .yellow, "Turn off JavaScript", "Fast and private; many sites won’t work", javaScriptOff)
                Divider().padding(.leading, 48)
                row("touchid", .pink, "Fingerprint protection", nil,
                    binding(\.fingerprinting, on: defaults.fingerprinting == .off ? .standard : defaults.fingerprinting, off: .off) { $0 != .off })
                Divider().padding(.leading, 48)
                row("hand.raised.fill", .teal, "Block other companies’ cookies", nil,
                    binding(\.cookies, on: .blockThirdParty, off: .allowAll) { $0 != .allowAll })
                Divider().padding(.leading, 48)
                row("clock.arrow.circlepath", .blue, "Forget when closed", "Signs you out once its last tab closes", forget)
                Divider().padding(.leading, 48)
                row("play.slash.fill", .purple, "Videos wait for a click", "Nothing plays by itself until you click the page", autoplay)
            }
            .guardCard()
            if !store.overrides(for: host, privately: isPrivate).isEmpty {
                Button("Use Settings for This Site") { store.reset(host, privately: isPrivate); onChange() }
                    .buttonStyle(.link)
                    .font(.callout)
                    .padding(.leading, 4)
            }
        }
    }

    private func row(_ symbol: String, _ tint: Color, _ title: String, _ detail: String?, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                SymbolTile(symbol: symbol, tint: tint, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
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

    private var scriptsFromOthers: Binding<Bool> {
        Binding(get: { now.scripts != .allow }, set: { set(\.scripts, $0 ? ScriptPolicy.blockThirdParty : .allow) })
    }
    private var javaScriptOff: Binding<Bool> {
        Binding(get: { now.scripts == .blockAll },
                set: { set(\.scripts, $0 ? ScriptPolicy.blockAll : (defaults.scripts == .blockAll ? .allow : defaults.scripts)) })
    }
    private var autoplay: Binding<Bool> {
        Binding(get: { now.autoplayWaits }, set: { value in
            store.update(host, privately: isPrivate) { $0.autoplayWaits = value == defaults.autoplayWaits ? nil : (value ? "on" : "off") }
            onChange()
        })
    }
    private var forget: Binding<Bool> {
        Binding(get: { now.forgetOnClose }, set: { value in
            store.update(host, privately: isPrivate) { $0.forgetOnClose = value == defaults.forgetOnClose ? nil : (value ? "on" : "off") }
            onChange()
        })
    }
}

/// What the popup can ask the window to do to the page.
struct SiteTools {
    /// What's hidden on sites, as the window sees it (a private window's own, never saved).
    var hidden: HiddenElements = .shared
    var hideElement: () -> Void = {}
    /// Clears the site's data, then calls back.
    var shred: (@escaping () -> Void) -> Void = { $0() }
}

/// Under a site's switches: keep its data when shredding, hide things on it, shred it now.
private struct SiteToolsRow: View {
    let host: String
    let tools: SiteTools
    let onChange: () -> Void
    @ObservedObject private var hidden: HiddenElements
    @State private var kept: Bool
    @State private var shredded = false
    @State private var shredding = false

    init(host: String, tools: SiteTools, onChange: @escaping () -> Void) {
        self.host = host
        self.tools = tools
        self.onChange = onChange
        hidden = tools.hidden
        _kept = State(initialValue: KeptSites.contains(Domains.site(host)))
    }

    private var site: String { Domains.site(host) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { kept }, set: { kept = $0; KeptSites.set(site, kept: $0) })) {
                HStack(spacing: 10) {
                    SymbolTile(symbol: "person.crop.circle.badge.checkmark", tint: .green, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Keep data when shredding")
                        Text("Shred Site Data and auto-shred leave you signed in here").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .guardCard()
            HStack(spacing: 8) {
                Button { tools.hideElement() } label: {
                    Label("Hide an Element…", systemImage: "eye.slash").frame(maxWidth: .infinity)
                }
                Button {
                    shredding = true
                    tools.shred {
                        shredding = false
                        withAnimation(Motion.reduced ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.7)) { shredded = true }
                    }
                } label: {
                    Label(shredded ? "Shredded" : "Shred Site", systemImage: shredded ? "checkmark" : "flame")
                        .frame(maxWidth: .infinity)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(PanelButtonStyle(destructive: !shredded))
                .disabled(shredding || shredded)
                .help("Clears \(site)’s cookies and website data, signing you out, and loads its pages again")
            }
            .buttonStyle(PanelButtonStyle())
            let count = hidden.selectors(for: site).count
            if count > 0 {
                Button(count == 1 ? "Show 1 Hidden Item" : "Show \(count) Hidden Items") {
                    hidden.clear(site: site)
                    onChange()
                }
                .buttonStyle(.link)
                .font(.callout)
                .padding(.leading, 4)
            }
        }
    }
}
