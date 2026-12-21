import AppKit
import SwiftUI

/// What the shield button shows, for the site in front: how many things this page was stopped from loading; how hard
/// Force Field works here (Off, Standard, Strict); where on the page adverts were taken out; which companies were
/// stopped, each one click from being let in; and one button for a page that isn't working. The site's finer settings
/// are under More. The totals are in Settings › Force Field.
struct ForceFieldPanel: View {
    let host: String?
    var icon: NSImage? = nil
    /// Not observed: the parts that show the counts watch them themselves, so the whole panel isn't redrawn with every block.
    let page: PageBlockCount
    let onToggle: (Bool) -> Void
    /// Opened from a private window: what you change here lasts until Ufolio quits, never saved.
    var isPrivate = false
    var onSiteChange: () -> Void = {}
    /// The gear: Settings › Force Field (opened by the window; Settings isn't part of the blocker).
    var onSettings: () -> Void = {}
    /// Hide an Element, Shred and Show on Page, done by the window (they reach into its pages).
    var tools = SiteTools()
    /// Lowering for this visit and reporting a broken site (see `visiting`).
    var visit = VisitControls()
    @State private var shieldsUp: Bool
    /// Lowered or raised here, ahead of the window's next look at the tab.
    @State private var loweredChoice: Bool?
    @State private var showMore = false
    @Environment(\.colorScheme) private var scheme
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

    /// Also with Protection set to Off and this site not set otherwise: nothing is blocked, and the card said it was on.
    /// With ads and trackers off, only when nothing else blocks either: Strict, annoyances, chat widgets, miners and
    /// your own filter lists still did, and the card said Force Field was off.
    private var everywhereOff: Bool {
        let blocking = ShieldSettings.shared.effective(for: host, privately: isPrivate).blocking
        if BlockingMode.current == .off && blocking == .off { return true }
        guard !Prefs.bool(Prefs.adBlockEnabled) && !Prefs.bool(Prefs.trackerBlockEnabled) else { return false }
        return blocking == .off
            || (blocking != .strict && !Prefs.bool(Prefs.blockAnnoyances) && !Prefs.bool(Prefs.blockChatWidgets)
                && !Prefs.bool(Prefs.blockMiners) && !ContentBlocker.shared.lists.contains { $0.enabled && !$0.isOutdated })
    }
    /// Force Field turned off on this site by Ufolio itself (the Live pack), while it fixes a problem there.
    private var fixing: Bool { host.map { !Live.isOn("forceField", host: ContentBlocker.normalize($0)) } ?? false }
    private var lowered: Bool { loweredChoice ?? visit.lowered }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let host {
                VStack(alignment: .leading, spacing: 7) {
                    LevelPicker(level: level, lowered: lowered) { choose($0, on: host) }
                        .disabled(fixing)
                    Text(levelDetail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
                }
                if liveState == .on { ShowOnPageButton(page: page, show: tools.showOnPage) }
                StoppedCompanies(host: host, page: page.blocked, isPrivate: isPrivate, blocking: liveState == .on, onChange: onSiteChange)
                more(host)
            }
            Spacer(minLength: 0)
            foot
        }
        .padding(14)
        .frame(width: SlideOut.width)
        // Nothing in Force Field moves: numbers, sections and levels change in place.
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }

    // MARK: The site, and what was stopped

    /// The head: the site and this page's count on the left; Ufolio's saucer stamped into the frost on the right, over
    /// a soft halo of the address sheet's glow colours.
    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Group {
                    if let icon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16) }
                    else { Image(systemName: host == nil ? "safari" : "globe").font(.system(size: 13)).foregroundStyle(.secondary) }
                }
                .frame(width: 18, height: 18)
                Text(host.map(Domains.site) ?? "Start Page")
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            }
            if host != nil, liveState == .on {
                StoppedCount(page: page)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(restingTitle).font(.system(size: 22, weight: .bold)).tracking(-0.4)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(restingDetail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
        .frame(maxWidth: .infinity, minHeight: 106, alignment: .topLeading)
        .padding(.trailing, 112)   // the saucer's side
        .background(alignment: .topTrailing) { CornerSaucer(on: liveState == .on).equatable() }
    }

    private enum LiveState { case on, lowered, offHere, offEverywhere }
    private var liveState: LiveState {
        if !shieldsUp { return .offHere }
        if everywhereOff { return .offEverywhere }
        return lowered ? .lowered : .on
    }

    private var restingTitle: String {
        if host == nil { return "Force Field" }
        switch liveState {
        case .lowered: return "Lowered for this visit"
        default: return "Force Field is off"
        }
    }

    private var restingDetail: String {
        if host == nil { return "Open a website to see what’s stopped on it." }
        if fixing { return "Ufolio turned it off here while it fixes a problem with this site." }
        switch liveState {
        case .lowered: return "It comes back when you leave this site."
        case .offEverywhere where !Prefs.bool(Prefs.adBlockEnabled) && !Prefs.bool(Prefs.trackerBlockEnabled):
            return "Ad and tracker blocking are off in Settings."
        default: return "Ads and trackers can load on this site."
        }
    }

    // MARK: How hard it works here

    private var level: BlockingMode {
        guard let host, shieldsUp, !everywhereOff else { return .off }
        return siteShields.effective(for: host, privately: isPrivate).blocking
    }

    private var levelDetail: String {
        if lowered, level != .off { return "Lowered for this visit. \(level.label) comes back when you leave this site." }
        return switch level {
        // Standard is what Settings says to block, which is nothing here: picked, it went straight back to Off without a word.
        case .off where shieldsUp && everywhereOff && !Prefs.bool(Prefs.adBlockEnabled) && !Prefs.bool(Prefs.trackerBlockEnabled):
            "Standard needs ad or tracker blocking turned on in Settings."
        case .off: "Nothing is blocked on this site."
        case .standard: "Blocks ads and trackers without breaking sites."
        case .strict: "Also blocks social widgets and tracking pings."
        }
    }

    /// Off is the site's own switch, as it always was; Standard and Strict are kept for the site, or forgotten when
    /// they match Settings.
    private func choose(_ new: BlockingMode, on host: String) {
        guard new != level || lowered else { return }
        if new == .off {
            // Off for good drops the lowered visit too: left in place, picking a level later loaded the page twice.
            if lowered { loweredChoice = false; visit.dropLowered() }
            shieldsUp = false
            onToggle(false)
            return
        }
        let before = siteShields.effective(for: host, privately: isPrivate).blocking
        siteShields.update(host, privately: isPrivate) { $0.blocking = new == ShieldSettings.defaults.blocking ? nil : new.rawValue }
        // Each of these loads the page again itself, with the level just chosen.
        if !shieldsUp {
            shieldsUp = true
            onToggle(true)
            if lowered { setLowered(false) }
        } else if lowered {
            setLowered(false)
        } else if new != before {
            onSiteChange()
        }
    }

    private func setLowered(_ lower: Bool) {
        loweredChoice = lower
        visit.setLowered(lower)
    }

    // MARK: More

    private func more(_ host: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showMore.toggle() } label: {
                HStack(spacing: 8) {
                    Text("More for this site").font(.headline)
                    Spacer()
                    if !siteShields.overrides(for: host, privately: isPrivate).isEmpty {
                        Text("Custom").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showMore ? 90 : 0))
                }
                .padding(.horizontal, 4)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(showMore ? "Hides this site’s other settings" : "Shows this site’s other settings")
            if showMore {
                if shieldsUp { SiteSwitches(host: host, isPrivate: isPrivate, onChange: onSiteChange) }
                // With Force Field off here too: what you've hidden and what's kept can still be changed.
                SiteKeeping(host: host, tools: tools, isPrivate: isPrivate, onChange: onSiteChange)
            }
        }
    }

    // MARK: The foot

    private var foot: some View {
        VStack(spacing: 8) {
            if let host {
                if liveState == .on || liveState == .lowered {
                    Button { setLowered(!lowered) } label: {
                        Label(lowered ? "Raise Force Field Again" : "Page Not Working?",
                              systemImage: lowered ? "shield.lefthalf.filled" : "wrench.and.screwdriver")
                    }
                    .buttonStyle(UfolioButtonStyle(prominent: lowered, fills: true))
                    .help(lowered ? "Turns Force Field back on and loads the page again"
                                  : "Loads the page without Force Field, which comes back when you leave this site")
                }
                HStack(spacing: 8) {
                    Button { tools.hideElement() } label: { Label("Hide an Element…", systemImage: "eye.slash") }
                        .buttonStyle(UfolioButtonStyle(fills: true))
                        .help("Click anything on the page to hide it on this site")
                    ShredButton(site: Domains.site(host), shred: tools.shred)
                }
            }
            HStack(spacing: 8) {
                // Not from a private window: the report opens in your default browser, which keeps the site in its History.
                if host != nil, !isPrivate, let page = visit.pageURL {
                    Button("Report a Broken Site") {
                        if BrokenSiteReport.open(page) { BrokenSiteReport.announceOpened() } else { NSSound.beep() }
                    }
                    .buttonStyle(.link).font(.callout)
                }
                Spacer()
                PanelIconButton(symbol: "gearshape.fill", help: "Force Field Settings", action: onSettings)
            }
            .padding(.horizontal, 4)
        }
    }

    /// "3 Mar", or "3 Mar 2025" from an earlier year: without the year, a count kept since last March read as
    /// one started this March.
    static func since(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
    }

}

/// This page's count, the one number at the head of the panel.
private struct StoppedCount: View {
    @ObservedObject var page: PageBlockCount
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(page.count.formatted())
                .font(.system(size: 44, weight: .bold)).tracking(-1.2)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(page.count == 0 ? "Nothing to stop yet" : "stopped on this page").font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.count == 0 ? "Nothing to stop on this page yet" : "\(page.count) stopped on this page")
    }
}

/// Off, Standard, Strict: one control, three equal parts, the chosen one raised.
private struct LevelPicker: View {
    let level: BlockingMode
    /// Lowered for this visit: the level stays picked, but without its light, as nothing is being stopped.
    var lowered = false
    let choose: (BlockingMode) -> Void

    var body: some View {
        ChoiceBar(label: lowered ? "Protection on this site, lowered for this visit" : "Protection on this site",
                  options: lowered ? ChoiceBar.levels.map { .init(id: $0.id, title: $0.title) } : ChoiceBar.levels, chosen: level.rawValue) {
            if let level = BlockingMode(rawValue: $0) { choose(level) }
        }
    }
}

/// A few choices side by side in equal parts, the chosen one raised: Force Field's levels, and the setup guide's questions.
struct ChoiceBar: View {
    struct Option: Identifiable {
        let id: String
        let title: String
        /// A green light beside it while it's chosen: it's protecting you.
        var lights = false
    }
    static let levels = [BlockingMode.off, .standard, .strict].map { Option(id: $0.rawValue, title: $0.label, lights: $0 != .off) }

    let label: String
    let options: [Option]
    let chosen: String
    let choose: (String) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let on = option.id == chosen
                Button { choose(option.id) } label: {
                    HStack(spacing: 5) {
                        if on, option.lights { Circle().fill(Color.green).frame(width: 6, height: 6) }
                        Text(option.title).font(.system(size: 13, weight: on ? .semibold : .medium)).lineLimit(1)
                    }
                    .foregroundStyle(on ? .primary : .secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)   // inside the bar's (Design.Radius.item, 10), 3 in
                                .fill(scheme == .dark ? Color.white.opacity(0.17) : .white)
                                .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.12), radius: 1.5, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.08)))   // Design.Radius.item: Blocker is built without Window
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// Marks on the page where adverts were taken out, until pressed again or Force Field is put away.
private struct ShowOnPageButton: View {
    @ObservedObject var page: PageBlockCount
    let show: (Bool) -> Void

    var body: some View {
        let showing = (page.shownOnPage ?? 0) > 0
        VStack(alignment: .leading, spacing: 7) {
            Button { show(!showing) } label: {
                Label(showing ? "Stop Showing" : "Show on Page", systemImage: showing ? "eye.slash" : "eye")
            }
            .buttonStyle(UfolioButtonStyle(fills: true))
            .help(showing ? "Takes the marks off the page" : "Marks where adverts were taken out of this page")
            if let n = page.shownOnPage {
                Text(n == 0 ? "No gaps to show: nothing was taken out of the page itself."
                            : n == 1 ? "Marked in 1 place." : "Marked in \(n) places.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
            }
        }
    }
}

/// Clears the site's cookies and data, then loads its pages again.
private struct ShredButton: View {
    let site: String
    let shred: (@escaping () -> Void) -> Void
    @State private var shredded = false
    @State private var shredding = false

    var body: some View {
        Button {
            shredding = true
            shred {
                shredding = false
                shredded = true
                // A moment's tick, then ready again: the panel can stay open beside the page.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { shredded = false }
            }
        } label: {
            Label(shredded ? "Shredded" : "Shred Site", systemImage: shredded ? "checkmark" : "flame")
        }
        .buttonStyle(UfolioButtonStyle(destructive: !shredded, fills: true))
        .disabled(shredding || shredded)
        .help("Clears \(site)’s cookies and website data, signing you out, and loads its pages again")
        .onAppear { shredded = false }   // each time the card opens
    }
}

/// What Force Field has stopped: today, this week and all time, and the last 24 hours (Settings › Force Field).
struct BlockTotals: View {
    @ObservedObject private var stats = BlockStats.shared

    var body: some View {
        VStack(spacing: 10) {
            tiles
            dayChart
        }
        .onAppear { stats.rollHours() }
    }

    /// The start of an hour as this Mac writes times: "21:00", or "9 pm".
    private static func hour(_ date: Date) -> String {
        let start = Calendar.current.dateInterval(of: .hour, for: date)?.start ?? date
        let twelveHour = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") ?? false
        return twelveHour ? start.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated)))
                          : start.formatted(date: .omitted, time: .shortened)
    }

    private var tiles: some View {
        HStack(spacing: 8) {
            StatTile(title: "Today", symbol: "sun.max.fill", tint: .orange, value: stats.today.formatted(),
                     sparkline: Array(stats.hourly.suffix(12)))
            StatTile(title: "This week", symbol: "calendar", tint: .blue, value: stats.week.formatted())
            StatTile(title: "All time", symbol: "shield.lefthalf.filled", tint: .green, value: stats.total.formatted(),
                     detail: "since \(ForceFieldPanel.since(stats.since))")
        }
    }

    private var dayChart: some View {
        let hours = stats.hourly
        let peak = max(1, hours.max() ?? 1)
        let total = hours.reduce(0, +)
        let start = Calendar.current.date(byAdding: .hour, value: -23, to: Date()) ?? Date()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer()
                Text("\(total.formatted()) stopped").font(.subheadline.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(hours.indices, id: \.self) { i in
                    UnevenRoundedRectangle(topLeadingRadius: 2.5, topTrailingRadius: 2.5, style: .continuous)
                        .fill(i == hours.count - 1 ? AnyShapeStyle(Color.green)
                              : hours[i] > 0 ? AnyShapeStyle(Color.green.opacity(0.45)) : AnyShapeStyle(Color.primary.opacity(0.12)))
                        .frame(height: max(3, 54 * CGFloat(hours[i]) / CGFloat(peak)))
                        .frame(maxWidth: .infinity)
                        .help("\(hours[i].formatted()) stopped")   // grouped, as the total above it ("1,234", not "1234")
                }
            }
            .frame(height: 54, alignment: .bottom)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 0.5) }   // the baseline
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(total) stopped in the last 24 hours")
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
}

/// What every slide-out card shares, kept here (not with the cards in Window) so the tests, which build Core and
/// Blocker only, still compile.
enum SlideOut {
    /// Every slide-out's width (Force Field's, and Bookmarks and History's), so they're all alike.
    static let width: CGFloat = 340
    /// The address sheet's glow colours (AuroraGlow), round a circle: the halo behind a card's corner stamp.
    static let colours: [Color] = [0xff375f, 0xff2d92, 0xbf5af2, 0x5e5ce6, 0x0a84ff, 0x64d2ff, 0x5e5ce6, 0xbf5af2, 0xff375f]
        .map { (v: Int) -> Color in
            Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
        }
    /// Where a right-hand card's (Force Field's, Downloads') edges fall across its corner stamp: the card's 14 of margin
    /// against the stamp's own offsets. Its halo fades out before them, as Bookmarks and History's does on the left,
    /// so no card cuts its glow off, in a curve or square.
    static let rightStampEdges: (trailing: CGFloat, top: CGFloat) = (238 / 320, 38 / 250)
    static var aurora: AngularGradient { AngularGradient(colors: colours, center: .center, angle: .degrees(-90)) }
}

/// Ufolio's saucer at the head of the card, embossed as it is on the start page (EmbossedSaucer). With Force Field on
/// it's lit: bright silver (in the dark) over a stronger halo. Off (or lowered), it goes dark, its halo greys and it fades back.
/// Equatable, so it's drawn again only when Force Field goes on or off, not each time a block is counted (the
/// card's counts change several times a second, and the stamp's big blur redrawn with them flickered).
private struct CornerSaucer: View, Equatable {
    let on: Bool
    @Environment(\.colorScheme) private var scheme
    static func == (a: Self, b: Self) -> Bool { a.on == b.on }
    var body: some View {
        CornerStamp(lit: on, glow: 1.6, fadesBefore: SlideOut.rightStampEdges) {
            if let picture = scheme == .light ? EmbossedSaucer.light : on ? EmbossedSaucer.darkLit : EmbossedSaucer.dark {
                Image(decorative: picture, scale: 1).resizable().interpolation(.high)
                    .frame(width: 124, height: 124).offset(x: -18, y: 0)   // in the head, clear of the card's edge and the counts
            }
        }
    }
}

/// Art set into the head of a slide-out card (Force Field's saucer, Bookmarks' book): solid and crisp, with a fine
/// shadow under it so it sits on the glass, tilted a little, over a soft halo of the address sheet's glow colours.
/// Only the halo fades away; the art keeps its edges. (It was drawn see-through, ghosted with lit and shaded copies,
/// and faded out in a circle, which looked hazy.) `art` brings its own colours. Still, and never clickable.
struct CornerStamp<Art: View>: View {
    var lit = true
    /// How strong the halo is when lit, against the usual.
    var glow = 1.0
    /// Where the card's side and top edges fall across the stamp (fractions of its 320 × 250): the halo fades out
    /// before them, so no card cuts it off, in a curve or square, and left and right look alike. Nil: it runs on.
    var fadesBefore: (trailing: CGFloat, top: CGFloat)? = nil
    @ViewBuilder let art: () -> Art
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            // Room for the halo's blur on every side; the halo (not the art) fades out at the edge.
            Circle()
                .fill(SlideOut.aurora)
                .frame(width: 140, height: 140)
                .blur(radius: 34)
                .saturation(lit ? 1.2 : 0)
                .opacity(lit ? (dark ? 0.42 : 0.3) * glow : 0.12)
                .offset(x: 6 + 28, y: -6 - 8)
                .frame(width: 320, height: 250)
                .mask(RadialGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.75),
                                             .init(color: .clear, location: 1)],
                                     center: UnitPoint(x: 0.6, y: 0.36), startRadius: 0, endRadius: 160))
                .mask(edgeFade(across: true))
                .mask(edgeFade(across: false))
            art()
                .shadow(color: .black.opacity(dark ? 0.5 : 0.16), radius: 5, y: 3)
                .opacity(lit ? 1 : 0.6)
                .rotationEffect(.degrees(-10))
                .offset(x: 28, y: -8)
        }
        .frame(width: 320, height: 250)
        // Drawn into one picture: the blur, the three greys and the mask weren't redrawn as separate layers on
        // every change around them.
        .drawingGroup()
        .offset(x: 96, y: -52)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Solid, or (with `fadesBefore`) fading to nothing at the card's edge: across, its page side; else its top.
    private func edgeFade(across: Bool) -> LinearGradient {
        guard let edges = fadesBefore else { return LinearGradient(colors: [.black], startPoint: .leading, endPoint: .trailing) }
        if across {
            return LinearGradient(stops: [.init(color: .black, location: max(0, edges.trailing - 0.2)), .init(color: .clear, location: edges.trailing)],
                                  startPoint: .leading, endPoint: .trailing)
        }
        return LinearGradient(stops: [.init(color: .clear, location: edges.top), .init(color: .black, location: min(1, edges.top + 0.14))],
                              startPoint: .top, endPoint: .bottom)
    }
}

/// A reading: a title, a big number, and a detail or sparkline.
private struct StatTile: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .green
    let value: String
    var detail: String? = nil
    var sparkline: [Int]? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint) }
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(value)
                .font(.system(size: 22, weight: .semibold)).tracking(-0.4)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            if let sparkline {
                let peak = max(1, sparkline.max() ?? 1)
                HStack(alignment: .bottom, spacing: 1.5) {
                    ForEach(sparkline.indices, id: \.self) { i in
                        Capsule().fill(i == sparkline.count - 1 ? AnyShapeStyle(tint) : AnyShapeStyle(Color.primary.opacity(0.2)))
                            .frame(width: 2.5, height: max(2, 12 * CGFloat(sparkline[i]) / CGFloat(peak)))
                    }
                }
                .frame(height: 12, alignment: .bottom)
            } else if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .guardCard()
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// The panel's groups (Force Field's and Sync's): flat frosted glass, never Liquid Glass.
    func guardCard(radius: CGFloat = 14) -> some View { modifier(PanelGlass(shape: RoundedRectangle(cornerRadius: radius, style: .continuous))) }
}

/// Flat frosted glass: a pale, even wash over the frost behind it and an even hairline round it (no light catching
/// the top edge, no gradient). `lit` is a touch brighter.
struct PanelGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var lit = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .background(shape.fill(dark ? Color.white.opacity(lit ? 0.12 : 0.055) : Color.white.opacity(lit ? 0.85 : 0.55)))
            .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07), lineWidth: 0.5))
            .animation(Motion.contentHover, value: lit)
    }
}

/// A small square button, for a symbol alone (Settings, Sync Now).
struct PanelIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .symbolSwaps(on: symbol)
        }
        .buttonStyle(UfolioButtonStyle(icon: true, size: .regular))   // 28 points: the HIG's smallest pointer target
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A symbol on a small coloured tile, as System Settings marks its rows: one flat colour.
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
            .background(shape.fill(tint))
            .accessibilityHidden(true)
    }
}

/// A tab's blocked count for the page it shows, gathered and shown at most four times a second.
@MainActor
final class PageBlockCount: ObservableObject {
    @Published private(set) var count = 0
    @Published private(set) var ads = 0
    private var pending = 0, pendingAds = 0
    private var flushScheduled = false
    /// Which companies, for Blocked on This Page (forgotten with the count).
    let blocked = PageBlockedDomains()
    /// How many gaps are marked on the page (Show on Page); nil until asked. A new page has no marks.
    @Published var shownOnPage: Int?

    func reset() { if shownOnPage != nil { shownOnPage = nil }; pending = 0; pendingAds = 0; if count != 0 { count = 0 }; if ads != 0 { ads = 0 }; blocked.reset() }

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
    var body: some View {
        // Read once for the whole card: each switch worked out the site's settings and your defaults again.
        let now = self.now, defaults = self.defaults
        // JavaScript off everywhere (Settings): this site's switch said it was on, and changed nothing.
        let javaScriptEverywhere = Prefs.bool(Prefs.javaScript)
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                row("curlybraces", .orange, "Block other companies’ scripts", nil, scriptsFromOthers(now))
                    .disabled(now.scripts == .blockAll)
                Divider().padding(.leading, 48)
                row("bolt.slash.fill", .yellow, "Turn off JavaScript", "Fast and private; many sites won’t work",
                    javaScriptEverywhere ? javaScriptOff(now, defaults) : .constant(true))
                    .disabled(!javaScriptEverywhere)
                Divider().padding(.leading, 48)
                row("touchid", .pink, "Fingerprint protection", nil,
                    binding(\.fingerprinting, now, on: defaults.fingerprinting == .off ? .standard : defaults.fingerprinting, off: .off) { $0 != .off })
                Divider().padding(.leading, 48)
                row("hand.raised.fill", .teal, "Block other companies’ cookies", nil,
                    binding(\.cookies, now, on: defaults.cookies == .allowAll ? .blockThirdParty : defaults.cookies, off: .allowAll) { $0 != .allowAll })
                Divider().padding(.leading, 48)
                row("clock.arrow.circlepath", .blue, "Forget when closed", "Signs you out once its last tab closes", forget(now, defaults))
                Divider().padding(.leading, 48)
                row("play.slash.fill", .purple, "Videos wait for a click", "Nothing plays by itself until you click the page", autoplay(now, defaults))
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
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            // Fills the row, so every icon lines up on the left and every switch on the right.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .switchTint()
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    /// A switch for one setting: on and off mean these values; matching Settings clears the change.
    private func binding<T: RawRepresentable & Equatable>(_ path: KeyPath<Shields, T>, _ now: Shields, on: T, off: T,
                                                          isOn: @escaping (T) -> Bool) -> Binding<Bool> where T.RawValue == String {
        Binding(get: { isOn(now[keyPath: path]) }, set: { value in set(path, value ? on : off) })
    }

    private func set<T: RawRepresentable & Equatable>(_ path: KeyPath<Shields, T>, _ value: T) where T.RawValue == String {
        let raw = value == defaults[keyPath: path] ? nil : value.rawValue
        store.update(host, privately: isPrivate) { o in
            switch path {
            case \Shields.scripts: o.scripts = raw
            case \Shields.fingerprinting: o.fingerprinting = raw
            case \Shields.cookies: o.cookies = raw
            default: break
            }
        }
        onChange()
    }

    private func scriptsFromOthers(_ now: Shields) -> Binding<Bool> {
        Binding(get: { now.scripts != .allow }, set: { set(\.scripts, $0 ? ScriptPolicy.blockThirdParty : .allow) })
    }
    private func javaScriptOff(_ now: Shields, _ defaults: Shields) -> Binding<Bool> {
        Binding(get: { now.scripts == .blockAll },
                set: { set(\.scripts, $0 ? ScriptPolicy.blockAll : (defaults.scripts == .blockAll ? .allow : defaults.scripts)) })
    }
    private func autoplay(_ now: Shields, _ defaults: Shields) -> Binding<Bool> {
        Binding(get: { now.autoplayWaits }, set: { value in
            store.update(host, privately: isPrivate) { $0.autoplayWaits = value == defaults.autoplayWaits ? nil : (value ? "on" : "off") }
            onChange()
        })
    }
    private func forget(_ now: Shields, _ defaults: Shields) -> Binding<Bool> {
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
    /// Marks where adverts were taken out of the page, or takes the marks off; how many goes in `shownOnPage`.
    var showOnPage: (Bool) -> Void = { _ in }
}

/// Under a site's switches: whether its data is kept when shredding, and what you've hidden on it.
private struct SiteKeeping: View {
    let host: String
    /// A private window keeps no site's data to begin with, and a site kept from one was written down for good.
    let isPrivate: Bool
    let onChange: () -> Void
    @ObservedObject private var hidden: HiddenElements
    @State private var kept: Bool

    init(host: String, tools: SiteTools, isPrivate: Bool, onChange: @escaping () -> Void) {
        self.host = host
        self.isPrivate = isPrivate
        self.onChange = onChange
        hidden = tools.hidden
        _kept = State(initialValue: KeptSites.contains(Domains.site(host)))
    }

    private var site: String { Domains.site(host) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isPrivate {
                Toggle(isOn: Binding(get: { kept }, set: { kept = $0; KeptSites.set(site, kept: $0) })) {
                    HStack(spacing: 10) {
                        SymbolTile(symbol: "person.crop.circle.badge.checkmark", tint: .green, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Keep data when shredding")
                            Text("Shred Site and auto-shred leave you signed in here").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .switchTint()
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .guardCard()
            }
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
        .onAppear { kept = KeptSites.contains(site) }   // read again: it may have been changed in Settings meanwhile
    }
}
