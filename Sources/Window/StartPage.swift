import AppKit
import Combine
import SwiftUI

/// What a new tab shows, as Safari's start page: Extensions, Favourites (your bookmarks), the
/// Privacy Report, Recently Closed and Suggestions, all on one screen. Drawn by the app, not a web
/// page, so it's there at once and costs next to nothing; one per window, filled again each time it's shown.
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
    /// Bumped as icons arrive, so tiles redraw. An object of its own, watched by the tiles alone: as one of the
    /// model's own, each icon arriving redrew the whole page (every arrangement it tries to fit), and the Favourites
    /// drop-down under the address field with it.
    final class IconTick: ObservableObject { @Published fileprivate(set) var count = 0 }
    let icons = IconTick()

    var onOpen: (URL, _ newTab: Bool) -> Void = { _, _ in }
    /// The pointer rests on a tile (nil: it left): Head Start loads that page ahead, as it does for the
    /// Favourites bar. Tiles never did, so a page opened from them was hardly ever ready.
    var onRest: (URL?) -> Void = { _ in }
    /// Shown in a window: then history arriving (it loads in the background at launch) fills it in.
    var isShown = false
    private var historyWatch: AnyCancellable?
    private var favouritesWatch: AnyCancellable?

    /// The window's profile: its Favourites and history fill the page.
    let space: ProfileSpace

    /// Whether anything shows the Privacy Report (the Favourites sheet doesn't: it was worked out on every open).
    let showsReport: Bool
    /// Whether Suggestions come from your history: not under a Private window's address field, where your
    /// most visited sites were shown, as its start page says it keeps no history.
    let suggests: Bool

    init(space: ProfileSpace? = nil, showsReport: Bool = true, suggests: Bool = true) {
        let space = space ?? .personal
        self.space = space
        self.showsReport = showsReport
        self.suggests = suggests
        historyWatch = space.history.entriesChanged
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { if self?.isShown == true { self?.reload() } } }
        // A Favourite added, renamed or deleted (in the bar above, say) shows at once.
        favouritesWatch = space.bookmarks.itemsChanged
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { if self?.isShown == true { self?.reload() } } }
    }

    /// A tile's name: the page's title, tidied, or its site when the title is only spaces or invisible characters
    /// (a tile showed no name at all).
    nonisolated static func named(_ title: String, or site: String) -> String {
        let name = PasswordVault.shownName(title)
        return name.isEmpty ? site : name
    }

    func reload() {
        let marks = space.bookmarks.favourites
        // A favourite saved without a name goes by its site (its tile had no name under it, and VoiceOver read nothing).
        let sites = marks.prefix(24).map { Site(id: $0.id.uuidString, title: Self.named($0.title, or: TileIcons.host($0.url)), url: $0.url, bookmark: $0) }
        // Only when they changed: the same list set again redrew the tiles, and the address drop-down placed itself again.
        if sites != favourites { favourites = sites }
        // The Privacy Report is Personal's: other profiles' start pages showed its numbers as their own.
        // Set only when it changed, as the Favourites are: the same numbers set again redrew the whole page (each
        // Favourite added or history change).
        if showsReport {
            let fresh = space.profile.isPersonal ? PrivacyLog.shared.report() : PrivacyLog.Report()
            if fresh != report { report = fresh }
        }
        for site in favourites { TileIcons.shared.load(site.url) { [weak self] in self?.bumpIcons() } }
        // Suggestions are learnt from you: the sites you've visited most over the last 30 days.
        // (None while History is still loading at launch, rather than from a half-read list.)
        // Scoring all of history takes a moment, so it's done off the main thread and the last
        // suggestions stay on screen until the new ones are ready.
        // (Any scoring still on its way is dropped too: it put its suggestions back over the empty list.)
        guard suggests, space.history.isLoaded else { suggesting?.cancel(); if !frequent.isEmpty { frequent = [] }; return }
        let entries = Array(space.history.entries.values)
        // Sites are grouped as a whole (accounts.google.com is Google), so a favourite's other
        // addresses don't come back as more tiles for it, and one site gets one tile.
        let taken = Set(favourites.map { Domains.site(TileIcons.host($0.url)) }).union(hiddenSites)
        suggesting?.cancel()
        suggesting = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                HistoryEntry.mostVisitedSites(entries, limit: 6, site: { Domains.site(TileIcons.host($0)) }, excluding: taken)
                    .map { page, last in
                        let host = TileIcons.host(page.url)
                        return Site(id: Domains.site(host), title: Self.named(page.title, or: host), url: page.url, lastVisit: last)
                    }
            }.value
            guard let self, !Task.isCancelled else { return }
            if frequent != found { frequent = found }
            for site in found { TileIcons.shared.load(site.url) { [weak self] in self?.bumpIcons() } }
        }
    }
    private var suggesting: Task<Void, Never>?

    /// Icons arriving together redraw the page once, not once each.
    func bumpIcons() {
        guard !iconsQueued else { return }
        iconsQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.iconsQueued = false
                self.icons.count += 1
            }
        }
    }
    private var iconsQueued = false

    func remove(_ site: Site) {
        if let bookmark = site.bookmark { space.bookmarks.remove(bookmark) } else {
            // The site is no longer suggested; its history stays (removing the tile quietly erased all of it).
            hiddenSites.insert(Domains.site(TileIcons.host(site.url)))
        }
        reload()
    }

    /// Sites you've taken out of Suggestions, kept for each profile.
    private var hiddenKey: String { Self.hiddenKey(space) }
    private static func hiddenKey(_ space: ProfileSpace) -> String {
        space.isPersonal ? "startPage.hiddenSuggestions" : "startPage.hiddenSuggestions.\(space.id.uuidString)"
    }
    /// All History cleared: the sites taken out of Suggestions go too (the list named where you'd been after the
    /// history itself was gone).
    static func forgetHidden(_ space: ProfileSpace) { UserDefaults.standard.removeObject(forKey: hiddenKey(space)) }
    private var hiddenSites: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: hiddenKey) }
    }
}

struct StartPageView: View {
    @ObservedObject var model: StartPageModel
    @ObservedObject var closed: RecentlyClosed
    @ObservedObject private var extensions = ExtensionStore.shared
    /// The Extensions card was put away with its ×.
    @AppStorage("startPage.extensionsHidden") private var extensionsHidden = false
    /// The page has risen in: kept here, so it doesn't rise again as the arrangement changes.
    @State private var arrived = false

    /// The whole page on one screen, never a scroll: the fullest arrangement that fits the
    /// window, letting go of the least needed first (a second row of Favourites, then
    /// Suggestions, Recently Closed, the Extensions card, the Privacy Report), centred in the window.
    var body: some View {
        GeometryReader { geo in
            let width = min(940, max(0, geo.size.width - 96))
            ViewThatFits(in: .vertical) {
                page(width, favouriteRows: 2, suggestions: true, recent: true, promo: true, privacy: true, spacing: Self.roomy)
                page(width, favouriteRows: 2, suggestions: true, recent: true, promo: true, privacy: true)
                page(width, favouriteRows: 1, suggestions: true, recent: true, promo: true, privacy: true)
                page(width, favouriteRows: 1, suggestions: false, recent: true, promo: true, privacy: true)
                page(width, favouriteRows: 1, suggestions: false, recent: false, promo: true, privacy: true)
                page(width, favouriteRows: 1, suggestions: false, recent: false, promo: false, privacy: true)
                page(width, favouriteRows: 1, suggestions: false, recent: false, promo: false, privacy: false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear { arrived = true }
        // The website's wallpaper (ufoliobrowser.com's night sky), exactly; on World UFO Day, the saucer's night.
        .background {
            if ufoDay {
                UFODaySky(still: still).ignoresSafeArea()
            } else {
                WebsiteSky().ignoresSafeArea()
            }
        }
        .modifier(NightSky(on: true))   // light text on the sky, whatever the Mac's appearance
        .animation(Motion.contentSmooth, value: closed.tabs.count)
    }

    /// Favourites: as many tiles as fit across, in one or two rows.
    /// A column is as wide as the icon, so the first and last line up with the headings and cards; names spread into the gaps.
    private static let tile: CGFloat = SiteTile.icon, tileGap: CGFloat = 38
    /// Between sections: more where the window has the height, never at the cost of a section.
    private static let roomy: CGFloat = 30, snug: CGFloat = 20
    /// Suggestions: as many cards as fit across, one row.
    private static let card: CGFloat = 158, cardGap: CGFloat = 16

    /// Shown until you've added an extension or put it away.
    /// Personal only: extensions don't run in other profiles' windows.
    private var showsExtensions: Bool { !extensionsHidden && extensions.installed.isEmpty && model.space.isPersonal }

    private func page(_ width: CGFloat, favouriteRows: Int, suggestions: Bool, recent: Bool, promo: Bool, privacy: Bool, spacing: CGFloat = snug) -> some View {
        let tiles = max(1, Int((width + Self.tileGap) / (Self.tile + Self.tileGap)))
        let cards = max(1, Int((width + Self.cardGap) / (Self.card + Self.cardGap)))
        // The page is as wide as what it shows, centred in the window (as Safari's), so the
        // header, the headings and the tiles all line up, however few Favourites there are.
        let across = min(tiles, max(1, model.favourites.count))
        let shownCards = suggestions ? min(cards, model.frequent.count) : 0
        let column = min(width, max(Self.span(across, Self.tile, Self.tileGap), Self.span(shownCards, Self.card, Self.cardGap), 620))
        return VStack(alignment: .leading, spacing: spacing) {
            header.riseIn(0, arrived)
            if promo, showsExtensions {
                ExtensionsCard(model: model) { withAnimation(Motion.contentSmooth) { extensionsHidden = true } }
                    .perchedAlien(true)
                    .riseIn(1, arrived)
            }
            if recent, !closed.tabs.isEmpty {
                RecentlyClosedSection(tabs: Array(closed.tabs.prefix(3)), closed: closed, model: model).riseIn(1, arrived)
            }
            StartSection(title: "Favourites") {
                if model.favourites.isEmpty {
                    Text("Pages you add to Favourites show here.").foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.tile), spacing: Self.tileGap, alignment: .top), count: across),
                              alignment: .leading, spacing: 16) {
                        ForEach(model.favourites.prefix(across * favouriteRows)) { site in SiteTile(site: site, model: model) }
                    }
                }
            }
            .riseIn(2, arrived)
            if privacy, model.report.sitesVisited > 0 {
                // Without the Extensions card, the alien sits on the Privacy Report instead.
                PrivacyReportSection(report: model.report, perch: !(promo && showsExtensions)).riseIn(3, arrived)
            }
            if suggestions, !model.frequent.isEmpty {
                StartSection(title: "Suggestions") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.cardGap), count: max(1, shownCards)), alignment: .leading) {
                        ForEach(model.frequent.prefix(shownCards)) { site in SuggestionCard(site: site, model: model) }
                    }
                }
                .riseIn(4, arrived)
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
            UfolioLogoTile(size: 56).padding(.bottom, 4)
            AlienTitle(size: 46)
            HStack(spacing: 8) {
                // Looked at again each minute: a start page left open said "Good evening" all the next morning.
                TimelineView(.everyMinute) { context in Text(greeting(at: context.date)) }
                Text("·").foregroundStyle(.tertiary)
                BlockedSoFar()
            }
            .font(.system(size: 15))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func greeting(at date: Date) -> String {
        if ufoDay { return "Happy World UFO Day" }
        return switch Calendar.current.component(.hour, from: date) {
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
        // Ads and trackers: the total counts both (it called 2,000 trackers "ads"). Still, as all of Ufolio is.
        Text(stats.total == 1 ? "1 ad or tracker blocked so far" : "\(stats.total.formatted()) ads and trackers blocked so far")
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 20, weight: .bold)).tracking(-0.4).accessibilityAddTraits(.isHeader)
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
    /// The list shown: the window's own (a private window's, in one).
    let closed: RecentlyClosed
    @ObservedObject var model: StartPageModel

    var body: some View {
        StartSection(title: "Recently Closed Tabs") {
            Button { closed.clear() } label: {
                Label("Clear All", systemImage: "xmark.circle.fill").font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.press)
            .foregroundStyle(Brand.ink.opacity(0.85))
        } content: {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(tabs) { tab in ClosedTabPill(tab: tab, closed: closed, model: model) }
            }
        }
    }
}

private struct ClosedTabPill: View {
    private static let shape = RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous)
    let tab: RecentlyClosed.Tab
    let closed: RecentlyClosed
    let model: StartPageModel
    @ObservedObject private var icons: StartPageModel.IconTick
    @State private var hovering = false

    init(tab: RecentlyClosed.Tab, closed: RecentlyClosed, model: StartPageModel) {
        self.tab = tab
        self.closed = closed
        self.model = model
        _icons = ObservedObject(wrappedValue: model.icons)
    }

    var body: some View {
        let _ = icons.count   // redraws as icons arrive
        Button {
            closed.remove(tab)
            model.onOpen(tab.url, NSEvent.modifierFlags.contains(.command))
        } label: {
            HStack(spacing: 9) {
                Image(nsImage: Favicons.shared.icon(for: tab.url) ?? TileIcons.shared.icon(for: tab.url) ?? Favicons.placeholder)
                    .resizable().interpolation(.high).frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                    .foregroundStyle(.secondary)
                // A page closed before it had a title is named by its site (the pill was blank).
                Text(StartPageModel.named(tab.title, or: TileIcons.host(tab.url))).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(Self.shape.fill(Color.primary.opacity(hovering ? 0.15 : 0.09)))
            .modifier(LitEdge(shape: Self.shape, lit: hovering))
            .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .onHover { hovering = $0 }
        .animation(Motion.contentHover, value: hovering)
        .help(tab.url.absoluteString)
        .task(id: tab.url) { TileIcons.shared.load(tab.url) { model.bumpIcons() } }
    }
}

/// A favourite: an app-icon-style tile with its name underneath (a letter tile when it has no icon).
struct SiteTile: View {
    /// The icon's side, and its corners (the Dock's proportions).
    static let icon: CGFloat = 68
    private static let shape = RoundedRectangle(cornerRadius: icon * 0.235, style: .continuous)
    let site: StartPageModel.Site
    let model: StartPageModel
    @ObservedObject private var icons: StartPageModel.IconTick
    @State private var hovering = false
    @State private var resting: Task<Void, Never>?

    init(site: StartPageModel.Site, model: StartPageModel) {
        self.site = site
        self.model = model
        _icons = ObservedObject(wrappedValue: model.icons)
    }

    var body: some View {
        let _ = icons.count   // redraws as icons arrive
        Button {
            resting?.cancel()   // clicked before the rest: nothing to load ahead now (as a Favourites bar chip)
            model.onOpen(site.url, NSEvent.modifierFlags.contains(.command))
        } label: {
            VStack(spacing: 9) {
                SiteArtwork(url: site.url, title: site.title)
                .frame(width: Self.icon, height: Self.icon)
                .clipShape(Self.shape)
                .modifier(LitEdge(shape: Self.shape, lit: hovering))
                .shadow(color: .black.opacity(hovering ? 0.28 : 0.18), radius: hovering ? 8 : 3, y: hovering ? 4 : 2)
                .scaleEffect(hovering && !Motion.contentStill ? 1.05 : 1)
                Text(site.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: 92, alignment: .top)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .onHover { inside in
            hovering = inside
            resting?.cancel()
            if inside {
                let url = site.url
                resting = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))   // resting on it, not passing over
                    if !Task.isCancelled { model.onRest(url) }
                }
            } else {
                model.onRest(nil)
            }
        }
        .onDisappear { resting?.cancel() }
        .animation(Motion.contentSpring, value: hovering)
        .contextMenu {
            Button("Open in New Tab") { model.onOpen(site.url, true) }
            if site.bookmark == nil {
                // A Frequently Visited tile (the Favourites sheet shows them too): removing it forgets the
                // site's history, so it must say so, not "from Favourites".
                Button("Add to Favourites") { model.space.bookmarks.addFavourite(url: site.url, title: site.title); model.reload() }
                Divider()
                Button("Remove from Suggestions") { model.remove(site) }
            } else {
                Divider()
                Button("Remove from Favourites") { model.remove(site) }
            }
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
    let model: StartPageModel
    @ObservedObject private var icons: StartPageModel.IconTick
    @State private var hovering = false
    @State private var resting: Task<Void, Never>?

    init(site: StartPageModel.Site, model: StartPageModel) {
        self.site = site
        self.model = model
        _icons = ObservedObject(wrappedValue: model.icons)
    }

    var body: some View {
        let _ = icons.count   // redraws as icons arrive
        Button {
            resting?.cancel()   // clicked before the rest: nothing to load ahead now (as a Favourites bar chip)
            model.onOpen(site.url, NSEvent.modifierFlags.contains(.command))
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                SiteArtwork(url: site.url, title: site.title)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
                .frame(maxWidth: .infinity)
                .frame(height: 84)
                VStack(alignment: .leading, spacing: 3) {
                    Text(site.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(TileIcons.host(site.url)).font(.system(size: 12)).opacity(0.75).lineLimit(1)
                    Spacer(minLength: 10)
                    // Each minute too, so a card left on screen past midnight doesn't still say "Today".
                    if let date = site.lastVisit { TimelineView(.everyMinute) { _ in Text(Self.when(date)).font(.system(size: 12)).opacity(0.7) } }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
                .frame(height: 80, alignment: .top)
            }
            .foregroundStyle(.white)
            .background(
                RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous)
                    .fill(SiteArt.gradient(site.url))
            )
            .overlay(alignment: .top) {
                // A soft sheen across the top, like light on glass.
                RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .center))
                    .allowsHitTesting(false)
            }
            .modifier(LitEdge(shape: RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous), lit: hovering))
            // Lifted on hover rather than enlarged (scaling made its text go soft).
            .shadow(color: .black.opacity(hovering ? 0.26 : 0.16), radius: hovering ? 10 : 4, y: hovering ? 6 : 2)
            .offset(y: hovering && !Motion.contentStill ? -2 : 0)
            .contentShape(RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous))
        }
        .buttonStyle(.press)
        .onHover { inside in
            hovering = inside
            resting?.cancel()
            if inside {
                let url = site.url
                resting = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))   // resting on it, not passing over
                    if !Task.isCancelled { model.onRest(url) }
                }
            } else {
                model.onRest(nil)
            }
        }
        .onDisappear { resting?.cancel() }
        .animation(Motion.contentSpring, value: hovering)
        .contextMenu {
            Button("Open in New Tab") { model.onOpen(site.url, true) }
            Button("Add to Favourites") { model.space.bookmarks.addFavourite(url: site.url, title: site.title); model.reload() }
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
        // Counted in calendar days: by the clock, last Thursday at 10 was "6 days ago" on Thursday at 9, and read "Thursday",
        // as if today.
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

// MARK: Extensions and the Privacy Report

/// A pane of Liquid Glass over the wallpaper on macOS 26 (Project Beautify: one glass everywhere); flat frosted glass
/// on 15.
private struct StartGlass: ViewModifier {
    static let shape = RoundedRectangle(cornerRadius: Design.Radius.panel, style: .continuous)
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: Self.shape).modifier(LitEdge(shape: Self.shape))
        } else {
            content
                .background(Self.shape.fill(Color.white.opacity(0.06)))
                .background(.ultraThinMaterial, in: Self.shape)
                .overlay(Self.shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        }
    }
}

/// A button on one of the glass panes: a pale fill, a touch brighter under the pointer. Not glass itself: glass on glass
/// has nothing to bend, so the button couldn't be told from its card.
private struct FrostedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FrostedLabel(configuration: configuration)
    }

    private struct FrostedLabel: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            let shape = ControlShape(height: 30)
            let label = configuration.label
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 14)
                .frame(height: 30)
            label
                .background(shape.fill(Color.white.opacity(configuration.isPressed ? 0.26 : hovering ? 0.20 : 0.13)))
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !Motion.contentStill ? 0.97 : 1)
                .onHover { hovering = $0 }
                .animation(Motion.contentHover, value: hovering)
                .animation(Motion.contentSpring, value: configuration.isPressed)
        }
    }
}

/// Extensions, as Safari's start page offers them: a few in a cluster, a line on what they do and
/// a way to the Chrome Web Store. Gone once you've added one, or with its ×.
private struct ExtensionsCard: View {
    @ObservedObject var model: StartPageModel
    let hide: () -> Void

    /// Stand-ins for the kinds of extension there are (no other company's icons).
    private static let tiles: [(symbol: String, colours: [Color], x: CGFloat, y: CGFloat, size: CGFloat)] = [
        ("moon.fill", [Color(red: 0.55, green: 0.25, blue: 0.95), Color(red: 0.30, green: 0.10, blue: 0.65)], 0, 22, 36),
        ("tag.fill", [Color(red: 1.0, green: 0.84, blue: 0.25), Color(red: 0.95, green: 0.62, blue: 0.10)], 26, 0, 40),
        ("shield.lefthalf.filled", [Color(red: 0.92, green: 0.28, blue: 0.30), Color(red: 0.66, green: 0.10, blue: 0.16)], 52, 16, 46),
        ("clock.fill", [Color(red: 0.95, green: 0.45, blue: 0.85), Color(red: 0.70, green: 0.20, blue: 0.70)], 92, 0, 40),
        ("command", [Color(red: 0.80, green: 0.12, blue: 0.20), Color(red: 0.55, green: 0.04, blue: 0.10)], 104, 24, 38),
    ]

    var body: some View {
        HStack(spacing: 22) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(Self.tiles.enumerated()), id: \.offset) { _, tile in
                    RoundedRectangle(cornerRadius: tile.size * 0.25, style: .continuous)
                        .fill(LinearGradient(colors: tile.colours, startPoint: .top, endPoint: .bottom))
                        .overlay(Image(systemName: tile.symbol).font(.system(size: tile.size * 0.44, weight: .semibold)).foregroundStyle(.white))
                        .frame(width: tile.size, height: tile.size)
                        .shadow(color: .black.opacity(0.22), radius: 3, y: 2)
                        .offset(x: tile.x, y: tile.y)
                }
            }
            .frame(width: 142, height: 64, alignment: .topLeading)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Extensions").font(.system(size: 17, weight: .semibold)).tracking(-0.3)
                Text("Add extensions from the Chrome Web Store to find discounts, block more and do more.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                model.onOpen(URL(string: "https://chromewebstore.google.com/category/extensions")!, false)
            } label: {
                Label("Browse Extensions", systemImage: "puzzlepiece.extension")
            }
            .buttonStyle(FrostedButtonStyle())
            .fixedSize()
        }
        .padding(.leading, 24)
        .padding(.trailing, 20)
        .padding(.vertical, 16)
        .modifier(StartGlass())
        .overlay(alignment: .topLeading) {
            Button(action: hide) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.secondary)
            }
            .buttonStyle(.press)
            .help("Hide Extensions")
            .accessibilityLabel("Hide Extensions")
            .padding(8)
        }
    }
}

/// The Privacy Report, from Force Field's last 30 days: trackers it stopped, how many of the sites
/// you visited tried to contact one, and the tracker seen on the most sites.
private struct PrivacyReportSection: View {
    let report: PrivacyLog.Report
    var perch = false

    var body: some View {
        StartSection(title: "Privacy Report") {
            Button("Show More") { SettingsWindow.show(.forceField) }
                .buttonStyle(.press)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Brand.ink.opacity(0.85))
        } content: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(LinearGradient(colors: [Color(red: 0.45, green: 0.95, blue: 0.55), Color(red: 0.15, green: 0.70, blue: 0.40)],
                                                        startPoint: .top, endPoint: .bottom))
                    Text("Force Field stops trackers from profiling you.")
                        .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    Text("Last 30 days").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(16)
                .modifier(StartGlass())
                stat("Trackers stopped", report.trackers.formatted())
                stat("Websites that contacted trackers", report.share.formatted(.percent.precision(.fractionLength(0))))
                if let top = report.top {
                    stat("Most contacted tracker", top.tracker, detail: top.sites == 1 ? "on 1 website" : "on \(top.sites) websites")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .perchedAlien(perch, inset: 60)
        }
    }

    private func stat(_ title: String, _ value: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
            Text(value).font(.system(size: 26, weight: .semibold)).tracking(-0.6).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .modifier(StartGlass())
        .accessibilityElement(children: .combine)
    }
}

// MARK: Arriving

/// Each part rises in, one after another, the first time the page shows.
private struct RiseIn: ViewModifier {
    let order: Int
    let arrived: Bool

    func body(content: Content) -> some View {
        let shown = arrived || Motion.contentStill
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 8)
            .animation(Motion.contentStill ? nil : .smooth(duration: 0.32).delay(Double(order) * 0.03), value: arrived)
    }
}

private extension View {
    func riseIn(_ order: Int, _ arrived: Bool) -> some View { modifier(RiseIn(order: order, arrived: arrived)) }
}

// MARK: The website's sky

/// ufoliobrowser.com's wallpaper, the very file (Resources/Wallpaper.svg, the site's assets/img/wallpaper.svg): faint
/// saucers, planets and sparkles in grey line on black, laid as the site lays it (site.css): 1600 × 1600 tiles across
/// a black page, centred across and from the top.
struct WebsiteSky: View {
    /// Read once: the drawing is the same for every start page.
    private static let tile: NSImage? = Bundle.main.url(forResource: "Wallpaper", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
    private static let side: CGFloat = 1600

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            guard let tile = Self.tile else { return }
            let image = context.resolve(Image(nsImage: tile))
            // "50% 0": a tile's middle at the page's middle, its top at the top; repeated out to both sides.
            var x = size.width / 2 - Self.side / 2
            while x > 0 { x -= Self.side }
            while x < size.width {
                var y: CGFloat = 0
                while y < size.height {
                    context.draw(image, in: CGRect(x: x, y: y, width: Self.side, height: Self.side))
                    y += Self.side
                }
                x += Self.side
            }
        }
        .drawingGroup()
        .accessibilityHidden(true)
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
        withAnimation(nil) { flown = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 9.1) { flying = false }
    }
}
