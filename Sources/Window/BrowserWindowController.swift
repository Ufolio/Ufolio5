import AppKit
import Combine
import SwiftUI
import WebKit

/// One browser window: toolbar, tabs and the web content.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let tabs = TabList()
    let container = WebContainer()
    let tabBar = TabBar()
    let split: NSSplitViewController = {
        let controller = NSSplitViewController()
        controller.splitView = PlainSplitView()
        controller.splitView.isVertical = true
        controller.splitView.dividerStyle = .thin
        return controller
    }()
    let sidebar = SidebarController()
    lazy var sidebarItem: NSSplitViewItem = {
        // A plain pane, not a system sidebar: macOS 26 draws a system sidebar as a separate floating
        // panel of glass in a different grey. Here the tabs sit on the same frost as the rest of the
        // window, one sheet from edge to edge.
        let item = NSSplitViewItem(viewController: sidebar)
        item.minimumThickness = 150
        item.maximumThickness = 420
        item.canCollapse = true
        // Keeps its width when the window resizes (the page takes the change), as Safari's does.
        // Without it the sidebar took the extra width as the window opened, up to the 420 maximum.
        item.holdingPriority = NSLayoutConstraint.Priority(260)
        // Shut from the start with tabs along the top: shutting it once the window was laid out
        // laid the window out again as it opened.
        item.isCollapsed = TabLayout.current() != .side
        return item
    }()
    private var layout: TabLayout?
    private var defaultsObserver: NSObjectProtocol?
    private var powerObserver: NSObjectProtocol?
    /// The window's own resize and full-screen observers, removed when it closes.
    private var windowObservers: [NSObjectProtocol] = []
    private var sleepTimer: Timer?
    private var settingsCatchUpQueued = false
    /// When Light Sleep last freed each tab's memory (again only after you've been back to it).
    private var lightSlept: [TabID: Date] = [:]
    /// When each tab last stayed awake for unsent typing. It isn't asked again (which woke its
    /// page every 30 to 60 seconds) until you've been back to it, as with lightSlept.
    private var sleepDeclined: [TabID: Date] = [:]
    private var pendingScroll: [TabID: (url: URL, y: Double)] = [:]
    /// Each tab as you last saw it, shown while it wakes from sleep (Project Butter).
    let standIns = TabStandIns()
    /// The pages waking under their picture, by tab: the picture goes once that page has drawn.
    private var underStandIn: [TabID: ObjectIdentifier] = [:]
    /// The last address each page was cleaned to, and when: a server sending you straight back to
    /// the tagged address isn't cleaned again (that would loop), but a later visit is.
    private var lastCleaned: [ObjectIdentifier: (url: URL, at: Date)] = [:]
    /// A sleeping tab's Back and Forward history (WKWebView.interactionState), so it wakes with it.
    private var sleptHistory: [TabID: Any] = [:]
    /// Sites whose icon this window has asked for, for its pinned tabs.
    private var pinnedIconsAsked = Set<String>()

    /// A page opened from a link: its address shows while it loads.
    func noteAsked(_ url: URL, for webView: WKWebView) {
        askedURLs[ObjectIdentifier(webView)] = url
        if webView === selectedWebView { refreshChrome() }
    }

    /// A sleeping tab sent somewhere else (Back to Pinned Page): its kept history would have woken it on the old page.
    func dropSleptHistory(of id: TabID) { sleptHistory[id] = nil }

    /// A tab's Back and Forward history: its page's, or the one kept while it sleeps. None for a page that never arrived
    /// (its process ended first, or it was stopped): loaded from an empty history, the tab woke, or was copied, blank.
    func history(of id: TabID) -> Any? {
        guard let webView = webView(for: id) else { return sleptHistory[id] }
        return webView.isLoading || webView.backForwardList.currentItem != nil ? webView.interactionState : nil
    }
    /// How far down a tab is, from what its page says (`y`): one still on its way to its old place (loading, or showing
    /// an error) is at its top, and that place was lost when it slept again or was thrown.
    func keptPlace(_ id: TabID, _ y: Double) -> Double {
        guard y <= 0, let waiting = pendingScroll[id], waiting.url == tab(id)?.url else { return y }
        return waiting.y
    }
    /// Gives a tab moved here (Merge All Windows) the history it had: at once if its page is open, else when it wakes.
    func takeHistory(_ history: Any?, for id: TabID) {
        guard let history else { return }
        if let webView = webView(for: id) { webView.interactionState = history } else { sleptHistory[id] = history }
    }
    /// Web views whose page is on its way from Back or Forward: if it fails, the history stays as
    /// it was (an error page there would be a new entry, losing everything ahead).
    private var historyMoves: Set<ObjectIdentifier> = []
    /// The click (or key) that last opened a link in a new tab with ⌘ or the middle button: each opens one.
    private var clickUsedForNewTab: TimeInterval = -1   // (BrowserWindow.lastInput: the Mac's running time)
    private var pagePrefsSignature = ""
    private var shownFullAddress: Bool?
    /// Compact Mode: the strip along the top that brings the chrome back, whether it's showing,
    /// and the check that puts it away once the pointer has gone.
    var compactEdge: NSView?
    /// Follows the Mac's light and dark for Show website colour (paintWebsiteColor).
    private var appearanceWatch: NSKeyValueObservation?
    var compactBackdrop: NSVisualEffectView?
    var compactRevealed = false
    var compactWatch: Timer?
    /// Tabs whose site's Force Field switches changed while the card was out: each reloads when it goes (the tab in
    /// front did, whichever tab the change was made on).
    var shieldSiteChanged: Set<TabID> = []
    /// The page beside Force Field's panel about to load again with what was changed (siteShieldsChanged).
    var pendingSiteLoad: DispatchWorkItem?
    /// Hide an Element asked for while that page reloads with its new switches: the picker starts once it's in.
    var pickWhenLoaded: ObjectIdentifier?
    private var startPage: (model: StartPageModel, view: NSView)?
    /// The start page is what the selected tab shows.
    var startPageShown: Bool { startPage?.model.isShown == true }
    /// The address each page is really showing (set as it commits), and an address you asked for that's still loading.
    /// The address field shows a loading address only when you asked for it or it's on the same site: a page could
    /// send itself to "https://bank.com:81/" (a port that never answers), and while that hung the field read bank.com
    /// with a padlock over the page still on screen.
    private var committedURLs: [ObjectIdentifier: URL] = [:]
    private var askedURLs: [ObjectIdentifier: URL] = [:]
    private var provisional = Set<ObjectIdentifier>()
    /// Pages that have shown something: a tab woken offline hasn't, and was left blank.
    private var arrived = Set<ObjectIdentifier>()
    /// Pages with a warning up or waiting, and the last input when you chose Go Back on one: a page sending itself to a
    /// warned address again and again queued box after box, with no end to them.
    private var warning = Set<ObjectIdentifier>()
    private var turnedBack: [ObjectIdentifier: (site: String, input: TimeInterval)] = [:]

    /// A load Ufolio starts in place of the page's own (a cleaned link, a skipped redirect, past a warning): marked as
    /// under way first. The web view takes the new address at once, before WebKit says it's loading, and with nothing
    /// marked the address was taken as the page on screen: evil.com sending you to "bank.com:81/?utm_source=x" (a
    /// port that never answers) showed bank.com, padlock and all, over evil.com's page.
    /// `request`: the page's own, sent as it was (a form sent past a warning arrived as a plain visit, what you'd typed gone).
    func loadInstead(_ webView: WKWebView, _ url: URL, as request: URLRequest? = nil) {
        provisional.insert(ObjectIdentifier(webView))
        var sent = request ?? URLRequest(url: url)
        sent.url = url
        webView.load(sent)
    }

    /// An address you asked for, tidied: it still shows while it loads (the field went back to the old page's).
    private func askedInstead(_ webView: WKWebView, _ url: URL, _ tidied: URL) {
        if askedURLs[ObjectIdentifier(webView)] == url { askedURLs[ObjectIdentifier(webView)] = tidied }
    }

    /// A load you started (typed, picked or opened): its address shows at once.
    func userLoad(_ webView: WKWebView, _ url: URL) {
        askedURLs[ObjectIdentifier(webView)] = url
        if url.isFileURL { webView.loadFileURL(url, allowingReadAccessTo: Self.readAccess(for: url)); return }
        webView.load(URLRequest(url: url))
    }

    /// What a file opened as a page may read: itself only if it came from the web (given its folder, usually Downloads,
    /// it could read every other file there and send them anywhere); its own folder if it was made on this Mac.
    /// Loaded as an ordinary request, a file page could read the whole disk.
    static func readAccess(for url: URL) -> URL {
        var file = url
        file.removeCachedResourceValue(forKey: .quarantinePropertiesKey)
        let fromWeb = (try? file.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties != nil
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
        return fromWeb || isFolder.boolValue ? url : url.deletingLastPathComponent()
    }

    /// A page going away: nothing about its addresses is kept (a later view could be given the same identity).
    private func forgetAddresses(_ webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        committedURLs[key] = nil; askedURLs[key] = nil; provisional.remove(key); latestMainRequest[key] = nil
        arrived.remove(key); warning.remove(key); turnedBack[key] = nil
    }
    /// Each page's newest main-frame load allowed: an older one's "cancelled" arriving after it (another link clicked
    /// before the first page came) isn't taken as this one failing.
    private var latestMainRequest: [ObjectIdentifier: URL] = [:]

    /// The address of the page really in the web view now (not one still loading).
    func committedURL(_ webView: WKWebView) -> URL? { committedURLs[ObjectIdentifier(webView)] ?? webView.url }

    /// The address to show for a page: see `committedURLs`.
    func shownURL(_ webView: WKWebView?) -> URL? {
        guard let webView, let pending = webView.url else { return nil }
        let key = ObjectIdentifier(webView)
        // No load under way: a change of address is the page's own (pushState, #), on the page you see.
        // (Nor one you asked for that WebKit hasn't begun: a download typed over a page was taken as that page's address,
        // and gave it the download site's Force Field rules.)
        let asked = webView.isLoading && askedURLs[key] == pending && committedURLs[key] != pending
        guard provisional.contains(key) || asked else { committedURLs[key] = pending; return pending }
        guard let committed = committedURLs[key] else { return askedURLs[key] == pending ? pending : nil }
        if pending == committed || askedURLs[key] == pending { return pending }
        if let a = pending.host?.lowercased(), let b = committed.host?.lowercased(),
           Domains.site(a) == Domains.site(b), pending.scheme == committed.scheme, pending.port == committed.port { return pending }
        return committed
    }

    /// A warning for a tab in the background, shown when you go to it.
    var pendingWarnings: [TabID: () -> Void] = [:]

    /// Each tab's Reader, while it's open (see Reader.swift).
    var readers: [TabID: ReaderView] = [:]
    /// A private window's start page (it shows nothing of your history or Favourites).
    private lazy var privateStartPage: NSView = NSHostingView(rootView: PrivateStartPage())
    /// Split View's other side, when its tab is a new one too: a start page of its own (one view
    /// can't be on both sides), opening in that side's tab.
    private var otherStartPage: (model: StartPageModel, view: NSView)?
    private var otherStartTab: TabID?
    private lazy var otherPrivateStartPage: NSView = NSHostingView(rootView: PrivateStartPage())

    /// Private Browsing: this window keeps no history, recently closed tabs or suggestions, its
    /// cookies and website data live in memory only and go when it closes, and extensions, Sync
    /// and Head Start leave it alone.
    let isPrivate: Bool
    /// The profile this window belongs to (Personal unless Profiles is on and you chose another).
    let space: ProfileSpace
    /// A Personal window that isn't private: the one extensions and Sync see.
    var isPersonalWindow: Bool { !isPrivate && space.isPersonal }
    /// Tabs closed in this window can come back (⌘⇧T): the profile's list, or in Private Browsing
    /// one kept in memory for this window alone, gone when it closes (as Safari's).
    private lazy var closedTabs: RecentlyClosed = isPrivate ? RecentlyClosed(file: nil) : space.recentlyClosed
    /// The tabs you closed, latest first (History › Recently Closed).
    var recentlyClosedTabs: [RecentlyClosed.Tab] { closedTabs.tabs }
    /// A closed tab reopened from the menu leaves the list.
    func forgetClosed(_ tab: RecentlyClosed.Tab) { closedTabs.remove(tab) }
    weak var profileItem: NSToolbarItem?
    var profileSignature = ""
    /// The profile's Orbits (a private window keeps a single one of its own, in memory).
    lazy var orbitStore: OrbitStore = isPrivate ? OrbitStore(file: nil) : space.orbits
    /// Camera and microphone answers: a Private window reads its profile's, and keeps its own in memory.
    lazy var permissionStore: SitePermissionStore = isPrivate ? SitePermissionStore(privateOver: space.permissions) : space.permissions
    /// Hide an Element: a private window's are kept only while it's open.
    lazy var hiddenElements: HiddenElements = isPrivate ? HiddenElements(privateOver: .shared) : .shared
    /// Requests waiting on an answer, per tab; each token is WebKit's decision handler.
    let permissionQueue = PermissionQueue<@MainActor (WKPermissionDecision) -> Void>()
    /// Who each tab has let use the camera or microphone (for the Stop menu's Always Deny).
    var permissionGrants = TabGrants()
    /// The red capsule in the address field while the page in front uses the camera or microphone.
    lazy var captureCapsule: CaptureCapsule = makeCaptureCapsule()
    /// Each pinned tile's site and whether its icon had arrived when last drawn: the tiles redraw
    /// their icons only when one of these changes, not on every title or progress update.
    private var pinnedIconSeen: [TabID: String] = [:]
    /// The frosted bar asking about the selected tab's waiting request.
    lazy var permissionBar: PermissionBarHost = {
        let bar = PermissionBarHost(in: container)
        bar.onAnswer = { [weak self] allow, remember in
            guard let self, let id = self.frontID else { return }
            self.answerPermission(tab: id, allow: allow, remember: remember)
        }
        return bar
    }()
    /// The Orbit whose tabs this window shows.
    var currentOrbit = OrbitStore.firstID
    /// Closed by Merge All Windows: its tabs went to another window.
    var mergedAway = false
    /// A private window's Orbit tiles fetch icons without keeping them on disk.
    lazy var orbitModel: OrbitSidebarModel = { let m = OrbitSidebarModel(); m.keepsIcons = !isPrivate; return m }()
    var orbitWatch: AnyCancellable?
    weak var orbitItem: NSToolbarItem?
    var orbitSignature = ""
    /// The private window's own website data (each private window is kept apart from the others).
    private let privateStore: WKWebsiteDataStore?
    /// The website data this window's pages use: its own in a private window, else its profile's.
    var websiteData: WKWebsiteDataStore { privateStore ?? space.dataStore }
    private var sidebarWidthSave: Timer?
    private var favouritesPlacementQueued = false
    /// Opens a link in a new window (⌘⌥-click); the app delegate makes the window.
    var onNewWindow: (URL, Bool) -> Void = { _, _ in }
    /// Makes a new window for a page that asked for one (Settings › Tabs).
    var onWindowFromPage: (WKWebViewConfiguration) -> WKWebView = { _ in WKWebView() }

    /// What a new tab or window opens with: your homepage, or an empty page.
    static func newPage(_ key: String) -> URL? {
        guard Prefs.string(key) == "homepage" else { return nil }
        let home = Prefs.string(Prefs.homepage)
        return home.isEmpty ? nil : AddressInput.resolve(home, search: Prefs.searchURL(for:))
    }
    var onClose: (BrowserWindowController) -> Void = { _ in }

    let addressField = AddressField()
    lazy var suggestions = SuggestionsController(field: addressField)
    /// Your Favourites under the address field as you click in, as Safari's.
    var favouritesDropdown: FavouritesDropdown {
        if let madeDropdown { return madeDropdown }
        let made = FavouritesDropdown(field: addressField, space: space, privately: isPrivate) { [weak self] url, newTab in
            guard let self else { return }
            if newTab { self.openTab(url, select: Prefs.bool(Prefs.newTabsActive)) } else { self.go(to: url.absoluteString) }
        }
        made.anchor = { [weak self] in self?.suggestions.anchor }
        // As the start page's tiles: a tile you rest on loads ahead (the sheet never preloaded).
        made.onRest = { [weak self] url in
            guard let self else { return }
            if let url { self.preloadAhead(url) } else { self.headStart.discardShortLived() }
        }
        madeDropdown = made
        return made
    }
    /// The panel once it's been made (closing the window or leaving it never makes one just to hide it).
    private(set) var madeDropdown: FavouritesDropdown?
    let headStart = HeadStart()
    /// The tab whose video floated into Picture in Picture when you left it.
    private var floatingTab: TabID?
    /// Sites you chose to open over plain HTTP, or despite a look-alike warning (this run).
    var allowedThisRun: Set<String> = []
    /// Each tab's page asked for over plain http that Force Field is upgrading to https: if the
    /// secure one won't open, the plain one is offered instead (Safari's fallback).
    private var upgrading: [ObjectIdentifier: URL] = [:]
    var backForward: NSToolbarItemGroup?
    private var observations: [TabID: [NSKeyValueObservation]] = [:]
    var blockCounts: [TabID: PageBlockCount] = [:]
    /// Tabs with Force Field lowered for this visit, and the site each was lowered on (ForceFieldVisit).
    var loweredVisits = VisitLowering<TabID>()
    /// Tabs raised as they set off for another site, with the site they were lowered on, until the page arrives.
    var pendingRaise: [TabID: String] = [:]
    /// When each page last crashed and was reloaded (see webViewWebContentProcessDidTerminate).
    var crashedAt: [ObjectIdentifier: Date] = [:]
    /// Force Field: a card that slides out over the page's right edge (made the first time it's needed).
    private(set) var madeForceFieldCard: SlideCard?
    var forceFieldCard: SlideCard {
        if let madeForceFieldCard { return madeForceFieldCard }
        let card = SlideCard(width: SlideCard.width, label: "Force Field")
        card.prefersAside = true
        // The site's switches take effect on the page once the card goes (one reload, not one per switch), or with the
        // page beside it, a moment after the last change (siteShieldsChanged).
        card.onClose = { [weak self] in
            self?.loadChangedSitesWhenReady()
            self?.clearPageMarks()
        }
        container.forceFieldCard = card
        madeForceFieldCard = card
        return card
    }
    /// Throwaway Email's slide-out, from the ⋯ menu (made the first time it's needed).
    private var madeEmailCard: SlideCard?
    var emailCard: SlideCard {
        if let madeEmailCard { return madeEmailCard }
        let card = SlideCard(width: SlideCard.width, label: ThrowawayEmailPanel.title)
        container.emailCard = card
        madeEmailCard = card
        return card
    }
    /// ⋯ › Throwaway Email: its slide-out, or away again if it's out. Force Field's goes, so only one is out at a time.
    @objc func showThrowawayEmail(_ sender: Any?) {
        if emailCard.isOpen || emailCard.justClosedFromToolbar { emailCard.close(); return }
        closeSlideOuts(except: emailCard)
        // Its links open in this window: from a private one they opened in a normal window, with its cookies and History.
        emailCard.setContent(ThrowawayEmailPanel { [weak self] in self?.openTab($0, select: true) })
        container.layoutSubtreeIfNeeded()
        emailCard.open()
    }
    /// Downloads' slide-out, from its toolbar button or ⌥⌘L (made the first time it's needed).
    private var madeDownloadsCard: SlideCard?
    var downloadsCard: SlideCard {
        if let madeDownloadsCard { return madeDownloadsCard }
        let card = SlideCard(width: SlideCard.width, label: "Downloads")
        card.prefersAside = true
        container.downloadsCard = card
        madeDownloadsCard = card
        return card
    }
    /// Only one slide-out is out at a time: opening one puts the others away.
    func closeSlideOuts(except keep: NSView? = nil) {
        if let card = container.libraryCard, card !== keep, card.isOpen { card.close() }
        if let card = container.forceFieldCard, card !== keep, card.isOpen { card.close() }
        if let card = container.emailCard, card !== keep, card.isOpen { card.close() }
        if let card = container.downloadsCard, card !== keep, card.isOpen { card.close() }
    }
    private var tabBarAccessory = NSTitlebarAccessoryViewController()
    private let favouritesAccessory = NSTitlebarAccessoryViewController()
    /// Edit › Find's bar, under the tabs (made the first time you find).
    private var madeFindAccessory: NSTitlebarAccessoryViewController?
    var findAccessory: NSTitlebarAccessoryViewController {
        if let madeFindAccessory { return madeFindAccessory }
        let accessory = NSTitlebarAccessoryViewController()
        let bar = FindBar()
        // Reader's article while it shows: Find searched the page hidden under it.
        bar.webView = { [weak self] in
            guard let self else { return nil }
            return self.frontReader ?? self.frontWebView
        }
        bar.onClose = { [weak self] in self?.hideFindBar() }
        accessory.view = bar
        accessory.layoutAttribute = .bottom
        accessory.isHidden = true
        window?.addTitlebarAccessoryViewController(accessory)
        madeFindAccessory = accessory
        return accessory
    }
    var findBar: FindBar? { findAccessory.view as? FindBar }
    /// The find bar is up.
    var isFinding: Bool { madeFindAccessory?.isHidden == false }
    private let favourites = FavouritesBarModel()
    private var warmTimer: Timer?

    /// Opens connections (name lookup and secure handshake) to Head Start's sites (the first six
    /// Favourites and the ones you visit most) ahead of a click, through WebKit's own network
    /// session: a page then starts loading straight away. Only connections, not the pages.
    func warmFavourites() {
        guard HeadStart.enabled, let webView = selectedWebView ?? container.webViews.values.first else { return }
        let selector = NSSelectorFromString("_preconnectToServer:")
        guard webView.responds(to: selector) else { return }
        // Head Start's list: the first six Favourites and the sites you visit most.
        for url in HeadStartPicks.warmList(space: space) {
            webView.perform(selector, with: url as NSURL)
        }
    }

    convenience init(open urls: [URL?] = [nil], isPrivate: Bool = false, profile: UUID = Profiles.personalID, privateStore store: WKWebsiteDataStore? = nil) {
        self.init(building: isPrivate, profile: profile, privateStore: store)
        begin(urls)
    }

    /// A window built ahead (SpareWindow): everything but its place, its tabs and anyone knowing of it. `begin` uses it.
    convenience init(spare: Void) {
        self.init(building: false, profile: Profiles.personalID, privateStore: nil)
        isSpare = true
        // Not the window at last time's place while it waits unseen: built with none open there, it kept the place, and
        // the next window that wasn't it (another profile's) opened centred instead. `begin` places it as it's used.
        if Self.personalInPlace === self { Self.personalInPlace = nil }
        window?.isExcludedFromWindowsMenu = true
    }
    private(set) var isSpare = false

    /// A spare that's not wanted: gone without being remembered as a window you closed.
    func discardSpare() {
        guard isSpare else { return }
        window?.close()
    }

    /// The window that opened at last time's place, until it closes.
    private static weak var personalInPlace: BrowserWindowController?
    private static weak var privateInPlace: BrowserWindowController?

    /// Its size and place: last time's, or a step down and across from the window in front.
    private func place(_ window: NSWindow) {
        window.center()
        // Only one window of each kind opens there: the next would land exactly on top of it, so it steps down and
        // across from the window in front, as new windows do on the Mac. Not macOS's autosave name, which wrote to
        // Ufolio's settings at every step of a resize (9% of each step): `rememberSize` saves once, at the end.
        let holder = isPrivate ? Self.privateInPlace : Self.personalInPlace
        if holder == nil || holder === self {
            if isPrivate { Self.privateInPlace = self } else { Self.personalInPlace = self }
            window.setFrameUsingName(isPrivate ? "PrivateWindow" : "BrowserWindow")
        // (A browser window: ⌘N from Settings or the Library opened one at that window's size.)
        } else if let front = NSApp.mainWindow.flatMap({ $0 is BrowserWindow ? $0 : nil }) ?? NSApp.orderedWindows.first(where: { $0 is BrowserWindow && $0 !== window }) {
            window.setFrame(NSRect(origin: window.frame.origin, size: front.frame.size), display: false)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: front.frame.minX, y: front.frame.maxY)))
        }
    }

    /// Opens its tabs and tells the rest of Ufolio about it.
    func begin(_ urls: [URL?]) {
        if isSpare {
            isSpare = false
            window?.isExcludedFromWindowsMenu = false
            if let window { place(window) }
            // Settings changed since it was built (it heard of them too, but a moment later).
            applyLayout(TabLayout.current())
            // The sidebar as wide as you've made it since.
            let width = Prefs.double(Prefs.sideTabsWidth)
            if layout == .side, !sidebarItem.isCollapsed, width > 0 { split.splitView.setPosition(CGFloat(width), ofDividerAt: 0) }
            showSavedOrbit()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.prepareToolbarPanels() }
        if !isPrivate { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.warmFavourites() } }
        // A window restored from last session makes its pinned tabs once its own tabs are back.
        if !urls.isEmpty { makePinnedTabs() }
        for url in urls { openTab(url, select: true) }
        ExtensionEvents.windowOpened(self)
        addressField.onClickIn = { [weak self] in self?.askedForFavourites() }
        if !isPrivate { PageBench.startIfAsked(in: self); LinkBench.startIfAsked(in: self) }   // testing only
    }

    /// The window itself, with no tabs and nobody told (see `begin`).
    private init(building isPrivate: Bool, profile: UUID, privateStore store: WKWebsiteDataStore?) {
        self.isPrivate = isPrivate
        // A profile deleted meanwhile (a menu left open, say) means Personal, never a fresh folder for it.
        let known = Profiles.profile(profile) != nil ? profile : Profiles.personalID
        space = ProfileSpace.space(for: isPrivate ? Profiles.personalID : known)
        privateStore = isPrivate ? (store ?? .nonPersistent()) : nil
        let window = BrowserWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        window.title = "Ufolio Browser"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 520, height: 360)
        window.isRestorable = false   // Ufolio keeps its own session: macOS wrote the window's state down for nothing
        super.init(window: window)
        // Its size and place from last time, set while the window is still empty: done once the
        // tabs and toolbar were in, it laid the whole window out a second time.
        place(window)
        let placed = window.frame   // last time's size and place (or the centred default)
        window.delegate = self
        updateGate = UpdateGatePresenter(window: window)   // a version too old to keep using
        watchForUpdate()
        if isPrivate {
            window.title = "Private Browsing"
            window.appearance = NSAppearance(named: .darkAqua)   // dark and purple, so it's obvious at a glance
            headStart.isOff = true
            suggestions.isPrivate = true
        }
        suggestions.history = space.history
        if !space.isPersonal { headStart.store = space.dataStore }

        let content = NSViewController(); content.view = container
        let contentItem = NSSplitViewItem(viewController: content)
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        // One frosted sheet behind the whole window (sidebar, toolbar and the margins round the page).
        let frosted = NSViewController()
        frosted.view = WindowFrost(tint: isPrivate ? PrivateChrome.tint : nil)
        frosted.addChild(split)
        split.view.frame = frosted.view.bounds
        split.view.autoresizingMask = [.width, .height]
        frosted.view.addSubview(split.view)
        window.contentViewController = frosted
        // Show website colour pins the pages to the app's own look while the toolbar's differs: that follows the Mac.
        appearanceWatch = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated {
                // Not a private window: its dark look is its own (this took it away when the Mac changed). And always
                // painted again, not only when overridden: a light site under a Mac just turned dark needs the flip now.
                guard let self, !self.isPrivate else { return }
                self.window?.appearance = nil
                self.container.appearance = nil
                self.paintWebsiteColor()
            }
        }
        window.setFrame(placed, display: false)   // setting the controller shrank it to the empty view's size

        setUpSplitView()
        tabBar.onSelect = { [weak self] in self?.clickedTab($0) }
        tabBar.onRest = { [weak self] in self?.restingOn($0) }
        standIns.isOpen = { [weak self] in self?.tabs.index(of: $0) != nil }
        tabBar.onClose = { [weak self] in self?.closeTabByUser($0) }
        tabBar.onMute = { [weak self] in self?.toggleMute($0) }
        tabBar.menuFor = { [weak self] in self?.tabMenu($0) }
        // The tabs centre under the address field (in the toolbar while tabs are along the top).
        tabBar.centreX = { [weak self] in
            guard let field = self?.suggestions.anchor, field.window != nil, field.bounds.width > 0 else { return nil }
            return field.convert(field.bounds, to: nil).midX
        }
        tabBar.onMove = { [weak self] id, index in
            guard let self else { return }
            // Counted among the tabs the bar shows: a folder's are behind its button, but for the one in front (counted
            // too, they sent a dragged tab to the wrong place).
            let row = self.visibleTabs.filter { self.folder(of: $0.id) == nil || $0.id == self.tabs.selectedID }
            self.moveShown(id, to: index, among: row.map(\.id))
        }
        sidebar.onSelect = { [weak self] in self?.clickedTab($0) }
        // The arrow keys in the list: as ⌃Tab, so holding ↓ doesn't wake every tab it passes.
        sidebar.onKeySelect = { [weak self] in self?.select($0, settling: true) }
        sidebar.onRest = { [weak self] in self?.restingOn($0) }
        sidebar.onClose = { [weak self] in self?.closeTabByUser($0) }
        sidebar.onMute = { [weak self] in self?.toggleMute($0) }
        sidebar.menuFor = { [weak self] in self?.tabMenu($0) }
        sidebar.onNewTab = { [weak self] in self?.newTab(nil) }
        setUpFolders()
        // The Favourites bar first, so it sits above the tabs (as Safari's).
        // ⌘-click: in front if Settings › Tabs makes new tabs active, as a ⌘-clicked link (it always opened behind).
        favourites.onOpen = { [weak self] url, newTab in self?.openBookmark(url, inNewTab: newTab, selectNewTab: Prefs.bool(Prefs.newTabsActive)) }
        favourites.onRest = { [weak self] url in
            guard let self else { return }
            if let url { self.preloadAhead(url) } else { self.headStart.discardShortLived() }
        }
        // The tab row straight under the toolbar, then the Favourites bar under it.
        tabBarAccessory.view = tabBar
        tabBarAccessory.layoutAttribute = .bottom
        tabBar.frame.size.height = tabBar.intrinsicContentSize.height
        window.addTitlebarAccessoryViewController(tabBarAccessory)
        favouritesAccessory.view = FavouritesBar.makeView(favourites, store: space.bookmarks)
        // The first six Favourites' connections are kept open, so they start loading at once.
        if !isPrivate {
            warmTimer = Timer.scheduledTimer(withTimeInterval: 240, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Only while you could click one: Ufolio in front and this window on screen
                    // (every window used to reconnect every 4 minutes, hidden or not).
                    guard let self, NSApp.isActive, let window = self.window, !window.isMiniaturized,
                          window.occlusionState.contains(.visible) else { return }
                    self.warmFavourites()
                }
            }
            warmTimer?.tolerance = 30
        }
        favouritesAccessory.layoutAttribute = .bottom
        window.addTitlebarAccessoryViewController(favouritesAccessory)

        installToolbar()
        applyLayout(TabLayout.current())
        // Settings are written in bursts (the Force Field's counters save seven at once, every few
        // seconds while ads are blocked): the window catches up once per burst, not once per write.
        // Low Power Mode switches the Performance mode to Glide: new page settings from now on.
        powerObserver = NotificationCenter.default.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPagePreferences() }
        }
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.settingsCatchUpQueued else { return }
                self.settingsCatchUpQueued = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.settingsCatchUpQueued = false
                    self.applyPagePreferences()   // (has its own check of what changed)
                    // The window's layout only when a setting it's built from changed: every write in the app (a window's
                    // saved frame as you drag or resize it, Force Field's counters, Split View's ratio) laid out the
                    // toolbar, tab bar, Favourites bar and profile button again in every window.
                    let layout = Self.layoutSignature()
                    guard layout != self.layoutSettings else { return }
                    self.layoutSettings = layout
                    self.applyLayout(TabLayout.current()); self.applyCompactMode(); self.updateTabBarVisibility()
                    self.placeFavourites(); self.updateProfileItem(); self.updateOrbitItem()
                }
            }
        }
        windowObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.placeFavourites(); self?.madeDropdown?.follow(); self?.suggestions.follow() }
        })
        applyPagePreferences()
        applyCompactMode()
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyCompactMode() }
            })
        }
        // The sidebar's width is kept as you drag it (not only when the window closes, so a
        // crash or a new window doesn't lose it).
        windowObservers.append(NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split.splitView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sidebarResized(); self?.placeFavourites() }
        })
        placeFavourites()
        setUpOrbits()
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepIdleTabs() }
        }
        sleepTimer?.tolerance = 10
    }

    /// Each tab's stand-in for extensions (made when first asked for).
    private var extensionTabs: [TabID: ExtensionTab] = [:]
    func extensionTab(_ id: TabID) -> ExtensionTab {
        if let tab = extensionTabs[id] { return tab }
        let tab = ExtensionTab(id: id, window: self)
        extensionTabs[id] = tab
        return tab
    }
    /// Pages made before your first extension can't run extensions (WebKit fixes that when a
    /// page is made): background tabs go to sleep and wake ready, the tab in front reloads.
    func rebuildForExtensions() {
        guard #available(macOS 15.4, *) else { return }
        for (id, webView) in container.webViews where webView.configuration.webExtensionController == nil {
            if !tabs.isOnScreen(id) {
                // As any tab is put to sleep: it wakes where you'd scrolled to (and one with
                // something typed and not sent is left as it is).
                if floatingTab != id { sleepNow([id]) }
                continue
            }
            let url = webView.url
            let history = self.history(of: id)   // Back and Forward come along (a plain reload lost them)
            let hadKeyboard = window?.firstResponder.map { ($0 as? NSView)?.isDescendant(of: webView) == true } ?? false
            // Let go as any page is: a camera or microphone question it had left waiting would
            // otherwise be asked of the new page (forgetWebView also starts it with Force Field up).
            forgetWebView(id)
            let fresh = makeWebView(for: id, configuration: nil)
            // A file's page loads first, as in openTab and wake: its read access comes from loading it.
            if let history { if let url { if url.isFileURL { userLoad(fresh, url) } else { askedURLs[ObjectIdentifier(fresh)] = url } }; fresh.interactionState = history }
            else if let url { userLoad(fresh, url) }
            showPages()
            if hadKeyboard { window?.makeFirstResponder(fresh) }   // typing carries on in the page
        }
    }
    /// The toolbar's Extensions button (pop-ups open under it).
    var extensionsButtonView: NSView?
    var extensionsWatch: AnyCancellable?
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Tabs

    func webView(for id: TabID) -> WKWebView? { container.webView(for: id) }
    /// A tab's page closes (or sleeps): nothing about it is kept.
    private func removeWebView(_ id: TabID) {
        if let webView = container.webView(for: id) {
            PageError.forget(webView); DialogGuard.forget(webView); DownloadGate.forget(webView); WebsiteColor.forget(webView)
            PageTranslator.forget(webView)
            forgetAddresses(webView)
        }
        // Its Reader goes with the page: left over the tab, it came back stuck when the tab woke (⇧⌘R and Escape no
        // longer knew it was there).
        if let reader = readers.removeValue(forKey: id), container.overlay(forTab: id) === reader { container.setOverlay(nil, forTab: id) }
        pendingWarnings[id] = nil
        headStartAnnounced[id] = nil
        container.remove(id)
    }
    var selectedWebView: WKWebView? { tabs.selectedID.flatMap(webView(for:)) }
    /// The page you're looking at: the one floating in Glance while it's up, else the tab in front. Back, Reload, Find,
    /// Zoom, Print and permission requests go to it (they went to the page covered by the Glance).
    var frontID: TabID? { shownGlance?.tab ?? tabs.selectedID }
    var frontWebView: WKWebView? { frontID.flatMap(webView(for:)) }
    /// Where the keyboard goes for the page in front: its Reader if one is over it (the page underneath took the keys,
    /// and Space scrolled a page you couldn't see).
    var keyTarget: NSView? { frontReader ?? frontWebView }
    /// The article on screen, if Reader is over the page you're looking at.
    var frontReader: WKWebView? { shownGlance == nil ? tabs.selectedID.flatMap { readers[$0]?.web } : nil }

    /// A Glance came up or went: the buttons, the camera capsule and any waiting request follow the page now in front.
    func refreshFront() {
        backForward?.subitems.first?.isEnabled = frontWebView?.canGoBack ?? false
        backForward?.subitems.last?.isEnabled = frontWebView?.canGoForward ?? false
        updateReloadButton()
        updateCaptureCapsule()
        if let id = frontID { showPermissionBar(for: id) }
    }

    @discardableResult
    /// `after` places it (the selected tab by default); `asleep` keeps a background tab from
    /// loading until it's first selected.
    func openTab(_ url: URL?, select: Bool, configuration: WKWebViewConfiguration? = nil, after: TabID? = nil, asleep: Bool = false,
                 history: Any? = nil) -> TabID {
        // Not selected here, but by select(_:) below: it has to see the tab you're leaving, to pause
        // its video, put away the find bar and tell extensions (it saw no change and did none of it).
        let id = tabs.open(url, after: TabHabits.placeAfter(asked: after, current: tabs.selectedID, nextToCurrent: Prefs.bool(Prefs.newTabsNextToCurrent)), select: false, now: Date(), orbit: currentOrbit)
        if url != nil, configuration == nil,
           (asleep && !select) || TabSleepPolicy.opensAsleep(selected: select, liveCount: container.webViews.count) {
            tabs.markSuspended([id])   // loads when first selected
            if let history { sleptHistory[id] = history }
            ExtensionEvents.tabOpened(id, in: self)
            reloadTabBar()
            return id
        }
        let webView = makeWebView(for: id, configuration: configuration ?? extensionConfiguration(for: url))
        ExtensionEvents.tabOpened(id, in: self)
        // With Back and Forward given (Duplicate Tab), the page comes from them: loaded first as well, it was fetched twice.
        if let url, let history, !url.isFileURL { noteAsked(url, for: webView); webView.interactionState = history }
        else if let url {
            userLoad(webView, url)
            if let history { webView.interactionState = history }   // a file: its read access comes from loading it
        }
        if select { self.select(id) } else { reloadTabBar() }
        if url == nil && select { focusAddressField() }
        return id
    }

    /// The page for Glance: a tab beside `parent`, in no list yet (see WindowGlance).
    func openGlancePage(_ url: URL, over parent: TabID) {
        let id = tabs.open(url, after: parent, select: false, now: Date(), orbit: tab(parent)?.orbit ?? currentOrbit)
        tabs.setGlance(.init(tab: id, over: parent))
        let webView = makeWebView(for: id, configuration: nil)
        ExtensionEvents.tabOpened(id, in: self)
        userLoad(webView, url)
    }

    /// The web view for a tab created from a page (target=_blank, window.open): WebKit supplies the configuration.
    func openTabFromPage(configuration: WKWebViewConfiguration, select: Bool = true) -> WKWebView {
        let id = tabs.open(nil, after: TabHabits.placeAfter(asked: nil, current: tabs.selectedID, nextToCurrent: Prefs.bool(Prefs.newTabsNextToCurrent)), select: false, now: Date(), orbit: currentOrbit)   // select(_:) below
        configuration.userContentController = WKUserContentController()   // its own page rules, not the opener's
        let webView = makeWebView(for: id, configuration: configuration)
        openedByPage.insert(id)
        ExtensionEvents.tabOpened(id, in: self)
        if select { self.select(id, forPage: true) } else { reloadTabBar() }
        return webView
    }

    /// A click on a tab (the tab bar, the sidebar, a pinned tile). On the tab already in front and
    /// awake, only the keyboard moves there: it used to lay the pages out and rebuild the whole tab
    /// bar for nothing. Everything else goes through select(), which always redraws.
    func clickedTab(_ id: TabID) {
        if tabs.selectedID == id, floatingTab != id, tab(id)?.orbit == currentOrbit, let webView = container.webView(for: id) {
            // What's typed there stays: clicking the tab you're typing in threw it away.
            if selectedTabIsEmpty { focusAddressField(keepTyping: true) } else { window?.makeFirstResponder(keyTarget ?? webView) }
            return
        }
        select(id)
    }

    /// `settling`: switched to from the keyboard (Next Tab, ⌘1…). Held down, that passes a tab 20 times a second: a
    /// sleeping tab passed by wakes only once you stop on it. Woken at each step, it started a web process for every
    /// tab passed and ended one for the tab put to sleep, and with 100 tabs frames froze for up to 5 seconds (stress
    /// test, 19 December 2026).
    ///
    /// `forPage`: a page opened it, and its address is on the way: the keyboard goes to the page. With nothing loading yet
    /// it was taken for an empty tab, and Space or an arrow after following a link typed in the address field.
    func select(_ id: TabID, settling: Bool = false, forPage: Bool = false) {
        let now = CACurrentMediaTime()
        let rapid = settling && now - lastKeyboardSwitch < 0.25
        if settling { lastKeyboardSwitch = now }
        showOrbit(of: id)   // a tab in another Orbit (an extension, Recently Closed…) brings its Orbit
        // A tab gone since it was asked for (a menu open on it while its page closed itself): nothing to select. Its
        // tab left and a web view made for it, with nothing ever to close it.
        guard tabs.index(of: id) != nil else { return }
        let previous = tabs.selectedID
        if previous != id { hideFindBar() }   // the matches were the other tab's
        defer { if previous != id { ExtensionEvents.tabActivated(id, previous: previous, in: self) } }
        // Going from one side of Split View to the other leaves nothing: both stay on screen.
        let pair = tabs.shownSplit
        if let leaving = tabs.selectedID, leaving != id, pair?.contains(id) != true {
            if let old = container.webView(for: leaving) {
                // Before it's hidden: a picture for if it sleeps. Not while ⌃Tab is held down (twenty a second).
                // Skipped: its older picture goes too (it showed the page as it was before, then jumped).
                if !rapid { standIns.capture(leaving, from: old) } else { standIns.forget(leaving) }
                leftTab(leaving, old)
                ElementHider.stopPicking(in: old)
            }
            if let other = pair?.partner(of: leaving) { wentOutOfSight(other) }   // the other side goes with it
            // And the page floating over it, whatever Settings say: it's in no list, so nothing showed where its sound came from.
            if let g = shownGlance, g.tab != id { webView(for: g.tab)?.pauseAllMediaPlayback(completionHandler: nil) }
        }
        if floatingTab == id, let back = container.webView(for: id) {   // its video comes home
            floatingTab = nil
            if WebKitExtras.isPictureInPictureActive(back) { WebKitExtras.togglePictureInPicture(back) }
        }
        tabs.select(id, now: Date())
        if rapid, container.webView(for: id) == nil, tabs.shownSplit == nil {
            settleWake?.cancel()
            // Still asleep until you stop on it: marked awake with no page, its place on the page wasn't saved.
            tabs.update(id) { $0.isSuspended = true }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.tabs.selectedID == id, self.container.webView(for: id) == nil else { return }
                    self.wake(id)
                    self.showPages()
                    self.coverWhileWaking(id)
                    self.refreshTabUI(id)
                    self.refreshChrome()
                    if let webView = self.container.webView(for: id), self.window?.firstResponder === self.window { self.window?.makeFirstResponder(webView) }
                }
            }
            settleWake = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        } else {
            let wasAsleep = container.webView(for: id) == nil   // (selecting has marked it awake already)
            wake(id)
            // Its row alone, now it's awake: otherwise the sidebar saw a changed row and rebuilt the whole list, on the
            // very click that chose it.
            if wasAsleep { refreshTabUI(id) }
        }
        let other = tabs.shownSplit?.partner(of: id)
        let wokenBeside = other.flatMap { container.webView(for: $0) == nil ? $0 : nil }
        if let wokenBeside { wake(wokenBeside) }   // never asleep while on screen
        showPages()
        coverWhileWaking(id)
        // Split View's other side too: never covered, it still counted as covered, and scrolling it as it loaded was undone.
        if let wokenBeside { coverWhileWaking(wokenBeside) }
        reloadTabBar()
        // Shown a moment later, and only if this tab is still the one in front (switching straight on showed it over the next).
        // Split View's other side too: it's on screen, and stayed blank until clicked.
        for waiting in [id, tabs.shownSplit?.partner(of: id)].compactMap({ $0 }) where pendingWarnings[waiting] != nil {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.tabs.selectedID == id, self.tabs.isOnScreen(waiting) else { return }
                    self.pendingWarnings.removeValue(forKey: waiting)?()
                }
            }
        }
        refreshChrome()
        if madeForceFieldCard?.isOpen == true { prepareForceField() }   // the card shows the tab now in front
        // An empty tab: typing goes to the address field (as ⌘T's), not the blank page hidden under the start page.
        if selectedTabIsEmpty, !forPage { focusAddressField() } else if let target = keyTarget { window?.makeFirstResponder(target) }
        showPermissionBar(for: frontID ?? id)   // a request waiting on this tab comes back with it
        updateCaptureCapsule()
    }

    /// The pointer has rested on a tab: an awake one's page goes into the window ready to show, a sleeping one's picture
    /// is decoded, so either shows at once when chosen.
    private func restingOn(_ id: TabID) {
        if container.webView(for: id) != nil { container.ready(id) } else { standIns.prepare(id) }
    }

    /// A tab just woken from sleep: its picture shows over the card until the page has drawn, rather than a blank card
    /// for as long as it loads. Nothing if it wasn't asleep, has no picture, or you've moved on by the time it's decoded.
    private func coverWhileWaking(_ id: TabID) {
        guard let page = container.webView(for: id), underStandIn[id] == ObjectIdentifier(page) else { return }
        standIns.picture(for: id) { [weak self, weak page] image in
            guard let self, let page else { return }
            // Not shown (moved on, or no picture after all): let go now, or coming back later showed it over the live page.
            guard let image, self.underStandIn[id] == ObjectIdentifier(page), self.tabs.isOnScreen(id) else { self.uncover(id, page); return }
            self.container.showStandIn(image, for: id)
            // However the page fares, the picture never stays long.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak page] in
                MainActor.assumeIsolated {
                    guard let self, let page, self.underStandIn[id] == ObjectIdentifier(page) else { return }
                    self.uncover(id, page)
                    // Still loading: it's the page itself you scroll from here (see didCommit).
                    if self.pendingScroll[id] != nil { page.evaluateJavaScript(Self.noteMoves, in: nil, in: .defaultClient) { _ in } }
                }
            }
        }
    }

    /// The waking page has drawn (or failed, or it's taking too long): its picture goes.
    private func uncover(_ id: TabID, _ page: WKWebView) {
        guard underStandIn[id] == ObjectIdentifier(page) else { return }
        underStandIn[id] = nil
        container.dropStandIn(for: id)
    }

    /// The page has arrived: once it has something on screen (its document read, then two frames drawn), the picture goes.
    private func uncoverWhenDrawn(_ webView: WKWebView) {
        guard let id = tabID(of: webView), underStandIn[id] == ObjectIdentifier(webView) else { return }
        // Going back to where you'd scrolled (didFinish): the picture stays till then, rather than fading to the top
        // of the page and jumping down.
        guard pendingScroll[id] == nil else { return }
        let drawn = """
            await new Promise(done => {
              const frames = () => requestAnimationFrame(() => requestAnimationFrame(done));
              if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', frames, { once: true });
              else frames();
            });
            return true;
            """
        webView.callAsyncJavaScript(drawn, arguments: [:], in: nil, in: .defaultClient) { [weak self, weak webView] _ in
            MainActor.assumeIsolated { if let self, let webView { self.uncover(id, webView) } }
        }
    }

    /// A sleeping tab's page loads again, where it was.
    func wake(_ id: TabID) {
        // Only a tab still here: an extension's tabs.update or tabs.reload on a tab closed (or moved to another window)
        // made a page for it, out of every list, that nothing ever closed (its web process kept until the window went).
        guard container.webView(for: id) == nil, tabs.index(of: id) != nil else { return }
        let webView = makeWebView(for: id, configuration: extensionConfiguration(for: tab(id)?.url))
        // Only for a tab woken to be looked at: one woken behind (an extension reloading it) was never uncovered, as its
        // page never drew in the window, and its old picture covered the live page when you went to it later.
        underStandIn[id] = tabs.isOnScreen(id) && standIns.has(id, showing: tab(id)?.url) ? ObjectIdentifier(webView) : nil
        if let tab = tabs.tabs.first(where: { $0.id == id }), let url = tab.url {
            if tab.scrollY > 0 { pendingScroll[id] = (url, tab.scrollY) }
            // Its Back and Forward history comes back with it, where there is one; else just the page.
            if let history = sleptHistory.removeValue(forKey: id) {
                // A file's page is loaded first, as openTab does: its read access comes from loading it (from its history
                // alone it couldn't be read, and the tab woke on an error).
                if url.isFileURL { userLoad(webView, url) }
                else { askedURLs[ObjectIdentifier(webView)] = url }   // your tab waking: its address shows while it loads
                webView.interactionState = history
            } else {
                userLoad(webView, url)
            }
        }
        tabs.update(id) { $0.isSuspended = false }
    }

    /// An extension's tabs.update or tabs.reload on a sleeping tab: it wakes where it is, without
    /// taking you to it.
    func wakeInBackground(_ id: TabID) { wake(id); reloadTabBar() }

    func closeTab(_ id: TabID) { closeTabs([id]) }

    /// Closes these tabs, then selects and redraws once: Close Other Tabs with hundreds open
    /// doesn't rebuild the tab bar (or wake a neighbour) for every tab it closes.
    /// `remembering`: listed in Recently Closed (not for a tab moved to another window).
    func closeTabs(_ ids: [TabID], remembering: Bool = true) {
        // Only tabs still here: one gone meanwhile (closed by its page while its menu was open, or before a download's
        // tab was tidied away) was closed again, and extensions were told of it twice.
        let present = Set(tabs.tabs.map(\.id))
        var ids = ids.filter(present.contains)
        guard !ids.isEmpty else { return }
        // The page floating over a tab that closes goes with it.
        // Not kept in Recently Closed: ⌘⇧T brought back the page you'd only glanced at, not the tab you closed.
        var glanceGoing: TabID?
        if let g = tabs.glance, ids.contains(g.over), !ids.contains(g.tab) { ids.append(g.tab); glanceGoing = g.tab }
        let closing = Set(ids)
        // Closing one side of Split View shows the other.
        let next = tabs.selectionAfterClosing(closing, shown: reachableTabs, lastUsed: Prefs.bool(Prefs.closeGoesToLastUsed))
        let previous = tabs.selectedID
        let closingSelected = previous.map(closing.contains) ?? false
        // A window a page opened (a sign-in pop-up) has no pinned tabs: they were made as its only tab closed, and it
        // stayed up showing your first pinned page.
        let emptied = tabs.tabs.allSatisfy { closing.contains($0.id) && $0.pinnedPage == nil }
        // The tab that takes over is chosen first: closing would otherwise pass the selection to
        // the next tab in the list, which may be in another Orbit (and pause its music on the way).
        if closingSelected, let next, !closing.contains(next) { tabs.select(next, now: Date()) }
        for id in ids {
            mutedTabs.remove(id)
            if floatingTab == id { floatingTab = nil }
            // A sleeping tab has no page, only its saved address and title.
            let state = tabs.tabs.first { $0.id == id }
            if remembering, id != glanceGoing, let url = container.webView(for: id)?.url ?? state?.url {
                // Not the title of Ufolio's own "can't open this page" page: Recently Closed listed the tab by the error.
                let page = container.webView(for: id)
                // A tab still waking has no title from its page yet: the one it slept with (it was listed by its address).
                let live = page?.title ?? ""
                let title = page.map(PageError.isShowing) == true ? "" : live.isEmpty ? state?.title ?? "" : live
                closedTabs.add(url, title: title, orbit: state?.orbit.raw)
            }
            ExtensionEvents.tabClosed(id, in: self)
            extensionTabs[id] = nil
            openedByPage.remove(id)
            forgetTab(id)
            tabs.close(id)
        }
        // A pinned tab closed any way at all (moved to a new window, Shred, closed by its page or an
        // extension) stays pinned, asleep.
        let repinned = isPrivate || emptied ? [] : tabs.ensurePinned(shownOrbit, now: Date())
        if !closingSelected, let previous, tabs.index(of: previous) != nil {
            // Tabs closed in the background: what you're doing (typing an address, say) carries on.
            showPages()
            reloadTabBar()
        } else if let next, tabs.index(of: next) != nil {
            if closingSelected { hideFindBar() }   // before: it took the keyboard from an empty tab's address field
            // As ⌃Tab: ⌘W held down (it repeats) woke every tab it passed, only to close it.
            select(next, settling: true)
            if closingSelected { ExtensionEvents.tabActivated(next, previous: nil, in: self) }
        }
        else if let pinned = repinned.first { select(pinned) }   // only its pinned tab is left: shown
        else if !tabs.tabs.isEmpty { openTab(nil, select: true) }   // this Orbit is empty; others aren't
        else { window?.close() }
        ForgetOnClose.noteChange()
    }

    /// ⌘⇧[ and ⌘⇧] go through the tabs shown (this Orbit's).
    func selectTab(offset: Int) {
        let shown = reachableTabs
        guard let id = tabs.selectedID, let i = shown.firstIndex(where: { $0.id == id }) else { return }
        let n = shown.count
        select(shown[((i + offset) % n + n) % n].id, settling: true)
    }

    func selectTab(number: Int) {   // ⌘1–⌘8 pick that tab, ⌘9 the last one (as Safari), in this Orbit
        let shown = reachableTabs
        guard !shown.isEmpty, Prefs.bool(Prefs.commandNumberTabs) else { return }
        let i = number == 9 ? shown.count - 1 : number - 1
        if shown.indices.contains(i) { select(shown[i].id, settling: true) }
    }

    private var lastKeyboardSwitch: CFTimeInterval = 0
    private var settleWake: DispatchWorkItem?

    private static func isExtensionPage(_ url: URL?) -> Bool { url?.scheme?.lowercased() == "webkit-extension" }

    /// What an extension's own page (its settings, its welcome page) has to be made with: WebKit turns it away in any
    /// other web view, and the tab stayed blank. nil for every other page.
    private func extensionConfiguration(for url: URL?) -> WKWebViewConfiguration? {
        guard #available(macOS 15.4, *), let url, Self.isExtensionPage(url), !isPrivate else { return nil }
        let configuration = ExtensionManager.shared.controller.extensionContext(for: url)?.webViewConfiguration
        configuration?.userContentController = WKUserContentController()   // this tab's own page rules
        return configuration
    }

    /// The tab's web view, ready for `url`: a new one if it's going from a website to an extension's page or back
    /// (neither kind can show the other).
    func webView(for id: TabID, going url: URL) -> WKWebView? {
        guard let now = container.webView(for: id) else { return nil }
        guard Self.isExtensionPage(now.url) != Self.isExtensionPage(url) else { return now }
        forgetWebView(id)
        let fresh = makeWebView(for: id, configuration: extensionConfiguration(for: url))
        showPages()
        return fresh
    }

    private func makeWebView(for id: TabID, configuration: WKWebViewConfiguration?) -> WKWebView {
        let webView = WebViewFactory.make(configuration: configuration, store: privateStore ?? (space.isPersonal ? nil : space.dataStore))
        webView.navigationDelegate = self
        webView.uiDelegate = self
        container.add(webView, for: id)
        attach(webView, for: id)
        return webView
    }

    private func attach(_ webView: WKWebView, for id: TabID) {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if blockCounts[id] == nil { blockCounts[id] = PageBlockCount() }
        AutofillCenter.shared.register(webView, in: self)   // Passwords & AutoFill (pages loaded ahead too)
        observations[id] = [
            webView.observe(\.title) { [weak self] wv, _ in MainActor.assumeIsolated { self?.pageChanged(id, wv, titleChanged: true) } },
            webView.observe(\.url) { [weak self] wv, _ in MainActor.assumeIsolated { self?.pageChanged(id, wv) } },
            // Back and Forward only follow the tab in front.
            webView.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { if self?.frontID == id { self?.refreshChrome() } } },
            webView.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { if self?.frontID == id { self?.refreshChrome() } } },
            webView.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { if self?.tabs.selectedID == id || self?.frontID == id { self?.updateReloadButton(); self?.updateGlanceTitle() }
                // Extensions waiting for a page to finish loading: told only of its address and title, they waited for ever.
                if let self { ExtensionEvents.tabChanged(id, in: self) } } },
            webView.observe(\.themeColor) { [weak self] _, _ in MainActor.assumeIsolated { if self?.tabs.selectedID == id { self?.paintWebsiteColor() } } },
            webView.observe(\.cameraCaptureState, options: .initial) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateCapture(id) } },
            webView.observe(\.microphoneCaptureState, options: .initial) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateCapture(id) } },
        ]
        if mutedTabs.contains(id) { WebKitExtras.setMuted(true, webView) }   // still muted after sleeping
        audioWatchers[id] = KeyWatcher(webView, key: "_isPlayingAudio") { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateAudio(id) } }
        }
        updateAudio(id)
    }

    /// `titleChanged`: the title is the page's own. When only the address has changed, the title
    /// is still the last page's: given to History then, it named pages after the one before.
    private func pageChanged(_ id: TabID, _ webView: WKWebView, titleChanged: Bool = false) {
        // (Nor while the next page is on its way: the address is already that one's, the title still this one's.)
        if titleChanged, !isPrivate, !provisional.contains(ObjectIdentifier(webView)), !PageError.isShowing(webView), let url = webView.url, let title = webView.title { space.history.updateTitle(url, title: title) }
        let before = tabs.tabs.first { $0.id == id }
        // A tab waking keeps the name it slept with until its page is in (it went by its site's name meanwhile).
        let waking = !arrived.contains(ObjectIdentifier(webView)) && (webView.title ?? "").isEmpty
        tabs.update(id) {
            let slept = $0.url
            if let url = self.shownURL(webView) {
                // On to another page: where the last one slept isn't this one's place (its process ended behind, it woke there).
                if url != $0.url { $0.scrollY = 0 }
                $0.url = url
            }
            if waking, $0.url == slept, !PageError.isShowing(webView) { return }
            $0.title = PageError.isShowing(webView) ? "" : (webView.title ?? "")   // asleep, it kept the error as its name
        }
        let after = tabs.tabs.first { $0.id == id }
        guard after?.title != before?.title || after?.url != before?.url else { return }   // KVO fires with nothing new
        // On to another page without loading one, as many sites do: it isn't the page that was translated (Show Original
        // was offered for it, and gave it the old page's title).
        if let a = after?.url, let b = before?.url, a.absoluteString.prefix(while: { $0 != "#" }) != b.absoluteString.prefix(while: { $0 != "#" }) { PageTranslator.forget(webView) }
        // Only this tab's button or row is redrawn (redrawing all of them for one title cost
        // real CPU with hundreds of tabs and a chat site changing its title every few seconds).
        if after != nil { refreshTabUI(id) }
        if id == tabs.selectedID { refreshChrome() }
        offerExtension(on: webView)   // at once, not once the store's page has loaded
        if after?.url != before?.url, !webView.isLoading { lookForPurchase(webView) }   // moved on without loading, as many checkouts do
        ExtensionEvents.tabChanged(id, in: self)
    }

    /// Redraws only this tab's button or row (its title, icon, sound or sleep changed).
    func refreshTabUI(_ id: TabID) {
        if tabs.glance?.tab == id { updateGlanceTitle(); return }   // in no list
        guard let tab = tabs.tabs.first(where: { $0.id == id }), tab.orbit == currentOrbit else { return }
        if layout != .side { tabBar.refresh(tab, selected: id == tabs.selectedID) }
        else if tab.pinnedPage != nil, folder(of: id) == nil {
            updatePinnedTiles(visibleTabs.filter { $0.pinnedPage != nil && folder(of: $0.id) == nil })
            let seen = "\(tab.url?.host() ?? "")|\(Favicons.shared.icon(for: tab.url) != nil)"
            if pinnedIconSeen.updateValue(seen, forKey: id) != seen { orbitModel.icons += 1 }
        }
        else { sidebar.refresh(tab) }
    }

    /// Shows the current Orbit's tabs: pinned ones as tiles (down the side) or icon-only tabs
    /// at the start of the bar (along the top), then the rest.
    func reloadTabBar() {
        let shown = visibleTabs, orbit = shownOrbit
        let pinned = shown.filter { $0.pinnedPage != nil }
        // The folder each pinned tab is in (worked out once: this runs on every switch).
        var folderOf: [TabID: UUID] = [:]
        if !orbit.folders.isEmpty {
            let known = Set(orbit.folders.map(\.id))
            let byPage = Dictionary(orbit.pinned.compactMap { page in page.folder.flatMap { known.contains($0) ? (page.id, $0) : nil } },
                                    uniquingKeysWith: { a, _ in a })
            for tab in pinned { folderOf[tab.id] = tab.pinnedPage.flatMap { byPage[$0] } }
        }
        let tiles = folderOf.isEmpty ? pinned : pinned.filter { folderOf[$0.id] == nil }
        if layout == .side {
            let folders = orbit.folders.map { folder -> SidebarController.Folder in
                let inside = pinned.filter { folderOf[$0.id] == folder.id }
                return (folder, folder.isOpen ? inside : inside.filter { $0.id == tabs.selectedID }, inside.count)
            }
            sidebar.reload(shown.filter { $0.pinnedPage == nil }, folders: folders, selected: tabs.selectedID, split: splitTabs)
            updatePinnedTiles(tiles)
        } else {
            // A folder is a button there; only its tab in front sits beside it.
            let row = shown.filter { folderOf[$0.id] == nil || $0.id == tabs.selectedID }
            tabBar.reload(row, selected: tabs.selectedID, pinned: Set(pinned.map(\.id)).intersection(row.map(\.id)),
                          folders: orbit.folders, folderOf: folderOf.filter { $0.key == tabs.selectedID }, split: splitTabs)
        }
        // The site's icon, asked for once by this window: every redraw of the tab bar asked again (a sleeping pinned tab
        // never has a page icon), checking the disk each time. (Down the side, the tiles ask for their own.)
        for tab in layout == .side ? pinned.filter({ folderOf[$0.id] != nil }) : pinned where Favicons.shared.icon(for: tab.url) == nil {
            if let url = tab.url, pinnedIconsAsked.insert(TileIcons.host(url)).inserted {
                TileIcons.shared.load(url, keep: !isPrivate) { [weak self] in self?.refreshTabUI(tab.id) }
            }
        }
        updateTabBarVisibility()
    }

    /// With tabs along the top, the tab bar shows once there's a second tab (as Safari's does):
    /// one tab is the page and the toolbar, nothing more. View › Always Show Tab Bar keeps it.
    func updateTabBarVisibility() {
        // Counted in one pass, not by building the Orbit's tab list: this runs on every setting
        // written anywhere (the Force Field's counters among them), in every window.
        let orbit = shownOrbit.id
        var count = 0, anyPinned = !shownOrbit.folders.isEmpty
        for tab in tabs.tabs where tab.orbit == orbit && tab.id != tabs.glance?.tab {
            count += 1
            if tab.pinnedPage != nil { anyPinned = true }
            if count > 1 { break }
        }
        // Pinned tabs always show, as Safari's do.
        let shown = layout != .side && !chromeHidden
            && (count > 1 || anyPinned || Prefs.bool(Prefs.alwaysShowTabBar))
        guard tabBarAccessory.isHidden == shown else { return }
        // Slides in or out with the window's own animation (straight away while it opens). The row
        // itself is hidden once it has slid away (a hidden accessory's buttons were still there
        // for VoiceOver), not before, or it vanished rather than sliding.
        if shown { tabBar.isHidden = false } else { tabBar.letGo() }
        guard window?.isVisible == true, !Motion.reduced else {
            tabBarAccessory.isHidden = !shown
            tabBar.isHidden = !shown
            refreshCompactBackdrop()
            return
        }
        NSAnimationContext.runAnimationGroup({ _ in tabBarAccessory.animator().isHidden = !shown },
                                             completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.tabBarAccessory.isHidden { self.tabBar.isHidden = true }
                // Compact Mode's backing takes the bar's new height once it has slid (only a bar shown or hidden at
                // once did: one that slid in left the backing the toolbar's height, the tabs over the page).
                self.refreshCompactBackdrop()
            }
        })
    }

    /// Original (tabs along the top) or Vertical (tabs in the sidebar), switched live from Settings.
    func applyLayout(_ new: TabLayout) {
        guard new != layout else { return }
        layout = new
        let vertical = new == .side
        sidebar.canPin = !isPrivate
        if vertical { sidebar.setOrbits(orbitModel) }   // made only for tabs down the side, where they show
        // The sidebar's field is narrower: a shorter prompt, so it's never cut off.
        addressField.placeholderString = switch (isPrivate, vertical) {
        case (false, false): "Search or enter website name"
        case (false, true): "Search or enter site"
        case (true, false): "Search privately or enter website name"
        case (true, true): "Search privately"
        }
        updateTabBarVisibility()
        if sidebarItem.isCollapsed == vertical { sidebarItem.isCollapsed = !vertical }
        // Both layouts alike: the whole window is frosted glass, the toolbar, tabs and Favourites
        // sit straight on the frost, and the page is a rounded card inset from the window's edges.
        // (With tabs along the top the toolbar had a bar of its own over the page, and its glass
        // capsules turned to bright pills over the start page.)
        container.isCard = true
        window?.titlebarAppearsTransparent = true
        window?.titlebarSeparatorStyle = .none   // the card makes its own edge
        if let toolbar = window?.toolbar {
            let hasToggle = toolbar.items.first?.itemIdentifier == .tabSidebar
            // The address field: at the top of the sidebar with tabs down the side, in the
            // middle of the toolbar with tabs along the top.
            if vertical, let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .address }) {
                toolbar.removeItem(at: index)
                sidebar.setAddress(makeSidebarAddress())
            } else if !vertical, !toolbar.items.contains(where: { $0.itemIdentifier == .address }) {
                sidebar.setAddress(nil)
                // Between the two flexible spaces, where it started: counted from Back and Forward, it landed ahead of
                // Home, which then sat stuck to the field's end.
                let at = (toolbar.items.firstIndex { $0.itemIdentifier == .flexibleSpace } ?? 0) + 1
                toolbar.insertItem(withItemIdentifier: .address, at: min(at, toolbar.items.count))
            }
            // The book (History and Bookmarks) in either layout: beside Sidebar with tabs down the
            // side, at the leading edge with tabs along the top.
            if vertical && !hasToggle {
                if let book = toolbar.items.firstIndex(where: { $0.itemIdentifier == .library }) { toolbar.removeItem(at: book) }
                toolbar.insertItem(withItemIdentifier: .tabSidebar, at: 0)
                toolbar.insertItem(withItemIdentifier: .library, at: 1)
                toolbar.insertItem(withItemIdentifier: .tabSidebarSeparator, at: 2)
            } else if !vertical && hasToggle {
                toolbar.removeItem(at: 2)   // the separator, then Sidebar: the book stays
                toolbar.removeItem(at: 0)
            } else if !vertical, !toolbar.items.contains(where: { $0.itemIdentifier == .library }) {
                toolbar.insertItem(withItemIdentifier: .library, at: 0)
            }
        }
        if vertical {
            let width = CGFloat(UserDefaults.standard.double(forKey: Prefs.sideTabsWidth))
            split.splitView.setPosition(width > 0 ? width : 253.5, ofDividerAt: 0)
        }
        container.sidebarShown = vertical && !sidebarItem.isCollapsed
        reloadTabBar()
    }

    /// History › Reopen Last Closed Tab (⇧⌘T).
    @objc func reopenClosedTab(_ sender: Any?) {
        guard let tab = closedTabs.popLatest() else { NSSound.beep(); return }
        reopen(tab)
    }

    /// A closed tab back in the Orbit it was closed from (from ⇧⌘T, or the Library's Recently Closed list, which
    /// put it in whichever Orbit was showing).
    func reopen(_ tab: RecentlyClosed.Tab) {
        if let raw = tab.orbit, let orbit = orbitStore.orbit(OrbitID(raw))?.id, orbit != currentOrbit { switchOrbit(to: orbit) }
        if selectedTabIsEmpty { go(to: tab.url.absoluteString) } else { openTab(tab.url, select: true) }
    }

    /// History and Bookmarks: a card that slides out over the page's left edge (built the first
    /// time it's asked for). The book button, or a page opened from it, puts it away.
    private lazy var libraryCard: LibraryCard = {
        let card = LibraryCard(model: LibraryModel(space: space), canSave: !isPrivate) { [weak self] url, newTab in
            // In front if Settings › Tabs says new tabs are made active, as from the start page (it always opened behind).
            if newTab { self?.openTab(url, select: Prefs.bool(Prefs.newTabsActive)) } else { self?.go(to: url.absoluteString) }
        } openAll: { [weak self] in self?.openBehind($0) }
        card.onClose = { [weak self] in self?.showLibraryButton(open: false) }
        container.libraryCard = card
        return card
    }()

    /// The book button (and Bookmarks › Show Bookmarks): the card slides out, or away.
    @objc func toggleSidebarLibrary(_ sender: Any?) {
        if libraryCard.isOpen || libraryCard.justClosedFromToolbar { libraryCard.close(); return }
        closeSlideOuts(except: libraryCard)   // one at a time
        container.slideOut(libraryCard)
        showLibraryButton(open: true)
    }

    /// The book fills while the card is out, as a toolbar button that's on.
    private func showLibraryButton(open: Bool) {
        guard let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == .library }) else { return }
        item.image = NSImage(systemSymbolName: open ? "book.fill" : "book", accessibilityDescription: "History and Bookmarks")
    }

    @objc func toggleTabSidebar(_ sender: Any?) {
        guard layout == .side else { return }
        let collapse = !sidebarItem.isCollapsed
        container.sidebarShown = !collapse
        container.resizingPages(Motion.standard) { [self] in sidebarItem.animator().isCollapsed = collapse }
    }

    func refreshChrome() {
        let webView = selectedWebView
        addressField.fullAddress = shownURL(webView).map(displayAddress) ?? ""
        backForward?.subitems.first?.isEnabled = frontWebView?.canGoBack ?? false
        backForward?.subitems.last?.isEnabled = frontWebView?.canGoForward ?? false
        // Set only when it changes: each set has AppKit redo the title bar and tell everyone.
        // An empty tab's page has "" for a title, not nil: the window was untitled (blank in the Window menu, Mission
        // Control and VoiceOver), and a private window lost "Private Browsing".
        // Made plain first: the Window menu, Mission Control and the Dock showed a page's marks that turn text round, so
        // "\u{202E}moc.knab" read as bank.com there. Spaces alone are no name either.
        let title = webView?.title.map(Self.plainTitle).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            ?? (isPrivate ? "Private Browsing" : "Ufolio Browser")
        if window?.title != title { window?.title = title }
        updateReloadButton()
        updateStartPage()
        paintWebsiteColor()
    }

    /// Show website colour: the frost takes on the colour of the site in front (WebsiteColor), and the toolbar's
    /// icons and text turn light or dark to stay readable on it, while the page keeps the look it had. Never in a
    /// private window, which keeps its purple.
    func paintWebsiteColor() {
        guard !isPrivate, let window, let frost = window.contentViewController?.view as? WindowFrost else { return }
        // Not the hidden page's colour round Reader's own page.
        let readerUp = tabs.selectedID.map { readers[$0] != nil } ?? false
        let color = readerUp ? nil : selectedWebView.flatMap(WebsiteColor.color)
        // A tab that finished loading behind was never read (only the front one is, below): read it now it's in front.
        if !readerUp, let page = selectedWebView {
            WebsiteColor.ensureSampled(page) { [weak self, weak page] in
                if let self, let page, self.selectedWebView === page { self.paintWebsiteColor() }
            }
        }
        frost.siteColor = color
        let appDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let wantDark = color.map(WebsiteColor.isDark) ?? appDark
        let chrome: NSAppearance? = wantDark == appDark ? nil : NSAppearance(named: wantDark ? .darkAqua : .aqua)
        if window.appearance?.name != chrome?.name {
            // The pages keep the app's own look (a site's dark mode follows Ufolio's, not the toolbar's colour). Pinned
            // first: set after, the pages took the flipped look for a moment and flashed their other scheme.
            container.appearance = chrome == nil ? nil : NSApp.effectiveAppearance
            window.appearance = chrome
        }
        container.forceFieldCard?.matchWindow()
        container.libraryCard?.matchWindow()
        container.downloadsCard?.matchWindow()
    }

    /// Reload, at the end of the address field (Stop while a page loads), as Safari's.
    lazy var reloadButton: HoverIconButton = {
        let button = HoverIconButton(symbol: "arrow.clockwise", label: "Reload Page", pointSize: 12, weight: .semibold, size: 24)
        button.toolTip = "Reload Page"
        button.action = { [weak self] in
            guard let self, let id = self.frontID, let webView = self.webView(for: id) else { return }
            if webView.isLoading { webView.stopLoading() } else { self.reloadButton.turnOnce(); self.reloadTab(id) }
        }
        return button
    }()

    /// The star at the end of the address field: hollow, and a click bookmarks the page (into Favourites, as ⌘D);
    /// filled yellow when it's a bookmark, and a click takes it out again. Kept in step with the bookmarks however
    /// they change (the Library, Sync, another window).
    lazy var starButton: HoverIconButton = {
        let button = HoverIconButton(symbol: "star", label: "Bookmark This Page", pointSize: 12, weight: .semibold, size: 24)
        button.toolTip = "Bookmark This Page"
        button.action = { [weak self] in self?.toggleStar() }
        starWatch = space.bookmarks.itemsChanged.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.bookmarkKeys = nil; self?.updateStar() } }
        return button
    }()
    private var starWatch: AnyCancellable?
    /// The page the star last spoke for, and what it said: it only moves when that page is bookmarked, not when you go to another.
    private var starShown: (page: String, marked: Bool)?
    /// Every bookmark's key, worked out once per change to the bookmarks: the star asked every bookmark again on each
    /// title change and load of the page in front (thousands of addresses parsed, on a chat site every few seconds).
    private var bookmarkKeys: Set<String>?

    /// The page in front, if it's one that can be bookmarked.
    private var bookmarkablePage: URL? {
        guard let url = shownURL(selectedWebView), ["http", "https"].contains(url.scheme ?? "") else { return nil }
        return url
    }

    func updateStar() {
        let page = bookmarkablePage
        starButton.isHidden = page == nil || addressField.isEditing
        let keys = bookmarkKeys ?? Set(space.bookmarks.items.map { BookmarkStore.key($0.url) })
        bookmarkKeys = keys
        let key = page.map { BookmarkStore.key($0) }
        let marked = key.map(keys.contains) ?? false
        let justChanged = key != nil && starShown?.page == key && starShown?.marked != marked
        starShown = key.map { ($0, marked) }
        starButton.setSymbol(marked ? "star.fill" : "star", label: marked ? "Remove Bookmark" : "Bookmark This Page",
                             changesOver: justChanged, bounces: marked)
        starButton.tint = marked ? .systemYellow : .secondaryLabelColor
        starButton.toolTip = marked ? "Remove Bookmark" : "Bookmark This Page"
    }

    private func toggleStar() {
        guard let page = bookmarkablePage else { NSSound.beep(); return }
        let key = BookmarkStore.key(page)
        let marked = space.bookmarks.items.filter { BookmarkStore.key($0.url) == key }
        if marked.isEmpty { addBookmark(nil) } else { space.bookmarks.remove(ids: Set(marked.map(\.id))) }
        bookmarkKeys = nil   // changed just now: the watch hears of it a moment later
        updateStar()
    }

    /// At the start of the address field: a padlock on a secure page (open when parts of it came
    /// over plain http), a globe on one that isn't, and a magnifying glass while you type.
    lazy var securityIcon: NSImageView = {
        let icon = NSImageView()
        icon.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        icon.contentTintColor = .secondaryLabelColor
        return icon
    }()
    private var securitySymbol = ""

    /// The padlock for a page, and what it means: the address field's and Glance's.
    func pageSecurity(_ webView: WKWebView?) -> (symbol: String, help: String?) {
        let shown = shownURL(webView)
        if let webView, PageError.isShowingOrArriving(webView) {
            // Arriving too: while "This connection isn't private" loaded, the address counted as loading over https
            // and the padlock said "Secure connection" for a site whose certificate had just failed.
            return ("exclamationmark.triangle", "This page couldn’t be opened")   // nothing secure about it
        }
        // VoiceOver heard nothing on a plain-HTTP page; sighted users see the globe.
        guard shown?.scheme == "https" else { return ("globe", shown?.scheme == "http" ? "This page isn’t secure" : nil) }
        // The padlock speaks for the page on screen: "loading" only counts for an address that's the one shown.
        if shown == webView?.url, webView?.isLoading == true || webView?.hasOnlySecureContent == true { return ("lock.fill", "Secure connection") }
        return ("lock.open", "Parts of this page aren’t sent securely")
    }

    /// Reload or Stop, and hidden on the start page and while you type; the padlock with them.
    func updateReloadButton() {
        let webView = selectedWebView
        let loading = frontWebView?.isLoading ?? false
        let shown = shownURL(webView)
        reloadButton.setSymbol(loading ? "xmark" : "arrow.clockwise", label: loading ? "Stop Loading" : "Reload Page")
        reloadButton.isHidden = webView?.url == nil || addressField.isEditing
        updateStar()
        let symbol: String, help: String?
        if addressField.isEditing || shown == nil || shown?.scheme == "about" {
            (symbol, help) = ("magnifyingglass", nil)
        } else {
            (symbol, help) = pageSecurity(webView)
        }
        // What it means too: a plain-HTTP page and a file share the globe, and kept each other's words.
        let security = "\(symbol)|\(help ?? "")"
        if security != securitySymbol {
            securitySymbol = security
            securityIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: help ?? symbol)
            securityIcon.toolTip = help
            securityIcon.setAccessibilityElement(help != nil)
        }
    }

    var downloadsWatch: AnyCancellable?
    /// Tabs a page opened (a link to a new tab, window.open), as opposed to ones you opened.
    private var openedByPage: Set<TabID> = []
    /// Sites you've let download more than one file, while this window is open.
    var downloadSites: Set<String> = []
    /// The last start-page Head Start, in any window (a window opening was working it out again).
    private static var lastStartPageHeadStart = Date.distantPast
    /// The site Head Start loaded for the start page, and why.
    private var startPagePick: HeadStartPicks.Pick?
    /// Testing only: see showForceFieldForReview.
    private var reviewPanel: NSWindow?
    /// Every notice this window shows: the update, Head Start, milestones.
    private(set) lazy var notices: WindowNotices = {
        let notices = WindowNotices(in: container)
        notices.roomOnLeft = container.roomOnLeft
        notices.roomOnRight = container.roomOnRight
        container.onRoomBeside = { [weak self, weak notices] left, right in
            notices?.roomOnLeft = left
            notices?.roomOnRight = right
            self?.permissionBar.keepClear(left: left, right: right)
        }
        return notices
    }()
    private var updateWatch: AnyCancellable?
    private var updateGate: UpdateGatePresenter?
    /// Tabs you muted (Window › Mute Tab, or the speaker on the tab).
    var mutedTabs: Set<TabID> = []
    /// Each tab's sound, for the speaker on it.
    private var audioWatchers: [TabID: KeyWatcher] = [:]

    /// The speaker on a tab: shown while it plays sound, crossed out while muted.
    func updateAudio(_ id: TabID) {
        let playing = container.webView(for: id).map(WebKitExtras.isPlayingAudio) ?? false
        let audio: TabAudio = mutedTabs.contains(id) ? .muted : playing ? .playing : .silent
        guard let tab = tabs.tabs.first(where: { $0.id == id }), tab.audio != audio else { return }
        tabs.update(id) { $0.audio = audio }
        refreshTabUI(id)
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // A page's box ("evil.com says…") is up: it belongs to this tab, so nothing moves you to another tab under it.
        // Closing the tab still works: that's the way out of a page that keeps asking.
        let tabMoves: [Selector] = [#selector(newTab(_:)), #selector(nextTab(_:)), #selector(previousTab(_:)), #selector(selectTabByNumber(_:)),
                                    #selector(duplicateTab(_:)), #selector(moveTabToNewWindow(_:)), #selector(reopenClosedTab(_:)),
                                    #selector(reopenClosedFromMenu(_:)), #selector(nextOrbit(_:)), #selector(previousOrbit(_:)),
                                    #selector(selectOrbit(_:)), #selector(toggleSplitView(_:)), #selector(showStartPage(_:))]
        if let action = item.action, tabMoves.contains(action), let window, UfolioAlert.isShowing(over: window) { return false }
        if item.action == #selector(toggleSidebarLibrary(_:)) {   // Show or Hide, as Safari's
            item.title = container.libraryCard?.isOpen == true ? "Hide Bookmarks" : "Show Bookmarks"
        }
        if item.action == #selector(showDownloads(_:)) {   // a slide-out now, put away as it's brought out
            item.title = container.downloadsCard?.isOpen == true ? "Hide Downloads" : "Show Downloads"
        }
        let onWebPage = selectedWebView?.url?.scheme.map { $0 == "http" || $0 == "https" } ?? false
        if item.action == #selector(toggleReader(_:)) {
            let open = tabs.selectedID.map { readers[$0] != nil } ?? false
            item.title = open ? "Hide Reader" : "Show Reader"
            return open || onWebPage
        }
        if item.action == #selector(translatePage(_:)) {
            let done = frontWebView.map(PageTranslator.isTranslated) ?? false
            item.title = done ? "Show Original Page" : "Translate Page"
            return onWebPage && frontReader == nil   // under Reader it translated the page you couldn't see
        }
        if item.action == #selector(addToSave4Later(_:)) { return onWebPage && !isPrivate }
        // Nothing on the clipboard to open: off (Edit › Paste and Go, and the address field's own menu, were on and beeped).
        // Only whether there's text, not the text itself: reading it here copied the whole clipboard (megabytes, at
        // times) each time the Edit menu opened or a ⌘ key was checked, and reads the Mac counts as pasting.
        if item.action == #selector(pasteAndGo(_:)) {
            return NSPasteboard.general.availableType(from: [.string]) != nil
        }
        // Only on a web page, where they do something: on the start page or an empty tab they were on, and beeped.
        // Not under Reader: the picker started in the hidden page and caught your next click after Reader closed.
        if item.action == #selector(hideElement(_:)) { return onWebPage && frontReader == nil }
        if [#selector(addBookmark(_:)), #selector(sharePage(_:))].contains(item.action) { return onWebPage }
        return validatePageCommand(item) ?? true
    }

    /// The toolbar's Back and Forward follow the page's history. Without this, AppKit enables any
    /// item whose action we answer, so Back looked available with nowhere to go.
    @objc func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.action {
        case #selector(goBack(_:)): return frontWebView?.canGoBack == true
        case #selector(goForward(_:)): return frontWebView?.canGoForward == true
        default: return true
        }
    }

    /// Head Start on the start page: your likeliest site loads ahead in full (kept three minutes
    /// while the start page waits), and a few seconds later the next three are fetched into the
    /// cache one at a time, each let go once loaded, so at most two extra pages are ever in memory.
    /// At most every ten minutes, only on a fast unmetered connection, never in Low Power Mode.
    /// Worked out once the start page is on screen, so it never holds up a new window or tab.
    private func headStartOnStartPage() {
        // Ten minutes by the clock either way: set back, it was "not yet ten minutes" until the clock caught up, and the
        // start page loaded nothing ahead for as long as it had gone back.
        guard HeadStart.enabled, !(0...600).contains(Date().timeIntervalSince(Self.lastStartPageHeadStart)) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            // Counted only once it really starts: a new tab you typed straight into (it's gone by now) used up the
            // ten minutes in every window, so the start page hardly ever loaded anything ahead.
            guard let self, self.startPage?.model.isShown == true,
                  !(0...600).contains(Date().timeIntervalSince(Self.lastStartPageHeadStart)) else { return }
            Self.lastStartPageHeadStart = Date()
            self.headStartOnStartPageNow()
        }
    }

    private func headStartOnStartPageNow() {
        HeadStartPicks.likely(space: space) { [weak self] picks in
            guard let self, self.startPage?.model.isShown == true else { return }
            self.headStartOnStartPage(picks)
        }
    }

    private func headStartOnStartPage(_ picks: [HeadStartPicks.Pick]) {
        guard let top = picks.first else { return }
        // Said only once you open it (PageNotice), not while it waits: then it's news, not an advert.
        startPagePick = top
        HeadStartPicks.onFastConnection { [weak self] in
            guard let self, self.startPage?.model.isShown == true else { return }
            self.preloadAhead(top.url, lifetime: 180)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                // The cache warmer loads with Personal's website data, so only for Personal windows.
                guard self?.startPage?.model.isShown == true, self?.space.isPersonal == true else { return }
                CacheWarmer.warm(picks.dropFirst().map(\.url))
            }
        }
    }

    /// Shred Site Data with "Also close all tabs": the window starts again with one new tab.
    func closeAllTabsForShred() {
        let old = tabs.tabs.map(\.id)
        openTab(Self.newPage(Prefs.newTabPage), select: true)   // not newTab: it brought every window out of the Dock
        closeTabs(old)
        closedTabs.clear()   // they'd still name the sites just shredded (this window's list: its profile's, or private)
    }

    /// View › Hide an Element…
    @objc func hideElement(_ sender: Any?) {
        guard let webView = frontWebView else { NSSound.beep(); return }
        ElementHider.pick(in: webView, into: hiddenElements)
    }

    /// History › Shred Site Data… (⇧⌘⌫).
    @objc func shredSiteData(_ sender: Any?) { Shredder.confirmShredAll(in: window) }

    /// The selected tab shows the start page (nothing loaded or loading in it).
    var selectedTabIsEmpty: Bool {
        guard let id = tabs.selectedID, let tab = tabs.tabs.first(where: { $0.id == id }) else { return false }
        return tab.url == nil && selectedWebView?.url == nil
    }

    /// The page in front had ads or trackers blocked: the milestone notice shows when Force Field passes
    /// 1,000, 10,000… (once each, in the window you're using).
    private func celebrateBlocking() {
        guard let window, window.isMainWindow else { return }
        guard let milestone = AbductionMilestones.check(total: BlockStats.shared.total),
              AbductionMilestones.noticesAllowed() else { return }
        showMilestone(milestone)
    }

    /// The extension last offered (so the store's page changing its address doesn't offer it over
    /// again), the tab's title when it was (the page before's, until the store's page names it),
    /// and whether the notice has its name yet.
    private var offeredExtension: (id: String, staleTitle: String?, named: Bool)?

    /// An extension's page in the Chrome Web Store (its own "Add to Chrome" button doesn't work
    /// outside Chrome): a notice offers to add it to Ufolio there and then.
    private func offerExtension(on webView: WKWebView) {
        guard ExtensionStore.isSupported, !isPrivate, let id = tabID(of: webView), id == tabs.selectedID, let url = webView.url,
              let extensionID = WebStoreLink.pageID(url),
              !ExtensionStore.shared.installed.contains(where: { $0.id == extensionID }) else { return }
        // The name, once the title is this page's own (not the page before's, nor the store's).
        // Made plain, as every page title in Ufolio's own text is: an extension's name is its developer's, and marks that
        // turn text round made "Add “…” to Ufolio?" read as another extension's name.
        var name = Self.plainTitle(webView.title ?? "").replacingOccurrences(of: " - Chrome Web Store", with: "")
        if name == "Chrome Web Store" { name = "" }
        if let offered = offeredExtension, offered.id == extensionID {
            // Offered already: shown again only to give it its name, the moment the page has it.
            guard !offered.named, !name.isEmpty, webView.title != offered.staleTitle else { return }
            offeredExtension?.named = true
        } else {
            offeredExtension = (extensionID, webView.title, false)
            name = ""
        }
        notices.show(.extensionOffer(extensionID, name: name),
                     buttons: [NoticeButton(title: NoticeWords.addToUfolio, prominent: true) { [weak self] in
                         Task { @MainActor in
                             let store = ExtensionStore.shared
                             // Another extension is being added (in Settings): this one waits its turn.
                             guard !store.isWorking else {
                                 self?.notices.show(.extensionBusy(extensionID))
                                 return
                             }
                             self?.notices.show(.extensionAdding(extensionID))
                             await store.install(fromWebStore: url.absoluteString)
                             let added = store.installed.contains { $0.id == extensionID }
                             self?.notices.show(.extensionDone(extensionID, added: added, failed: store.statusIsError, status: store.status))
                         }
                     }],
                     // Closed with its ×: not offered again once the page has its name (it came straight back).
                     onDismiss: { [weak self] in if self?.offeredExtension?.id == extensionID { self?.offeredExtension?.named = true } })
    }

    private func showMilestone(_ milestone: Int) {
        notices.show(.milestone(milestone),
                     buttons: [NoticeButton(title: NoticeWords.mute, help: NoticeWords.milestoneMuteHelp) { AbductionMilestones.mute() },
                               NoticeButton(title: NoticeWords.turnOff, help: NoticeWords.milestoneTurnOffHelp) { AbductionMilestones.turnOff() }])
    }

    /// An update downloaded and ready: a standing notice in every window (Install Now, or Mute for
    /// 7 Days) until it's muted in one of them, or installed. One installing now counts down in
    /// every window, muted or not.
    private func watchForUpdate() {
        let board = NoticeBoard.shared
        updateWatch = board.$update.combineLatest(board.$updateDismissed, board.$installsOn, board.$installingIn)
            .map { update, dismissed, installsOn, installingIn -> (version: String, installsOn: Date?, installingIn: Int?)? in
                if let installingIn, let update, update.progress >= 1 { return (update.version, nil, installingIn) }
                return NoticeBoard.ready(update, dismissed: dismissed).map { ($0.version, installsOn, nil) }
            }
            .removeDuplicates { $0?.version == $1?.version && $0?.installsOn == $1?.installsOn && $0?.installingIn == $1?.installingIn }
            .receive(on: RunLoop.main)
            .sink { [weak self] shown in
                guard let self else { return }
                guard let shown else { self.notices.clearStanding(); return }
                let installNow = NoticeButton(title: NoticeWords.installNow, prominent: true) { board.install() }
                if let seconds = shown.installingIn {
                    self.notices.show(.installing(version: shown.version, seconds: seconds), buttons: [installNow], standing: true)
                } else {
                    self.notices.show(.update(version: shown.version, installsOn: shown.installsOn),
                                      buttons: [NoticeButton(title: NoticeWords.muteForAWeek) { board.muteUpdate() }, installNow],
                                      standing: true, onDismiss: { board.dismissUpdate() })
                }
            }
        board.showSampleIfAsked()
        // Testing only: UFOLIO_NOTICE_TEST=headStart or milestone shows that notice as it really looks.
        switch TestHooks.value("UFOLIO_NOTICE_TEST") {
        case "headStart"?: if let url = URL(string: "https://www.wikipedia.org") { showHeadStart(url, name: "Wikipedia", often: true) }
        case "milestone"?: showMilestone(10_000)
        case "forceField"?: showForceFieldForReview()
        default: break
        }
    }

    /// Testing only (UFOLIO_NOTICE_TEST=forceField): the Force Field panel in a window of its own,
    /// on the popover's own material, so it can be looked at while Ufolio is in the background
    /// (a popover closes as soon as the app isn't in front).
    private func showForceFieldForReview() {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        let host = NSHostingView(rootView: ForceFieldPanel(host: "www.bbc.co.uk", page: PageBlockCount(), onToggle: { _ in }).brandTint())
        host.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(host)
        NSLayoutConstraint.activate([host.topAnchor.constraint(equalTo: effect.topAnchor), host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
                                     host.leadingAnchor.constraint(equalTo: effect.leadingAnchor), host.trailingAnchor.constraint(equalTo: effect.trailingAnchor)])
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "Force Field (review)"
        panel.hidesOnDeactivate = false   // a panel hides while its app is in the background
        panel.contentView = effect
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.orderFront(nil)
        reviewPanel = panel
    }

    /// The site each tab was last told about: moving between pages of one site says nothing more, coming back to it
    /// from another site says it again.
    private var headStartAnnounced: [TabID: String] = [:]

    /// A page Head Start loaded ahead (the start page's pick, a Favourite or suggestion you rested on) was just opened.
    private func announceHeadStart(_ url: URL) {
        guard let id = tabs.selectedID else { return }
        noteHeadStartVisit(url, tab: id, ahead: true)
    }

    /// You arrived at a site, by any route (typed, a link, a Favourite, the start page, Back): if it's one Head Start
    /// has learned you visit often (and keeps loaded ahead), or the page came from Head Start, its notice says so.
    /// Every visit, unless you've muted that site or turned the notices off. It was said only for a page opened from
    /// Head Start's own preload, fully loaded, at most every ten minutes: so almost never.
    private func noteHeadStartVisit(_ url: URL, tab id: TabID, ahead: Bool) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let host = TileIcons.host(url)
        let pick = startPagePick.flatMap { PageRules.same(url, $0.url) || TileIcons.host($0.url) == host ? $0 : nil }
        if ahead { startPagePick = nil }
        guard headStartAnnounced[id] != host else { return }
        // Only the tab you're looking at: a restored session or a tab loading behind says nothing.
        guard id == tabs.selectedID, !isPrivate, HeadStart.enabled, Prefs.bool(Prefs.headStartNotices) else { return }
        let often = pick?.frequent ?? HeadStartPicks.learned(url, space: space)
        guard ahead || often else { return }
        headStartAnnounced[id] = host
        guard !HeadStartNotices.isMuted(host) else { return }
        let favourite = space.bookmarks.favourites.first { TileIcons.host($0.url) == host }?.title
        // Made plain as the start page's tiles are: a favourite named from a page's title brought that page's marks
        // that turn text round, and its line breaks, into the notice.
        let name = StartPageModel.named([pick?.title, favourite].compactMap { $0 }.first { !$0.isEmpty } ?? "", or: host)
        showHeadStart(url, name: name, often: often)
    }

    private func showHeadStart(_ url: URL, name: String, often: Bool) {
        let host = TileIcons.host(url)
        notices.show(.headStart(url, name: name, often: often),
                     buttons: [NoticeButton(title: NoticeWords.mute, help: NoticeWords.headStartMuteHelp(host)) { HeadStartNotices.mute(host) },
                               NoticeButton(title: NoticeWords.turnOff, help: NoticeWords.headStartTurnOffHelp) {
                                   UserDefaults.standard.set(false, forKey: Prefs.headStartNotices)
                               }])
    }

    /// A search typed in the address field: the search engine (Private Browsing's in a private window).
    private func searchURL(for query: String) -> URL {
        return isPrivate ? Prefs.privateSearchURL(for: query) : Prefs.searchURL(for: query)
    }

    /// An empty tab shows the start page (made the first time it's needed, filled again when shown).
    func updateStartPage() {
        let tab = tabs.selectedID.flatMap { id in tabs.tabs.first { $0.id == id } }
        let empty = tab != nil && tab?.url == nil && selectedWebView?.url == nil
        if empty, isPrivate {
            container.setOverlay(privateStartPage)
        } else if empty {
            if startPage == nil {
                let model = StartPageModel(space: space)
                model.onOpen = { [weak self] url, newTab in
                    guard let self else { return }
                    if newTab { self.openTab(url, select: Prefs.bool(Prefs.newTabsActive)) } else { self.go(to: url.absoluteString) }
                }
                model.onOpenAll = { [weak self] in self?.openTogether($0) }
                // Resting on a tile loads it ahead, as on the Favourites bar (leaving it keeps the start page's own pick).
                model.onRest = { [weak self] url in
                    guard let self else { return }
                    if let url { self.preloadAhead(url) } else { self.headStart.discardShortLived() }
                }
                startPage = (model, NSHostingView(rootView: StartPageView(model: model, closed: closedTabs).brandTint()))
            }
            if container.overlayShown == false { startPage?.model.reload() }
            startPage?.model.isShown = true
            container.setOverlay(startPage?.view)
            headStartOnStartPage()
        } else {
            // The start page went away without its page loaded ahead being opened (go(to:) takes
            // it, and then this does nothing): let it go now rather than keep it three minutes.
            // Only the start page's kind: a hover's short one is left alone.
            if startPage?.model.isShown == true, headStart.isLongLived { headStart.discard() }
            startPage?.model.isShown = false
            container.setOverlay(reader(for: tabs.selectedID, at: selectedWebView?.url))
        }
        updateOtherStartPage()
    }

    /// Several pages at once (a trip from History): the first here, the rest in tabs behind it, in order.
    private func openTogether(_ urls: [URL]) {
        guard let first = urls.first else { return }
        openBehind(Array(urls.dropFirst()))
        go(to: first.absoluteString)
    }

    /// Pages in tabs behind this one, in the order given: each after the last (with Open New Tabs Next to the Current
    /// One, every tab went in right beside it, so they came out backwards).
    private func openBehind(_ urls: [URL]) {
        var last: TabID?
        for url in urls {
            let after = Prefs.bool(Prefs.newTabsNextToCurrent) ? last : nil
            last = openTab(url, select: false, after: after)
        }
    }

    /// The side of Split View you're not in: a start page too if its tab hasn't been anywhere yet.
    private func updateOtherStartPage() {
        let other = container.shownTabIDs.first { $0 != tabs.selectedID }
        guard let other, let tab = tabs.tabs.first(where: { $0.id == other }),
              tab.url == nil, webView(for: other)?.url == nil else {
            otherStartPage?.model.isShown = false
            if let shownOver = otherStartTab, shownOver != tabs.selectedID { container.setOverlay(nil, forTab: shownOver) }
            // Its Reader stays over it (it went, the menu still saying Hide Reader, when you clicked into this side).
            if let other { container.setOverlay(reader(for: other, at: webView(for: other)?.url), forTab: other) }
            otherStartTab = nil
            return
        }
        otherStartTab = other
        if isPrivate { container.setOverlay(otherPrivateStartPage, forTab: other); return }
        if otherStartPage == nil {
            let model = StartPageModel(space: space)
            otherStartPage = (model, NSHostingView(rootView: StartPageView(model: model, closed: closedTabs).brandTint()))
        }
        guard let page = otherStartPage else { return }
        // A tile there opens in that side's tab (it becomes the one you're in).
        page.model.onOpen = { [weak self] url, newTab in
            guard let self else { return }
            if newTab { self.openTab(url, select: Prefs.bool(Prefs.newTabsActive)); return }
            self.select(other)
            self.go(to: url.absoluteString)
        }
        page.model.onOpenAll = { [weak self] urls in
            guard let self else { return }
            self.select(other)
            self.openTogether(urls)
        }
        if container.overlay(forTab: other) !== page.view { page.model.reload() }
        page.model.isShown = true
        container.setOverlay(page.view, forTab: other)
    }

    private func displayAddress(_ url: URL) -> String {
        guard url.scheme != "about" else { return "" }
        // Never the part before an @: "https://www.apple.com@evil.example/" showed as it was, the real site hidden
        // at the end (and a password typed into an address was shown to anyone looking).
        if var c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.user != nil || c.password != nil {
            c.user = nil; c.password = nil
            return c.url?.absoluteString ?? url.absoluteString
        }
        return url.absoluteString
    }

    /// A page's title as Ufolio's own text shows it (the window's name, its boxes, the address suggestions): without the
    /// marks that turn text round ("\u{202E}moc.knab" read as bank.com, and turned round the site named after it too),
    /// and with line breaks and other control characters as spaces. As the sidebar's rows do.
    nonisolated static func plainTitle(_ text: String) -> String {
        let turning: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]
        guard text.unicodeScalars.contains(where: { turning.contains($0.value) || $0.properties.generalCategory == .control }) else { return text }
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !turning.contains(scalar.value) {
            scalars.append(scalar.properties.generalCategory == .control ? " " : scalar)
        }
        return String(scalars)
    }

    // MARK: Address field

    /// `keepTyping`: ⌘L while already typing there keeps what's typed, selected (it put the page's address back over it).
    /// Everywhere else (a new tab, an empty tab chosen) it starts afresh: kept, one tab's half-typed words came with you.
    func focusAddressField(keepTyping: Bool = false) {
        revealChrome()   // Compact Mode: the toolbar comes back while you type
        if !keepTyping || addressField.currentEditor() == nil { window?.makeFirstResponder(addressField) }
        addressField.currentEditor()?.selectAll(nil)
    }

    @objc func addressEntered(_ sender: NSTextField) { go(to: sender.stringValue) }

    func go(to text: String) {
        suggestions.hide()
        guard let url = AddressInput.resolve(text, search: searchURL(for:)) else { return }
        // A mail address typed or pasted (mailto:): it opens in your mail app, as Safari's does. Loaded as a page, it was
        // turned away (pages can't open other apps unasked) and Return did nothing at all.
        if url.scheme?.lowercased() == "mailto" { NSWorkspace.shared.open(url); return }
        if shownGlance != nil { closeGlance() }   // the page opens in the tab: it loaded unseen behind the Glance
        // Head Start already loaded it: it takes the tab's place, carrying the tab's history (so Back still works).
        // Said only when it really was ready: a page still loading ahead is handed over all the same (it's further
        // on than a fresh load), but it isn't announced as ready to go.
        let finished = headStart.holds(url) && headStart.isFinished
        let ready = headStart.take(url, tab: tabs.selectedID, showing: selectedWebView)
        if ready == nil { headStart.discard() }
        if let id = tabs.selectedID, let ready {
            adopt(ready, for: id)
            window?.makeFirstResponder(ready)
            if finished { announceHeadStart(url) }
        } else if let id = tabs.selectedID, let webView = webView(for: id, going: url) {
            userLoad(webView, url)
            window?.makeFirstResponder(webView)
        } else {
            openTab(url, select: true)
        }
    }

    /// Head Start: `url` loads out of sight, behind the selected tab's history, ready to take its place.
    func preloadAhead(_ url: URL, lifetime: TimeInterval = 30) {
        let tab = tabs.selectedID.flatMap { id in selectedWebView.map { (id: id, view: $0) } }
        headStart.preload(url, size: container.bounds.size, lifetime: lifetime, from: tab)
    }

    /// Puts a page loaded ahead in a tab's place, as if it had loaded there.
    private func adopt(_ webView: WKWebView, for id: TabID) {
        observations[id] = nil; audioWatchers[id] = nil
        // What Find found was the page it replaces: its count stayed up over this one.
        if isFinding, id == tabs.selectedID { findBar?.forgetFound() }
        // The page it replaces goes, and so does all that was kept about it (a later page at the
        // same address mustn't inherit its silenced dialogs or error state).
        if let old = container.webView(for: id) {
            // A picker waiting for the old page's reload: that page is gone (left, a later page given its identity started
            // a picker unasked).
            if pickWhenLoaded == ObjectIdentifier(old) { pickWhenLoaded = nil }
            lastCleaned[ObjectIdentifier(old)] = nil; upgrading[ObjectIdentifier(old)] = nil
            historyMoves.remove(ObjectIdentifier(old)); crashedAt[ObjectIdentifier(old)] = nil
            forgetAddresses(old)
            PageError.forget(old); DialogGuard.forget(old); DownloadGate.forget(old); WebsiteColor.forget(old)
            PageTranslator.forget(old)   // its "Show Original Page" isn't the new page's
        }
        // Nothing of the old page's carries over: its camera question, Force Field lowered for its visit, its count.
        denyPendingPermissions(tab: id)
        loweredVisits.raise(id)
        blockCounts[id]?.reset()
        pendingScroll[id] = nil
        // Its picture, if one was over the page it replaces: never let go, as its timers were waiting on that page.
        if underStandIn.removeValue(forKey: id) != nil { container.dropStandIn(for: id) }
        container.replace(id, with: webView)
        attach(webView, for: id)
        // It arrived while out of sight, so what a page's arrival does happens now: History, the site's zoom, things
        // you've hidden there, the Privacy Report. (It used to be skipped: such visits never reached History.)
        if !webView.isLoading || webView.backForwardList.currentItem?.url == webView.url { pageArrived(webView) }
        // It finished under Head Start's own eye, so the window never sampled its colour (Show website colour).
        if !webView.isLoading {
            WebsiteColor.sample(webView) { [weak self, weak webView] in
                if let self, let webView, self.selectedWebView === webView { self.paintWebsiteColor() }
            }
        }
        pageChanged(id, webView, titleChanged: true)   // loaded ahead: its title is its own
        if !isPrivate, let url = webView.url, let title = webView.title, !title.isEmpty { space.history.updateTitle(url, title: title) }
        // Force Field's panel is for this page now. It had arrived before it was put here, so didCommit never said so, and
        // the panel's switches (and Shred Site) still acted on the last site.
        if madeForceFieldCard?.isOpen == true, id == tabs.selectedID { prepareForceField() }
        refreshChrome()
    }

    /// The settings the window's own layout is built from (see the settings catch-up in init).
    private static func layoutSignature() -> String {
        let d = UserDefaults.standard
        return [Prefs.tabLayout, Prefs.compactMode, Prefs.alwaysShowTabBar, Prefs.showBookmarkBar, Prefs.profilesEnabled]
            .map { "\(d.object(forKey: $0) ?? "-")" }.joined(separator: "|")
            + "|\(d.double(forKey: Prefs.sideTabsWidth))|\(d.data(forKey: Profiles.key)?.base64EncodedString() ?? "")|\(d.string(forKey: Profiles.key)?.hashValue ?? 0)"
    }
    private var layoutSettings: String?

    /// Settings that apply to open pages too (Privacy & Security, Advanced), applied only when one of them changed (any
    /// setting written anywhere calls this, and going through hundreds of tabs each time would stutter).
    func applyPagePreferences() {
        // Show full website address, from Settings or Sync: open windows kept the old address until the page or tab changed.
        let full = Prefs.bool(Prefs.showFullAddress)
        if let shown = shownFullAddress, shown != full { refreshChrome() }
        shownFullAddress = full
        let signature = [Prefs.fraudWarning, Prefs.tabHighlightsLinks, Prefs.blockPopups, Prefs.developerFeatures, Prefs.showWebsiteColor]
            .map { Prefs.bool($0) ? "1" : "0" }.joined() + "\(Prefs.double(Prefs.minimumFontSize))|\(Prefs.double(Prefs.defaultZoom))" + PerformanceMode.current.rawValue
        guard signature != pagePrefsSignature else { return }
        let first = pagePrefsSignature.isEmpty
        pagePrefsSignature = signature
        if first { return }   // pages made from now on already have them
        let inspectable = Prefs.bool(Prefs.developerFeatures)
        for webView in container.webViews.values {
            WebViewFactory.apply(webView.configuration.preferences)
            if webView.isInspectable != inspectable { webView.isInspectable = inspectable }
            applySiteZoom(webView)   // Settings' page zoom: pages already open kept the old one until they next loaded
        }
        if let webView = selectedWebView { WebsiteColor.sample(webView) { [weak self] in self?.paintWebsiteColor() } }
        paintWebsiteColor()
    }

    /// You switched away from a tab: its video floats (Picture in Picture), or its sound and
    /// video pause, as Settings say.
    private func leftTab(_ id: TabID, _ webView: WKWebView) {
        let pause = Prefs.bool(Prefs.pauseBackgroundMedia) || PerformanceMode.current.pausesBackgroundMedia
        let pauseNow = { [weak webView] in if pause { webView?.pauseAllMediaPlayback(completionHandler: nil) } }
        // Pausing waits for the Picture in Picture check: a paused video would float frozen.
        if Self.autoPiP(webView) { floatIfPlaying(id, webView, onlyIfAway: true, otherwise: pauseNow) } else { pauseNow() }
    }

    /// Settings › Appearance, unless PushQuick has switched it off (everywhere or on this site).
    static func autoPiP(_ webView: WKWebView) -> Bool {
        Prefs.bool(Prefs.autoPictureInPicture) && Live.isOn("autoPiP", host: webView.url?.host)
    }

    /// `onlyIfAway`: you'd left the tab; if you're back on it by the time the check answers,
    /// nothing floats or pauses.
    func floatIfPlaying(_ id: TabID, _ webView: WKWebView, onlyIfAway: Bool = false, otherwise: @escaping @MainActor () -> Void = {}) {
        guard WebKitExtras.canPictureInPicture(webView), !WebKitExtras.isPictureInPictureActive(webView) else {
            if !WebKitExtras.isPictureInPictureActive(webView) { otherwise() }
            return
        }
        // A video you're watching: with its sound on, and more than a moment long. A muted, looping background video
        // (the moving banners many sites have) floated out as you switched tabs.
        let playing = "return Array.from(document.querySelectorAll('video')).some(v => !v.paused && !v.ended && v.readyState > 2 && v.offsetWidth > 150 && !v.muted && v.volume > 0 && !(v.loop && !v.controls) && (!(v.duration < 15)));"
        webView.callAsyncJavaScript(playing, arguments: [:], in: nil, in: .defaultClient) { [weak self, weak webView] result in
            MainActor.assumeIsolated {
                // Closed (or its page let go) while the page answered: no video floats out of a tab that's gone.
                guard let self, let webView, self.webView(for: id) === webView else { return }
                if onlyIfAway && self.tabs.isOnScreen(id) { return }
                guard case .success(let value) = result, (value as? Bool) == true else { otherwise(); return }
                WebKitExtras.togglePictureInPicture(webView)
                self.floatingTab = id
            }
        }
    }

    /// A floating video closed with its own window's button: its tab is an ordinary tab again
    /// (otherwise it was never put to sleep).
    private func clearEndedFloat() {
        guard let id = floatingTab else { return }
        if !(container.webView(for: id).map(WebKitExtras.isPictureInPictureActive) ?? false) { floatingTab = nil }
    }

    /// Ufolio left (another app in front, or the window minimised): the video in front floats.
    func appLeft() {
        guard Prefs.bool(Prefs.autoPictureInPictureAway), let id = tabs.selectedID, let webView = selectedWebView,
              Self.autoPiP(webView) else { return }
        floatIfPlaying(id, webView)
    }

    /// Back in Ufolio: the floating video returns to its tab, if that tab is in front.
    func appReturned() {
        guard let id = floatingTab, id == tabs.selectedID, let webView = selectedWebView else { return }
        floatingTab = nil
        if WebKitExtras.isPictureInPictureActive(webView) { WebKitExtras.togglePictureInPicture(webView) }
    }

    // MARK: Window

    /// Lets go of the web views of tabs nobody has looked at for a while (Settings › Memory Saver
    /// and its minutes, as in Ufolio2). The tab keeps its place, title and scroll position.
    func sleepIdleTabs() {
        clearEndedFloat()
        closeUnseenTabs()
        let minutes = PerformanceMode.current.sleepAfter(minutes: UserDefaults.standard.double(forKey: Prefs.tabSleepMinutes))
        let idle = TabSleepPolicy.idleAfter(minutes: minutes)
        // Tabs about to sleep fully this tick are left out of Light Sleep: freeing a page's memory
        // just before it's let go anyway only wakes it for nothing (when Light Sleep's time is at
        // or past your sleep time). Your recent tabs, which never sleep, still get Light Sleep.
        let sleepingNow = idle.map { Set(tabs.suspendCandidates(now: Date(), keepRecent: TabSleepPolicy.keepRecent, idleAfter: $0)
            .filter { !declinedSleep($0) }) } ?? []
        lightSleepIdleTabs(skipping: sleepingNow)
        guard let idle else { return }
        sleepTabs(keepRecent: TabSleepPolicy.keepRecent, idleAfter: idle)
    }

    /// Light Sleep (see LightSleep), checked each minute with tab sleeping.
    /// `after`: sooner than the Performance mode's time, when memory is short.
    func lightSleepIdleTabs(skipping sleepingNow: Set<TabID> = [], after: TimeInterval = PerformanceMode.current.lightSleepAfter) {
        guard Prefs.bool(Prefs.freeMemoryAutomatically) else { return }
        let now = Date()
        let candidates: [LightSleep.Tab<TabID>] = tabs.tabs.compactMap { tab in
            guard !tab.isSuspended, let webView = container.webView(for: tab.id) else { return nil }
            return .init(id: tab.id, idle: now.timeIntervalSince(tab.lastSelected), pid: WebKitExtras.processID(webView), busy: isBusy(tab, webView),
                         releasedThisSpell: lightSlept[tab.id].map { $0 > tab.lastSelected } ?? false)
        }
        lightSlept = lightSlept.filter { id, _ in tabs.index(of: id) != nil }   // closed tabs forgotten
        // A page process can be shared with a tab in another window (a popup and its opener), so
        // the busy ones there count too: pausing it would pause what you're using over there.
        let elsewhere = (AppDelegate.shared?.allWindows ?? []).filter { $0 !== self }
        let alsoBusy = elsewhere.reduce(into: Set<Int32>()) { $0.formUnion($1.busyProcessIDs()) }
        for id in LightSleep.due(candidates, after: min(after, PerformanceMode.current.lightSleepAfter), alsoBusy: alsoBusy)
            where !sleepingNow.contains(id) {   // still counted above, so a busy one still guards its process
            guard let webView = container.webView(for: id) else { continue }
            lightSlept[id] = now
            WebKitExtras.releaseMemory(webView)
        }
    }

    /// A tab Light Sleep must leave alone, and whose page process it must not pause: on screen,
    /// floating, loading, using the camera or microphone, playing sound or in Picture in Picture.
    private func isBusy(_ tab: TabState, _ webView: WKWebView) -> Bool {
        tabs.isOnScreen(tab.id) || tab.id == floatingTab || webView.isLoading || tab.capture.isLive
            || WebKitExtras.isPlayingAudio(webView) || WebKitExtras.isPictureInPictureActive(webView)
    }

    /// The page processes of this window's busy tabs (for Light Sleep in other windows).
    func busyProcessIDs() -> Set<Int32> {
        Set(tabs.tabs.compactMap { tab in
            guard !tab.isSuspended, let webView = container.webView(for: tab.id), isBusy(tab, webView) else { return nil }
            return WebKitExtras.processID(webView)
        })
    }

    /// Busy-page watch (see BusyPageWatch): this window's background tabs with a page running,
    /// other than the ones Light Sleep leaves alone (loading, playing sound, in Picture in Picture,
    /// using the camera or microphone, floating).
    func backgroundPages() -> [(id: TabID, pid: pid_t, url: URL?)] {
        tabs.tabs.compactMap { tab in
            guard !tab.isSuspended, let webView = container.webView(for: tab.id), !isBusy(tab, webView) else { return nil }
            return (tab.id, WebKitExtras.processID(webView), webView.url ?? tab.url)
        }
    }

    /// A background tab keeps its page busy: the notice, with a way to put the tab to sleep (as
    /// Memory Saver would, so unsent typing keeps it awake) or to hear no more about it.
    func warnBusyPage(_ id: TabID, site: String, ignore: @escaping () -> Void) {
        notices.show(.busyPage(site),
                     buttons: [NoticeButton(title: NoticeWords.sleepTab, prominent: true) { [weak self] in self?.sleepNow([id]) },
                               NoticeButton(title: NoticeWords.ignore, help: NoticeWords.busyPageIgnoreHelp, action: ignore)])
    }

    /// Closed sites' data cleared (see SiteForgottenNotice): told here, with nothing to press.
    func tellSitesForgotten(_ notice: Notice, onDismiss: @escaping () -> Void) {
        notices.show(notice, onDismiss: onDismiss)
    }

    /// Memory Saver over its limit: this window's tabs that may sleep, with their page processes
    /// and how long they've been idle. Never the tab in front, your few most recent tabs, the
    /// floating one, or one playing sound, in Picture in Picture or using the camera or microphone.
    func memorySaverCandidates() -> [(id: TabID, pid: pid_t, idle: TimeInterval)] {
        let now = Date()
        let byID = Dictionary(tabs.tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })   // not a search per tab
        return tabs.suspendCandidates(now: now, keepRecent: 3, idleAfter: 0).compactMap { id in
            guard id != floatingTab, !declinedSleep(id), let webView = container.webView(for: id), let tab = byID[id],
                  !tab.capture.isLive,
                  !WebKitExtras.isPlayingAudio(webView), !WebKitExtras.isPictureInPictureActive(webView) else { return nil }
            return (id, WebKitExtras.processID(webView), now.timeIntervalSince(tab.lastSelected))
        }
    }

    /// Puts these tabs to sleep now, each keeping its place on the page. A tab you've typed into
    /// and not sent (a reply, a form, a search) stays awake, so the words are never lost.
    func sleepNow(_ ids: [TabID]) {
        for id in ids where !declinedSleep(id) {
            guard let webView = container.webView(for: id) else { tabs.markSuspended([id]); continue }
            webView.evaluateJavaScript(Self.sleepCheck, in: nil, in: .defaultClient) { [weak self] result in
                MainActor.assumeIsolated {
                    let answer = (try? result.get()) as? [Any]
                    guard let self, self.tabs.index(of: id) != nil else { return }   // closed meanwhile: nothing kept for it
                    if (answer?.last as? Bool) == true { self.sleepDeclined[id] = Date(); return }   // unsent typing: left awake
                    self.putToSleep(id, scrollY: (answer?.first as? Double) ?? 0)
                }
            }
        }
    }

    /// [scroll position, whether there's typing not yet sent]: a text field changed from what the
    /// page gave it, or the editor you were writing in. Run apart from the page's own scripts.
    private static let sleepCheck = """
        (() => {
          const fields = document.querySelectorAll('textarea, input:not([type=hidden]):not([type=checkbox]):not([type=radio]):not([type=submit]):not([type=button]):not([type=reset]):not([type=range]):not([type=color]):not([type=file])');
          const changed = [...fields].some(f => f.value !== f.defaultValue);
          let a = document.activeElement;
          // Into a site's own components, whose fields the page can't list: a comment half-written in one was lost.
          while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement;
          const typed = !!a && (a.tagName === 'TEXTAREA' || (a.tagName === 'INPUT' && /^(text|search|email|url|tel|number|password)$/.test(a.type)))
            && a.value !== a.defaultValue;
          const writing = typed || (!!a && a.isContentEditable && a.textContent.trim().length > 0);
          return [window.scrollY, changed || writing];
        })()
        """

    /// Settings › Tabs › Automatically close tabs (checked each minute, with tab sleeping).
    /// Tabs playing sound or using the camera or microphone, and the floating tab, are left open.
    private func closeUnseenTabs() {
        guard let after = TabAutoClose.after(Prefs.string(Prefs.autoCloseTabs)) else { return }
        let onCall = Set(tabs.tabs.filter { $0.capture.isLive }.map(\.id))
        let unseen = tabs.unseenTabs(now: Date(), after: after).filter { id in
            id != floatingTab && !(container.webView(for: id).map(WebKitExtras.isPlayingAudio) ?? false)   // music keeps playing
                && !onCall.contains(id)   // and a call stays on
                && !declinedSleep(id)   // nor half-written typing, which sleep keeps awake for the same reason
                && !(container.webView(for: id).map(WebKitExtras.isPictureInPictureActive) ?? false)   // nor a floating video
        }
        closeTabs(unseen.filter { container.webView(for: $0) == nil })
        // An awake one is asked about unsent typing first: with sleep set to Never, or the Mac itself asleep since you
        // left the tab, nothing had asked, and a half-written reply went with it.
        for id in unseen {
            guard let webView = container.webView(for: id) else { continue }
            webView.evaluateJavaScript(Self.sleepCheck, in: nil, in: .defaultClient) { [weak self] result in
                MainActor.assumeIsolated {
                    // No answer (its process ended, or its window closed, while it was asked): left alone, not closed unasked.
                    guard let self, case .success(let value) = result, let answer = value as? [Any],
                          self.tabs.index(of: id) != nil else { return }
                    if (answer.last as? Bool) == true { self.sleepDeclined[id] = Date(); return }
                    // Still unseen: you may have gone to it while its page answered.
                    guard id != self.floatingTab, self.tabs.unseenTabs(now: Date(), after: after).contains(id) else { return }
                    self.closeTabs([id])
                }
            }
        }
    }

    /// The Mac is short of memory: only the last few tabs stay awake (as Ufolio2 did).
    func memoryPressure(critical: Bool) {
        headStart.discard()   // a page loaded ahead is the first thing to go
        container.keepFewerPages()
        standIns.forgetAll()
        guard Prefs.bool(Prefs.freeMemoryAutomatically) else { return }
        let rule = TabSleepPolicy.underPressure(critical: critical)
        // The few left awake give back what they can rebuild (they gave nothing until half an hour had gone by).
        let sleepingNow = Set(tabs.suspendCandidates(now: Date(), keepRecent: rule.keepRecent, idleAfter: rule.idleAfter).filter { !declinedSleep($0) })
        lightSleepIdleTabs(skipping: sleepingNow, after: critical ? 0 : 60)
        sleepTabs(keepRecent: rule.keepRecent, idleAfter: rule.idleAfter)
    }

    /// The tab stayed awake for unsent typing and you haven't been back to it since.
    private func declinedSleep(_ id: TabID) -> Bool {
        guard let declined = sleepDeclined[id] else { return false }
        guard let tab = tabs.tabs.first(where: { $0.id == id }) else { sleepDeclined[id] = nil; return false }
        return declined > tab.lastSelected
    }

    func sleepTabs(keepRecent: Int, idleAfter: TimeInterval) {
        clearEndedFloat()
        sleepNow(tabs.suspendCandidates(now: Date(), keepRecent: keepRecent, idleAfter: idleAfter).filter { id in
            guard id != floatingTab, let webView = container.webView(for: id) else { return id != floatingTab }
            return !WebKitExtras.isPlayingAudio(webView) && !WebKitExtras.isPictureInPictureActive(webView)   // music and video keep playing
        })
    }

    /// Never a tab using the camera or microphone: sleeping it would end the call.
    @discardableResult
    private func putToSleep(_ id: TabID, scrollY: Double) -> Bool {
        guard !tabs.isOnScreen(id), floatingTab != id, container.webView(for: id) != nil,
              tabs.tabs.first(where: { $0.id == id })?.capture.isLive != true else { return false }
        let place = keptPlace(id, scrollY)
        tabs.update(id) { $0.scrollY = place }
        sleptHistory[id] = history(of: id)   // Back and Forward, kept for waking
        tabs.markSuspended([id])
        forgetWebView(id)
        refreshTabUI(id)   // it dims at once, not at the next tab switch
        return true
    }

    /// Drops what this window kept about a tab's page (it closed, or a pinned tab went back to
    /// its pinned page).
    func forgetTab(_ id: TabID) {
        lightSlept[id] = nil; sleepDeclined[id] = nil; pendingScroll[id] = nil; pinnedIconSeen[id] = nil; sleptHistory[id] = nil
        standIns.forget(id); underStandIn[id] = nil
        // A pinned tab closed while its video floated: its page has gone, so nothing floats (it was still taken for the
        // floating tab, kept awake and its video "brought home" when next clicked).
        if floatingTab == id { floatingTab = nil }
        forgetWebView(id)
        blockCounts[id] = nil
    }

    /// Drops what this window kept about a tab's web view, then the web view itself.
    private func forgetWebView(_ id: TabID) {
        denyPendingPermissions(tab: id)   // it closed or went to sleep: the page that asked is gone
        if underStandIn.removeValue(forKey: id) != nil { container.dropStandIn(for: id) }   // its page has gone
        observations[id] = nil; audioWatchers[id] = nil
        loweredVisits.raise(id)   // a new web view for the tab starts with Force Field up
        if let webView = container.webView(for: id) {
            if pickWhenLoaded == ObjectIdentifier(webView) { pickWhenLoaded = nil }
            lastCleaned[ObjectIdentifier(webView)] = nil; upgrading[ObjectIdentifier(webView)] = nil
            historyMoves.remove(ObjectIdentifier(webView)); crashedAt[ObjectIdentifier(webView)] = nil
        }
        pendingRaise[id] = nil
        removeWebView(id)
        updateCapture(id)   // the page is gone, so is its camera: no red mark left behind
        updateAudio(id)   // nor its speaker (a pinned tab closed while playing went on showing it)
    }

    /// Shows or hides the Favourites bar and lines it up with the toolbar: centred under the
    /// address bar, or (tabs down the side) starting under Back and Forward. After the toolbar
    /// has laid itself out for the new size.
    func placeFavourites() {
        let shown = Prefs.bool(Prefs.showBookmarkBar) && !chromeHidden
        if favouritesAccessory.isHidden == shown { favouritesAccessory.isHidden = !shown; refreshCompactBackdrop() }
        guard shown, !favouritesPlacementQueued else { return }
        // Once per pass of the run loop: a resize or sidebar slide calls this every frame.
        favouritesPlacementQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.favouritesPlacementQueued = false
                guard let self, let toolbar = self.window?.toolbar else { return }
                func frame(_ id: NSToolbarItem.Identifier) -> NSRect? {
                    guard let view = toolbar.items.first(where: { $0.itemIdentifier == id })?.view, view.window != nil else { return nil }
                    return view.convert(view.bounds, to: nil)
                }
                // Back and Forward have no view of their own (image items in a group): they sit
                // at the sidebar's edge, so the bar starts there.
                let sidebarEdge = self.sidebar.view.convert(self.sidebar.view.bounds, to: nil).maxX
                let anchor: FavouritesBarModel.Anchor? = self.layout == .side
                    ? .leading(sidebarEdge + 6)
                    : frame(.address).map { .centre($0.midX) }
                if let anchor, anchor != self.favourites.anchor { self.favourites.anchor = anchor }
            }
        }
    }

    private func sidebarResized() {
        container.sidebarShown = layout == .side && !sidebarItem.isCollapsed   // also when dragged shut
        // Only your own drags of the divider (not the widths the window sets while it opens or resizes).
        guard layout == .side, !sidebarItem.isCollapsed, window?.inLiveResize == false,
              NSApp.currentEvent?.type == .leftMouseDragged else { return }
        let width = Double(sidebar.view.frame.width)
        guard width >= 150, abs(width - UserDefaults.standard.double(forKey: Prefs.sideTabsWidth)) >= 1 else { return }
        sidebarWidthSave?.invalidate()
        sidebarWidthSave = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
            UserDefaults.standard.set(width, forKey: Prefs.sideTabsWidth)
        }
    }

    /// Another window or app in front: the Favourites and suggestions under the field go, as Safari's do (they stayed over the page).
    func windowDidResignKey(_ notification: Notification) { madeDropdown?.hide(); suggestions.hide() }

    /// Where the window was before full screen: the session kept the full-screen size, and it came back filling the screen.
    private(set) var frameBeforeFullScreen: String?
    func windowWillEnterFullScreen(_ notification: Notification) { frameBeforeFullScreen = window?.frameDescriptor }

    /// Tabs (nil: the window) whose "Close…?" box is up: ⌘W again put up another, one behind the other.
    var askingToClose = Set<TabID?>()

    /// The size and place new windows open at, and Ufolio's first window when it opens without its last session: the
    /// window you last resized, moved or closed, whichever it was. (Only the first window opened kept it, so after
    /// closing that one, the size you left the others at was forgotten.) Not while full screen, and private windows
    /// keep their own.
    func rememberSize() {
        guard !isSpare, let window, !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
        window.saveFrame(usingName: isPrivate ? "PrivateWindow" : "BrowserWindow")
    }
    func windowDidEndLiveResize(_ notification: Notification) { rememberSize() }
    /// Once the window has come to rest: a drag moves it many times over, and each save was a write to Ufolio's settings
    /// that every window then caught up with.
    func windowDidMove(_ notification: Notification) { rememberWhenStill() }
    /// Zoomed, tiled or sized by a menu (a drag saves as it ends).
    func windowDidResize(_ notification: Notification) { if window?.inLiveResize == false { rememberWhenStill() } }
    private func rememberWhenStill() {
        rememberSoon?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.rememberSize() } }
        rememberSoon = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
    private var rememberSoon: DispatchWorkItem?

    func windowWillClose(_ notification: Notification) {
        // A sheet still up (a download's save panel, when a pop-up closes itself) is answered Cancel: left, what waited
        // on it never heard, and the download hung.
        if let window, let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        if Self.personalInPlace === self { Self.personalInPlace = nil }
        if Self.privateInPlace === self { Self.privateInPlace = nil }
        rememberSoon?.cancel()
        settleWake?.cancel()   // a tab just passed by from the keyboard isn't woken in a window that's gone
        if !isSpare { rememberSize() }
        if !mergedAway, !isSpare { MenuFiller.shared.windowClosed(savedWindow) }   // History › Reopen Last Closed Window
        denyAllPendingPermissions()   // WebKit must hear back about every request, even as the window goes
        // The last window of this private session: windows a private page opened share it.
        if let privateStore, !(AppDelegate.shared?.allWindows ?? []).contains(where: { $0 !== self && $0.websiteData === privateStore }) {
            DownloadCenter.shared.closing(private: privateStore)
            PagePool.letGo()   // nor is a page process of its sites kept
        }   // a private window's list goes with it
        sleepTimer?.invalidate()
        warmTimer?.invalidate()
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        if let powerObserver { NotificationCenter.default.removeObserver(powerObserver) }
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
        compactWatch?.invalidate()
        orbitWatch = nil
        if !isSpare, layout == .side, !sidebarItem.isCollapsed {   // a spare's is the width from when it was made
            UserDefaults.standard.set(Double(sidebar.view.frame.width), forKey: Prefs.sideTabsWidth)
        }
        sidebarWidthSave?.invalidate()
        observations.removeAll(); audioWatchers.removeAll()
        blockCounts.removeAll(); lastCleaned.removeAll(); upgrading.removeAll()
        suggestions.hide()
        madeDropdown?.hide()
        headStart.discard()
        ExtensionEvents.windowClosed(self)   // before its tabs go, so extensions hear of the real ones
        extensionTabs.removeAll()
        for tab in tabs.tabs { removeWebView(tab.id) }
        onClose(self)
        DispatchQueue.main.async { ForgetOnClose.noteChange() }   // a closed window's sites are closed too
    }
}

extension BrowserWindowController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A website linked from an extension's page can't open in a web view made for the extension.
        if Self.isExtensionPage(webView.url), let url = navigationAction.request.url, !Self.isExtensionPage(url) {
            if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { openTab(url, select: true) }
            return nil
        }
        // Settings › Tabs › Open pages in tabs instead of windows (Automatically: a page asking
        // for a small window of its own, like a sign-in pop-up, gets one).
        // The right-click menu's Open Link in New Tab / New Window (BrowserWebView).
        let made: WKWebView?
        let opening = (webView as? BrowserWebView)?.takeMenuOpening()
        if let opening {
            made = opening == .window ? onWindowFromPage(configuration)
                                      : openTabFromPage(configuration: configuration, select: Prefs.bool(Prefs.newTabsActive))
        } else {
            let choice = Prefs.string(Prefs.pagesInTabs)
            let wantsWindow = choice == "never" || (choice == "automatic" && windowFeatures.width != nil)
            made = wantsWindow ? onWindowFromPage(configuration) : openTabFromPage(configuration: configuration)
        }
        // A link you chose from the right-click menu: its address shows while it loads. Any other waits for its page
        // (see shownURL): a page's script clicking a hidden link during your click showed your bank's address and
        // padlock over a tab it then wrote its own sign-in page into, the load to the bank left hanging.
        if let made, opening != nil, let url = navigationAction.request.url {
            // Kept by the window the page went to: written here, a new window's address field stayed empty while it
            // loaded (and the entry was never cleared here).
            let owner = AppDelegate.shared?.allWindows.first { $0.tabID(of: made) != nil } ?? self
            owner.noteAsked(url, for: made)
        }
        return made
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let id = tabID(of: webView) else { return }
        if shownGlance?.tab == id { closeGlance(); return }   // the keyboard goes back to the page under it
        // A sign-in tab a page opened, done: back to the page it came from, not to whichever tab is beside it.
        if tabs.selectedID == id, openedByPage.contains(id), tabs.shownSplit == nil,
           let back = TabHabits.lastUsed(in: reachableTabs, closing: [id]) { select(back) }
        closeTab(id)
    }

    /// A page's process ended (often macOS reclaiming memory): the tab in front reloads; a background
    /// tab goes to sleep instead, so memory pressure doesn't bring every page straight back.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let id = tabID(of: webView), !tabs.isOnScreen(id) else {
            let key = ObjectIdentifier(webView), now = Date()
            // (Not "from the future": with the clock set back, every crash showed the error page rather than reloading.)
            if let last = crashedAt[key], (0..<20).contains(now.timeIntervalSince(last)) { crashedAt[key] = nil; PageError.showCrashed(in: webView); return }
            crashedAt[key] = now
            if let front = tabID(of: webView) { reloadTab(front) } else { webView.reload() }
            return
        }
        // One that can't sleep (its video floating, a call on) reloads, or it would stay blank.
        if !putToSleep(id, scrollY: tabs.tabs.first { $0.id == id }?.scrollY ?? 0) { reloadTab(id) }
    }

    func tabID(of webView: WKWebView) -> TabID? { container.tabID(of: webView) }

    /// Something a page can't show (a zip, a disk image) or a server sends as an attachment: downloaded.
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let attachment = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        let download = attachment || !response.canShowMIMEType
        // The page stays: its own site's Force Field rules go back on (they were switched for the
        // link's site as the link was followed).
        if download, response.isForMainFrame { restoreShields(webView) }
        guard download else {
            if response.isForMainFrame { LinkWarmupHandler.shared.pageAnswered(response.response, in: webView) }
            return decisionHandler(.allow)
        }
        // A frame inside the page (an ad, say) downloading by itself, with no click or key from you just before: refused.
        // Hidden frames were a way to drop files into Downloads unasked.
        if !response.isForMainFrame, ((window as? BrowserWindow)?.sinceInput ?? .infinity) > 5 {
            return decisionHandler(.cancel)
        }
        mayDownload(from: webView) { decisionHandler($0 ? .download : .cancel) }
    }

    /// The same address, but for http taken to https on the way (by Force Field or the site): stopping such a load was
    /// taken for an older one, and the page still showing kept the other site's rules.
    private static func sameLoad(_ a: URL, _ b: URL) -> Bool {
        func rest(_ url: URL) -> Substring { url.absoluteString.drop { $0 != ":" } }
        return a == b || [a, b].allSatisfy { ["http", "https"].contains($0.scheme?.lowercased() ?? "") } && rest(a) == rest(b)
    }

    /// A link followed that never became a page (it failed, or was stopped): the page still
    /// showing gets its own site's Force Field rules back.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // A load cut short by a newer one: the newer one's state stays (it took the new site's Force Field rules, its
        // https fallback and its lowered visit away, the page arriving with the old site's rules).
        let failure = error as NSError
        if failure.code == NSURLErrorCancelled, let failing = failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
           let latest = latestMainRequest[ObjectIdentifier(webView)], !Self.sameLoad(failing, latest) { return }
        if pickWhenLoaded == ObjectIdentifier(webView) { pickWhenLoaded = nil }   // never popping up on some later load
        provisional.remove(ObjectIdentifier(webView))
        if let id = tabID(of: webView) { uncover(id, webView) }   // the error page shows, not the old picture
        askedURLs[ObjectIdentifier(webView)] = nil
        restoreShields(webView)
        let wasHistoryMove = historyMoves.remove(ObjectIdentifier(webView)) != nil
        if fallBackToHTTP(webView, after: error) { return }
        // Back or Forward that couldn't load (offline, say): the page you were on stays, and so
        // does the history. An error page here would be a new entry, wiping out Forward.
        // (A sleeping tab waking is a history move too, with no page to stay on: it gets the error page.)
        if wasHistoryMove, arrived.contains(ObjectIdentifier(webView)), (error as NSError).code != NSURLErrorCancelled {
            NSSound.beep()
            return
        }
        PageError.show(error, in: webView)   // rather than a blank page with nothing to say why
        if failure.domain == "WebKitErrorDomain" { emptyIfNothingCame(webView) }   // it became a download
    }

    /// A new tab whose only address never became a page (it was a download, or you turned back at a warning): the start
    /// page again, not a blank page with an empty address field.
    private func emptyIfNothingCame(_ webView: WKWebView) {
        DispatchQueue.main.async { [weak self, weak webView] in   // once WebKit has let go of the address
            MainActor.assumeIsolated {
                guard let self, let webView, let id = self.tabID(of: webView), !webView.isLoading, webView.url == nil,
                      webView.backForwardList.currentItem == nil, self.pendingWarnings[id] == nil,
                      let tab = self.tab(id), tab.url != nil, tab.pinnedPage == nil, self.tabs.glance?.tab != id else { return }
                self.tabs.update(id) { $0.url = nil; $0.title = "" }
                self.refreshTabUI(id)
                if self.tabs.isOnScreen(id) { self.refreshChrome() }
                // Typing goes to the address field, as on any empty tab: it went to the blank page hidden under the start page.
                if self.tabs.selectedID == id, self.window?.firstResponder === webView { self.focusAddressField() }
            }
        }
    }

    /// An upgraded page whose secure version won't open: the plain one, as Safari does, once you've
    /// said so if you're warned before HTTP (Settings › Privacy). True when it's handled.
    private func fallBackToHTTP(_ webView: WKWebView, after error: any Error) -> Bool {
        guard let plain = upgrading.removeValue(forKey: ObjectIdentifier(webView)), let host = plain.host else { return false }
        let nsError = error as NSError
        let failing = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        // Never for a certificate that's wrong: that's what someone between you and the site shows, and falling back to
        // plain http handed them the page (and every later visit, as the site was then let through over http).
        let noSecureSite: Set<Int> = [NSURLErrorCannotConnectToHost, NSURLErrorSecureConnectionFailed, NSURLErrorNetworkConnectionLost,
                                      NSURLErrorTimedOut]
        guard nsError.domain == NSURLErrorDomain, noSecureSite.contains(nsError.code),
              failing == nil || (failing?.scheme == "https" && failing?.host?.lowercased() == host.lowercased()) else { return false }
        let site = Domains.site(host)
        if Prefs.bool(Prefs.warnHTTP), !allowedThisRun.contains(site) {
            PageError.show(error, in: webView)   // behind the question, so Go Back never leaves a blank tab
            warn(webView, url: plain, site: site, title: Live.text("warning.http.title", "This website isn’t secure"),
                 detail: Live.text("warning.http.detail", "\(host) doesn’t use an encrypted connection, so others on your network could see or change what you send it.", ["site": host]),
                 remember: { [isPrivate] in ContentBlocker.shared.allowPlainHTTP(host, privately: isPrivate) })
        } else {
            ContentBlocker.shared.allowPlainHTTP(host, privately: isPrivate)   // first, or the plain load is upgraded again
            loadInstead(webView, plain)
        }
        return true
    }

    /// Hosts Force Field's https upgrade leaves on plain http (BuiltInRules' httpsUpgrade): IP addresses, one-word names
    /// and home-network names.
    private static func leftOnHTTP(_ host: String) -> Bool {
        let name = host.lowercased()
        return !name.contains(".") || name.contains(":") || name.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }
            || ["localhost", "local", "test", "lan", "home", "home.arpa", "internal"].contains { name == $0 || name.hasSuffix("." + $0) }
    }

    private func restoreShields(_ webView: WKWebView) {
        // The page that stays, not the download's address (still provisional here): a file from a CDN put the CDN's
        // rules on the page and raised a lowered visit for good.
        ContentBlocker.shared.update(webView.configuration.userContentController, forHost: committedURL(webView)?.host)
        lowerAgainIfStayed(webView)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        DownloadCenter.shared.adopt(download)
        closeIfOnlyADownload(webView)   // a new tab opened only for it (target=_blank download) was left blank
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        DownloadCenter.shared.adopt(download)
        closeIfOnlyADownload(webView)
    }

    /// Opens a link meant for another app once you say so (the app's name and the site asking are shown).
    private func offerOtherApp(_ url: URL, from webView: WKWebView, frame: WKFrameInfo) {
        // Only from the page you're looking at, just after you clicked or typed: a script's a.click() or form.submit()
        // in a loop (or in a background tab) asked again and again.
        guard let id = tabID(of: webView), container.shownTabIDs.contains(id) || shownGlance?.tab == id, window?.isKeyWindow == true,
              ((window as? BrowserWindow)?.sinceInput ?? .infinity) < 2 else { return }
        // Nor while a box is up or waiting: these are Ufolio's own boxes, not sheets, so one click let a script's
        // a.click() loop queue box after box.
        guard let window, let app = NSWorkspace.shared.urlForApplication(toOpen: url), window.attachedSheet == nil,
              !UfolioAlert.isShowing(over: window) else { return }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        let alert = UfolioAlert()
        alert.messageText = "Open “\(name)”?"
        // Who really asked: a frame inside the page (an ad, say) was named as the page you're on.
        let page = committedURL(webView)?.host ?? "This page"   // the one on screen, not one it's on its way to
        let asker = frame.isMainFrame ? page : frame.securityOrigin.host.isEmpty ? "Something on \(page)" : frame.securityOrigin.host
        alert.informativeText = "\(asker) wants to open \(name)."
        alert.icon = NSWorkspace.shared.icon(forFile: app.path)
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        DialogGuard.track(alert, for: webView)   // taken down with its tab, answered Cancel
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                DialogGuard.untrack(alert, for: webView)
                if response == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
            }
        }
    }

    /// A download link that opened a new tab leaves nothing to see in it: the tab goes once the
    /// download has started, as in Safari.
    private func closeIfOnlyADownload(_ webView: WKWebView) {
        guard webView.backForwardList.currentItem == nil, let id = tabID(of: webView),
              openedByPage.contains(id) || tabs.glance?.tab == id, tabs.tabs.count > 1 else { emptyIfNothingCame(webView); return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // A Glance has the keyboard, which goes back to the page under it.
            if self.tabs.glance?.tab == id { self.closeGlance(remembering: false) }
            else { self.closeTabs([id], remembering: false) }   // Reopen Closed Tab downloaded it again
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        if mainFrame, action.targetFrame != nil, Self.isExtensionPage(webView.url), let url = action.request.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let id = tabID(of: webView) {
            decisionHandler(.cancel, preferences)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { if let self, let fresh = self.webView(for: id, going: url) { self.userLoad(fresh, url) } }
            }
            return
        }
        if mainFrame {
            if action.navigationType == .backForward || action.navigationType == .reload, let url = action.request.url {
                askedURLs[ObjectIdentifier(webView)] = url
            }
            if action.navigationType == .backForward { historyMoves.insert(ObjectIdentifier(webView)) }
            else { historyMoves.remove(ObjectIdentifier(webView)) }
        }
        // A link for another app (mailto:, facetime:, zoommtg:…): WebKit can't open it, and it did nothing. Asked
        // first, as Safari does, and only for a link you clicked (a page can't launch apps by itself).
        if let url = action.request.url, let scheme = url.scheme?.lowercased(),
           // Nor an extension's own pages (its Options, or a tab it opens): they were stopped, and offered to "another app".
           !["http", "https", "about", "blob", "data", "file", "javascript", "webkit-extension"].contains(scheme) {
            decisionHandler(.cancel, preferences)
            // A script's `location = "zoommtg:…"` (or a redirect) straight after your click too: a meeting's Launch button
            // did nothing. offerOtherApp still asks only for the page in front, just after a click or key of yours.
            if [.linkActivated, .formSubmitted, .other].contains(action.navigationType) { offerOtherApp(url, from: webView, frame: action.sourceFrame) }
            return
        }
        // <a download> and the like.
        if action.shouldPerformDownload {
            // As a response that becomes a download: a frame in the page (an ad) downloading with no click or key from
            // you just before is refused. This way (a download link it clicks itself) it got through.
            if action.targetFrame?.isMainFrame == false || action.sourceFrame.isMainFrame == false,
               ((window as? BrowserWindow)?.sinceInput ?? .infinity) > 5 {
                decisionHandler(.cancel, preferences); return
            }
            mayDownload(from: webView) { decisionHandler($0 ? .download : .cancel, preferences) }
            return
        }
        // Middle-click on a link: a new tab behind, as in every browser (WebKit leaves it to the app, and it opened
        // in this tab, over the page you were on).
        // (WebKit numbers the buttons 1, 2 and 4, the middle one 4; the right one, 2, never follows a link.)
        if action.navigationType == .linkActivated, action.buttonNumber == 2 || action.buttonNumber == 4, let url = action.request.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""), takeClickForNewTab() {
            decisionHandler(.cancel, preferences)
            openTab(url, select: action.modifierFlags.contains(.shift) != Prefs.bool(Prefs.newTabsActive))
            return
        }
        // ⌘-click: a new tab (⇧ makes it the one in front; ⌥ a new window), as Safari.
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command),
           Prefs.bool(Prefs.commandClickTabs), let url = action.request.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),   // never data:, file: or javascript: as a page of its own
           takeClickForNewTab() {
            decisionHandler(.cancel, preferences)
            let front = action.modifierFlags.contains(.shift) != Prefs.bool(Prefs.newTabsActive)
            if action.modifierFlags.contains(.option) { onNewWindow(url, front) } else { openTab(url, select: front) }
            return
        }
        // ⌥-click: its page floats over this one (Glance). Not from a page floating already: there the link just opens.
        if action.navigationType == .linkActivated, action.modifierFlags.intersection([.option, .command, .shift, .control]) == .option,
           Prefs.bool(Prefs.optionClickGlances), let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           let id = tabID(of: webView), tabs.isOnScreen(id), tabs.glance?.tab != id, takeClickForNewTab() {
            decisionHandler(.cancel, preferences)
            openGlance(url, over: id)
            return
        }
        // Not for a link opening a new tab (no target frame: WebKit asks this tab first). Cleaning or warning here loaded
        // the page in THIS tab, over the one you were reading; the new tab does its own, as it opens.
        if mainFrame, action.targetFrame != nil, let url = action.request.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            // Skip tracking redirects and AMP copies, straight to the real page.
            if action.navigationType != .backForward, let real = CleanLinks.skipRedirect(url) {
                askedInstead(webView, url, real); decisionHandler(.cancel, preferences); loadInstead(webView, real); return
            }
            // The same page without tracking tags (not twice in a row: a server sending you back would loop).
            let previous = lastCleaned[ObjectIdentifier(webView)]
            // Never on Back, Forward or Reload: loading the clean copy would be a new history entry,
            // dropping Forward and making Back bounce you forward again.
            if CleanLinks.isEnabled, action.navigationType != .backForward, action.navigationType != .reload,
               action.request.httpMethod ?? "GET" == "GET", let clean = CleanLinks.cleaned(url),
               // (Within 10 seconds and not "from the future": with the clock set back, the link went uncleaned until it caught up.)
               !(previous.map { $0.url == clean && (0..<10).contains(Date().timeIntervalSince($0.at)) } ?? false) {
                lastCleaned[ObjectIdentifier(webView)] = (clean, Date())
                askedInstead(webView, url, clean); decisionHandler(.cancel, preferences); loadInstead(webView, clean); return
            }
            let site = url.host.map(Domains.site) ?? ""
            if action.navigationType != .backForward, !allowedThisRun.contains(site), let host = url.host,
               let match = Lookalike.check(host: host, isPrivate: isPrivate) {
                decisionHandler(.cancel, preferences)
                warn(webView, url: url, site: site,
                     title: Live.text("warning.lookalike.title", "This might not be \(match.real)", ["real": match.real]),
                     detail: Live.text("warning.lookalike.detail", "\(match.visited) looks like \(match.real), a site often copied to steal passwords. Check the address before you sign in or pay.",
                                       ["visited": match.visited, "real": match.real]),
                     // From a private window, only until its windows close: never written down.
                     remember: { [isPrivate] in Lookalike.allow(site, remember: !isPrivate) }, request: action.request)
                return
            }
            // Upgraded to https by Force Field: if the secure page won't open, fallBackToHTTP offers
            // the plain one (and warns first then, rather than here).
            let local = AddressInput.isLocal(url.host ?? "")
            // Only what Force Field's rule really takes to https: a server at a public IP address (or a .test site) was
            // counted as upgraded, so it opened over plain http unwarned, even with Warn before HTTP on.
            let upgraded = Prefs.bool(Prefs.httpsUpgrade) && !ContentBlocker.shared.allowsPlainHTTP(url.host, privately: isPrivate) && !local
                && !Self.leftOnHTTP(url.host ?? "")
            if scheme == "http", upgraded { upgrading[ObjectIdentifier(webView)] = url } else { upgrading[ObjectIdentifier(webView)] = nil }
            if scheme == "http", !upgraded, !local, Prefs.bool(Prefs.warnHTTP), !allowedThisRun.contains(site) {
                decisionHandler(.cancel, preferences)
                let host = url.host ?? site
                warn(webView, url: url, site: site, title: Live.text("warning.http.title", "This website isn’t secure"),
                     detail: Live.text("warning.http.detail", "\(host) doesn’t use an encrypted connection, so others on your network could see or change what you send it.", ["site": host]),
                     remember: nil, request: action.request)
                return
            }
        }
        // Not for a link opening a new tab or window (no target frame): this tab stays where it is,
        // and it was un-lowered (and set up for the new page's site) while still on its own.
        if mainFrame, action.targetFrame != nil {
            raiseVisitIfLeaving(webView, for: action.request.url?.host)   // lowered for this visit: back up off the site
            // Per-site shields must be in place before the page starts loading.
            ContentBlocker.shared.update(webView.configuration.userContentController, forHost: action.request.url?.host)
        }
        // Script blocking: the site's Force Field setting (Block all turns JavaScript off for it).
        let scriptHost = mainFrame ? action.request.url?.host : webView.url?.host
        let siteOn = !(scriptHost.map { ContentBlocker.shared.isShieldsDown($0, privately: isPrivate) } ?? false)
            && !ContentBlocker.shared.isLowered(webView.configuration.userContentController)
        let scriptsBlocked = siteOn && ShieldSettings.shared.effective(for: scriptHost, privately: isPrivate).scripts == .blockAll
        preferences.allowsContentJavaScript = Prefs.bool(Prefs.javaScript) && !scriptsBlocked
        if mainFrame, action.targetFrame != nil, let url = action.request.url { latestMainRequest[ObjectIdentifier(webView)] = url }
        decisionHandler(.allow, preferences)
    }

    /// A middle-click or ⌘-click opens a new tab only straight after a real click or key in this window, one tab for each:
    /// a page's script can send the same clicks (`new MouseEvent("click", { metaKey: true })`), and it opened as many
    /// tabs and windows as it liked, by itself, past the pop-up blocker. Otherwise the link opens as a plain click would.
    private func takeClickForNewTab() -> Bool {
        guard let browser = window as? BrowserWindow, browser.sinceInput < 2,
              browser.lastInput != clickUsedForNewTab else { return false }
        let input = browser.lastInput
        clickUsedForNewTab = input
        return true
    }

    /// Stops a page and asks first (a look-alike site, or a plain HTTP connection).
    private func warn(_ webView: WKWebView, url: URL, site: String, title: String, detail: String, remember: (() -> Void)?,
                      request: URLRequest? = nil) {
        guard let window else { return }
        // A tab you're not looking at: asked when you go to it, never over the page you're reading.
        if let id = tabID(of: webView), !container.shownTabIDs.contains(id), shownGlance?.tab != id {
            pendingWarnings[id] = { [weak self, weak webView] in
                guard let self, let webView else { return }
                self.warn(webView, url: url, site: site, title: title, detail: detail, remember: remember, request: request)
            }
            return
        }
        let key = ObjectIdentifier(webView)
        if warning.contains(key) { return }
        // Turned back from this site, and you've done nothing since: the page is asking again by itself.
        // (Not an address you asked for: picked again from a menu, whose clicks the window never sees, it did nothing.)
        if askedURLs[key] != url, let last = turnedBack[key], last.site == site, last.input == (window as? BrowserWindow)?.lastInput { return }
        warning.insert(key)
        let alert = UfolioAlert()
        alert.alertStyle = .warning
        alert.symbol = "exclamationmark.shield.fill"
        alert.subtitle = site.isEmpty ? nil : site
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: Live.text("warning.goBack", "Go Back"))
        alert.addButton(withTitle: Live.text("warning.visit", "Visit Website"))
        alert.escapeGoesAhead = true   // Esc is Go Back too: it visited the site
        // Taken down with its tab, as a page's own boxes are: it stayed up over the next tab, warning of a site no
        // longer there. (Taken down, it answers with its last button, Visit Website: never acted on for a closed tab.)
        DialogGuard.track(alert, for: webView)
        alert.beginSheetModal(for: window) { [weak self, weak webView] answer in
            MainActor.assumeIsolated {
                guard let self, let webView else { return }
                DialogGuard.untrack(alert, for: webView)
                self.warning.remove(key)
                guard self.tabID(of: webView) != nil else { return }
                guard answer == .alertSecondButtonReturn else {
                    if let browser = self.window as? BrowserWindow { self.turnedBack[key] = (site, browser.lastInput) }
                    // Go Back: off the error page behind the question, to the page before.
                    if PageError.isShowing(webView), webView.canGoBack { webView.goBack() }
                    self.askedURLs[key] = nil   // turned down: the page asking for it now isn't you
                    self.emptyIfNothingCame(webView)
                    return
                }
                self.allowedThisRun.insert(site)
                remember?()
                self.loadInstead(webView, url, as: request)
            }
        }
    }

    /// A page arrived: it goes in History, its title following once the page has one (the title
    /// here is still the last page's).
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        denyPendingPermissions(in: webView)   // the page that asked has gone
        upgrading[ObjectIdentifier(webView)] = nil   // the secure page opened
        provisional.remove(ObjectIdentifier(webView))
        committedURLs[ObjectIdentifier(webView)] = webView.url
        askedURLs[ObjectIdentifier(webView)] = nil
        if let id = tabID(of: webView) { blockCounts[id]?.reset() }
        uncoverWhenDrawn(webView)
        pageArrived(webView)
        // A woken tab goes back to its place once it has loaded (didFinish), unless you've moved in it by then: on a slow
        // page you'd begun to read, it threw you back to the old place.
        // (Not while its picture is still up: you scroll that, and it's the picture's place the page is to go to.)
        if let id = tabID(of: webView), pendingScroll[id] != nil, underStandIn[id] != ObjectIdentifier(webView) {
            webView.evaluateJavaScript(Self.noteMoves, in: nil, in: .defaultClient) { _ in }
        }
        // The address was held back while it loaded, and WebKit doesn't say it again: a PDF or text file, with no title to
        // tell us either, left the last address (or none) in the field, and a tab that slept with none was lost.
        if let id = tabID(of: webView) { pageChanged(id, webView) }
        // A warning waiting for you to come to this tab was about a page it has since gone past (but for the error page
        // that waits behind one).
        if let id = tabID(of: webView), !PageError.isShowing(webView) { pendingWarnings[id] = nil }
        // Glance's header names the page now in it, even one with no title to tell us (it kept the last site's name and padlock).
        if let id = tabID(of: webView), tabs.glance?.tab == id {
            tabs.update(id) { $0.url = webView.url }
            updateGlanceTitle()
        }
        // The card out over a tab that's gone to another site: it shows (and its switches act on) the new one.
        if madeForceFieldCard?.isOpen == true, webView === selectedWebView { prepareForceField() }
    }

    /// Notes you scrolling the page, by wheel or key, or typing in it (see didCommit), in Ufolio's own script world. Not a
    /// click or a key like Shift: accepting a cookie banner while the page loaded lost the tab its place.
    private static let noteMoves = """
        ['wheel', 'keydown'].forEach(type => addEventListener(type, e => {
          if (!e.isTrusted || e.metaKey) return;
          const t = e.composedPath()[0];
          const typing = type === 'keydown' && !!t && (t.isContentEditable || ['INPUT', 'TEXTAREA', 'SELECT'].includes(t.tagName));
          if (type === 'wheel' || typing || [' ', 'PageUp', 'PageDown', 'Home', 'End', 'ArrowUp', 'ArrowDown'].includes(e.key)) window.__ufolioMoved = true;
        }, { capture: true, passive: true })); true
        """

    /// A page is in the tab: as it commits, or as Head Start hands over one it loaded ahead.
    private func pageArrived(_ webView: WKWebView) {
        arrived.insert(ObjectIdentifier(webView))   // Head Start's too: Back while offline put an error page over it, losing Forward
        raiseVisitIfLeaving(webView, for: webView.url?.host)   // in case a page arrived from another site unasked
        if let id = tabID(of: webView) { pendingRaise[id] = nil }   // it left: raised for good
        PageTranslator.forget(webView)   // a new page comes untranslated
        if let id = tabID(of: webView), let reader = readers[id], reader.pageURL != webView.url { closeReader(id) }
        applySiteZoom(webView)
        let failed = PageError.committed(webView)   // "can't open this page": not a visit
        DownloadGate.arrived(webView)
        if !isPrivate, !failed, let url = webView.url {
            space.history.record(url, title: "")
            Save4Later.shared.opened(url)   // a saved page opened any way: counted as read (it never was)
        }
        if !failed, let url = webView.url, let id = tabID(of: webView) {
            if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { noteHeadStartVisit(url, tab: id, ahead: false) }
            // Left for another site (or a page of Ufolio's own): coming back is a new visit.
            if let told = headStartAnnounced[id], TileIcons.host(url) != told { headStartAnnounced[id] = nil }
        }
        ForgetOnClose.noteChange()   // the page may have left a site that's to be forgotten
        ElementHider.apply(in: webView, from: hiddenElements)   // things you've hidden on this site
        // A private window's sites are never counted: the report is saved on disk. Nor another profile's: the report is
        // Personal's, cleared with Personal's history (Work's sites stayed in it after Work's history was cleared).
        if isPersonalWindow, !failed, let host = webView.url?.host, ["http", "https"].contains(webView.url?.scheme ?? "") {
            PrivacyLog.shared.visited(Domains.site(host))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if pickWhenLoaded == ObjectIdentifier(webView) {
            pickWhenLoaded = nil
            if webView === selectedWebView { ElementHider.pick(in: webView, into: hiddenElements) }
        }
        CacheWarmer.resume()   // Head Start's fetching carries on now your page is in
        lookForPurchase(webView)   // a trial started or an order placed, offered to The Vault
        // Show website colour, for a site that names no theme colour: the colour along the top of the page. Only the
        // front tab's (a page loaded behind is read when it comes to the front): a burst of links ran a page script
        // in every tab as each finished.
        if selectedWebView === webView {
            WebsiteColor.sample(webView) { [weak self, weak webView] in
                if let self, let webView, self.selectedWebView === webView { self.paintWebsiteColor() }
            }
        }
        // "Can't open this page", not the page: History named the page after the error, and where you'd scrolled to was
        // used up on it, gone when the real page came.
        let failed = PageError.isShowing(webView)
        // A page titled as the one before never changes the title, so History hears it here.
        if !isPrivate, !failed, let url = webView.url, let title = webView.title { space.history.updateTitle(url, title: title) }
        if let id = tabID(of: webView), id == tabs.selectedID, (blockCounts[id]?.count ?? 0) > 0 { celebrateBlocking() }
        // Ad slots can be left empty with nothing blocked (a site that loads no ads once its cookie
        // pop-up is refused): on a page the Force Field protects, they close up too.
        if Prefs.bool(Prefs.collapseAdSpace), let host = webView.url?.host, !ContentBlocker.shared.isShieldsDown(host, privately: isPrivate) {
            webView.evaluateJavaScript("window.__hushEmptySlots && window.__hushEmptySlots();", in: nil, in: .defaultClient) { _ in }
        }
        Favicons.shared.load(from: webView) { [weak self, weak webView] in   // its tab shows it once it arrives
            guard let self, let webView, let host = webView.url?.host else { return }
            // Every tab on that site gets the icon, not only the one that fetched it.
            // Compared without making new strings per tab: hundreds of icons arrive as a session restores.
            for tab in self.tabs.tabs where tab.url?.host?.caseInsensitiveCompare(host) == .orderedSame { self.refreshTabUI(tab.id) }
            // Force Field's too: a site's first visit showed a globe there for as long as the panel stayed open.
            if self.madeForceFieldCard?.isOpen == true, webView === self.selectedWebView { self.prepareForceField() }
        }
        // Only on the page it was saved for: a load that failed or went elsewhere first left it
        // waiting, and some later page jumped to the old place.
        if !failed, let id = tabID(of: webView), let saved = pendingScroll.removeValue(forKey: id),
           webView.url?.host == saved.url.host, webView.url?.path == saved.url.path {   // the page, not just its site (a sign-in page jumped down)
            webView.evaluateJavaScript("window.__ufolioMoved || window.scrollTo(0, \(saved.y)); true", in: nil, in: .defaultClient) { [weak self, weak webView] _ in
                MainActor.assumeIsolated {
                    guard let self, let webView, let id = self.tabID(of: webView) else { return }
                    DispatchQueue.main.async { self.uncover(id, webView) }   // a frame at the new place first
                }
            }
        }
        // Finished with nowhere to go back to (or a different page): a picture still up goes now.
        if let id = tabID(of: webView), pendingScroll[id] == nil, underStandIn[id] == ObjectIdentifier(webView) { uncoverWhenDrawn(webView) }
    }

    /// A page that stopped part-way after it had begun to arrive (Stop, or its connection lost): it never finishes, so
    /// Hide an Element waiting for it is called off, as when one never arrives (it started on some later load, unasked).
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if pickWhenLoaded == ObjectIdentifier(webView) { pickWhenLoaded = nil }
        if let id = tabID(of: webView) { uncover(id, webView) }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        provisional.insert(ObjectIdentifier(webView))
        CacheWarmer.pause()   // the network is yours until this page has loaded
        // Counts start again once the new page arrives (didCommit): a download or dead link wiped the page's counts,
        // companies and radar while the page stayed.
        // Not here: a load that never arrives (a download, a dead link) leaves the page that asked where it was.
        // Its requests are answered once the next page has really replaced it (didCommit).
    }

    /// WebKit reports each blocked request here: part of WebKit's private navigation-delegate API
    /// (the one Safari uses for its counts). If WebKit drops it, blocking still works; only the count stops.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func ufolio_webView(_ webView: WKWebView, contentRuleListWithIdentifier identifier: String,
                        performedAction action: NSObject, forURL url: URL) {
        guard action.responds(to: NSSelectorFromString("blockedLoad")),
              (action.value(forKey: "blockedLoad") as? Bool) == true,
              BuiltInRules.category(of: identifier) != .other else { return }
        BlockStats.shared.record(identifier)
        if isPersonalWindow, let tracker = url.host, let page = webView.url?.host {   // the start page's Privacy Report (it names sites, so not private ones)
            PrivacyLog.shared.blocked(tracker: Domains.site(tracker), on: Domains.site(page))
        }
        guard let id = tabID(of: webView), let total = blockCounts[id]?.note(ad: BuiltInRules.category(of: identifier) == .ads) else { return }
        blockCounts[id]?.blocked.note(url.host, by: identifier)   // Blocked on This Page: which companies
        // Tell the page's ad-space collapser that ads really were blocked (again at the 5th and 20th,
        // in case the first came before the page's script was ready).
        if [1, 5, 20].contains(total) && Prefs.bool(Prefs.collapseAdSpace) {
            webView.evaluateJavaScript("window.__hushAdsBlocked = true; window.__hushSweep && window.__hushSweep();",
                                       in: nil, in: .defaultClient) { _ in }
        }
    }
}

extension BrowserWindowController {
    /// Facebook or X hid `n` ads from the feed (FeedAds): counted as ads blocked, on the page's card and in the totals.
    func noteFeedAds(_ n: Int, in webView: WKWebView) {
        for _ in 0..<n { BlockStats.shared.record("hush-ads-feed") }
        guard let id = tabID(of: webView) else { return }
        if blockCounts[id] == nil { blockCounts[id] = PageBlockCount() }
        for _ in 0..<n { blockCounts[id]?.note(ad: true) }
    }
}

// MARK: Force Field button

extension BrowserWindowController {
    @objc func showForceField(_ sender: Any?) {
        if forceFieldCard.isOpen || forceFieldCard.justClosedFromToolbar { forceFieldCard.close(); return }
        guard prepareForceField() else { return }
        closeSlideOuts(except: forceFieldCard)   // a change still waiting to load is left to: forgotten here, it never did
        container.slideOut(forceFieldCard)
    }

    /// The Force Field card for the tab in front: its views are made once, then brought up to date for each click and
    /// each tab switched to while it's out (a different site starts its own, so its switches show that site).
    @discardableResult
    func prepareForceField() -> Bool {
        guard let id = tabs.selectedID else { return false }
        // The page on screen, not one still on its way: its switches would have changed a site you weren't on.
        let shown = selectedWebView.flatMap(committedURL)
        let host = shown?.host
        let page = blockCounts[id] ?? PageBlockCount()
        let shieldsDown = host.map { ContentBlocker.shared.isShieldsDown($0, privately: isPrivate) } ?? false
        let visit = visitControls()
        forceFieldCard.setContent(ForceFieldPanel(host: host, icon: Favicons.shared.icon(for: shown), page: page, isPrivate: isPrivate, onToggle: { [weak self] up in
            guard let host, let self else { return }
            // Off for the whole site the card names ("bbc.co.uk · Off for this site"): it was kept for the subdomain
            // only, so the site's other pages stayed blocked. On again from any of its pages clears it.
            ContentBlocker.shared.setShields(up, for: up ? host : Domains.site(host), privately: self.isPrivate)
            self.reloadTab(id)
        }, onSiteChange: { [weak self] in self?.siteShieldsChanged(id) }, onSettings: { [weak self] in
            self?.forceFieldCard.close()
            SettingsWindow.show(.forceField)
        }, tools: SiteTools(hidden: hiddenElements, hideElement: { [weak self] in
            guard let self else { return }
            // Its switches changed: the page reloads as the card goes, so the picker waits for the new page (started
            // at once, it went into the page being replaced, and never appeared).
            // Beside the page, it may be loading again already.
            if let page = self.webView(for: id), self.shieldSiteChanged.contains(id) || self.provisional.contains(ObjectIdentifier(page)) { self.pickWhenLoaded = ObjectIdentifier(page) }
            self.forceFieldCard.close()
            if self.pickWhenLoaded == nil { self.hideElement(nil) }
        }, shred: { [weak self] done in
            // Weak here too: `[weak self]` only on the closure inside made this one hold the window strongly, and the
            // card holds this: every window whose Force Field card had been made was never freed once closed (found
            // by the stress test, 19 December 2026: 10 of 10 closed windows still in memory, 90 MB).
            guard let host else { done(); return }
            Shredder.shred(site: Domains.site(host)) { [weak self] in done(); ShredZap.play(in: self?.window) }
        }, showOnPage: { [weak self] show in self?.markBlocked(show, in: id) })).visiting(visit).id("\(id)|\(host ?? "")|\(shieldsDown)|\(visit.lowered)"), fillsHeight: true)   // each tab its own card
        return true
    }

    /// A few seconds after the window opens, while it's idle: the toolbar's pop-ups are made
    /// ahead, so even the first click on Force Field opens at once.
    func prepareToolbarPanels() {
        guard window?.isVisible == true else { return }
        if madeForceFieldCard == nil { prepareForceField() }
    }
}
