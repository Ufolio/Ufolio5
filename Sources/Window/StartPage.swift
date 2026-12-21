import AppKit
import Combine
import SwiftUI

/// What a new tab shows: your Favourites, what you were in the middle of, and a line on what Force Field has stopped,
/// all on one screen (Edit This Page chooses, and adds Suggestions). Drawn by the app, not a web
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
    /// What you were in the middle of, from the last few days' History.
    @Published private(set) var trips: [HistoryTrip] = []
    /// Bumped as icons arrive, so tiles redraw. An object of its own, watched by the tiles alone: as one of the
    /// model's own, each icon arriving redrew the whole page (every arrangement it tries to fit), and the Favourites
    /// drop-down under the address field with it.
    final class IconTick: ObservableObject { @Published fileprivate(set) var count = 0 }
    let icons = IconTick()

    var onOpen: (URL, _ newTab: Bool) -> Void = { _, _ in }
    /// Several pages at once: the first here, the rest in tabs behind it.
    var onOpenAll: ([URL]) -> Void = { _ in }
    /// The pointer rests on a tile (nil: it left): Head Start loads that page ahead, as it does for the
    /// Favourites bar. Tiles never did, so a page opened from them was hardly ever ready.
    var onRest: (URL?) -> Void = { _ in }
    /// Shown in a window: then history arriving (it loads in the background at launch) fills it in.
    var isShown = false
    private var historyWatch: AnyCancellable?
    private var favouritesWatch: AnyCancellable?

    /// The window's profile: its Favourites and history fill the page.
    let space: ProfileSpace

    /// Whether it shows what you were in the middle of (the Favourites sheet doesn't).
    let carriesOn: Bool
    /// Whether Suggestions come from your history: not under a Private window's address field, where your
    /// most visited sites were shown, as its start page says it keeps no history.
    let suggests: Bool

    init(space: ProfileSpace? = nil, carriesOn: Bool = true, suggests: Bool = true) {
        let space = space ?? .personal
        self.space = space
        self.carriesOn = carriesOn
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
        for site in favourites { TileIcons.shared.load(site.url) { [weak self] in self?.bumpIcons() } }
        // Suggestions are learnt from you: the sites you've visited most over the last 30 days.
        // (None while History is still loading at launch, rather than from a half-read list.)
        // Scoring all of history takes a moment, so it's done off the main thread and the last
        // suggestions stay on screen until the new ones are ready.
        // (Any scoring still on its way is dropped too: it put its suggestions back over the empty list.)
        guard suggests, space.history.isLoaded else { suggesting?.cancel()
            if !frequent.isEmpty { frequent = [] }
            if !trips.isEmpty { trips = [] }
            return
        }
        let history = space.history.entries   // the dictionary, not its values: copying 10,000 of them cost a frame as ⌘T's tab grew in
        // Sites are grouped as a whole (accounts.google.com is Google), so a favourite's other
        // addresses don't come back as more tiles for it, and one site gets one tile.
        let hiddenNow = hiddenTrips, carriesOn = carriesOn
        let taken = Set(favourites.map { Domains.site(TileIcons.host($0.url)) }).union(hiddenSites)
        suggesting?.cancel()
        suggesting = Task { [weak self] in
            let (found, going) = await Task.detached(priority: .userInitiated) {
                let entries = Array(history.values)
                return (HistoryEntry.mostVisitedSites(entries, limit: 6, site: { Domains.site(TileIcons.host($0)) }, excluding: taken)
                    .map { page, last in
                        let host = TileIcons.host(page.url)
                        return Site(id: Domains.site(host), title: Self.named(page.title, or: host), url: page.url, lastVisit: last)
                    }, carriesOn ? HistoryTrip.unfinished(in: entries, limit: CarryOnSection.mostEver, hidden: hiddenNow) : [])
            }.value
            guard let self, !Task.isCancelled else { return }
            if frequent != found { frequent = found }
            if trips != going { trips = going }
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
    static func forgetHidden(_ space: ProfileSpace) {
        UserDefaults.standard.removeObject(forKey: hiddenKey(space))
        UserDefaults.standard.removeObject(forKey: hiddenKey(space) + ".trips")
    }
    /// A site forgotten (Library › Forget This Site): its name goes from the sites taken out of Suggestions too (it
    /// stayed in the preferences file for good).
    /// True if it was there (so Undo knows to put it back).
    @discardableResult
    static func forgetHidden(site: String, in space: ProfileSpace) -> Bool {
        let key = hiddenKey(space)
        guard var hidden = UserDefaults.standard.stringArray(forKey: key), hidden.contains(site) else { return false }
        hidden.removeAll { $0 == site }
        UserDefaults.standard.set(hidden, forKey: key)
        return true
    }
    /// Undo of Forget This Site: taken out of Suggestions again, as it was.
    static func hide(site: String, in space: ProfileSpace) {
        let key = hiddenKey(space)
        var hidden = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !hidden.contains(site) else { return }
        hidden.append(site)
        UserDefaults.standard.set(hidden.sorted(), forKey: key)
    }
    /// Not shown under Carry On again; its pages stay in History.
    func hide(_ trip: HistoryTrip) {
        hiddenTrips.insert(trip.subject)
        trips.removeAll { $0.id == trip.id }
        reload()
    }
    private var hiddenTrips: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: hiddenKey + ".trips") ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: hiddenKey + ".trips") }
    }
    private var hiddenSites: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: hiddenKey) }
    }
}

struct StartPageView: View {
    @ObservedObject var model: StartPageModel
    @ObservedObject var closed: RecentlyClosed
    /// What's on the page, chosen with Edit This Page.
    @AppStorage("startPage.favourites") private var showsFavourites = true
    @AppStorage("startPage.carryOn") private var showsCarryOn = true
    @AppStorage("startPage.suggestions") private var showsSuggestions = false
    @AppStorage("startPage.stopped") private var showsStopped = true
    /// The page has risen in: kept here, so it doesn't rise again as the arrangement changes.
    @State private var arrived = false
    /// The shown arrangement's width, so the foot lines up with the cards above it.
    @State private var footWidth: CGFloat?

    /// The whole page on one screen, never a scroll: the fullest arrangement that fits the window, letting go of the
    /// least needed first (Carry On's second row, a second row of Favourites beside Suggestions, then Suggestions, then
    /// Carry On), centred in the window. Up to 12 Favourites (two rows of six) and 6 to carry on with (two rows of three).
    var body: some View {
        GeometryReader { geo in
            let width = min(860, max(0, geo.size.width - 96))
            ViewThatFits(in: .vertical) {
                page(width, favouriteRows: 2, suggestions: true, carryOn: 2, spacing: Self.roomy)
                page(width, favouriteRows: 2, suggestions: true, carryOn: 1, spacing: Self.roomy)
                page(width, favouriteRows: 1, suggestions: true, carryOn: 1, spacing: Self.roomy)
                page(width, favouriteRows: 1, suggestions: true, carryOn: 1)
                page(width, favouriteRows: 2, suggestions: false, carryOn: 2, spacing: Self.roomy)
                page(width, favouriteRows: 2, suggestions: false, carryOn: 1, spacing: Self.roomy)
                page(width, favouriteRows: 1, suggestions: false, carryOn: 1, spacing: Self.roomy)
                page(width, favouriteRows: 1, suggestions: false, carryOn: 1)
                page(width, favouriteRows: 1, suggestions: false, carryOn: 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .overlay(alignment: .bottom) { foot.frame(width: footWidth ?? min(width, 620)).padding(.bottom, 18).riseIn(3, arrived) }
            .onPreferenceChange(StartColumn.self) { footWidth = $0 }
        }
        .onAppear { arrived = true }
        // Black with the saucer embossed in it; on World UFO Day, the saucer's night.
        .background {
            if ufoDay {
                UFODaySky(still: still).ignoresSafeArea()
            } else {
                UfolioWallpaper().ignoresSafeArea()
            }
        }
        .modifier(NightSky(on: true))   // light text on the sky, whatever the Mac's appearance
        .animation(Motion.contentSmooth, value: closed.tabs.count)
    }

    /// Favourites: as many tiles as fit across, in one or two rows.
    /// A column is as wide as the icon, so the first and last line up with the headings and cards; names spread into the gaps.
    private static let tile: CGFloat = SiteTile.icon, tileGap: CGFloat = 38
    /// Six to a row, so two rows hold 12.
    private static let favouritesAcross = 6
    /// Between sections: more where the window has the height, never at the cost of a section.
    private static let roomy: CGFloat = 38, snug: CGFloat = 22
    /// Suggestions: as many cards as fit across, one row.
    private static let card: CGFloat = 158, cardGap: CGFloat = 16

    /// `carryOn`: rows of Carry On cards (none, one or two).
    private func page(_ width: CGFloat, favouriteRows: Int, suggestions: Bool, carryOn: Int, spacing: CGFloat = snug) -> some View {
        let tiles = max(1, Int((width + Self.tileGap) / (Self.tile + Self.tileGap)))
        let cards = max(1, Int((width + Self.cardGap) / (Self.card + Self.cardGap)))
        // The page is as wide as what it shows, centred in the window (as Safari's), so the
        // header, the headings and the tiles all line up, however few Favourites there are.
        let across = min(tiles, Self.favouritesAcross, max(1, model.favourites.count))
        // With no Favourites yet, Suggestions fill the page whether chosen or not.
        let suggests = suggestions && (showsSuggestions || (showsFavourites && model.favourites.isEmpty))
        let carriesOn = carryOn > 0 && showsCarryOn && (!model.trips.isEmpty || !closed.tabs.isEmpty)
        let shownCards = suggests ? min(cards, model.frequent.count) : 0
        let column = min(width, max(showsFavourites ? Self.span(across, Self.tile, Self.tileGap) : 0, Self.span(shownCards, Self.card, Self.cardGap),
                                    carriesOn || (showsFavourites && model.favourites.isEmpty) ? 620 : 0))
        return VStack(alignment: .leading, spacing: spacing) {
            header.fixedSize().frame(maxWidth: .infinity).riseIn(0, arrived)
            if showsFavourites {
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
                .riseIn(1, arrived)
            }
            if carriesOn {
                CarryOnSection(model: model, closed: closed, most: CarryOnSection.across * carryOn).riseIn(2, arrived)
            }
            if suggests, !model.frequent.isEmpty {
                StartSection(title: "Suggestions") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.cardGap), count: max(1, shownCards)), alignment: .leading) {
                        ForEach(model.frequent.prefix(shownCards)) { site in SuggestionCard(site: site, model: model) }
                    }
                }
                .riseIn(3, arrived)
            }
        }
        .frame(width: column, alignment: .leading)
        .preference(key: StartColumn.self, value: column)
        .padding(.top, 24)
        .padding(.bottom, 56)   // the line at the foot
    }

    /// The foot of the page: what Force Field has stopped today, and what the page shows.
    private var foot: some View {
        HStack {
            if showsStopped { StoppedToday() }
            Spacer()
            Menu {
                Toggle("Favourites", isOn: $showsFavourites)
                Toggle("Carry On", isOn: $showsCarryOn)
                Toggle("Suggestions", isOn: $showsSuggestions)
                Toggle("Stopped Today", isOn: $showsStopped)
                // Personal only: extensions don't run in other profiles' windows.
                if model.space.isPersonal {
                    Divider()
                    Button("Browse Extensions…") { model.onOpen(URL(string: "https://chromewebstore.google.com/category/extensions")!, false) }
                }
            } label: {
                Label("Edit This Page", systemImage: "slider.horizontal.3").contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.press)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.secondary)
    }

    /// The width of `count` items side by side.
    private static func span(_ count: Int, _ item: CGFloat, _ gap: CGFloat) -> CGFloat {
        count > 0 ? CGFloat(count) * item + CGFloat(count - 1) * gap : 0
    }

    private var still: Bool { Motion.reduced }
    /// 2 July (or UFOLIO_UFO_DAY=1 when testing).
    private var ufoDay: Bool { UFODay.isToday() || TestHooks.value("UFOLIO_UFO_DAY") == "1" }

    /// The logo and a greeting.
    private var header: some View {
        VStack(spacing: 12) {
            UfolioLogoTile(size: 56)
            // Looked at again each minute: a start page left open said "Good evening" all the next morning.
            TimelineView(.everyMinute) { context in Text(greeting(at: context.date)) }
                .font(.system(size: 32, weight: .bold)).tracking(-0.8)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity)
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

/// "214 ads and trackers stopped today": on its own, so the count ticking up redraws only these words. Opens Force
/// Field's settings, where the rest of the figures are.
private struct StoppedToday: View {
    @ObservedObject private var stats = BlockStats.shared
    @AppStorage(Prefs.blockingMode) private var mode = BlockingMode.strict.rawValue

    var body: some View {
        Button { SettingsWindow.show(.forceField) } label: {
            // Each minute too: yesterday's count stayed as today's until something was next stopped.
            TimelineView(.everyMinute) { _ in Label(words, systemImage: "shield.lefthalf.filled").monospacedDigit() }
                .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .help("Open Force Field’s settings")
    }
    private var words: String {
        let n = stats.today
        if BlockingMode(rawValue: mode) == .off { return "Force Field is off" }
        return n == 0 ? "Force Field is ready" : n == 1 ? "1 ad or tracker stopped today" : "\(n.formatted()) ads and trackers stopped today"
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

/// Carry On: what you were in the middle of, from History, then tabs you've just closed. Three cards.
private struct CarryOnSection: View {
    @ObservedObject var model: StartPageModel
    /// The list shown: the window's own.
    @ObservedObject var closed: RecentlyClosed
    /// How many it shows: a row of three, or two rows (six) where the window has the height.
    var most = 3
    static let across = 3
    nonisolated static let mostEver = 6

    var body: some View {
        let trips = Array(model.trips.prefix(most))
        // Not a closed tab that's already one of a trip's pages.
        let inTrips = Set(trips.flatMap { $0.entries.map(\.id) })
        let tabs = closed.tabs.filter { !inTrips.contains($0.id) }.prefix(most - trips.count)
        if !trips.isEmpty || !tabs.isEmpty {
            StartSection(title: "Carry On") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: min(Self.across, max(2, trips.count + tabs.count))), spacing: 12) {
                    ForEach(trips) { trip in
                        CarryOnCard(url: trip.entries[0].url, title: trip.name, pages: trip.entries.count, date: trip.latest, model: model) {
                            model.onOpenAll(trip.openable)
                        }
                        .help(trip.entries.prefix(HistoryTrip.mostOpened).map { StartPageModel.named($0.title, or: TileIcons.host($0.url)) }.joined(separator: "\n"))
                        .contextMenu {
                            Button("Open Last Page Only") { model.onOpen(trip.entries[0].url, false) }
                            Divider()
                            Button(trip.isTopic ? "Don’t Show Trips About “\(trip.subject.capitalized)”" : "Don’t Show “\(trip.name)”") { withAnimation(Motion.contentSmooth) { model.hide(trip) } }
                        }
                    }
                    ForEach(tabs) { tab in
                        CarryOnCard(url: tab.url, title: StartPageModel.named(tab.title, or: TileIcons.host(tab.url)), pages: nil, date: tab.closed, model: model) {
                            closed.remove(tab)
                            model.onOpen(tab.url, NSEvent.modifierFlags.contains(.command))
                        }
                        .help(tab.url.absoluteString)
                        .contextMenu {
                            Button("Open in New Tab") { closed.remove(tab); model.onOpen(tab.url, true) }
                            Divider()
                            Button("Remove") { closed.remove(tab) }
                            Button("Clear Recently Closed Tabs") { closed.clear() }
                        }
                    }
                }
            }
        }
    }
}

private struct CarryOnCard: View {
    let url: URL
    let title: String
    /// How many pages it opens; nil for a closed tab.
    let pages: Int?
    let date: Date
    let model: StartPageModel
    let open: () -> Void
    @ObservedObject private var icons: StartPageModel.IconTick
    @State private var iconArrived = 0   // the icon read from disk off the main thread
    @State private var hovering = false

    init(url: URL, title: String, pages: Int?, date: Date, model: StartPageModel, open: @escaping () -> Void) {
        self.url = url
        self.title = title
        self.pages = pages
        self.date = date
        self.model = model
        self.open = open
        _icons = ObservedObject(wrappedValue: model.icons)
    }

    var body: some View {
        let _ = iconArrived
        let _ = icons.count   // redraws as icons arrive
        Button(action: open) {
            HStack(spacing: 11) {
                Image(nsImage: Favicons.shared.icon(for: url) ?? TileIcons.shared.icon(for: url) { iconArrived += 1 } ?? Favicons.placeholder)
                    .resizable().interpolation(.high).frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: Design.Radius.favicon, style: .continuous))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    TimelineView(.everyMinute) { context in
                        Text(detail(at: context.date)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: 58)
            .modifier(StartGlass(radius: Design.Radius.tile, lit: hovering))
            .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .onHover { hovering = $0 }
        .animation(Motion.contentHover, value: hovering)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .task(id: url) { TileIcons.shared.load(url) { model.bumpIcons() } }
    }

    private static let ago: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.dateTimeStyle = .named
        f.unitsStyle = .short   // three cards side by side leave no room for "minutes"
        return f
    }()
    private func detail(at now: Date) -> String {
        let when = now.timeIntervalSince(date) < 60 ? "just now" : Self.ago.localizedString(for: date, relativeTo: now)
        guard let pages else { return "Closed " + when }
        return (pages > HistoryTrip.mostOpened ? "Last \(HistoryTrip.mostOpened) pages" : "\(pages) pages") + ", " + when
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
        // Gone from under the pointer (removed from Favourites, the panel closing): no "left" ever came, and the page it
        // had loaded ahead was kept.
        .onDisappear {
            resting?.cancel()
            if hovering { hovering = false; model.onRest(nil) }
        }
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

/// A suggestion from your history: a quiet glass card with the site's icon, name,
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
            VStack(alignment: .leading, spacing: 3) {
                SiteArtwork(url: site.url, title: site.title)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 40 * 0.235, style: .continuous))
                    .padding(.bottom, 11)
                Text(site.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(TileIcons.host(site.url)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                // Each minute too, so a card left on screen past midnight doesn't still say "Today".
                if let date = site.lastVisit { TimelineView(.everyMinute) { _ in Text(Self.when(date)).font(.system(size: 12)).foregroundStyle(.secondary) } }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 144, alignment: .top)
            // Glass like the page's other cards: each was filled with its site's colour, and a row of them outshone everything.
            .modifier(StartGlass(radius: Design.Radius.tile, lit: hovering))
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
        // Gone from under the pointer (removed from Favourites, the panel closing): no "left" ever came, and the page it
        // had loaded ahead was kept.
        .onDisappear {
            resting?.cancel()
            if hovering { hovering = false; model.onRest(nil) }
        }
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

// MARK: Glass

/// A pane of Liquid Glass over the wallpaper on macOS 26 (Project Beautify: one glass everywhere); flat frosted glass
/// on 15.
struct StartGlass: ViewModifier {
    var radius: CGFloat = Design.Radius.panel
    var lit = false
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            // Clear glass: the regular kind frosts over the saucers behind it.
            content.background(shape.fill(Color.white.opacity(lit ? 0.10 : 0.06)))
                .glassEffect(.clear, in: shape).modifier(LitEdge(shape: shape, lit: lit))
        } else {
            content
                .background(shape.fill(Color.white.opacity(lit ? 0.10 : 0.06)))
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        }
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
        // The Mac's own day (as UFODay.isToday): by UTC's it flew again partway through the day.
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let today = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let forced = TestHooks.value("UFOLIO_UFO_DAY") == "1"
        guard !still, forced || UserDefaults.standard.string(forKey: Self.flightKey) != today else { return }
        UserDefaults.standard.set(today, forKey: Self.flightKey)
        flying = true
        withAnimation(.easeInOut(duration: 9)) { flown = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 9.1) { flying = false }
    }
}

/// The width of the start page's arrangement on show.
private struct StartColumn: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}
