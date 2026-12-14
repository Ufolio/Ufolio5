import AppKit
import Combine
import SwiftUI

/// What a new tab shows, as Safari's start page: Favourites (your bookmarks), Frequently Visited,
/// the Privacy Report and your other Macs' tabs. Drawn by the app, not a web page, so it's there
/// at once and costs next to nothing; one per window, filled again each time it's shown.
@MainActor
final class StartPageModel: ObservableObject {
    struct Site: Identifiable, Equatable {
        var id: String
        var title: String
        var url: URL
        var bookmark: Bookmark?
        var lastVisit: Date?
    }

    @Published private(set) var favourites: [Site] = []
    @Published private(set) var frequent: [Site] = []
    @Published private(set) var report = PrivacyLog.Report()
    @Published private(set) var otherMacs: [UfolioSync.Device] = []
    /// Bumped as icons arrive, so tiles redraw.
    @Published private(set) var icons = 0

    var onOpen: (URL, _ newTab: Bool) -> Void = { _, _ in }
    /// Shown in a window: then history arriving (it loads in the background at launch) fills it in.
    var isShown = false
    private var historyWatch: AnyCancellable?
    private var favouritesWatch: AnyCancellable?

    /// The window's profile: its Favourites and history fill the page.
    let space: ProfileSpace

    init(space: ProfileSpace? = nil) {
        let space = space ?? .personal
        self.space = space
        historyWatch = space.history.$entries
            .dropFirst()
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { if self?.isShown == true { self?.reload() } } }
        // A Favourite added, renamed or deleted (in the bar above, say) shows at once.
        favouritesWatch = space.bookmarks.$items
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { if self?.isShown == true { self?.reload() } } }
    }

    func reload() {
        let marks = space.bookmarks.favourites
        favourites = marks.prefix(24).map { Site(id: $0.id.uuidString, title: $0.title, url: $0.url, bookmark: $0) }
        // The sites you go to most, one tile each, leaving out ones already in Favourites.
        frequent = HistoryEntry.top(space.history.entries.values, limit: 6, site: TileIcons.host,
                                    excluding: Set(favourites.map { TileIcons.host($0.url) }))
            .map { Site(id: $0.id, title: $0.title.isEmpty ? TileIcons.host($0.url) : $0.title, url: $0.url, lastVisit: $0.lastVisit) }
        report = PrivacyLog.shared.report()
        otherMacs = space.isPersonal ? UfolioSync.shared.devices.filter { !$0.isThisMac && !$0.tabs.isEmpty } : []   // Sync is Personal's
        for site in favourites + frequent {
            TileIcons.shared.load(site.url) { [weak self] in self?.bumpIcons() }
        }
    }

    /// Icons arriving together redraw the page once, not once each.
    func bumpIcons() {
        guard !iconsQueued else { return }
        iconsQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.iconsQueued = false
                self.icons += 1
            }
        }
    }
    private var iconsQueued = false

    func remove(_ site: Site) {
        if let bookmark = site.bookmark { space.bookmarks.remove(bookmark) } else {
            // The tile stands for the whole site: all its pages go, or the next one takes its place.
            let host = TileIcons.host(site.url)
            space.history.remove(ids: Set(space.history.entries.values.filter { TileIcons.host($0.url) == host }.map(\.id)))
        }
        reload()
    }
}

struct StartPageView: View {
    @ObservedObject var model: StartPageModel
    @ObservedObject var closed: RecentlyClosed
    /// The page has risen in: kept here, so it doesn't rise again as the arrangement changes.
    @State private var arrived = false

    /// The whole page on one screen, never a scroll: the fullest arrangement that fits the
    /// window, letting go of the least needed first (your other Macs, then a second row of
    /// Favourites, then Suggestions, then Recently Closed), centred in the window.
    var body: some View {
        GeometryReader { geo in
            let width = min(940, max(0, geo.size.width - 96))
            ViewThatFits(in: .vertical) {
                page(width, favouriteRows: 2, suggestions: true, macs: true, recent: true)
                page(width, favouriteRows: 2, suggestions: true, macs: false, recent: true)
                page(width, favouriteRows: 1, suggestions: true, macs: false, recent: true)
                page(width, favouriteRows: 1, suggestions: false, macs: false, recent: true)
                page(width, favouriteRows: 1, suggestions: false, macs: false, recent: false)
                // A window too short even for that: it scrolls rather than being cut off.
                ScrollView { page(width, favouriteRows: 1, suggestions: false, macs: false, recent: false).padding(.vertical, 24) }
                    .scrollIndicators(.automatic)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear { arrived = true }
        // Frosted glass in Ufolio's violet, the desktop showing softly through it, as the setup
        // guide (whatever the wallpaper's colour); on World UFO Day, a night sky.
        .background {
            if ufoDay {
                UFODaySky(still: still).ignoresSafeArea()
            } else {
                Frost(material: .underWindowBackground).ignoresSafeArea()
                    .overlay(GuideNebula(solid: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency))
            }
        }
        .modifier(NightSky(on: ufoDay))
        .animation(Motion.smooth, value: closed.tabs.count)
    }

    /// Favourites: as many tiles as fit across, in one or two rows.
    private static let tile: CGFloat = 92, tileGap: CGFloat = 14
    /// Suggestions: as many cards as fit across, one row.
    private static let card: CGFloat = 158, cardGap: CGFloat = 16

    private func page(_ width: CGFloat, favouriteRows: Int, suggestions: Bool, macs: Bool, recent: Bool) -> some View {
        let tiles = max(1, Int((width + Self.tileGap) / (Self.tile + Self.tileGap)))
        let cards = max(1, Int((width + Self.cardGap) / (Self.card + Self.cardGap)))
        // The page is as wide as what it shows, centred in the window (as Safari's), so the
        // header, the headings and the tiles all line up, however few Favourites there are.
        let across = min(tiles, max(1, model.favourites.count))
        let shownCards = suggestions ? min(cards, model.frequent.count) : 0
        let column = min(width, max(Self.span(across, Self.tile, Self.tileGap), Self.span(shownCards, Self.card, Self.cardGap), 440))
        return VStack(alignment: .leading, spacing: 26) {
            header.riseIn(0, arrived)
            if recent, !closed.tabs.isEmpty {
                RecentlyClosedSection(tabs: Array(closed.tabs.prefix(3)), model: model).riseIn(1, arrived)
            }
            StartSection(title: "Favourites") {
                if model.favourites.isEmpty {
                    Text("Press ⌘D on a page to add it here.").foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.tile), spacing: Self.tileGap, alignment: .top), count: across),
                              alignment: .leading, spacing: 16) {
                        ForEach(model.favourites.prefix(across * favouriteRows)) { site in SiteTile(site: site, model: model) }
                    }
                }
            }
            .riseIn(2, arrived)
            if suggestions, !model.frequent.isEmpty {
                StartSection(title: "Suggestions") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.cardGap), count: max(1, shownCards)), alignment: .leading) {
                        ForEach(model.frequent.prefix(shownCards)) { site in SuggestionCard(site: site, model: model) }
                    }
                }
                .riseIn(3, arrived)
            }
            if macs {
                ForEach(model.otherMacs) { mac in
                    StartSection(title: mac.name) { OtherMacTabs(device: mac, model: model, limit: 3) }
                }
            }
        }
        .frame(width: column, alignment: .leading)
        .padding(.vertical, 24)
    }

    /// The width of `count` items side by side.
    private static func span(_ count: Int, _ item: CGFloat, _ gap: CGFloat) -> CGFloat {
        count > 0 ? CGFloat(count) * item + CGFloat(count - 1) * gap : 0
    }

    private var still: Bool { Motion.reduced }
    /// 2 July (or UFOLIO_UFO_DAY=1 when testing).
    private var ufoDay: Bool { UFODay.isToday() || TestHooks.value("UFOLIO_UFO_DAY") == "1" }

    /// The logo, the wordmark, then the greeting with how many ads Ufolio has blocked so far.
    private var header: some View {
        VStack(spacing: 6) {
            HushLogoTile(size: 44).padding(.bottom, 2)
            AlienTitle(size: 40)
            HStack(spacing: 8) {
                Text(greeting)
                Text("·").foregroundStyle(.tertiary)
                BlockedSoFar()
            }
            .font(.system(size: 14, design: .rounded))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var greeting: String {
        if ufoDay { return "Happy World UFO Day" }
        return switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }
}

/// "12,345 ads blocked so far": on its own, so the count ticking up redraws only these words.
private struct BlockedSoFar: View {
    @ObservedObject private var stats = BlockStats.shared

    var body: some View {
        Text(stats.total == 1 ? "1 ad blocked so far" : "\(stats.total.formatted()) ads blocked so far")
            .contentTransition(.numericText())
            .animation(Motion.smooth, value: stats.total)
    }
}

private struct StartSection<Content: View, Accessory: View>: View {
    let title: String
    let accessory: Accessory
    let content: Content

    init(title: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 21, weight: .semibold)).tracking(-0.45).accessibilityAddTraits(.isHeader)
                Spacer()
                accessory
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RecentlyClosedSection: View {
    let tabs: [RecentlyClosed.Tab]
    @ObservedObject var model: StartPageModel

    var body: some View {
        StartSection(title: "Recently Closed Tabs") {
            Button { model.space.recentlyClosed.clear() } label: {
                Label("Clear All", systemImage: "xmark.circle.fill").font(.callout.weight(.medium))
            }
            .buttonStyle(.pop)
            .foregroundStyle(.tint)
        } content: {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(tabs) { tab in ClosedTabPill(tab: tab, model: model) }
            }
        }
    }
}

private struct ClosedTabPill: View {
    let tab: RecentlyClosed.Tab
    @ObservedObject var model: StartPageModel
    @State private var hovering = false

    var body: some View {
        let _ = model.icons
        Button {
            model.space.recentlyClosed.remove(tab)
            model.onOpen(tab.url, NSEvent.modifierFlags.contains(.command))
        } label: {
            HStack(spacing: 9) {
                Image(nsImage: Favicons.shared.icon(for: tab.url) ?? TileIcons.shared.icon(for: tab.url) ?? Favicons.placeholder)
                    .resizable().interpolation(.high).frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                    .foregroundStyle(.secondary)
                Text(tab.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hovering ? 0.14 : 0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pop)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .help(tab.url.absoluteString)
        .task(id: tab.url) { TileIcons.shared.load(tab.url) { model.bumpIcons() } }
    }
}

/// A favourite: an app-icon-style tile with its name underneath (a letter tile when it has no icon).
private struct SiteTile: View {
    let site: StartPageModel.Site
    @ObservedObject var model: StartPageModel
    @State private var hovering = false

    var body: some View {
        let _ = model.icons   // redraws as icons arrive
        Button { model.onOpen(site.url, NSEvent.modifierFlags.contains(.command)) } label: {
            VStack(spacing: 9) {
                SiteArtwork(url: site.url, title: site.title)
                .frame(width: 66, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.primary.opacity(0.09)))
                .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
                .scaleEffect(hovering ? 1.05 : 1)
                Text(site.title)
                    .font(.system(size: 12))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: 92, alignment: .top)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pop)
        .onHover { hovering = $0 }
        .animation(Motion.spring, value: hovering)
        .contextMenu {
            Button("Open in New Tab") { model.onOpen(site.url, true) }
            Divider()
            Button("Remove from Favourites") { model.remove(site) }
        }
        .help(site.url.absoluteString)
        .accessibilityLabel(site.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.onOpen(site.url, false) }   // a context menu took away VoiceOver's press
        .accessibilityAction(named: "Open in New Tab") { model.onOpen(site.url, true) }
    }
}

/// A suggestion from your history: a card tinted with the site's own colour, its icon, name,
/// address and when you were last there.
private struct SuggestionCard: View {
    let site: StartPageModel.Site
    @ObservedObject var model: StartPageModel
    @State private var hovering = false

    var body: some View {
        let _ = model.icons
        Button { model.onOpen(site.url, NSEvent.modifierFlags.contains(.command)) } label: {
            VStack(alignment: .leading, spacing: 0) {
                SiteArtwork(url: site.url, title: site.title)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
                .frame(maxWidth: .infinity)
                .frame(height: 84)
                VStack(alignment: .leading, spacing: 3) {
                    Text(site.title).font(.body.weight(.semibold)).lineLimit(1)
                    Text(TileIcons.host(site.url)).font(.subheadline).opacity(0.75).lineLimit(1)
                    Spacer(minLength: 10)
                    if let date = site.lastVisit { Text(Self.when(date)).font(.subheadline).opacity(0.7) }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
                .frame(height: 80, alignment: .top)
            }
            .foregroundStyle(.white)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(SiteArt.gradient(site.url))
            )
            .overlay(alignment: .top) {
                // A soft sheen across the top, like light on glass.
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .center))
                    .allowsHitTesting(false)
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
            // Lifted on hover rather than enlarged (scaling made its text go soft).
            .shadow(color: .black.opacity(hovering ? 0.26 : 0.16), radius: hovering ? 10 : 4, y: hovering ? 6 : 2)
            .offset(y: hovering ? -2 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.pop)
        .onHover { hovering = $0 }
        .animation(Motion.spring, value: hovering)
        .contextMenu {
            Button("Open in New Tab") { model.onOpen(site.url, true) }
            Button("Add to Favourites") { model.space.bookmarks.add(url: site.url, title: site.title); model.reload() }
            Divider()
            Button("Remove from Suggestions") { model.remove(site) }
        }
        .help(site.url.absoluteString)
        .accessibilityLabel("\(site.title), \(TileIcons.host(site.url))")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.onOpen(site.url, false) }
    }

    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

// MARK: Arriving

/// Each part rises in, one after another, the first time the page shows.
private struct RiseIn: ViewModifier {
    let order: Int
    let arrived: Bool

    func body(content: Content) -> some View {
        let shown = arrived || Motion.reduced
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .animation(Motion.reduced ? nil : .smooth(duration: 0.5).delay(0.04 + Double(order) * 0.05), value: arrived)
    }
}

private extension View {
    func riseIn(_ order: Int, _ arrived: Bool) -> some View { modifier(RiseIn(order: order, arrived: arrived)) }
}

/// The tabs open on another of your Macs (Sync).
private struct OtherMacTabs: View {
    let device: UfolioSync.Device
    @ObservedObject var model: StartPageModel
    /// The most tabs shown, so the page fits on one screen.
    let limit: Int

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(device.tabs.prefix(limit).enumerated()), id: \.offset) { index, tab in
                if index > 0 { Divider().padding(.leading, 40) }
                Button { model.onOpen(tab.url, NSEvent.modifierFlags.contains(.command)) } label: {
                    HStack(spacing: 10) {
                        Image(nsImage: Favicons.shared.icon(for: tab.url) ?? Favicons.placeholder)
                            .resizable().frame(width: 16, height: 16).foregroundStyle(.secondary)
                        Text(tab.title.isEmpty ? TileIcons.host(tab.url) : tab.title).lineLimit(1)
                        Spacer()
                        Text(TileIcons.host(tab.url)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pop)
            }
        }
        .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: World UFO Day

/// The start page in night colours on World UFO Day.
private struct NightSky: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.environment(\.colorScheme, .dark) } else { content }
    }
}

/// A deep-blue night with a fixed field of stars (drawn once), and the saucer drifting across it
/// the first time the start page shows that day.
private struct UFODaySky: View {
    let still: Bool
    @State private var flying = false
    @State private var flown = false
    private static let flightKey = "ufoDayFlight"

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.20), Color(red: 0.02, green: 0.02, blue: 0.07)],
                               startPoint: .top, endPoint: .bottom)
                Canvas { context, size in
                    var seed: UInt64 = 0x5EED_2026
                    func next() -> Double {
                        seed = seed &* 6364136223846793005 &+ 1442695040888963407
                        return Double(seed >> 11) / Double(1 << 53)
                    }
                    for _ in 0..<160 {
                        let point = CGPoint(x: next() * size.width, y: next() * size.height)
                        let r = 0.4 + next() * 0.9
                        context.fill(Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2)),
                                     with: .color(.white.opacity(0.25 + next() * 0.6)))
                    }
                }
                .drawingGroup()
                SaucerArt(beam: 0.6)
                    .frame(width: 58, height: 58)
                    .rotationEffect(.degrees(flown ? 4 : -6))
                    .offset(x: flown ? geo.size.width + 80 : -90, y: flown ? 80 : 130)
                    .opacity(flying ? 1 : 0)
            }
        }
        .accessibilityHidden(true)
        .onAppear(perform: fly)
    }

    /// Once a day, and not at all with Reduce Motion.
    private func fly() {
        let today = Date().formatted(.iso8601.year().month().day())
        let forced = TestHooks.value("UFOLIO_UFO_DAY") == "1"
        guard !still, forced || UserDefaults.standard.string(forKey: Self.flightKey) != today else { return }
        UserDefaults.standard.set(today, forKey: Self.flightKey)
        flying = true
        withAnimation(.easeInOut(duration: 9)) { flown = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 9.1) { flying = false }
    }
}
