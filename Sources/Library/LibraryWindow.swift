import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// History & Bookmarks (⌥⌘B, ⌘Y): one window, frosted like Settings, with your bookmark folders
/// and History down the side, and search, editing and Clear History on the right.
@MainActor
enum LibraryWindow {
    /// One window for each profile, each showing that profile's History and Bookmarks (it always showed
    /// Personal's, even opened from a Work window).
    private static var controllers: [UUID: NSWindowController] = [:]
    private static var models: [UUID: LibraryModel] = [:]

    /// The library of `space` (made the first time it's asked for).
    static func model(for space: ProfileSpace) -> LibraryModel {
        if let model = models[space.id] { return model }
        let model = LibraryModel(space: space)
        models[space.id] = model
        return model
    }

    /// Opens the library of `space`, or of the library window you're in, or of the front window's profile.
    @discardableResult
    static func show(_ place: LibraryModel.Place? = nil, space given: ProfileSpace? = nil) -> LibraryModel {
        // The library window you're in first: from a Work one, History › Clear History… cleared Personal's.
        let space = given ?? controllers.first(where: { $0.value.window?.isKeyWindow == true }).flatMap { models[$0.key]?.space }
            ?? AppDelegate.shared?.frontNormalWindow?.space ?? .personal
        let model = model(for: space)
        var controller = controllers[space.id]
        // Opened afresh, it starts with no search: ⌘Y showed "Search Results" for whatever was typed
        // the last time the window was open, with History seemingly gone.
        if let window = controller?.window, !window.isVisible, !window.isMiniaturized { model.search = "" }
        // Moving to another place sorts it already when it shows (or, the first time, before there's a window to say
        // otherwise): the refresh below sorted all of History a second time, ⌘Y's first opening included.
        let sorted = place.map { $0 != model.place } == true && model.isShowing()
        if let place { model.place = place }
        if controller == nil {
            let hosting = NSHostingController(rootView: LibraryRoot(model: model).brandTint())
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbarStyle = .unified
            window.isRestorable = false
            window.minSize = NSSize(width: 640, height: 420)
            window.setContentSize(NSSize(width: 860, height: 580))
            // Where you last left it; centred only the first time (centring after the saved frame
            // was put back moved it every time it opened).
            let frameName = space.isPersonal ? "Library" : "Library \(space.id.uuidString)"
            if !window.setFrameUsingName(frameName) { window.center() }
            FrameSaver.remember(window, as: frameName)   // once a move or resize ends, not at every step
            let made = SettingsWindowController(window: window)   // ⌘W closes it
            controllers[space.id] = made
            controller = made
            // Closed, it stops re-sorting History as you browse (it's sorted afresh when it opens again).
            model.isShowing = { [weak made] in made?.window.map { $0.isVisible || $0.isMiniaturized } ?? false }
        }
        // Each time, so a profile renamed since is named in it.
        controller?.window?.title = space.isPersonal ? "History & Bookmarks" : "History & Bookmarks — \(space.profile.name)"
        if !sorted { model.refresh() }
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
        return model
    }

    /// A deleted profile's library goes with it (its window stayed open, showing History and Bookmarks that were gone).
    static func forget(profile id: UUID) {
        controllers.removeValue(forKey: id)?.close()
        models[id] = nil
        NSWindow.removeFrame(usingName: "Library \(id.uuidString)")   // where its window sat stayed in settings for good
    }

    /// Short of memory, or Ufolio left alone in the background: library windows you've closed go, with the whole of
    /// History they had sorted (each was kept until Ufolio quit). Made again when next opened.
    static func letGoClosed() {
        guard !NSApp.isHidden else { return }   // hidden with ⌘H, an open window says it isn't visible
        for (id, controller) in controllers {
            guard let window = controller.window, !window.isVisible, !window.isMiniaturized else { continue }
            controllers[id] = nil
            models[id] = nil
        }
    }

    /// The profile of the library window you're in (Personal from anywhere else). Its sheet counts too: Quick Look's
    /// Open in New Tab opened a Work page in a Personal window, with Personal's cookies.
    private static var keyProfile: UUID {
        controllers.first { $0.value.window.map { $0.isKeyWindow || $0.attachedSheet?.isKeyWindow == true } == true }?.key
            ?? Profiles.personalID
    }

    /// Opens a page in the front browser window (a new one if there's none).
    /// `given`: the profile of the library it's opened from. A right-click doesn't bring a window to the front, so from a
    /// Work library behind another window, Open in New Tab went to a Personal window, with Personal's cookies.
    static func open(_ url: URL, newTab: Bool, in given: UUID? = nil) {
        // None, or only private ones: a window opens with the page itself. A new window first, then the page,
        // left the homepage (when new windows open with it) in a tab of its own beside it.
        // In a window of the library's profile, so a Work bookmark opens with Work's cookies.
        let profile = given ?? keyProfile
        guard let browser = AppDelegate.shared?.frontNormalWindow(in: profile) else {
            AppDelegate.shared?.openWindow([url], profile: profile).window?.makeKeyAndOrderFront(nil)
            return
        }
        // Into an empty New Tab rather than beside it (a window opened just for this was left with one).
        if newTab, !browser.selectedTabIsEmpty { browser.openTab(url, select: true) } else { browser.go(to: url.absoluteString) }
        browser.window?.makeKeyAndOrderFront(nil)
    }

    /// Several pages at once (Open in New Tabs, Open All), each in a new tab in their order: the first is shown and
    /// the rest wait behind it, asleep past your most recent tabs, as the Favourites bar's do. Each was brought to the
    /// front in turn, so a folder of a hundred loaded a hundred pages together.
    static func open(all urls: [URL], in given: UUID? = nil) {
        guard urls.count > 1, let app = AppDelegate.shared else { if let url = urls.first { open(url, newTab: true, in: given) }; return }
        let profile = given ?? keyProfile
        var after: TabID?
        let browser: BrowserWindowController
        if let front = app.frontNormalWindow(in: profile) {
            browser = front
        } else {
            browser = app.openWindow([urls[0]], profile: profile)   // a window of its own, with the first
            after = browser.tabs.selectedID
        }
        for url in after == nil ? urls[...] : urls.dropFirst() {
            if after == nil, browser.selectedTabIsEmpty {   // into an empty New Tab, as one page opens
                browser.go(to: url.absoluteString)
                after = browser.tabs.selectedID
            } else {
                after = browser.openTab(url, select: after == nil, after: after)
            }
        }
        browser.window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class LibraryModel: ObservableObject {
    enum Place: Hashable {
        case overview, favourites, folder(String), history, recentlyClosed
        var title: String {
            switch self {
            case .overview: "Overview"
            case .favourites: "Favourites"
            case .folder(let name): name
            case .history: "History"
            case .recentlyClosed: "Recently Closed"
            }
        }
        var isBookmarks: Bool { if case .favourites = self { true } else if case .folder = self { true } else { false } }
        /// Its symbol in the sidebar (the same colours as Settings › Sync).
        var symbol: String {
            switch self {
            case .overview: "square.grid.2x2.fill"
            case .favourites: "star.fill"
            case .folder: "folder.fill"
            case .history: "clock.fill"
            case .recentlyClosed: "arrow.uturn.backward"
            }
        }
        var color: Color {
            switch self {
            case .overview: .primary
            case .favourites: .yellow
            case .folder: .blue
            case .history: .orange
            case .recentlyClosed: .teal   // tabs are teal in Settings too
            }
        }
    }

    /// How far back History looks.
    enum Span: String, CaseIterable, Identifiable {
        case all, today, week, month
        var id: Self { self }
        var title: String {
            switch self {
            case .all: "All Time"
            case .today: "Today"
            case .week: "Past 7 Days"
            case .month: "Past 30 Days"
            }
        }
        var start: Date? {
            switch self {
            case .all: nil
            case .today: Calendar.current.startOfDay(for: Date())
            case .week: Date(timeIntervalSinceNow: -7 * 86_400)
            case .month: Date(timeIntervalSinceNow: -30 * 86_400)
            }
        }
    }

    /// History at a glance: your past week, and the sites you've been to most in it.
    struct Glance: Equatable {
        var pagesThisWeek = 0
        var sitesThisWeek = 0
        /// One page for each of your busiest sites this week, busiest first.
        var topSites: [HistoryEntry] = []
        /// Trackers Force Field kept from profiling you in the last 30 days (Personal's report).
        var trackers = 0
    }

    struct Day: Identifiable {
        var id: String { title }
        var title: String
        /// "Today", "Mon", "3 Dec": its name on the Overview's row of days.
        var short: String
        var entries: [HistoryEntry]
        /// Its pages as the timeline draws them (the window's; the slide-out has `trips`).
        var rows: [HistoryRow] = []
        /// The same pages by site, grouped with the sort (off the main thread), not each time
        /// the list redraws.
        var sites: [HistoryGroup]
        /// And by what you were doing (the slide-out's list; see `groupsTrips`).
        var trips: [HistoryTrip] = []
    }

    /// History's Clear sheet (also opened by History › Clear History…).
    @Published var clearingHistory = false
    // Sorted only while it's showing (it's sorted afresh as it opens): a card put away re-sorted all of History.
    @Published var place: Place = .favourites { didSet {
        guard place != oldValue else { return }
        selection = []; historySelection = []
        clearingHistory = false   // left with Clear History's question up: it came back by itself the next time
        if isShowing() { refresh() }
    } }
    @Published var search = "" { didSet { if search != oldValue { refreshSoon() } } }
    /// Spaces alone aren't a search (the lists ignore them): the window said "Search Results" or
    /// "No Results" over everything.
    var searchIsEmpty: Bool { search.trimmingCharacters(in: .whitespaces).isEmpty }
    @Published var span: Span = .all { didSet { if span != oldValue, isShowing() { refresh() } } }
    @Published private(set) var glance = Glance()
    @Published var selection: Set<UUID> = []
    @Published var historySelection: Set<String> = []
    @Published private(set) var bookmarks: [Bookmark] = []
    @Published private(set) var days: [Day] = [] { didSet { if days.isEmpty { listedIDs = [] } } }
    /// Every page in `days`, gathered with the sort (off the main thread): a right-click gathered all of
    /// them, up to tens of thousands, several times over.
    private(set) var listedIDs: Set<String> = []
    /// Every page found, though a very long History lists only the newest of them.
    @Published private(set) var historyTotal = 0
    /// History is being sorted (off the main thread): its "No History" waits until it's known.
    @Published private(set) var sortingHistory = false
    /// Counts refreshes, so a slow History sort that's been overtaken is dropped.
    private var generation = 0
    @Published private(set) var folders: [String] = []
    /// How many bookmarks each folder has, and Favourites ("" here), for the sidebar.
    @Published private(set) var counts: [String: Int] = [:]
    private var watch: Set<AnyCancellable> = []
    private var pending: DispatchWorkItem?
    /// Whether the window showing this is open. Shut, every page you visited re-filtered and re-sorted
    /// all of History, and asked for the Privacy Report, for a window nobody could see.
    var isShowing: () -> Bool = { true }
    /// The slide-out lists History by what you were doing; the window has its own lists, and no use for this.
    var groupsTrips = false

    /// The profile's stores this library shows.
    let bookmarkStore: BookmarkStore
    let historyStore: HistoryStore
    let closedStore: RecentlyClosed

    /// The profile whose History and Bookmarks these are.
    let space: ProfileSpace

    init(space given: ProfileSpace? = nil) {
        let space = given ?? .personal
        self.space = space
        bookmarkStore = space.bookmarks
        historyStore = space.history
        closedStore = space.recentlyClosed
        bookmarkStore.objectWillChange.sink { [weak self] _ in
            guard let self else { return }
            // Showing History or closed tabs, a bookmark change needs only the sidebar's folders: it
            // re-sorted all of History each time.
            // (The Overview's search looks through bookmarks too.)
            if self.place.isBookmarks || (self.place == .overview && !self.searchIsEmpty) { self.refreshSoon(0.05) }
            // Once it has changed, and only while it shows (it's read afresh as it opens) and when the folders did change:
            // put away, every bookmark added from a browser window redrew this window's sidebar unseen.
            else {
                DispatchQueue.main.async {
                    guard self.isShowing() else { return }
                    self.refreshFolders()
                    if self.place == .overview, self.searchIsEmpty { self.bookmarks = self.bookmarkStore.favourites }
                }
            }
        }.store(in: &watch)
        historyStore.entriesChanged.sink { [weak self] _ in
            MainActor.assumeIsolated { if self?.showsHistory == true { self?.refreshSoon(0.5) } }
        }.store(in: &watch)
        // Left open past midnight (or on a trip to another time zone), yesterday's pages stayed under "Today" until the
        // next page was visited.
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { if self?.showsHistory == true { self?.refreshSoon() } }
            }.store(in: &watch)
    }

    private var showsHistory: Bool { place == .history || place == .overview }

    /// Each set only when it differs: set every time, each page you visit with this open redrew the sidebar for nothing.
    private func refreshFolders() {
        let now = bookmarkStore.folders
        if folders != now { folders = now }
        var tally: [String: Int] = [:]
        for mark in bookmarkStore.items { tally[BookmarkStore.isFavouritesFolder(mark.folder) ? "" : mark.folder ?? "", default: 0] += 1 }
        if counts != tally { counts = tally }
    }

    private func refreshSoon(_ delay: Double = 0.15) {
        pending?.cancel()
        guard isShowing() else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func refresh() {
        let store = bookmarkStore
        refreshFolders()
        // The folder shown went (undone, or removed by Sync): back to Favourites rather than an
        // empty list for a folder the sidebar no longer has.
        if case .folder(let name) = place, !folders.contains(name) { place = .favourites; return }
        generation += 1
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ title: String, _ url: URL) -> Bool { Self.matches(title, url, q) }
        switch place {
        case .favourites, .folder:
            let folder: String? = if case .folder(let name) = place { name } else { nil }
            // A search looks through every folder, as Safari's does.
            // Favourites are the bookmarks in no folder or a folder named for them (as imported).
            let inPlace: (Bookmark) -> Bool = folder == nil ? { BookmarkStore.isFavouritesFolder($0.folder) } : { $0.folder == folder }
            // Set even when it's the same: the slide-out card lists every folder from the store itself, and redraws
            // with this (skipped, a bookmark added to a folder would wait to be listed until the card next opened).
            bookmarks = q.isEmpty ? store.items.filter(inPlace) : store.items.filter { matches($0.title, $0.url) }
            if !days.isEmpty { days = [] }
        case .recentlyClosed:
            if !bookmarks.isEmpty { bookmarks = [] }
            if !days.isEmpty { days = [] }
        case .history, .overview:
            // Filtering, sorting and grouping up to tens of thousands of pages happens off the
            // main thread, so typing in the search field never stutters.
            if place == .overview {
                // Favourites along the top, or every bookmark a search finds.
                bookmarks = q.isEmpty ? store.favourites : store.items.filter { matches($0.title, $0.url) }
            } else if !bookmarks.isEmpty { bookmarks = [] }
            if !sortingHistory { sortingHistory = true }
            let entries = historyStore.entries, since = place == .overview ? .distantPast : span.start ?? .distantPast, ticket = generation, cap = HistoryStore.maxEntries
            // The glance shows only with no search: every key typed in the search went through all of History for it
            // again, and asked for the Privacy Report on the main thread.
            // Only where it shows: the window's History over All Time (the slide-out has none, and each page visited with
            // it open went through all of History for a glance nobody saw).
            let wantsGlance = place == .history && q.isEmpty && !groupsTrips && span == .all, trips = groupsTrips && q.isEmpty
            let timeline = !groupsTrips
            let trackers = wantsGlance && historyStore === HistoryStore.shared ? PrivacyLog.shared.report().trackers : 0
            Task { [weak self] in
                let sorted = await Task.detached(priority: .userInitiated) {
                    var glance: Glance?
                    if wantsGlance {
                        glance = Self.glance(of: entries.values)
                        glance?.trackers = trackers
                    }
                    let days = Self.days(of: entries, since: since, query: q, cap: cap, trips: trips, timeline: timeline)
                    return (days: days, glance: glance, ids: Set(days.days.lazy.flatMap { $0.entries.map(\.id) }))
                }.value
                guard let self, self.generation == ticket else { return }
                self.listedIDs = sorted.ids
                self.days = sorted.days.days
                if self.historyTotal != sorted.days.total { self.historyTotal = sorted.days.total }
                if let glance = sorted.glance, glance != self.glance { self.glance = glance }
                self.sortingHistory = false
            }
        }
    }

    nonisolated private static func matches(_ title: String, _ url: URL, _ q: String) -> Bool {
        // The address as it reads ("bücher.de"), as the address bar's suggestions match it.
        q.isEmpty || title.lowercased().contains(q) || HistoryStore.readable(url).contains(q)
    }

    /// History since a date matching a search, newest first, grouped by day (at most `cap` pages, as
    /// many as History keeps: at 5,000 the rest of a full History was missing, and the count with it),
    /// and how many pages matched in all.
    nonisolated private static func days(of entries: [String: HistoryEntry], since: Date, query q: String, cap: Int, trips: Bool, timeline: Bool) -> (days: [Day], total: Int) {
        let list = entries.values.filter { $0.lastVisit >= since && matches($0.title, $0.url, q) }.sorted { $0.lastVisit > $1.lastVisit }
        let calendar = Calendar.current
        var grouped: [(Date, [HistoryEntry])] = []
        for entry in list.prefix(cap) {
            let day = calendar.startOfDay(for: entry.lastVisit)
            if grouped.last?.0 == day { grouped[grouped.count - 1].1.append(entry) } else { grouped.append((day, [entry])) }
        }
        return (grouped.enumerated().map { i, day in
            Day(title: dayTitle(day.0), short: shortTitle(day.0), entries: day.1,
                rows: timeline ? HistoryRow.rows(of: HistorySitting.sittings(in: day.1, today: calendar.isDateInToday(day.0))) : [],
                sites: HistoryGroup.bySite(day.1),
                trips: trips && i < listedDays ? HistoryTrip.trips(in: day.1.prefix(listedPages)) : [])
        }, list.count)
    }

    /// How much of History the slide-out lists: the latest days you browsed on, and pages in each.
    nonisolated static let listedDays = 14, listedPages = 300

    nonisolated private static func glance(of entries: some Sequence<HistoryEntry>) -> Glance {
        let week = Date(timeIntervalSinceNow: -7 * 86_400)
        var glance = Glance()
        var sites: [String: (page: HistoryEntry, visits: Int)] = [:]
        for entry in entries where entry.lastVisit >= week {
            guard let host = entry.url.host, !host.isEmpty else { continue }
            let site = Domains.site(host)
            glance.pagesThisWeek += 1
            if let known = sites[site] {
                sites[site] = (known.page.visits >= entry.visits ? known.page : entry, known.visits + entry.visits)
            } else {
                sites[site] = (entry, entry.visits)
            }
        }
        glance.sitesThisWeek = sites.count
        // Ties by name: sites visited as often swapped places each time History was sorted.
        glance.topSites = sites.sorted { $0.value.visits != $1.value.visits ? $0.value.visits > $1.value.visits : $0.key < $1.key }
            .prefix(5).map(\.value.page)
        return glance
    }

    /// A weekday's name for the past week only: last Monday and the one before were both "Mon".
    nonisolated private static func shortTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        let ago = calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: Date())).day ?? 0
        return ago > 0 && ago < 7 ? day.formatted(.dateTime.weekday(.abbreviated)) : day.formatted(.dateTime.day().month(.abbreviated))
    }

    nonisolated private static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }

    /// Spaces alone aren't a search: a stray space in the field stopped bookmarks being dragged into order.
    var canReorder: Bool { searchIsEmpty && place.isBookmarks }
    var currentFolder: String? { if case .folder(let name) = place { name } else { nil } }

    // MARK: Changes you can undo (⌘Z, and Edit › Redo)

    /// Makes a change to bookmarks that Undo puts back exactly as it was.
    func changeBookmarks(_ name: String, undo: UndoManager?, _ change: () -> Void) {
        let before = bookmarkStore.snapshot
        change()
        // Nothing changed (a page that was a Favourite already): no Undo that does nothing.
        guard bookmarkStore.items != before.items || bookmarkStore.emptyFolders != before.emptyFolders else { return }
        registerBookmarks(before, name: name, undo: undo)
    }

    private func registerBookmarks(_ state: BookmarkStore.Snapshot, name: String, undo: UndoManager?) {
        let after = bookmarkStore.snapshot
        let shown = place   // the folder you were in, before a rename or delete moved you
        // The undo manager weakly, in this and the changes below: held by its own actions, it was never let go, and kept
        // every page Clear History removed after the window itself had gone.
        undo?.registerUndo(withTarget: self) { [weak undo] model in
            let current = model.bookmarkStore.snapshot
            // Only what the change did is taken back: bookmarks and folders added, deleted, renamed or moved since (in a
            // browser window, or on your other Macs) stay as they are now. Those renamed or moved went back with the rest.
            model.bookmarkStore.restore(UndoMerge.bookmarks(before: state, after: after, now: current))
            model.registerBookmarks(current, name: name, undo: undo)   // Redo
            // Back in the folder you were in, once it's back (undoing a rename left you on Favourites).
            if case .folder(let folder) = shown, model.bookmarkStore.folders.contains(folder) { model.place = shown }
        }
        undo?.setActionName(name)
    }

    /// Removes pages from History; Undo puts them back.
    func removeHistory(_ ids: Set<String>, name: String, undo: UndoManager?) {
        let removed = ids.compactMap { historyStore.entries[$0] }
        guard !removed.isEmpty else { return }
        historyStore.remove(ids: Set(removed.map(\.id)))
        // Registered with History itself, not this model: Clear All History lets go of History's undos
        // only (it took the bookmark undos with them).
        undo?.registerUndo(withTarget: historyStore) { [weak self, weak undo] store in
            store.restore(removed)
            undo?.registerUndo(withTarget: store) { [weak self, weak undo] _ in self?.removeHistory(Set(removed.map(\.id)), name: name, undo: undo) }   // Redo
            undo?.setActionName(name)
        }
        undo?.setActionName(name)
    }

    /// Every visit to a site, its subdomains included, and whether it may use your camera and
    /// microphone. One Undo brings both back.
    func forgetSite(_ host: String, undo: UndoManager?) {
        let site = Domains.site(host)
        removeHistory(historyStore.ids(forSite: host), name: "Forget \(site)", undo: undo)
        forgetPermissions(site: site, undo: undo)
        // Its closed tabs too: the start page and History › Recently Closed went on naming it (and reopening one put
        // it back in History).
        clearClosedTabs(name: "Forget \(site)", undo: undo) { $0.clear(site: site) }
        TileIcons.shared.remove(site: site)   // its kept icons told where you'd been
        forgetHidden(site: site, undo: undo)   // and its name in the sites taken out of Suggestions
        if historyStore === HistoryStore.shared { PrivacyLog.shared.forget(site: site) }   // the Privacy Report named it
        undo?.setActionName("Forget \(site)")   // a site with no History left Edit › Undo with no name
    }

    /// Undo puts it back among the sites taken out of Suggestions: it came back to Suggestions after an Undo.
    private func forgetHidden(site: String, undo: UndoManager?) {
        let space = space
        guard StartPageModel.forgetHidden(site: site, in: space) else { return }
        undo?.registerUndo(withTarget: historyStore) { [weak self, weak undo] store in
            StartPageModel.hide(site: site, in: space)
            undo?.registerUndo(withTarget: store) { [weak self, weak undo] _ in self?.forgetHidden(site: site, undo: undo) }   // Redo
        }
    }

    private func forgetPermissions(site: String, undo: UndoManager?) {
        let snapshot = space.permissions.forget(site: site)
        undo?.registerUndo(withTarget: historyStore) { [weak self, weak undo] store in
            self?.space.permissions.restore(snapshot)
            undo?.registerUndo(withTarget: store) { [weak self, weak undo] _ in self?.forgetPermissions(site: site, undo: undo) }   // Redo
        }
    }

    /// History for a time span, and the tabs closed in it (the start page would still show them).
    func clearHistory(since start: Date, undo: UndoManager?) {
        let cleared = historyStore.entries.values.filter { $0.lastVisit >= start }
        removeHistory(Set(cleared.map(\.id)), name: "Clear History", undo: undo)
        // Still being read at launch: what the file has from then on goes too, once it's in (it came back).
        if !historyStore.isLoaded { historyStore.clear(since: start) }
        // The icons kept for sites no longer in History go too: the folder listed where you'd been.
        // Not a bookmarked site's: it's listed there anyway, and the start page's Favourites turned to letters.
        let left = Set(historyStore.entries.values.map { TileIcons.host($0.url) } + bookmarkStore.items.map { TileIcons.host($0.url) })
        TileIcons.shared.remove(hosts: Set(cleared.map { TileIcons.host($0.url) }).subtracting(left))
        clearClosedTabs(name: "Clear History", undo: undo) { $0.clear(since: start) }
        if historyStore === HistoryStore.shared { PrivacyLog.shared.clear(since: start) }   // those days' sites, in the Privacy Report
    }

    /// Undo brings the closed tabs back too (only the history came back, and they'd gone for good),
    /// and Redo clears them again. Tabs closed since stay at the top, and a page is listed once.
    /// Named too: with only closed tabs to clear (no History in the span), Edit › Undo had no name.
    private func clearClosedTabs(name: String, undo: UndoManager?, _ clear: @escaping (RecentlyClosed) -> Void) {
        let closed = closedStore.tabs
        clear(closedStore)
        guard closedStore.tabs != closed else { return }   // nothing cleared: no Undo that does nothing
        undo?.registerUndo(withTarget: historyStore) { [weak self, weak undo] store in
            guard let self else { return }
            let since = self.closedStore.tabs.filter { !closed.contains($0) }
            let urls = Set(since.map(\.url))
            self.closedStore.restore(since + closed.filter { !urls.contains($0.url) })
            undo?.registerUndo(withTarget: store) { [weak self, weak undo] _ in self?.clearClosedTabs(name: name, undo: undo, clear) }   // Redo
            undo?.setActionName(name)
        }
        undo?.setActionName(name)
    }
}


// MARK: The window

struct LibraryRoot: View {
    @ObservedObject var model: LibraryModel
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var renaming: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.undoManager) private var undo

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 224)
                .background { Frost(material: .sidebar).ignoresSafeArea() }
            Group {
                switch model.place {
                case .history: HistoryList(model: model)
                case .overview: HistoryList(model: model, overview: true)
                case .recentlyClosed: RecentlyClosedList(model: model, closed: model.closedStore)
                case .favourites, .folder: BookmarkList(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Solid behind the lists, frosted only behind the sidebar, as Settings: frosted edge to edge,
            // every frame of a scroll through History had the window server blur what's behind the whole
            // window again, and on a Mac whose graphics can't keep up (an older GPU, or macOS on a patched
            // driver) scrolling stuttered.
            .background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }
        }
        .onAppear { DispatchQueue.main.async { searchFocused = false } }   // not lit up on opening; ⌘F or a click
        .background {
            // ⌘F: to the search field, as in Safari's and Finder's windows.
            Button("Search") { searchFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
        .ask($newFolder) {
            Ask(title: "New Folder", symbol: "folder.fill",
                field: .init(placeholder: "Name", text: $folderName, valid: { canName($0, except: nil) }),
                answers: [.init(title: "Create") { model.changeBookmarks("New Folder", undo: undo) { model.bookmarkStore.addFolder(folderName) } }])
        }
        .ask(about: $renaming) { old in
            Ask(title: "Rename Folder", symbol: "folder.fill",
                field: .init(placeholder: "Name", text: $folderName, valid: { canName($0, except: old) }),
                answers: [.init(title: "Rename") {
                    let new = folderName.trimmingCharacters(in: .whitespacesAndNewlines)   // as the store trims it, so the folder stays selected
                    model.changeBookmarks("Rename Folder", undo: undo) { model.bookmarkStore.renameFolder(old, to: new) }
                    if model.place == .folder(old), !new.isEmpty { model.place = .folder(new) }
                }])
        }
    }

    /// A folder can't be named for Favourites (it would vanish into them) or, when new, for one
    /// that's there already. Renaming onto another folder's name merges the two, as Safari's does.
    private func canName(_ name: String, except old: String?) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name != old && !BookmarkStore.isFavouritesFolder(name)
            && !model.folders.contains(name)   // renaming onto another folder's name quietly merged the two
    }

    private var searchPrompt: String {
        switch model.place {
        case .overview: "Search Everything"
        case .favourites, .folder: "Search Bookmarks"
        case .recentlyClosed: "Search Closed Tabs"
        case .history: "Search History"
        }
    }

    private var sidebar: some View {
        VStack(spacing: 6) {
            LibrarySearchField(text: $model.search, prompt: searchPrompt, focused: $searchFocused)
                .padding(.horizontal, 10)
                .padding(.top, 6)
            List(selection: Binding(get: { model.place }, set: { if let p = $0 { model.place = p } })) {
                placeRow(.overview)
                placeRow(.history)
                ClosedRow(closed: model.closedStore) { placeRow(.recentlyClosed, count: $0) }
                    .tag(LibraryModel.Place.recentlyClosed)
                    .listRowBackground(picked(.recentlyClosed))
                Section {
                    placeRow(.favourites, count: model.counts[""] ?? 0)
                        .dropDestination(for: String.self) { ids, _ in
                            // Only bookmarks: other text dropped here left an Undo that did nothing.
                            let moving = Set(ids.compactMap(UUID.init(uuidString:)))
                            guard !moving.isEmpty else { return false }
                            model.changeBookmarks("Move Bookmarks", undo: undo) { model.bookmarkStore.move(moving, toFolder: nil) }
                            return true
                        }
                    ForEach(model.folders.filter { !BookmarkStore.isFavouritesFolder($0) }, id: \.self) { folder in
                        placeRow(.folder(folder), count: model.counts[folder] ?? 0)
                            .contextMenu {
                                Button("Rename…") { folderName = folder; renaming = folder }
                                Button("Delete Folder", role: .destructive) {
                                    model.changeBookmarks("Delete Folder", undo: undo) { model.bookmarkStore.deleteFolder(folder) }
                                    if model.place == .folder(folder) { model.place = .favourites }
                                }
                            }
                            .dropDestination(for: String.self) { ids, _ in
                                let moving = Set(ids.compactMap(UUID.init(uuidString:)))
                                guard !moving.isEmpty else { return false }
                                model.changeBookmarks("Move Bookmarks", undo: undo) { model.bookmarkStore.move(moving, toFolder: folder) }
                                return true
                            }
                    }
                } header: {
                    HStack {
                        Text("Bookmarks")
                        Spacer()
                        Button { folderName = ""; newFolder = true } label: {
                            Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pop)   // a borderless button draws in the accent colour, not grey
                        .help("New Folder")
                        .accessibilityLabel("New Folder")
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background { QuietSelection() }
            BlockedBadge()
        }
    }

    private func placeRow(_ place: LibraryModel.Place, count: Int = 0) -> some View {
        HStack(spacing: 10) {
            Image(systemName: place.symbol).font(.system(size: 14)).foregroundStyle(place.color).frame(width: 20)
                .accessibilityHidden(true)
            Text(place.title).lineLimit(1)
            Spacer(minLength: 4)
            if count > 0 { Text(count.formatted()).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary) }
        }
        .frame(height: 24)
        .environment(\.backgroundProminence, .standard)
        .tag(place)
        .listRowBackground(picked(place))
    }

    /// The place you're in, lit as the selected tab is, rather than the list's blue bar.
    @ViewBuilder private func picked(_ place: LibraryModel.Place) -> some View {
        if model.place == place {
            let shape = RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous)
            shape.fill(.primary.opacity(0.12)).modifier(LitEdge(shape: shape, lit: true)).padding(.horizontal, 10)
        } else {
            Color.clear
        }
    }
}

/// Recently Closed's row, which counts as tabs close without redrawing the rest of the sidebar.
private struct ClosedRow<Row: View>: View {
    @ObservedObject var closed: RecentlyClosed
    let row: (Int) -> Row
    var body: some View { row(closed.tabs.count) }
}

/// Force Field's running total at the foot of the sidebar: what Ufolio has kept off your pages.
/// On its own, so the count ticking up redraws only this.
private struct BlockedBadge: View {
    @ObservedObject private var stats = BlockStats.shared
    @State private var hovering = false

    var body: some View {
        Button { SettingsWindow.show(.forceField) } label: {
            HStack(spacing: 10) {
                Image(systemName: SettingsPane.forceField.symbol).font(.system(size: 20)).foregroundStyle(SettingsPane.forceField.color.gradient)
                    .frame(width: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(stats.total.formatted())
                        .font(.headline).monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(Motion.contentSmooth, value: stats.total)
                    Text("ads and trackers blocked").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous).fill(Color.primary.opacity(hovering ? 0.10 : 0.06)))
            .contentShape(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous))
        }
        .buttonStyle(.press)
        .onHover { hovering = $0 }
        .animation(Motion.contentHover, value: hovering)
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .help("Force Field settings")
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Force Field settings")
    }
}

/// The top of each list: its name, how many there are, and its buttons.
private struct LibraryHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.system(size: 20, weight: .bold)).tracking(-0.4)
                if !subtitle.isEmpty { Text(subtitle).font(.system(size: 12.5)).foregroundStyle(.secondary).contentTransition(.numericText()) }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            HStack(spacing: 8) { trailing }
        }
        .frame(minHeight: 28)   // with no buttons, the heading moved up as you searched
        .padding(.horizontal, LibraryLayout.edge)
        .padding(.top, 5)   // its middle level with the sidebar's search field
        .padding(.bottom, 10)
    }
}

/// The header floats over its list on macOS 26, which scrolls up beneath it (as Safari's pages do
/// under its toolbar); before that it sits above the list.
private struct LibraryBar<Bar: View>: ViewModifier {
    let bar: Bar
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.safeAreaBar(edge: .top, spacing: 0) { bar }
        } else {
            VStack(spacing: 0) { bar; content }
        }
    }
}

private extension View {
    func libraryBar(@ViewBuilder _ bar: () -> some View) -> some View { modifier(LibraryBar(bar: bar())) }
}

/// A page's row: its icon, its title, and its address without the https://www.
struct PageRow: View {
    let title: String
    let url: URL
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            SiteIcon(url: url)
            VStack(alignment: .leading, spacing: 1) {
                Text(title.isEmpty ? (url.host?.strippingWWW ?? url.absoluteString) : title).lineLimit(1)
                Text(Self.shortAddress(url)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let trailing { Text(trailing).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.vertical, 3)
        .help(url.absoluteString)
    }

    /// The site and the page's path, without the query string's ?continue=…&dsh=… noise (the full
    /// address is in the row's tooltip).
    static func shortAddress(_ url: URL) -> String {
        guard let host = url.host else { return url.absoluteString }
        let path = url.path(percentEncoded: false)
        return host.strippingWWW + (path == "/" ? "" : path)
    }
}

/// The small icon from this session, else the start page's saved one, else a globe.
private struct SiteIcon: View {
    let url: URL
    /// Bumped when a saved icon has been read from disk (off the main thread), so the row draws it.
    @State private var arrived = 0
    var body: some View {
        let _ = arrived   // read here, or SwiftUI doesn't redraw the row when it changes
        Image(nsImage: Favicons.shared.icon(for: url) ?? TileIcons.shared.icon(for: url) { arrived += 1 } ?? Favicons.placeholder)
            .resizable().interpolation(.high).frame(width: 16, height: 16)
            .clipShape(RoundedRectangle(cornerRadius: Design.Radius.favicon, style: .continuous))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

private func copyAddresses(_ urls: [URL]) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(urls.map(\.absoluteString).joined(separator: "\n"), forType: .string)
}

private func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

// MARK: Bookmarks

private struct BookmarkList: View {
    @ObservedObject var model: LibraryModel
    @State private var editing: Bookmark?
    @State private var preview: URL?
    @AppStorage("library.bookmarksGrid") private var grid = false
    @Environment(\.undoManager) private var undo
    var body: some View {
        Group {
            if model.bookmarks.isEmpty {
                ContentUnavailableView(model.searchIsEmpty ? "No Bookmarks" : "No Results", systemImage: model.searchIsEmpty ? "star" : "magnifyingglass",
                                       description: Text(model.searchIsEmpty ? "Bookmark a page, or drag bookmarks here." : "Try another word."))
            } else if grid {
                cards
            } else {
                let first = model.bookmarks.first?.id, last = model.bookmarks.last?.id
                List(selection: $model.selection) {
                    ForEach(model.bookmarks) { mark in
                        CardPage(title: mark.title, url: mark.url, first: mark.id == first, last: mark.id == last,
                                 selected: model.selection.contains(mark.id)).tag(mark.id)
                            .draggable(mark.id.uuidString)
                    }
                    .onMove(perform: model.canReorder ? { source, destination in
                        model.changeBookmarks("Move Bookmark", undo: undo) {
                            model.bookmarkStore.reorder(in: model.currentFolder, from: source, to: destination)
                        }
                    } : nil)
                }
                .cardList()
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    menu(for: ids)
                } primaryAction: { ids in
                    open(ids)
                }
                .onDeleteCommand { delete(model.selection) }
                .onKeyPress(.space) { preview = marks(model.selection).first?.url; return preview == nil ? .ignored : .handled }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Bookmarks dragged in from another folder (or from the sidebar's) move here.
        .dropDestination(for: String.self) { ids, _ in
            guard model.searchIsEmpty else { return false }
            let moving = Set(ids.compactMap(UUID.init(uuidString:))).subtracting(model.bookmarks.map(\.id))
            guard !moving.isEmpty else { return false }
            model.changeBookmarks("Move Bookmarks", undo: undo) { model.bookmarkStore.move(moving, toFolder: model.currentFolder) }
            return true
        }
        .libraryBar {
            LibraryHeader(title: model.searchIsEmpty ? model.place.title : "Search Results",
                          subtitle: count(model.bookmarks.count, "bookmark", "bookmarks")) {
                Picker("View", selection: $grid) {
                    Image(systemName: "list.bullet").accessibilityLabel("List").tag(false)
                    Image(systemName: "square.grid.2x2").accessibilityLabel("Grid").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Show as a list or as cards")
                BookmarkMenu(model: model)
            }
        }
        .sheet(item: $editing) { mark in EditBookmark(bookmark: mark, model: model) }
        .sheet(item: $preview) { url in PagePreview(url: url, profile: model.space.id) }
    }

    /// The bookmarks as cards in their sites' own colours. Dragging to reorder is the list's job.
    private var cards: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 14)], spacing: 14) {
                ForEach(model.bookmarks) { mark in
                    BookmarkCard(mark: mark) {
                        LibraryWindow.open(mark.url, newTab: TabHabits.bookmarkInNewTab(asked: NSEvent.modifierFlags.contains(.command)), in: model.space.id)
                    }
                    .draggable(mark.id.uuidString)
                    .contextMenu { menu(for: [mark.id]) }
                    // The card's picture hears of its icon itself: counted here, each one arriving as you scrolled redrew
                    // the whole grid.
                    .task(id: mark.url) { TileIcons.shared.load(mark.url) {} }
                }
            }
            .padding(16)
        }
    }

    private func marks(_ ids: Set<UUID>) -> [Bookmark] { model.bookmarks.filter { ids.contains($0.id) } }

    /// One where Settings says, or several in new tabs.
    private func open(_ ids: Set<UUID>) {
        let list = marks(ids)
        if list.count > 1 { LibraryWindow.open(all: list.map(\.url), in: model.space.id) }
        else if let mark = list.first { LibraryWindow.open(mark.url, newTab: TabHabits.bookmarkInNewTab(asked: false), in: model.space.id) }
    }

    /// Only what's listed: a bookmark selected and then hidden by a search was moved unseen.
    private func shown(_ ids: Set<UUID>) -> Set<UUID> { ids.intersection(model.bookmarks.map(\.id)) }

    private func delete(_ ids: Set<UUID>) {
        // Only what's listed: a bookmark selected and then hidden by a search was deleted unseen.
        let ids = ids.intersection(model.bookmarks.map(\.id))
        guard !ids.isEmpty else { return }
        model.changeBookmarks(ids.count == 1 ? "Delete Bookmark" : "Delete Bookmarks", undo: undo) { model.bookmarkStore.remove(ids: ids) }
    }

    @ViewBuilder private func menu(for ids: Set<UUID>) -> some View {
        if !ids.isEmpty {
            Button("Open") { open(ids) }
            Button(ids.count > 1 ? "Open in New Tabs" : "Open in New Tab") { LibraryWindow.open(all: marks(ids).map(\.url), in: model.space.id) }
            if ids.count == 1, let mark = marks(ids).first { Button("Quick Look") { preview = mark.url } }
            Divider()
            if ids.count == 1, let mark = marks(ids).first { Button("Edit…") { editing = mark } }
            Menu("Move To") {
                Button("Favourites") { model.changeBookmarks("Move Bookmarks", undo: undo) { model.bookmarkStore.move(shown(ids), toFolder: nil) } }
                ForEach(model.folders.filter { !BookmarkStore.isFavouritesFolder($0) }, id: \.self) { folder in
                    Button(folder) { model.changeBookmarks("Move Bookmarks", undo: undo) { model.bookmarkStore.move(shown(ids), toFolder: folder) } }
                }
            }
            Button(ids.count > 1 ? "Copy Addresses" : "Copy Address") { copyAddresses(marks(ids).map(\.url)) }
            Divider()
            Button("Delete", role: .destructive) { delete(ids) }
        }
    }
}

/// The ⋯ beside your bookmarks: opening them all, bringing them in and taking them out, and Tidy Up.
private struct BookmarkMenu: View {
    @ObservedObject var model: LibraryModel
    @State private var tidying = false
    @State private var message: String?
    @State private var arcResult: ArcImporter.Message?
    @Environment(\.undoManager) private var undo
    /// The other browsers' bookmark files there are to import, looked for as the list appears: looked for in the ⋯
    /// menu itself, that was four file checks on the main thread at every redraw (each key typed in the search,
    /// each click on a row).
    @State private var importSources: [(browser: String, file: URL)] = []
    @State private var canImportArc = false

    var body: some View {
        Menu {
            Button("Open All in New Tabs") { LibraryWindow.open(all: model.bookmarks.map(\.url), in: model.space.id) }
                .disabled(model.bookmarks.isEmpty)
            Divider()
            ForEach(importSources, id: \.browser) { source in
                Button("Import from \(source.browser)") {
                    // Read off the main thread, as a bookmarks file is: a big Chrome file held the whole app up.
                    let file = source.file, browser = source.browser
                    Task {
                        let list = await Task.detached(priority: .userInitiated) { () -> [ImportedBookmark]? in
                            guard let data = try? Data(contentsOf: file) else { return nil }
                            return BookmarkImport.chrome(data)
                        }.value
                        guard let list else { message = "Ufolio couldn’t read \(browser)’s bookmarks."; return }
                        imported(list, from: browser)
                    }
                }
            }
            if canImportArc {
                Button("Import from Arc…") {
                    // Its heading and its detail, as File › Import from Arc… shows them (only the detail showed).
                    arcResult = ArcImporter.run(space: model.space, undo: undo)
                }
            }
            Button("Import Bookmarks File…") { importFile() }
            Button("Export Bookmarks…") { exportFile() }
            Divider()
            Button("Tidy Up…") { tidying = true }
        } label: {
            Image(systemName: "ellipsis").foregroundStyle(.primary)   // not the accent colour
        }
        .menuStyle(.button)
        .buttonStyle(UfolioButtonStyle())   // a button like its neighbours
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Import, Export and Tidy Up")
        .accessibilityLabel("More")
        .onAppear {
            importSources = BookmarkImport.chromeLikeFiles
            canImportArc = FileManager.default.isReadableFile(atPath: ArcSidebar.file.path)
        }
        .sheet(isPresented: $tidying) { TidyUp(model: model) }
        .ask(about: $message) { Ask(title: $0) }
        .ask(about: $arcResult) { Ask(title: $0.title, message: $0.detail) }
    }

    private func imported(_ list: [ImportedBookmark], from source: String) {
        // Nothing read at all (a file that isn't a bookmarks file, or an empty one): said so, not "you have them all".
        guard !list.isEmpty else { message = "Ufolio didn’t find any bookmarks to import from \(source)."; return }
        var added = 0
        model.changeBookmarks("Import Bookmarks", undo: undo) { added = model.bookmarkStore.importing(list) }
        message = added == 0 ? "You have all of \(source)’s bookmarks already."
                             : "Added \(count(added, "bookmark", "bookmarks")) from \(source)."
    }

    /// The bookmarks file any browser exports: Safari (File › Export › Bookmarks), Firefox and more.
    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.message = "Choose a bookmarks file exported from Safari, Firefox or another browser."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Read off the main thread: a big file held the whole app up while it was read.
        Task {
            let list = await Task.detached(priority: .userInitiated) { () -> [ImportedBookmark]? in
                guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return nil }
                return BookmarkImport.html(text)
            }.value
            guard let list else { message = "Ufolio couldn’t read that file."; return }
            imported(list, from: url.deletingPathExtension().lastPathComponent)
        }
    }

    private func exportFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "Ufolio Bookmarks.html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try BookmarkExport.html(model.bookmarkStore.items, folders: model.bookmarkStore.folders).write(to: url, atomically: true, encoding: .utf8) }
        catch { message = "Ufolio couldn’t save the file." }
    }
}

/// A bookmark as a card: its site's icon, its name and where it goes.
private struct BookmarkCard: View {
    let mark: Bookmark
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                SiteArtwork(url: mark.url, title: mark.title)
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 38 * 0.235, style: .continuous))
                Spacer(minLength: 12)
                Text(mark.title.isEmpty ? TileIcons.host(mark.url) : mark.title)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Text(TileIcons.host(mark.url)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            // The same quiet card for every site, as the start page's Suggestions (each was filled with its site's colour).
            .background(RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous).fill(.primary.opacity(hovering ? 0.10 : 0.06)))
            .modifier(LitEdge(shape: RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous), lit: hovering))
            // Lifted on hover rather than enlarged, which makes text go soft.
            .offset(y: hovering && !Motion.contentStill ? -2 : 0)
            .contentShape(RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous))
        }
        .buttonStyle(.press)
        .onHover { hovering = $0 }
        .animation(Motion.contentSpring, value: hovering)
        .help(mark.url.absoluteString)
        // Named as the card reads: an untitled bookmark was read out as ", example.com".
        .accessibilityLabel(mark.title.isEmpty ? TileIcons.host(mark.url) : "\(mark.title), \(TileIcons.host(mark.url))")
    }
}

private struct EditBookmark: View {
    let bookmark: Bookmark
    let model: LibraryModel
    @State private var title: String
    @State private var address: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undo

    init(bookmark: Bookmark, model: LibraryModel) {
        self.bookmark = bookmark
        self.model = model
        _title = State(initialValue: bookmark.title)
        _address = State(initialValue: bookmark.url.absoluteString)
    }

    private var url: URL? {
        // Left as it was, its own address: a bookmarklet (javascript:…) isn't an address as typed, so it couldn't be renamed.
        if address == bookmark.url.absoluteString { return bookmark.url }
        return AddressInput.isAddress(address) ? AddressInput.resolve(address, search: Prefs.searchURL(for:)) : nil
    }

    var body: some View {
        Form {
            TextField("Name", text: $title)
            TextField("Address", text: $address)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    // Without the spaces around it: " News " was saved as typed, and listed out of line.
                    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let url { model.changeBookmarks("Edit Bookmark", undo: undo) { model.bookmarkStore.update(bookmark.id, title: name, url: url) } }
                    dismiss()
                }
                // A name only if it had one: an untitled bookmark (listed by its site, as imported ones can be) couldn't
                // have its address changed without making one up.
                // Trimmed as Save trims it: a name of only a line break passed here and was saved empty.
                .disabled(url == nil || (title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !bookmark.title.isEmpty))
            }
        }
    }
}

/// Tidy Up: bookmarks of the same page twice, and pages that are gone, removed in one go.
private struct TidyUp: View {
    @ObservedObject var model: LibraryModel
    @State private var dead: [Bookmark]?
    @State private var checked = 0
    @State private var checking = false
    /// How many are being checked: counted against the bookmarks now, one deleted mid-check read "Checking 50 of 49".
    @State private var total = 0
    @State private var checker: Task<Void, Never>?
    /// No internet, so nothing could be told: it said "No dead links" without having reached one page.
    @State private var offline = false
    /// Worked out as bookmarks change, not on every tick of the check: it went through them all each time.
    @State private var duplicates: Set<UUID> = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undo

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tidy Up Bookmarks").font(.title3.weight(.semibold))
            row(symbol: "square.on.square", title: duplicates.isEmpty ? "No duplicates" : count(duplicates.count, "duplicate", "duplicates"),
                detail: "Bookmarks of a page you’ve bookmarked already. The first one stays.") {
                Button("Remove") {
                    model.changeBookmarks("Remove Duplicates", undo: undo) { model.bookmarkStore.remove(ids: duplicates) }
                }
                .disabled(duplicates.isEmpty)
            }
            row(symbol: "link.badge.plus", title: deadTitle,
                detail: "Pages that no longer exist, or sites that have closed. Slow or private pages count as fine.") {
                if let dead {
                    Button("Remove") {
                        let ids = Set(dead.map(\.id))
                        model.changeBookmarks("Remove Dead Links", undo: undo) { model.bookmarkStore.remove(ids: ids) }
                        self.dead = []
                    }
                    .disabled(dead.isEmpty)
                } else {
                    Button(checking ? "Checking…" : "Check") { check() }.disabled(checking)
                }
            }
            if let dead, !dead.isEmpty {
                List(dead) { PageRow(title: $0.title, url: $0.url) }
                    .frame(height: min(CGFloat(dead.count) * 40 + 12, 200))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(UfolioButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        // Esc puts it away, as it does every other sheet here (only Done did).
        .background {
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
        // Closed mid-check, it stopped: it went on visiting every bookmarked site unseen.
        .onDisappear { checker?.cancel() }
        .onReceive(model.bookmarkStore.itemsChanged.prepend(())) { duplicates = BookmarkStore.duplicateIDs(in: model.bookmarkStore.items) }
    }

    private var deadTitle: String {
        if checking { return "Checking \(checked) of \(total)…" }
        guard let dead else { return offline ? "Couldn’t check: you’re offline" : "Dead links" }
        return dead.isEmpty ? "No dead links" : count(dead.count, "dead link", "dead links")
    }

    private func row(symbol: String, title: String, detail: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).contentTransition(.numericText())
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            action()
        }
    }

    private func check() {
        checking = true
        offline = false
        checked = 0
        let marks = model.bookmarkStore.items
        total = marks.count
        checker = Task {
            let found = await LinkChecker.dead(marks) { checked = $0 }
            guard !Task.isCancelled else { return }
            dead = found
            offline = found == nil
            checking = false
        }
    }
}

/// Visits each bookmark's page (a few at a time, without cookies) to find those that are gone.
private enum LinkChecker {
    /// nil: this Mac is offline, so there's no telling.
    static func dead(_ marks: [Bookmark], progress: @escaping @MainActor (Int) -> Void) async -> [Bookmark]? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var pending = marks[...], found: [Bookmark] = [], done = 0, offline = false, answered = false
        await withTaskGroup(of: (Bookmark, Answer).self) { group in
            for _ in 0..<min(6, pending.count) {
                let mark = pending.removeFirst()
                group.addTask { (mark, await ask(mark.url, session)) }
            }
            for await (mark, answer) in group {
                // Tidy Up put away mid-check: no more sites are asked. Its checks were cancelled, but each one still
                // waiting was started in turn, through the whole of your bookmarks.
                if Task.isCancelled { group.cancelAll(); break }
                done += 1
                await progress(done)
                if answer == .offline { offline = true; group.cancelAll(); break }
                if answer == .alive || answer == .gone { answered = true }
                if answer == .gone || answer == .noSuchSite { found.append(mark) }
                if let next = pending.popFirst() { group.addTask { (next, await ask(next.url, session)) } }
            }
        }
        // Not one site answered, and names weren't found: Wi-Fi with no internet behind it, which macOS doesn't call offline.
        // Every bookmark was listed as a dead link, with Remove beside them.
        if offline || (!answered && !found.isEmpty) { return nil }
        let gone = Set(found.map(\.id))   // looked up, not searched for each bookmark: thousands of each took a while
        return marks.filter { gone.contains($0.id) }   // in the bookmarks' own order
    }

    /// `alive` and `gone`: the site answered. `unknown`: not asked, or no answer.
    private enum Answer { case alive, gone, noSuchSite, unknown, offline }

    private static func ask(_ url: URL, _ session: URLSession) async -> Answer {
        guard LinkHealth.canCheck(url) else { return .unknown }   // your own network's: can't tell from here
        do {
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.httpMethod = "HEAD"
            var status = (try await session.data(for: request, delegate: StayPublic.shared).1 as? HTTPURLResponse)?.statusCode
            if status.map({ $0 >= 400 }) == true {   // some sites refuse HEAD: ask for the page itself
                // Its answer only, not the page: a bookmark of a big file was downloaded whole into memory.
                let (body, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 12), delegate: StayPublic.shared)
                body.task.cancel()
                status = (response as? HTTPURLResponse)?.statusCode
            }
            return LinkHealth.isDead(status: status, errorCode: nil) ? .gone : .alive
        } catch {
            if (error as NSError).code == NSURLErrorNotConnectedToInternet { return .offline }
            return LinkHealth.isDead(status: nil, errorCode: (error as NSError).code) ? .noSuchSite : .unknown
        }
    }

    /// A redirect is followed only to another public site: a bookmarked page could send the check to your router or
    /// another device on your network (it was checked from inside it, with no way of telling). Stopped there, the
    /// redirect itself is the answer, and the page counts as fine.
    private final class StayPublic: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        static let shared = StayPublic()
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url.map(LinkHealth.canCheck) == true ? request : nil
        }
    }
}

// MARK: History

/// History by the day, down a timeline; and the Overview, which is a day of it under your Favourites.
private struct HistoryList: View {
    @ObservedObject var model: LibraryModel
    var overview = false
    /// The day the Overview shows, by its title: the latest until you choose one.
    @State private var pickedDay: String?
    /// The sites opened to show their pages, in Sites.
    @State private var openSites: Set<String> = []
    @State private var addingFavourite = false
    @State private var newAddress = ""
    @AppStorage("library.historyBySite") private var bySite = false
    @State private var preview: URL?
    @Environment(\.undoManager) private var undo

    var body: some View {
        Group {
            if model.days.isEmpty && model.sortingHistory && !overview {
                Color.clear   // a moment: History is being sorted
            } else if !model.searchIsEmpty && model.days.isEmpty && model.bookmarks.isEmpty {
                if model.sortingHistory { Color.clear }
                else { ContentUnavailableView("No Results", systemImage: "magnifyingglass", description: Text("Try another word.")) }
            } else if model.days.isEmpty && !overview {
                if model.span != .all {
                    ContentUnavailableView {
                        Label("Nothing \(model.span == .today ? "Today" : "in the \(model.span.title)")", systemImage: "clock")
                    } description: {
                        Text("Pages you visit appear here.")
                    } actions: {
                        Button("Show All History") { model.span = .all }
                    }
                } else {
                    ContentUnavailableView("No History", systemImage: "clock", description: Text("Pages you visit appear here."))
                }
            } else {
                List(selection: $model.historySelection) {
                    if overview && model.searchIsEmpty { overviewRows } else { allRows }
                }
                .cardList()
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    if !ids.isEmpty { menu(for: ids) }
                } primaryAction: { ids in
                    open(ids)
                }
                .onDeleteCommand { delete(model.historySelection) }
                .onChange(of: bySite) { model.historySelection = [] }   // Sites come closed: pages picked in Pages were deleted unseen
                .onKeyPress(.space) { preview = urls(model.historySelection).first; return preview == nil ? .ignored : .handled }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .libraryBar {
            if overview {
                LibraryHeader(title: model.searchIsEmpty ? "Favourites" : "Search Results", subtitle: "") {
                    if model.searchIsEmpty {
                        Button { newAddress = ""; addingFavourite = true } label: { Image(systemName: "plus") }
                            .buttonStyle(UfolioButtonStyle())
                            .help("Add a Favourite")
                            .accessibilityLabel("Add a Favourite")
                        BookmarkMenu(model: model)
                    }
                }
            } else {
            LibraryHeader(title: model.searchIsEmpty ? "History" : "Search Results",
                          subtitle: count(model.days.isEmpty ? 0 : model.historyTotal, "page", "pages")) {
                Picker("Show", selection: $bySite) {
                    Text("Pages").tag(false)
                    Text("Sites").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Show each page, or group them by site")
                Menu {
                    Picker("Show", selection: $model.span) {
                        ForEach(LibraryModel.Span.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Label(model.span.title, systemImage: "calendar").symbolRenderingMode(.monochrome).foregroundStyle(.primary)
                }
                .menuStyle(.button)
                .buttonStyle(UfolioButtonStyle())
                .fixedSize()
                .help("How far back to look")
                // Not while searching: it clears all of History, not what's found (and the
                // header has no room for it beside "Search Results").
                if model.searchIsEmpty {
                    Button("Clear History…") { model.clearingHistory = true }
                        .buttonStyle(UfolioButtonStyle())
                        .fixedSize()
                }
            }
            }
        }
        .ask($addingFavourite) {
            Ask(title: "Add a Favourite", symbol: "star.fill",
                field: .init(placeholder: "Address", text: $newAddress, valid: { Self.address($0) != nil }),
                answers: [.init(title: "Add") {
                    guard let url = Self.address(newAddress) else { return }
                    // Named by History if you've been there, else by its site.
                    let known = model.historyStore.entries[url.absoluteString]?.title ?? ""
                    model.changeBookmarks("Add to Favourites", undo: undo) {
                        model.bookmarkStore.addFavourite(url: url, title: known.isEmpty ? (url.host?.strippingWWW ?? url.absoluteString) : known)
                    }
                }])
        }
        .sheet(item: $preview) { url in PagePreview(url: url, profile: model.space.id) }
        .ask($model.clearingHistory) {
            // Sync is Personal's: another profile's History never leaves this Mac, so it isn't cleared anywhere else.
            Ask(title: "Clear History",
                message: "Pages you visited are removed from History" + (model.space.isPersonal ? ", and from your other Macs if Sync is on" : "")
                    + ". Cookies and website data stay. All History can’t be undone.",
                symbol: "clock.fill",
                answers: [
                    .init(title: "The Last Hour") { model.clearHistory(since: Date(timeIntervalSinceNow: -3600), undo: undo) },
                    .init(title: "Today") { model.clearHistory(since: Calendar.current.startOfDay(for: Date()), undo: undo) },
                    .init(title: "Today and Yesterday") {
                        model.clearHistory(since: Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: Date()))!, undo: undo)
                    },
                    .init(title: "All History", destructive: true) {
                        // Nothing before it can be undone either: ⌘Z after it brought back a page deleted earlier, and Sync
                        // put it back on your other Macs.
                        // (History's own, not the bookmark changes made in this window.)
                        undo?.removeAllActions(withTarget: model.historyStore)
                        // Closed tabs taken off the list before register their Undo with the list itself: ⌘Z after
                        // this brought them back, though All History can't be undone.
                        undo?.removeAllActions(withTarget: model.closedStore)
                        model.historyStore.clear(); model.closedStore.clear()
                        TileIcons.shared.removeAll()   // the icons kept for sites listed where you'd been
                        StartPageModel.forgetHidden(model.space)
                        if model.historyStore === HistoryStore.shared { PrivacyLog.shared.clear() }   // the Privacy Report is Personal's
                    },
                ])
        }
    }

    private static func address(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return AddressInput.isAddress(text) ? AddressInput.resolve(text, search: Prefs.searchURL(for:)) : nil
    }

    private static func tag(_ mark: Bookmark) -> String { "\u{0}bookmark " + mark.id.uuidString }

    // MARK: The rows

    @ViewBuilder private var overviewRows: some View {
        still(FavouritesShelf(marks: model.bookmarks) { mark in
            LibraryWindow.open(mark.url, newTab: TabHabits.bookmarkInNewTab(asked: NSEvent.modifierFlags.contains(.command)), in: model.space.id)
        } menu: { mark in
            Button("Open") { LibraryWindow.open(mark.url, newTab: TabHabits.bookmarkInNewTab(asked: false), in: model.space.id) }
            Button("Open in New Tab") { LibraryWindow.open(mark.url, newTab: true, in: model.space.id) }
            Button("Quick Look") { preview = mark.url }
            Divider()
            Button("Copy Address") { copyAddresses([mark.url]) }
            Divider()
            Button("Delete", role: .destructive) {
                model.changeBookmarks("Delete Bookmark", undo: undo) { model.bookmarkStore.remove(ids: [mark.id]) }
            }
        }
        .padding(LibraryLayout.row)
        .padding(.bottom, 14))
        if let day = shownDay {
            still(DayPicker(days: model.days, shown: day) { picked in
                model.historySelection = []   // a page picked on the day before was deleted unseen
                pickedDay = picked.id == model.days.first?.id ? nil : picked.id
            } showAll: {
                model.span = .all
                model.place = .history
            }
            .padding(LibraryLayout.row)
            .padding(.bottom, 10))
            timeline(day.rows)
        } else if !model.sortingHistory {
            still(ContentUnavailableView("No History", systemImage: "clock", description: Text("Pages you visit appear here."))
                .frame(maxWidth: .infinity).padding(.vertical, 40))
        }
    }

    @ViewBuilder private var allRows: some View {
        if !overview && model.searchIsEmpty && model.span == .all {
            still(GlanceCards(glance: model.glance, profile: model.space.id).padding(LibraryLayout.row))
        }
        if overview && !model.bookmarks.isEmpty {
            still(HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Bookmarks").font(.system(size: 18, weight: .bold)).tracking(-0.3)
                Text(model.bookmarks.count.formatted()).font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(LibraryLayout.row).padding(.top, 8).padding(.bottom, 10))
            let first = model.bookmarks.first?.id, last = model.bookmarks.last?.id
            ForEach(model.bookmarks) { mark in
                CardPage(title: mark.title, url: mark.url,
                         trailing: BookmarkStore.isFavouritesFolder(mark.folder) ? "Favourites" : mark.folder,
                         first: mark.id == first, last: mark.id == last, selected: model.historySelection.contains(Self.tag(mark)))
                    .tag(Self.tag(mark))
            }
            still(Color.clear.frame(height: 14))
        }
        ForEach(model.days) { day in
            still(TimelineRow(row: .day(day.title, pages: day.entries.count)))
            if bySite && !overview {
                let rows = siteRows(of: day), first = rows.first?.id, last = rows.last?.id
                ForEach(rows) { row in
                    if let entry = row.page {
                        CardPage(title: entry.title, url: entry.url, trailing: entry.lastVisit.formatted(date: .omitted, time: .shortened),
                                 first: false, last: row.id == last, selected: model.historySelection.contains(entry.id), indent: 24)
                            .tag(entry.id)
                    } else {
                        siteRow(row.group, key: row.id, first: row.id == first, last: row.id == last)
                    }
                }
                still(Color.clear.frame(height: 14))
            } else {
                timeline(day.rows)
            }
        }
    }

    /// A site in a day, or one of its pages under it once it's opened.
    private struct SiteRow: Identifiable {
        let id: String
        let group: HistoryGroup
        var page: HistoryEntry?
    }

    private func siteRows(of day: LibraryModel.Day) -> [SiteRow] {
        day.sites.flatMap { group -> [SiteRow] in
            let key = "\u{0}site " + day.id + " " + group.site
            let site = SiteRow(id: key, group: group)
            return openSites.contains(key) ? [site] + group.entries.map { SiteRow(id: $0.id, group: group, page: $0) } : [site]
        }
    }

    private func timeline(_ rows: [HistoryRow]) -> some View {
        ForEach(rows) { row in
            let page = if case .page = row { true } else { false }
            TimelineRow(row: row, selected: page && model.historySelection.contains(row.id)).bareRow()
                .selectionDisabled(!page)
        }
    }

    /// One that isn't a page, so can't be picked.
    private func still(_ row: some View) -> some View { row.bareRow().selectionDisabled() }

    /// A site's front page. As you last reached it when that was the site itself: a router or a local server
    /// (http://192.168.1.1:8080) was opened over https with no port, and nothing answered.
    private static func front(of group: HistoryGroup) -> URL? {
        if let latest = group.entries.first?.url, latest.host?.strippingWWW == group.site,
           var parts = URLComponents(url: latest, resolvingAgainstBaseURL: true) {
            parts.path = "/"
            parts.query = nil
            parts.fragment = nil
            parts.user = nil
            parts.password = nil
            if let url = parts.url { return url }
        }
        return URL(string: "https://\(group.site)")
    }

    private func siteRow(_ group: HistoryGroup, key: String, first: Bool, last: Bool) -> some View {
        let open = openSites.contains(key)
        return Button {
            // Its pages leave the list as it closes: any picked was still there to be deleted unseen.
            if open { openSites.remove(key); model.historySelection.subtract(group.entries.map(\.id)) } else { openSites.insert(key) }
        } label: {
            HStack(spacing: 11) {
                if let page = group.entries.first {
                    SiteArtwork(url: page.url, title: "")
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 24 * 0.235, style: .continuous))
                        .accessibilityHidden(true)
                }
                Text(group.site).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(count(group.entries.count, "page", "pages")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let latest = group.entries.first?.lastVisit {
                    Text(latest.formatted(date: .omitted, time: .shortened)).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .cardRow(first: first, last: last)
        .selectionDisabled()
        .contextMenu {
            // Only a website: pages opened from files on this Mac are grouped by their address, and "Open file:///…" went
            // to https://file:///…, a page that doesn't exist.
            // Forget too: a file's group is named by its whole address, which matched no page, so it did nothing but
            // leave an Undo named "Forget file:///…".
            if group.entries.first?.url.host?.isEmpty == false {
                Button("Open \(group.site)") { if let url = Self.front(of: group) { LibraryWindow.open(url, newTab: true, in: model.space.id) } }
                Divider()
                Button("Forget This Site", role: .destructive) { model.forgetSite(group.site, undo: undo) }
            }
        }
    }

    @ViewBuilder private func menu(for ids: Set<String>) -> some View {
        Button("Open") { open(ids) }
        Button(ids.count > 1 ? "Open in New Tabs" : "Open in New Tab") { LibraryWindow.open(all: urls(ids), in: model.space.id) }
        if ids.count == 1, let url = urls(ids).first { Button("Quick Look") { preview = url } }
        Divider()
        if !listed(ids).isEmpty { Button("Add to Favourites") {
            model.changeBookmarks("Add to Favourites", undo: undo) {
                // Newest first, as listed (a Set has no order: they landed on the Favourites bar every which way).
                let entries = listed(ids).compactMap { model.historyStore.entries[$0] }.sorted { $0.lastVisit > $1.lastVisit }
                // An untitled page by its site's name, as listed (it was a Favourite with no name).
                for e in entries { model.bookmarkStore.addFavourite(url: e.url, title: e.title.isEmpty ? (e.url.host?.strippingWWW ?? e.url.absoluteString) : e.title) }
            }
        } }
        Button(ids.count > 1 ? "Copy Addresses" : "Copy Address") { copyAddresses(urls(ids)) }
        Divider()
        Button("Delete", role: .destructive) { delete(ids) }
        // A website's only: an empty host read "Forget " and went after every page with no site.
        if marks(ids).isEmpty, let host = urls(ids).first?.host, !host.isEmpty, Set(urls(ids).compactMap { $0.host.map(Domains.site) }).count == 1 {
            Button("Forget \(Domains.site(host))", role: .destructive) { model.forgetSite(host, undo: undo) }
        }
    }

    /// The bookmarks among them, in the Overview's search.
    private func marks(_ ids: Set<String>) -> [Bookmark] {
        overview && !model.searchIsEmpty ? model.bookmarks.filter { ids.contains(Self.tag($0)) } : []
    }

    /// Only pages listed now: a selection hidden by a search or a shorter span was deleted, opened,
    /// copied or added to Favourites unseen.
    private func listed(_ ids: Set<String>) -> Set<String> {
        // The Overview lists one day: a page picked in its search stayed picked, on a day out of sight, once that was cleared.
        guard overview, model.searchIsEmpty else { return ids.intersection(model.listedIDs) }
        return ids.intersection(shownDay?.entries.map(\.id) ?? [])
    }

    /// The Overview's day: the one you chose, or the latest.
    private var shownDay: LibraryModel.Day? { model.days.first { $0.id == pickedDay } ?? model.days.first }

    /// One in place of the page you're on, or several in new tabs.
    private func open(_ ids: Set<String>) {
        let list = urls(ids)
        if list.count > 1 { LibraryWindow.open(all: list, in: model.space.id) } else if let url = list.first { LibraryWindow.open(url, newTab: false, in: model.space.id) }
    }

    private func delete(_ ids: Set<String>) {
        let found = Set(marks(ids).map(\.id))
        if !found.isEmpty {
            model.changeBookmarks(found.count == 1 ? "Delete Bookmark" : "Delete Bookmarks", undo: undo) { model.bookmarkStore.remove(ids: found) }
        }
        let ids = listed(ids)
        model.removeHistory(ids, name: ids.count == 1 ? "Delete Page" : "Delete Pages", undo: undo)
    }

    /// Newest first, as listed (a Set has no order: several pages opened in tabs every which way).
    private func urls(_ ids: Set<String>) -> [URL] {
        marks(ids).map(\.url) + listed(ids).compactMap { model.historyStore.entries[$0] }.sorted { $0.lastVisit > $1.lastVisit }.map(\.url)
    }
}

/// History at a glance, above the days: your week, its busiest sites, and what Force Field kept
/// away. Each card names its own time span. The same quiet card as a bookmark's.
private struct GlanceCards: View {
    let glance: LibraryModel.Glance
    let profile: UUID

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            GlanceCard(symbol: "calendar", color: .orange, title: "This Week",
                       value: glance.pagesThisWeek.formatted(),
                       caption: glance.pagesThisWeek == 0 ? "No pages yet" : "\(glance.pagesThisWeek == 1 ? "page" : "pages") on \(count(glance.sitesThisWeek, "site", "sites"))") {
                EmptyView()
            }
            GlanceCard(symbol: "chart.bar.fill", color: .blue, title: "Most Visited", value: nil,
                       caption: glance.topSites.isEmpty ? "Sites you visit most appear here" : nil) {
                // As many icons as fit the card's width, busiest first.
                ViewThatFits(in: .horizontal) {
                    ForEach([5, 4, 3, 2], id: \.self) { n in
                        HStack(spacing: 8) { ForEach(glance.topSites.prefix(n)) { TopSite(page: $0, profile: profile) } }
                    }
                }
                .task(id: glance.topSites.map(\.url)) {
                    for page in glance.topSites { TileIcons.shared.load(page.url) {} }
                }
            }
            // Personal's only: the Privacy Report counts nothing in other profiles, whose card said "0 trackers stopped".
            if profile == Profiles.personalID {
            Button { SettingsWindow.show(.forceField) } label: {
                GlanceCard(symbol: SettingsPane.forceField.symbol, color: .purple, title: "Force Field",
                           value: glance.trackers.formatted(),
                           caption: "\(glance.trackers == 1 ? "tracker" : "trackers") stopped in 30 days") {
                    EmptyView()
                }
            }
            .buttonStyle(.press)
            .pointerStyle(.link)
            .help("Force Field settings")
            }
        }
        .padding(.vertical, 6)
    }
}

/// One of your busiest sites: its icon, lifted when you point at it, opening it in a new tab.
private struct TopSite: View {
    let page: HistoryEntry
    let profile: UUID
    @State private var hovering = false

    var body: some View {
        let site = Domains.site(page.url.host ?? "")
        Button { LibraryWindow.open(page.url, newTab: true, in: profile) } label: {
            SiteArtwork(url: page.url, title: page.title)
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 30 * 0.235, style: .continuous))   // as every site's picture
                .shadow(color: .black.opacity(hovering ? 0.3 : 0.2), radius: hovering ? 5 : 3, y: hovering ? 3 : 1)
                .offset(y: hovering && !Motion.contentStill ? -2 : 0)
        }
        .buttonStyle(.press)
        .onHover { hovering = $0 }
        .animation(Motion.contentSpring, value: hovering)
        .pointerStyle(.link)
        .help("Open \(site)")
        .accessibilityLabel(site)
    }
}

private struct GlanceCard<Extra: View>: View {
    let symbol: String
    /// The symbol's; the card itself was filled with it.
    let color: Color
    let title: String
    let value: String?
    let caption: String?
    @ViewBuilder var extra: Extra
    private static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(color) }
                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
            if let value {
                Text(value).font(.system(size: 24, weight: .bold)).tracking(-0.5).monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            extra
            if let caption { Text(caption).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
        }
        .padding(14)
        // Equal shares of the row whatever's inside: minWidth 0 stops the icons claiming more.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(Self.shape.fill(.primary.opacity(0.06)))
        .modifier(LitEdge(shape: Self.shape))
        .accessibilityElement(children: .contain)
    }
}

// MARK: Recently Closed

private struct RecentlyClosedList: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var closed: RecentlyClosed
    @State private var selection: Set<String> = []
    @State private var preview: URL?
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let shown = shownTabs
        Group {
            if shown.isEmpty {
                if model.searchIsEmpty {
                    ContentUnavailableView("No Closed Tabs", systemImage: "arrow.uturn.backward",
                                           description: Text("Tabs you close appear here, to open again."))
                } else {
                    ContentUnavailableView("No Results", systemImage: "arrow.uturn.backward", description: Text("Try another word."))
                }
            } else {
                let first = shown.first?.id, last = shown.last?.id
                List(selection: $selection) {
                    ForEach(shown) { tab in
                        TimelineView(.periodic(from: .now, by: 30)) { _ in   // "1 minute ago" kept up to date while the window's open
                            CardPage(title: tab.title, url: tab.url, trailing: tab.closed.formatted(.relative(presentation: .named)),
                                     first: tab.id == first, last: tab.id == last, selected: selection.contains(tab.id))
                        }
                        .bareRow()
                        .tag(tab.id)
                    }
                }
                .cardList()
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    if !ids.isEmpty {
                        Button(ids.count > 1 ? "Reopen Tabs" : "Reopen Tab") { reopen(tabs(ids)) }
                        if ids.count == 1, let tab = tabs(ids).first { Button("Quick Look") { preview = tab.url } }
                        Button(ids.count > 1 ? "Copy Addresses" : "Copy Address") { copyAddresses(tabs(ids).map(\.url)) }
                        Divider()
                        Button("Remove from List", role: .destructive) { remove(tabs(ids)) }
                    }
                } primaryAction: { ids in
                    reopen(tabs(ids))
                }
                .onDeleteCommand { remove(tabs(selection)) }
                .onKeyPress(.space) { preview = tabs(selection).first?.url; return preview == nil ? .ignored : .handled }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .libraryBar {
            LibraryHeader(title: model.searchIsEmpty ? "Recently Closed" : "Search Results", subtitle: count(shown.count, "tab", "tabs")) {
                Button("Reopen All") { reopen(shown) }
                    .buttonStyle(UfolioButtonStyle(prominent: true))
                    .disabled(shown.isEmpty)
            }
        }
        .sheet(item: $preview) { url in PagePreview(url: url, profile: model.space.id) }
    }

    /// Only those listed: a tab selected and then hidden by a search was removed unseen, with no Undo.
    private func tabs(_ ids: Set<String>) -> [RecentlyClosed.Tab] { shownTabs.filter { ids.contains($0.id) } }

    /// The closed tabs matching the search, newest first.
    private var shownTabs: [RecentlyClosed.Tab] {
        let q = model.search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return closed.tabs }
        return closed.tabs.filter { $0.title.lowercased().contains(q) || HistoryStore.readable($0.url).contains(q) }
    }

    /// Out of the list, with Edit › Undo to bring them back (there was none).
    private func remove(_ list: [RecentlyClosed.Tab]) {
        guard !list.isEmpty else { return }
        Self.take(list, from: closed, undo: undoManager)
    }

    /// Takes tabs off the list; Undo puts them back, and Redo takes them off again (Edit › Redo stayed
    /// greyed after an Undo here, as it wasn't in the rest of this window).
    private static func take(_ list: [RecentlyClosed.Tab], from closed: RecentlyClosed, undo: UndoManager?) {
        drop(list, from: closed)
        let name = list.count > 1 ? "Remove Closed Tabs" : "Remove Closed Tab"
        // Put back among any closed since, newest first, rather than the list as it was (which lost those).
        undo?.registerUndo(withTarget: closed) { [weak undo] store in
            // A page once (by address, as the list keeps it), so a tab closed again since isn't listed twice.
            let urls = Set(store.tabs.map(\.url))
            store.restore((store.tabs + list.filter { !urls.contains($0.url) }).sorted { $0.closed > $1.closed })
            undo?.registerUndo(withTarget: store) { [weak undo] in Self.take(list, from: $0, undo: undo) }   // Redo
            undo?.setActionName(name)
        }
        undo?.setActionName(name)
    }

    /// Opens them in the front window, and they leave the list (as ⇧⌘T's do).
    private func reopen(_ list: [RecentlyClosed.Tab]) {
        // No window open: one opens with them (a new window first left its homepage in a tab beside them).
        let profile = model.space.id   // in a window of this library's profile
        if AppDelegate.shared?.frontNormalWindow(in: profile) == nil, !list.isEmpty {
            AppDelegate.shared?.openWindow(list.map { Optional($0.url) }, profile: profile).window?.makeKeyAndOrderFront(nil)
            Self.drop(list, from: closed)
            return
        }
        for tab in list.reversed() {
            // Each back in the Orbit it was closed from, as ⇧⌘T does.
            if let browser = AppDelegate.shared?.frontNormalWindow(in: profile) {
                browser.reopen(tab)
                browser.window?.makeKeyAndOrderFront(nil)
            }
        }
        Self.drop(list, from: closed)
    }

    /// Off the list in one change: taken one at a time, Reopen All redrew the list and wrote it to disk once for each tab.
    private static func drop(_ list: [RecentlyClosed.Tab], from closed: RecentlyClosed) {
        guard !list.isEmpty else { return }
        closed.restore(closed.tabs.filter { !list.contains($0) })
    }
}

// MARK: Quick Look

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// Space on a row: the page itself, in a sheet, without opening a tab. It loads without your
/// cookies or website data, so nothing you're signed into notices, and nothing stays behind.
private struct PagePreview: View {
    let url: URL
    /// The library's, for Open in New Tab.
    let profile: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SiteIcon(url: url)
                Text(PageRow.shortAddress(url)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("Open in New Tab") { LibraryWindow.open(url, newTab: true, in: profile); dismiss() }
                Button("Done") { dismiss() }.buttonStyle(UfolioButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            PreviewWebView(url: url)
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 520, idealHeight: 640)
        .background {
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
    }
}

private struct PreviewWebView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        ContentBlocker.shared.attach(config.userContentController)   // Force Field, as in a tab
        ContentBlocker.shared.update(config.userContentController, forHost: url.host)   // the site's own settings, too
        // JavaScript turned off, everywhere or for this site, is off here too (a page looked at here still ran its scripts).
        let scriptsBlocked = url.host.map { !ContentBlocker.shared.isShieldsDown($0, privately: false)
            && ShieldSettings.shared.effective(for: $0).scripts == .blockAll } ?? false
        config.defaultWebpagePreferences.allowsContentJavaScript = Prefs.bool(Prefs.javaScript) && !scriptsBlocked
        let view = WKWebView(frame: .zero, configuration: config)
        // A file as a tab opens it: reading only what it may (itself, if it came from the web). Loaded as an ordinary
        // request, a downloaded page looked at here was given the whole disk to read. A bookmarklet (javascript:) isn't a
        // page to look at, and isn't run.
        if url.isFileURL {
            view.loadFileURL(url, allowingReadAccessTo: BrowserWindowController.readAccess(for: url))
        } else if url.scheme?.lowercased() != "javascript" {
            view.load(URLRequest(url: url))
        }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
