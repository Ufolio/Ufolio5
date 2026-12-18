import AppKit
import SwiftUI

/// What the shield button shows: the site and its switch; this page's ads, trackers and companies, as they're
/// blocked; a switcher for the latest stopped, the last 24 hours or the totals; this site's four main settings as
/// round buttons; then the rest of this site's settings, and Lower for This Visit.
struct ForceFieldPanel: View {
    let host: String?
    var icon: NSImage? = nil
    /// Not observed: the cards under it watch the counts themselves, so the whole panel isn't redrawn with every block.
    let page: PageBlockCount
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
    /// What the switcher under the counts shows: this page's latest, the last 24 hours, or the totals.
    enum Scope: Hashable { case page, today, allTime }
    @State private var scope: Scope = .page
    @Environment(\.colorScheme) private var scheme
    /// Not observed here: only the tiles and the day's chart show it (StatsObserver), and the whole panel was redrawn
    /// with every block counted anywhere.
    private var stats: BlockStats { BlockStats.shared }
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
        VStack(spacing: 10) {
            header
            if liveState == .on {
                PageCounts(page: page, blocked: page.blocked)
            } else {
                LiveCard(page: page, blocked: page.blocked, state: liveState, fixing: fixing)
            }
            scopePicker
            scopeContent
            if let host, liveState == .on { QuickSwitches(host: host, isPrivate: isPrivate, onChange: onSiteChange) }
            if let host { BlockedHereDisclosure(host: host, page: page.blocked, isPrivate: isPrivate, blocking: liveState == .on, onChange: onSiteChange) }
            if host != nil { siteDisclosure }
            if host != nil { footer }
            // Who’s being stopped on this page, company by company, at the foot of the card.
            if liveState == .on { RadarCard(page: page, blocked: page.blocked).padding(.top, 4) }
            // Settings, in the card's bottom corner under everything else (the card fills its whole height).
            Spacer(minLength: 0)
            HStack {
                Spacer()
                PanelIconButton(symbol: "gearshape.fill", help: "Force Field Settings", action: onSettings)
            }
            .padding(.horizontal, 2)
        }
        .padding(14)
        .frame(width: SlideOut.width)
        // Nothing in Force Field moves: numbers, sections and switches change in place.
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
        .onAppear { stats.rollHours() }
    }

    // MARK: The site and its switch

    /// The card's head: the site, how it's protected and its switch on the left; Ufolio's saucer stamped into the
    /// frost on the right, over a soft halo of the address sheet's glow colours, its beam fading down the card.
    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Group {
                    if let icon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18) }
                    else { Image(systemName: host == nil ? "safari" : "globe").font(.system(size: 14)).foregroundStyle(.secondary) }
                }
                .frame(width: 28, height: 28)
                .modifier(PanelGlass(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), lit: true))
                Text(host.map(Domains.site) ?? "Start Page")
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: 9) {
                if host != nil {
                    Toggle("", isOn: $shieldsUp)
                        .toggleStyle(.switch)
                        .tint(.green)
                        .labelsHidden()
                        .onChange(of: shieldsUp) { _, up in onToggle(up) }
                        // Turned off for this site by Ufolio itself (PushQuick): the switch said "on" and nothing changed.
                        .disabled(!Live.isOn("forceField", host: ContentBlocker.normalize(host ?? "")))
                        .accessibilityLabel("Force Field on this site")
                        .help(Live.isOn("forceField", host: ContentBlocker.normalize(host ?? "")) ? "Turn Force Field off if this site doesn’t work properly"
                                                                  : "Force Field is off on this site while Ufolio fixes a problem with it")
                }
                Text(caption).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(statusColor)
                    .accessibilityLabel("\(host.map(Domains.site) ?? "Start Page"): \(status)")
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .padding(.trailing, 120)   // the saucer's side
        .background(alignment: .topTrailing) { CornerSaucer(on: liveState == .on).equatable() }
    }

    private var caption: String {
        if everywhereOff { return "Force Field is off" }
        if !shieldsUp { return "Off for this site" }
        return lowered ? "Lowered for this visit" : "Force Field is on"
    }

    /// Dark enough to read on the light pop-up too (system green and orange are too pale for small text there).
    private var statusColor: Color {
        if everywhereOff || !shieldsUp { return .secondary }
        if scheme == .dark { return lowered ? .orange : .green }
        return lowered ? Color(red: 0.72, green: 0.38, blue: 0) : Color(red: 0.1, green: 0.52, blue: 0.22)
    }

    // MARK: The switcher

    private var shownScope: Scope { scope == .page && liveState != .on ? .today : scope }

    /// The readings' heading is the switch: "Just now ⌄" opens a menu of the three (a row of three buttons sat
    /// squeezed between the cards).
    private var scopePicker: some View {
        Menu {
            if liveState == .on { scopeItem(.page) }
            scopeItem(.today)
            scopeItem(.allTime)
        } label: {
            HStack(spacing: 5) {
                Text(Self.title(of: shownScope)).font(.headline).foregroundStyle(.primary)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        // Plain, so it reads as the heading it is (the borderless style tinted it the accent colour, arrow first).
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.top, 4)
        .accessibilityLabel("Show")
        .accessibilityValue(Self.title(of: shownScope))
    }

    private func scopeItem(_ choice: Scope) -> some View {
        Button { scope = choice } label: {
            if choice == shownScope { Label(Self.title(of: choice), systemImage: "checkmark") } else { Text(Self.title(of: choice)) }
        }
    }

    private static func title(of scope: Scope) -> String {
        switch scope {
        case .page: "Just now"
        case .today: "Last 24 hours"
        case .allTime: "All time"
        }
    }

    @ViewBuilder private var scopeContent: some View {
        switch shownScope {
        case .page: JustNowList(blocked: page.blocked)
        case .today: StatsObserver { dayChart }
        case .allTime: StatsObserver { tiles }
        }
    }

    private var liveState: LiveCard.State {
        if everywhereOff { return .offEverywhere }
        if !shieldsUp { return .offHere }
        return lowered ? .lowered : .on
    }

    private var status: String {
        if everywhereOff { return "Blocking is off everywhere" }
        if shieldsUp && lowered { return "Lowered until you leave" }
        return shieldsUp ? "Protected" : "Off for this site"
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
        HStack(spacing: 8) {
            StatTile(title: "Today", symbol: "sun.max.fill", tint: .orange, value: stats.today.formatted(),
                     sparkline: Array(stats.hourly.suffix(12)))
            StatTile(title: "This week", symbol: "calendar", tint: .blue, value: stats.week.formatted())
            StatTile(title: "All time", symbol: "shield.lefthalf.filled", tint: .green, value: stats.total.formatted(),
                     detail: "since \(Self.since(stats.since))")
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// "3 Mar", or "3 Mar 2025" from an earlier year: without the year, a count kept since last March read as
    /// one started this March.
    static func since(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private var dayChart: some View {
        let hours = stats.hourly
        let peak = max(1, hours.max() ?? 1)
        let total = hours.reduce(0, +)
        let start = Calendar.current.date(byAdding: .hour, value: -23, to: Date()) ?? Date()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer()
                Text("\(total.formatted()) blocked").font(.subheadline.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(hours.indices, id: \.self) { i in
                    UnevenRoundedRectangle(topLeadingRadius: 2.5, topTrailingRadius: 2.5, style: .continuous)
                        .fill(i == hours.count - 1 ? AnyShapeStyle(Color.green)
                              : hours[i] > 0 ? AnyShapeStyle(Color.green.opacity(0.45)) : AnyShapeStyle(Color.primary.opacity(0.12)))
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
                } else {
                    Text(fixing ? "Ufolio has turned Force Field off on this site while it fixes a problem here."
                                : "Turn Force Field back on to change this site’s settings.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                }
                // With Force Field off here too: Show Hidden Items, Shred Site and Keep Data couldn't be reached.
                SiteToolsRow(host: host, tools: tools, isPrivate: isPrivate, onChange: onSiteChange)
            }
        }
    }

    // MARK: Totals

    private var footer: some View {
        HStack(alignment: .center, spacing: 8) {
            if host != nil, shieldsUp, !everywhereOff {
                LowerForVisitButton(lowered: lowered) {
                    let lower = !lowered
                    loweredChoice = lower
                    visit.setLowered(lower)
                }
                .transition(.opacity)
            }
            Spacer()
            if host != nil {
                PanelIconButton(symbol: "eye.slash", help: "Hide an Element…", action: tools.hideElement)
            }
            // Not from a private window: the report opens in your default browser, which keeps the site in its History.
            if host != nil, !isPrivate, let page = visit.pageURL {
                PanelIconButton(symbol: "exclamationmark.bubble", help: "Report a Broken Site") {
                    if BrokenSiteReport.open(page) { BrokenSiteReport.announceOpened() } else { NSSound.beep() }
                }
            }
        }
        .padding(.horizontal, 2)
    }

}

/// Redraws what it holds as the counts change; the panel around it doesn't watch them.
private struct StatsObserver<Content: View>: View {
    @ObservedObject private var stats = BlockStats.shared
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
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
    static var aurora: AngularGradient { AngularGradient(colors: colours, center: .center, angle: .degrees(-90)) }
}

/// Ufolio's saucer at the head of the card, stamped into the frost (CornerStamp). Its beam reaches down and melts
/// into the card. With Force Field off (or lowered) the halo greys and the beam goes, as the website's saucer does.
/// Equatable, so it's drawn again only when Force Field goes on or off, not each time a block is counted (the
/// card's counts change several times a second, and the stamp's big blur redrawn with them flickered).
private struct CornerSaucer: View, Equatable {
    let on: Bool
    var body: some View {
        // On, its dome and rim lights glow in the halo's colours over the stamp; off, it's grey.
        CornerStamp(lit: on, glow: on ? AnyView(saucer(.lights)) : nil) { saucer(.hull) }
    }

    private func saucer(_ part: SleekSaucer.Part) -> some View {
        SleekSaucer(beam: on, part: part).frame(width: 178, height: 178).offset(x: -26, y: 4)   // clear of the card's edge
    }
}

/// Force Field's saucer, drawn for the frost (the sticker's cartoon outline looked clumsy greyed out): a slim
/// brushed-metal hull with a raised deck, a glass dome with a highlight, a row of small lights round the rim, and,
/// while it's guarding, a soft beam fading down beneath it. No outlines: shading alone. Still.
struct SleekSaucer: View {
    var beam = true
    /// The saucer itself, or only what lights up on it (its dome and rim lights, in the halo's colours), drawn over it
    /// at full strength while Force Field is on.
    enum Part { case hull, lights }
    var part: Part = .hull

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let cx = w / 2, hullY = h * 0.5
            let hull = CGRect(x: cx - w * 0.33, y: hullY - h * 0.075, width: w * 0.66, height: h * 0.15)
            let deck = CGRect(x: cx - w * 0.22, y: hullY - h * 0.12, width: w * 0.44, height: h * 0.1)
            let dome = CGRect(x: cx - w * 0.13, y: hullY - h * 0.27, width: w * 0.26, height: h * 0.26)

            if part == .lights {
                // The dome lit from inside: the halo's cyan, brightest low down where it meets the deck.
                let centre = CGPoint(x: dome.midX, y: dome.midY + dome.height * 0.12)
                var glass = Path()
                glass.addArc(center: centre, radius: dome.width / 2, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                glass.closeSubpath()
                let cyan = SlideOut.colours[5]
                context.fill(glass, with: .radialGradient(Gradient(colors: [cyan.opacity(0.75), cyan.opacity(0.2)]),
                                                          center: centre, startRadius: 0, endRadius: dome.width / 2))
                // The rim lights, each in one of the halo's colours, with a soft glow of it round a white-hot centre.
                let tints = [SlideOut.colours[1], SlideOut.colours[2], SlideOut.colours[4], SlideOut.colours[5], SlideOut.colours[0]]
                for i in 0..<5 {
                    let t = (Double(i) - 2) / 2.6
                    let x = cx + CGFloat(t) * hull.width * 0.36
                    let y = hullY + hull.height * 0.18 * CGFloat(1 - t * t * 0.6)
                    context.fill(Path(ellipseIn: CGRect(x: x - 7, y: y - 7, width: 14, height: 14)),
                                 with: .radialGradient(Gradient(colors: [tints[i].opacity(0.8), tints[i].opacity(0)]),
                                                       center: CGPoint(x: x, y: y), startRadius: 0, endRadius: 7))
                    context.fill(Path(ellipseIn: CGRect(x: x - 2.6, y: y - 2.6, width: 5.2, height: 5.2)), with: .color(tints[i]))
                    context.fill(Path(ellipseIn: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2)), with: .color(.white))
                }
                return
            }

            // The beam: from under the hull, widening and fading down.
            if beam {
                var cone = Path()
                cone.move(to: CGPoint(x: cx - w * 0.12, y: hullY + h * 0.05))
                cone.addLine(to: CGPoint(x: cx + w * 0.12, y: hullY + h * 0.05))
                cone.addLine(to: CGPoint(x: cx + w * 0.32, y: h))
                cone.addLine(to: CGPoint(x: cx - w * 0.32, y: h))
                cone.closeSubpath()
                context.fill(cone, with: .linearGradient(Gradient(colors: [.white.opacity(0.55), .white.opacity(0)]),
                                                         startPoint: CGPoint(x: cx, y: hullY), endPoint: CGPoint(x: cx, y: h)))
            }

            // The dome: glass, the top half of a circle, lit from the upper left.
            var glass = Path()
            glass.addArc(center: CGPoint(x: dome.midX, y: dome.midY + dome.height * 0.12), radius: dome.width / 2,
                         startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            glass.closeSubpath()
            context.fill(glass, with: .linearGradient(Gradient(colors: [.white.opacity(0.95), .white.opacity(0.35)]),
                                                      startPoint: CGPoint(x: dome.minX, y: dome.minY), endPoint: CGPoint(x: dome.maxX, y: dome.maxY)))
            var shine = Path()
            shine.addArc(center: CGPoint(x: dome.midX, y: dome.midY + dome.height * 0.12), radius: dome.width / 2 - 6,
                         startAngle: .degrees(200), endAngle: .degrees(250), clockwise: false)
            context.stroke(shine, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round))

            // The hull: a slim lens of brushed metal, light on top and darker underneath, with a raised deck.
            context.fill(Path(ellipseIn: hull), with: .linearGradient(
                Gradient(stops: [.init(color: Color(white: 0.98), location: 0), .init(color: Color(white: 0.78), location: 0.5),
                                 .init(color: Color(white: 0.45), location: 1)]),
                startPoint: CGPoint(x: cx, y: hull.minY), endPoint: CGPoint(x: cx, y: hull.maxY)))
            context.fill(Path(ellipseIn: deck), with: .linearGradient(
                Gradient(colors: [Color(white: 1), Color(white: 0.82)]),
                startPoint: CGPoint(x: cx, y: deck.minY), endPoint: CGPoint(x: cx, y: deck.maxY)))
            // A fine bright line where the deck meets the hull, so the two read as separate pieces.
            context.stroke(Path(ellipseIn: deck.insetBy(dx: 1, dy: 1)), with: .color(.white.opacity(0.9)), lineWidth: 0.8)

            // The lights round the rim: small, each with a soft glow.
            for i in 0..<5 {
                let t = (Double(i) - 2) / 2.6
                let x = cx + CGFloat(t) * hull.width * 0.36
                let y = hullY + hull.height * 0.18 * CGFloat(1 - t * t * 0.6)
                context.fill(Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)), with: .color(.white.opacity(0.35)))
                context.fill(Path(ellipseIn: CGRect(x: x - 2.2, y: y - 2.2, width: 4.4, height: 4.4)), with: .color(.white))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Art set into the head of a slide-out card (Force Field's saucer, Bookmarks' book): solid and crisp, with a fine
/// shadow under it so it sits on the glass, tilted a little, over a soft halo of the address sheet's glow colours.
/// Only the halo fades away; the art keeps its edges. (It was drawn see-through, ghosted with lit and shaded copies,
/// and faded out in a circle, which looked hazy.) `art` brings its own colours. Still, and never clickable.
struct CornerStamp<Art: View>: View {
    var lit = true
    /// Drawn over the stamped art at full strength while lit: what lights up on it.
    var glow: AnyView? = nil
    @ViewBuilder let art: () -> Art
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Circle()
                .fill(SlideOut.aurora)
                .frame(width: 140, height: 140)
                .blur(radius: 34)
                .saturation(lit ? 1.2 : 0)
                .opacity(lit ? (dark ? 0.42 : 0.3) : 0.12)
                .offset(x: 6, y: -6)
            ZStack {
                art()
                if lit, let glow { glow }
            }
            .shadow(color: .black.opacity(dark ? 0.5 : 0.16), radius: 5, y: 3)
            .opacity(lit ? 1 : 0.6)
            .rotationEffect(.degrees(-10))
        }
        .offset(x: 28, y: -8)
        // Room for the halo's blur on every side; the halo (not the art) fades out at the edge.
        .frame(width: 320, height: 250)
        .mask(RadialGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.75),
                                     .init(color: .clear, location: 1)],
                             center: UnitPoint(x: 0.6, y: 0.36), startRadius: 0, endRadius: 160))
        // Drawn into one picture: the blur, the three greys and the mask weren't redrawn as separate layers on
        // every change around them.
        .drawingGroup()
        .offset(x: 96, y: -52)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A reading: a title, a big number, and a detail, sparkline or meter.
private struct StatTile: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .green
    let value: String
    var detail: String? = nil
    var sparkline: [Int]? = nil
    var meter: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint) }
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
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
            } else if let meter {
                Capsule().fill(Color.primary.opacity(0.1)).frame(height: 4)
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in Capsule().fill(Color.green).frame(width: max(4, geo.size.width * meter)) }
                    }
                    .padding(.vertical, 4)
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
        // Read once for the whole card: each switch worked out the site's settings and your defaults again.
        let now = self.now, defaults = self.defaults
        // JavaScript off everywhere (Settings): this site's switch said it was on, and changed nothing.
        let javaScriptEverywhere = Prefs.bool(Prefs.javaScript)
        VStack(alignment: .leading, spacing: 8) {
            Text("On \(site)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                row("shield.lefthalf.filled", .red, "Strict blocking", "Also social widgets and tracking pings",
                    binding(\.blocking, now, on: .strict, off: defaults.blocking == .strict ? .standard : defaults.blocking) { $0 == .strict })
                Divider().padding(.leading, 48)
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
            case \Shields.blocking: o.blocking = raw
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
}

/// Under a site's switches: keep its data when shredding, hide things on it, shred it now.
private struct SiteToolsRow: View {
    let host: String
    let tools: SiteTools
    /// A private window keeps no site's data to begin with, and a site kept from one was written down for good.
    var isPrivate = false
    let onChange: () -> Void
    @ObservedObject private var hidden: HiddenElements
    @State private var kept: Bool
    @State private var shredded = false
    @State private var shredding = false

    init(host: String, tools: SiteTools, isPrivate: Bool = false, onChange: @escaping () -> Void) {
        self.host = host
        self.tools = tools
        self.isPrivate = isPrivate
        self.onChange = onChange
        hidden = tools.hidden
        _kept = State(initialValue: KeptSites.contains(Domains.site(host)))
    }

    private var site: String { Domains.site(host) }

    private var keepToggle: some View {
        Toggle(isOn: Binding(get: { kept }, set: { kept = $0; KeptSites.set(site, kept: $0) })) {
            HStack(spacing: 10) {
                SymbolTile(symbol: "person.crop.circle.badge.checkmark", tint: .green, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Keep data when shredding")
                    Text("Shred Site Data and auto-shred leave you signed in here").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)   // as wide as the card of switches above it
        .guardCard()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isPrivate { keepToggle }
            HStack(spacing: 8) {
                Button { tools.hideElement() } label: {
                    Label("Hide an Element…", systemImage: "eye.slash").frame(maxWidth: .infinity)
                }
                Button {
                    shredding = true
                    tools.shred {
                        shredding = false
                        shredded = true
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
        // Each time the card opens: "Shredded" stayed (and Shred Site stayed off) on the same site's next visit.
        .onAppear { shredded = false }
    }
}
