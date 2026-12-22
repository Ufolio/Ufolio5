import WebKit
import Combine

/// A filter list the user added (from a file or a web address).
struct FilterList: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var sourceURL: URL?
    var ruleCount: Int
    var skippedCount: Int
    var format: String
    var enabled = true
    var updatedAt = Date()
    /// FilterConverter.version that produced this list's rules (nil = version 1).
    var converterVersion: Int?
    /// When it was last tried, whether or not that worked: a list that won't download, or whose download was refused,
    /// is tried at most once a day, not again 90 seconds into every launch (up to 60 MB each time).
    var triedAt: Date?
    /// How many rules a download had when it was refused for shrinking the list by more than half: the same again
    /// on a later try is the list really getting smaller (it's taken), not a wifi login page.
    var refusedCount: Int?

    var isOutdated: Bool { (converterVersion ?? 1) < FilterConverter.version }

    var identifier: String { "hush-list-\(id.uuidString)" }
    /// How many extra compiled parts a big list was split into (nil = none).
    var extraParts: Int?
    /// Every compiled part's identifier: the first is `identifier`, as before.
    var identifiers: [String] { [identifier] + (0..<(extraParts ?? 0)).map { "\(identifier)-p\($0 + 2)" } }
    /// The sites that need the whole list; every other page gets its lean copy (FilterConverter.lean). nil = no copy.
    var fullSites: [String]?
    var leanIdentifier: String { "\(identifier)-lean" }
    /// Every compiled copy, for loading and clearing away.
    var allIdentifiers: [String] { identifiers + (fullSites == nil ? [] : [leanIdentifier]) }
}

/// Everything Hush blocks, built on WebKit's content blocker (the engine behind
/// Safari's ad-block extensions). Rules are compiled once and cached by WebKit,
/// so blocking costs almost nothing while you browse.
final class ContentBlocker: ObservableObject {
    static let shared = ContentBlocker()

    @Published private(set) var lists: [FilterList] = []
    /// Sites where the user switched shields off.
    @Published private(set) var shieldsDown: [String] = []
    @Published private(set) var isWorking = false
    @Published var status: String?
    @Published var statusIsError = false

    private var compiled: [String: WKContentRuleList] = [:]
    private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    private let hostOf = NSMapTable<WKUserContentController, NSString>.weakToStrongObjects()
    private let folder: URL
    private var settingsObserver: AnyCancellable?
    private var store: WKContentRuleListStore { WKContentRuleListStore.default() }

    private init() {
        folder = AppPaths.support.appendingPathComponent("Filters", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        switch AppPaths.read([FilterList].self, from: folder.appendingPathComponent("lists.json")) {
        case .found(let saved): lists = saved; listsRead = true
        case .none: listsRead = true
        // Not read (locked, or damaged and kept as a copy): the lists' rules stay where they are.
        case .damaged: break
        case .unreadable: listsUnreadable = true
        }
        shieldsDown = UserDefaults.standard.stringArray(forKey: "shieldsDown") ?? []

        // Re-apply rules when (and only when) a blocking setting changes.
        lastSignature = Self.settingsSignature()
        lastSites = ShieldSettings.shared.sites
        lastGlobal = Self.global(lastSignature)
        settingsObserver = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let signature = Self.settingsSignature()
                if signature != self.lastSignature {
                    // One site's own settings changed (the Force Field panel): only tabs on that
                    // site are set up again, not every tab in every window.
                    let global = Self.global(signature)
                    let sites = global != nil && global == self.lastGlobal
                        ? Self.changedSites(self.lastSites, ShieldSettings.shared.sites) : nil
                    self.lastSignature = signature
                    self.lastGlobal = global
                    self.lastSites = ShieldSettings.shared.sites
                    if let sites {
                        self.reconfigure { host in host.map { sites.contains(ShieldSettings.key(for: $0)) } ?? false }
                    } else {
                        self.refresh()
                    }
                    NotificationCenter.default.post(name: .ufolioLivePreferencesChanged, object: nil)   // pop-ups, fraud warnings
                }
            }
        // A new PushQuick pack (a site's fix, Force Field or its page scripts switched for a site): open tabs take it
        // now, not only tabs opened afterwards.
        // Only when its switches or site fixes changed: a pack with new wording or tuning alone set up every tab again.
        lastLiveRules = LiveRules(LivePack.shared.pack)
        livePackObserver = NotificationCenter.default.addObserver(forName: LivePack.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let pack = LivePack.shared.pack
                let now = LiveRules(pack)
                guard now != self.lastLiveRules else { return }
                self.lastLiveRules = now
                self.refresh()
            }
        }
    }
    private var livePackObserver: NSObjectProtocol?
    /// What of the live pack a page's set-up reads (not its wording or tuning).
    private struct LiveRules: Equatable {
        let switches: [String: Bool]?, sites: [String: LivePack.SiteFix]?, lists: LivePack.Lists?
        init(_ pack: LivePack.Pack) { switches = pack.switches; sites = pack.sites; lists = pack.lists }
    }
    /// What of the live pack the tabs were last set up with.
    private var lastLiveRules: LiveRules?
    /// lists.json was read, or isn't there at all: only then are rules no list names cleared away.
    /// A file that couldn't be opened gave no lists, and every list's rules were deleted.
    private var listsRead = false
    /// lists.json is there but couldn't be opened: never saved over, so your lists aren't lost.
    private var listsUnreadable = false

    private var lastSignature = ""
    /// The per-site settings when the signature was last taken, to tell which sites changed.
    private var lastSites: [String: SiteOverrides] = [:]

    /// The settings signature without its per-site part, taken with it.
    private var lastGlobal: String?

    /// A site's own settings were changed and its tabs set up straight away (ShieldSettings): the saved setting's
    /// change, heard a moment later, doesn't set the same tabs up a second time (every switch on the card rebuilt
    /// the site's rules and scripts twice).
    func siteSettingsApplied() { lastSites = ShieldSettings.shared.sites }

    /// `signature` without the per-site text. The signature ends with that text and then the
    /// style sheet; if that ever stops being so, this is nil and every tab is set up again, as before.
    private static func global(_ signature: String) -> String? {
        let sites = Prefs.string(ShieldSettings.sitesKey), style = Prefs.string(Prefs.styleSheet)
        guard signature.hasSuffix(sites + style) else { return nil }
        return String(signature.dropLast(sites.count + style.count)) + "\u{0}" + style
    }

    /// The sites whose own settings differ between two snapshots.
    private static func changedSites(_ old: [String: SiteOverrides], _ new: [String: SiteOverrides]) -> Set<String> {
        Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
    }

    private static func settingsSignature() -> String {
        [Prefs.adBlockEnabled, Prefs.trackerBlockEnabled, Prefs.hideCookieBanners, Prefs.collapseAdSpace, Prefs.autoRejectCookies,
         Prefs.autofillPasswords, Prefs.autofillCards, Prefs.autofillContact,
         Prefs.blockThirdPartyCookies, Prefs.httpsUpgrade, Prefs.globalPrivacyControl, Prefs.sessionTrackingGuard, Prefs.smoothText,
         Prefs.fingerprintProtection, Prefs.deAMP, Prefs.blockAnnoyances, Prefs.blockChatWidgets,
         Prefs.adWallRemover, Prefs.hideAppBanners, Prefs.blockMiners,
         Prefs.blockPopups, Prefs.fraudWarning, Prefs.autoplayWaits, Prefs.preloadPages]   // autoplay: open tabs follow the switch
            .map { Prefs.bool($0) ? "1" : "0" }.joined() + Prefs.string(Prefs.blockingMode)
            + Prefs.string(Prefs.scriptPolicy) + Prefs.string(Prefs.fingerprintMode) + Prefs.string(Prefs.cookiePolicy)
            // The per-site text and the style sheet last, as global() needs: with the performance mode after them, a
            // chosen mode made every site's switch set up every tab in every window again.
            + Prefs.string(Prefs.performanceMode) + Prefs.string(ShieldSettings.sitesKey) + Prefs.string(Prefs.styleSheet)
    }

    // MARK: Setup

    func prepare() {
        store.removeContentRuleList(forIdentifier: "hush-adblock-v1") { _ in } // from version 0.1.0
        // Only with lists.json read (or truly not there): a file that couldn't be opened gave no
        // lists, and every list's rules were then deleted as no longer used.
        if listsRead { removeUnusedRules() }
        for builtIn in BuiltInRules.allCases {
            loadCompiled(builtIn.identifier) { builtIn.json }
        }
        for list in lists {
            if list.isOutdated {
                // Converted by an older, buggy converter: never load those rules.
                // A web list you've switched off waits until it's switched on again (setEnabled): every one used
                // to be downloaded again at launch, tens of megabytes each, for rules nothing used.
                if let source = list.sourceURL {
                    // Not tried yet as it needs to be now: if this doesn't get through, the next look tries again.
                    if let i = lists.firstIndex(where: { $0.id == list.id }) { lists[i].triedAt = nil }
                    if list.enabled { importFromWeb(source, name: list.name) }
                } else if let i = lists.firstIndex(where: { $0.id == list.id }), lists[i].enabled {
                    // Only as it's turned off: once off, this said so again at every launch.
                    lists[i].enabled = false
                    saveLists()
                    status = "“\(list.name)” was turned off because an older version of Ufolio converted it incorrectly. Please import it again."
                    statusIsError = true
                }
                // Every part: a big list's later parts (tens of megabytes) stayed compiled on disk.
                for id in list.allIdentifiers { store.removeContentRuleList(forIdentifier: id) { _ in } }
                continue
            }
            for (part, id) in list.identifiers.enumerated() {
                let file = jsonFile(for: list, part: part)
                loadCompiled(id) { try? String(contentsOf: file, encoding: .utf8) }
            }
            // Missing, or WebKit won't have it: pages get the whole list, as before.
            if list.fullSites != nil {
                let file = leanFile(for: list)
                loadCompiled(list.leanIdentifier) { try? String(contentsOf: file, encoding: .utf8) }
            }
        }
    }

    /// Compiled copies and rule files that no list (nor the built-in rules) names any more.
    private func removeUnusedRules() {
        // Compiled copies of older built-in rules (each update's rules have their own name) are
        // removed, so they don't pile up on disk.
        // Filter lists that no longer exist go too: a compiled big list (Hushlist) is tens of
        // megabytes, and every re-import or removal used to leave its old copy behind for good.
        let current = Set(BuiltInRules.allCases.map(\.identifier)).union(lists.flatMap(\.allIdentifiers))
        // The same for the lists' rule files in the Filters folder.
        let known = Set(lists.map(\.id.uuidString))
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "json" && !file.lastPathComponent.hasPrefix("lists.")   // lists.json and its damaged-file copies stay
            && !known.contains(String(file.deletingPathExtension().lastPathComponent.prefix(36))) {
            try? FileManager.default.removeItem(at: file)
        }
        store.getAvailableContentRuleListIdentifiers { [weak self] ids in
            for id in ids ?? [] where id.hasPrefix("hush-")
                && id != "hush-zapper" && !current.contains(id) {
                self?.store.removeContentRuleList(forIdentifier: id) { _ in }
            }
        }
    }

    /// Uses WebKit's cached compiled list, or compiles it again if the cache was cleared.
    private func loadCompiled(_ identifier: String, source: @escaping () -> String?) {
        loading += 1
        store.lookUpContentRuleList(forIdentifier: identifier) { [weak self] list, _ in
            if let list {
                self?.install(list, as: identifier)
                self?.loaded()
                return
            }
            // The rules are read (or built) in the background: a big list's file is tens of
            // megabytes, and reading it on the main thread froze Ufolio as it opened.
            DispatchQueue.global(qos: .utility).async {
                guard let json = source() else {
                    DispatchQueue.main.async { self?.couldntLoad(identifier, "its rules file is missing"); self?.loaded() }
                    return
                }
                DispatchQueue.main.async {
                    self?.store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
                        if let list { self?.install(list, as: identifier) }
                        if let error { self?.couldntLoad(identifier, error.localizedDescription) }
                        self?.loaded()
                    }
                }
            }
        }
    }

    /// A list that couldn't be set up protects nothing: said in Force Field's settings, not only in the system log.
    private func couldntLoad(_ identifier: String, _ why: String) {
        NSLog("%@", "Ufolio: couldn't compile \(identifier): \(why)")   // as an argument: a "%" in the error was read as a format, and could crash
        if lists.contains(where: { $0.leanIdentifier == identifier }) { return }   // the whole list does its work
        guard let list = lists.first(where: { $0.identifiers.contains(identifier) }) else {
            // Built-in rules too: said only in the log, part of the protection was off without a word.
            if BuiltInRules.allCases.contains(where: { $0.identifier == identifier }) {
                status = "Some of Force Field’s built-in blocking couldn’t be set up, so it isn’t on. Quitting and reopening Ufolio may fix it."
                statusIsError = true
            }
            return
        }
        status = "“\(list.name)” couldn’t be set up, so it isn’t blocking anything. Update it, or import it again."
        statusIsError = true
    }

    // MARK: Ready at launch

    /// Lists still being looked up or compiled since launch.
    private var loading = 0
    private var whenLoaded: [() -> Void] = []

    private func loaded() {
        loading = max(0, loading - 1)
        guard loading == 0 else { return }
        let run = whenLoaded
        whenLoaded = []
        run.forEach { $0() }
    }

    /// Runs `body` once the lists set up at launch are in place (WebKit's cached copies take a few milliseconds),
    /// or after `limit` seconds if one has to be compiled afresh: so the pages restored as Ufolio opens are
    /// protected from their first request, without holding the windows up for long.
    func whenReady(limit: TimeInterval = 1, _ body: @escaping () -> Void) {
        guard loading > 0 else { return body() }
        var done = false
        let once = { if !done { done = true; body() } }
        whenLoaded.append(once)
        DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: once)
    }

    /// In place at once (WebKit answers on the main thread), not on a later turn: loaded() runs
    /// straight after, and the windows waiting in whenReady opened without the last list.
    private func install(_ list: WKContentRuleList, as identifier: String) {
        compiled[identifier] = list
        scheduleRefresh()
    }

    /// The rules pack asked for last: only its install may take the place of the others.
    private var latestRemoteRules: String?

    /// Force Field's rules pack from GitHub (RemoteRules): compiled under its version's name, older
    /// versions removed, and every tab set up again.
    func installRemoteRules(json: String, identifier: String, completion: @escaping (Bool) -> Void) {
        // Waited for with the lists set up at launch (whenReady): the windows opened before the pack was in, and the
        // pages they restored loaded what its rules block until it was.
        loading += 1
        latestRemoteRules = identifier
        let finish: (WKContentRuleList?) -> Void = { [weak self] list in
            guard let self else { return }
            DispatchQueue.main.async {
                defer { self.loaded() }   // after `completion`, which names the pack's rules for the tabs
                // A pack WebKit won't compile leaves the working one exactly as it was.
                guard list != nil else { completion(false); return }
                // A late answer for a pack since replaced (WebKit took minutes): it removed the newer pack's lists.
                guard identifier == self.latestRemoteRules else { completion(false); return }
                for old in self.compiled.keys where old.hasPrefix("ufolio-remote-") && old != identifier {
                    self.compiled[old] = nil
                }
                // Every older pack, including ones from earlier runs that were never loaded this
                // time (they stayed in WebKit's store for good, one per pack version).
                self.store.getAvailableContentRuleListIdentifiers { ids in
                    for old in ids ?? [] where old.hasPrefix("ufolio-remote-") && old != identifier {
                        self.store.removeContentRuleList(forIdentifier: old) { _ in }
                    }
                }
                if let list { self.compiled[identifier] = list }
                AllowRules.shared.prune(keeping: SiteAllowances.shared.inUse, currentPack: identifier)
                completion(list != nil)
                self.refresh()
            }
        }
        store.lookUpContentRuleList(forIdentifier: identifier) { [weak self] list, _ in
            if let list { finish(list); return }
            self?.store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
                if let error { NSLog("%@", "Ufolio: Force Field rules pack didn't compile: \(error)") }
                finish(list)
            }
        }
    }

    /// The rules pack no longer has rules of its own: its compiled lists go. They stayed in WebKit's store
    /// (and in memory) for good, until a later pack with rules happened to clear them.
    func removeRemoteRules() {
        latestRemoteRules = nil   // an install still compiling for a removed pack doesn't come back
        for old in compiled.keys where old.hasPrefix("ufolio-remote-") { compiled[old] = nil }
        // Sites' copies of it that let companies through go too (as when a pack is replaced): they stayed for good.
        AllowRules.shared.prune(keeping: SiteAllowances.shared.inUse, currentPack: "")
        store.getAvailableContentRuleListIdentifiers { [weak self] ids in
            for old in ids ?? [] where old.hasPrefix("ufolio-remote-") {
                self?.store.removeContentRuleList(forIdentifier: old) { _ in }
            }
        }
    }

    /// Several lists finish loading together at launch: apply them to the tabs once, not once each.
    private var refreshScheduled = false
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async {
            self.refreshScheduled = false
            self.refresh()
        }
    }

    // MARK: Applying to tabs

    /// `privately`: a private window's tab, which gets that window's own site choices (a normal tab never does).
    func attach(_ controller: WKUserContentController, privately: Bool = false) {
        controllers.add(controller)
        if privately { privateControllers.add(controller) }
        configure(controller)
    }
    private let privateControllers = NSHashTable<WKUserContentController>.weakObjects()
    private func isPrivate(_ controller: WKUserContentController) -> Bool { privateControllers.contains(controller) }

    /// Page scripts from outside Force Field that every page keeps (your location, the Mac's text
    /// smoothing). Setting a tab up starts by removing every script, so they're added again with
    /// the rest: added once when the tab was made, they were gone after its first site.
    private nonisolated(unsafe) static var keptScripts: [WKUserScript] = []

    /// Kept scripts left out while a setting is on (named by its Prefs key).
    private nonisolated(unsafe) static var keptUnless: [ObjectIdentifier: String] = [:]

    /// Adds `script` to this tab now, and to every tab each time it's set up again. `unless`: a
    /// setting that, while on, leaves it out (the Mac's text smoothing gives way to Smooth Text).
    static func keep(_ script: WKUserScript, in controller: WKUserContentController, unless setting: String? = nil) {
        if !keptScripts.contains(where: { $0 === script }) { keptScripts.append(script) }
        if let setting { keptUnless[ObjectIdentifier(script)] = setting }
        if isKeptOut(script) { return }
        if !controller.userScripts.contains(where: { $0 === script }) { controller.addUserScript(script) }
    }

    private static func isKeptOut(_ script: WKUserScript) -> Bool {
        keptUnless[ObjectIdentifier(script)].map(Prefs.bool) ?? false
    }

    /// Sites you chose to open over plain http, this run only: they have no secure version (an
    /// upgraded load failed), and you said Visit Website. Without this the https upgrade turns
    /// every visit back into the failing https one.
    private var plainHTTPHosts: Set<String> = []

    /// Lets `host` load over plain http until Ufolio quits, and sets its open tabs up again.
    func allowPlainHTTP(_ host: String, privately: Bool = false) {
        let host = host.lowercased()
        // From a Stealth window: Stealth's only, gone as it ends (it used to reach normal windows, and outlive Stealth).
        if privately { guard privatePlainHTTPHosts.insert(host).inserted else { return } }
        else { guard plainHTTPHosts.insert(host).inserted else { return } }
        // From Stealth, its own tabs only: normal tabs on the site were set up again for nothing.
        reconfigure { h, isPrivate in h?.lowercased() == host && (isPrivate || !privately) }
    }
    private var privatePlainHTTPHosts: Set<String> = []

    func allowsPlainHTTP(_ host: String?, privately: Bool = false) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return plainHTTPHosts.contains(host) || (privately && privatePlainHTTPHosts.contains(host))
    }

    /// Called as a tab starts loading a page, so per-site shields apply to it.
    func update(_ controller: WKUserContentController, forHost host: String?) {
        let old = hostOf.object(forKey: controller) as String?
        if let host { hostOf.setObject(host as NSString, forKey: controller) } else { hostOf.removeObject(forKey: controller) }
        let shields = ShieldSettings.shared, privately = isPrivate(controller)
        // Rebuilt only when this site needs different rules from the last page's. A new tab was
        // set up for "no site" when it was made, then rebuilt from scratch for its first page
        // whatever the site (every rule list and page script swapped out and in again, on the
        // main thread, before the page could start). "No site" is judged the way configure()
        // judges it: shields up, your defaults, https upgrades on, no YouTube script.
        func down(_ h: String?) -> Bool { h.map { isShieldsDown($0, privately: privately) } ?? false }
        // Embed stand-ins switched off for one site (PushQuick): a tab coming from another site kept them there.
        let standInsDiffer = EmbedStandIns.isOn(host: old) != EmbedStandIns.isOn(host: host)
        if down(old) != down(host) || shields.effective(for: old, privately: privately) != shields.effective(for: host, privately: privately)
            || YouTubeAds.applies(to: old) != YouTubeAds.applies(to: host)
            || FeedAds.applies(to: old) != FeedAds.applies(to: host) || Live.isOn("feedAds", host: old) != Live.isOn("feedAds", host: host)
            || MainActor.assumeIsolated({ UBlockOrigin.shared.signature(for: old) != UBlockOrigin.shared.signature(for: host) })
            || PageCleanups.siteFixDiffers(old, host)
            || standInsDiffer
            || listsInFull(for: old) != listsInFull(for: host)
            || allowsPlainHTTP(old, privately: privately) != allowsPlainHTTP(host, privately: privately)
            || SiteAllowances.shared.domains(for: old, privately: privately) != SiteAllowances.shared.domains(for: host, privately: privately) {
            configure(controller)
        }
    }

    func refresh() {
        for controller in controllers.allObjects { configure(controller) }
    }

    /// Sets up again the tabs whose current page passes `test` (a page script that changed, say).
    func reconfigure(where test: (String?) -> Bool) {
        reconfigure { host, _ in test(host) }
    }

    /// As above, told whether each tab is in a private window.
    func reconfigure(where test: (String?, Bool) -> Bool) {
        for controller in controllers.allObjects where test(hostOf.object(forKey: controller) as String?, isPrivate(controller)) {
            configure(controller)
        }
    }

    /// The lists with rules of their own for `host`'s pages, which get those lists whole. (An exception only undoes
    /// rules in its own list, so a site's rules can't be a list apart.)
    private func listsInFull(for host: String?) -> Set<UUID> {
        guard host != nil else { return [] }
        return Set(lists.lazy.filter { $0.enabled && $0.fullSites != nil }
            .filter { FilterConverter.needsFull(host, sites: self.fullSites(of: $0)) }.map(\.id))
    }
    /// Kept as sets: asked of each list at every page.
    private func fullSites(of list: FilterList) -> Set<String> {
        if let known = fullSitesOf[list.id], known.updatedAt == list.updatedAt { return known.sites }
        let sites = Set(list.fullSites ?? [])
        fullSitesOf[list.id] = (list.updatedAt, sites)
        return sites
    }
    private var fullSitesOf: [UUID: (updatedAt: Date, sites: Set<String>)] = [:]

    /// The rule lists a page gets with these protections.
    private func identifiers(for shields: Shields, host: String?) -> [String] {
        var ids: [String] = []
        if shields.blocking != .off {
            if Prefs.bool(Prefs.adBlockEnabled) {
                ids.append(BuiltInRules.ads.identifier)
                if let remote = RemoteRules.shared.ruleListID { ids.append(remote) }   // rules pack from GitHub
            }
            if Prefs.bool(Prefs.trackerBlockEnabled) { ids.append(BuiltInRules.trackers.identifier) }
            if shields.blocking == .strict { ids.append(BuiltInRules.strict.identifier) }
            if Prefs.bool(Prefs.blockAnnoyances) { ids.append(BuiltInRules.annoyances.identifier) }
            if Prefs.bool(Prefs.blockChatWidgets) { ids.append(BuiltInRules.chatWidgets.identifier) }
            if Prefs.bool(Prefs.blockMiners) { ids.append(BuiltInRules.miners.identifier) }
            let full = listsInFull(for: host)
            for list in lists where list.enabled && !list.isOutdated {
                let lean = list.fullSites != nil && !full.contains(list.id) && compiled[list.leanIdentifier] != nil
                ids += lean ? [list.leanIdentifier] : list.identifiers
            }
        }
        switch shields.cookies {
        case .blockThirdParty: ids.append(BuiltInRules.thirdPartyCookies.identifier)
        case .blockAll: ids.append(BuiltInRules.allCookies.identifier)
        case .allowAll: break
        }
        if shields.scripts == .blockThirdParty { ids.append(BuiltInRules.thirdPartyScripts.identifier) }
        // For measuring only: leave out named built-in lists (UFOLIO_SKIP_LISTS=ads,trackers…).
        if let skip = Self.measureSkipLists {
            let names = skip.split(separator: ",").map { "hush-" + $0 + "-" }
            ids.removeAll { id in names.contains { id.hasPrefix($0) } }
        }
        return ids
    }

    /// For measuring only: leave out the rule lists or page scripts (UFOLIO_NO_RULES, UFOLIO_NO_SCRIPTS).
    private static let measureNoRules = TestHooks.value("UFOLIO_NO_RULES") != nil
    private static let measureNoScripts = TestHooks.value("UFOLIO_NO_SCRIPTS") != nil
    // Read once: asking for the environment builds the whole table each time, and these were asked
    // for every new tab and every move to another site.
    private static let measureSkipScripts = TestHooks.value("UFOLIO_SKIP_SCRIPTS")
    private static let measureSkipLists = TestHooks.value("UFOLIO_SKIP_LISTS")

    private func configure(_ controller: WKUserContentController) {
        controller.removeAllContentRuleLists()
        controller.removeAllUserScripts()
        defer {
            if Self.measureNoRules { controller.removeAllContentRuleLists() }
            if Self.measureNoScripts { controller.removeAllUserScripts() }
            // For measuring only: leave out named page scripts (UFOLIO_SKIP_SCRIPTS=hover,autofill…).
            if let skip = Self.measureSkipScripts {
                let named: [String: WKUserScript] = [
                    "fpstandard": Fingerprinting.standard, "fpstrict": Fingerprinting.strict,
                    "rejectcookies": UserScripts.rejectCookieBanners, "hidecookies": UserScripts.hideCookieBanners,
                    "collapse": UserScripts.collapseAdSpace, "gpc": UserScripts.globalPrivacyControl,
                    "deamp": CleanLinks.deAMPScript, "autofill": AutofillScript.script, "warmup": LinkWarmup.script, "embeds": EmbedStandIns.script,
                ]
                    .merging(skip.contains("youtube") ? ["youtube": YouTubeAds.shared.script].compactMapValues { $0 } : [:]) { a, _ in a }
                let drop = Set(skip.split(separator: ",").compactMap { named[String($0)] }.map(ObjectIdentifier.init))
                let keep = controller.userScripts.filter { !drop.contains(ObjectIdentifier($0)) }
                controller.removeAllUserScripts()
                keep.forEach(controller.addUserScript)
            }
        }
        let host = hostOf.object(forKey: controller) as String?
        let privately = isPrivate(controller)
        // The site's switch in the Hush Guard panel turns everything off for it; otherwise
        // your defaults apply, with any of the site's own settings on top.
        // Lowered for this visit: off in this tab alone, until it leaves the site.
        let shieldsOn = !(host.map { isShieldsDown($0, privately: privately) } ?? false) && !lowered.contains(controller)
        // Wherever Force Field is, off or lowered too: the page before tagged window.name with its site as it left,
        // and only this script takes the tag off, so a site with Force Field off read where you'd come from.
        if Prefs.bool(Prefs.sessionTrackingGuard) { controller.addUserScript(Fingerprinting.windowNameGuard) }
        // Links' sites connected the moment the pointer settles on them (LinkWarmup), wherever Force Field stands.
        if LinkWarmup.isOn { controller.addUserScript(LinkWarmup.script) }
        if shieldsOn {
            let shields = ShieldSettings.shared.effective(for: host, privately: privately)
            switch shields.fingerprinting {
            case .standard: controller.addUserScript(Fingerprinting.standard)
            case .strict: controller.addUserScript(Fingerprinting.strict)
            case .off: break
            }
            for id in identifiers(for: shields, host: host) {
                // A site that lets some companies through gets copies of the lists that let them (AllowRules).
                if let list = AllowRules.shared.list(replacing: id, host: host, privately: privately) ?? compiled[id] { controller.add(list) }
            }
            // Video players as stand-ins until clicked, and big frames far down the page loaded as you near them.
            if EmbedStandIns.isOn(host: host) { controller.addUserScript(EmbedStandIns.script) }
            if shields.blocking != .off {
                if Prefs.bool(Prefs.autoRejectCookies) { controller.addUserScript(UserScripts.rejectCookieBanners) }
                if Prefs.bool(Prefs.hideCookieBanners) { controller.addUserScript(UserScripts.hideCookieBanners) }
                if Prefs.bool(Prefs.collapseAdSpace) && (Prefs.bool(Prefs.adBlockEnabled) || lists.contains(where: \.enabled)) {
                    controller.addUserScript(UserScripts.collapseAdSpace)
                }
                // YouTube's video ads: its own script, on YouTube's pages only.
                if Prefs.bool(Prefs.adBlockEnabled), YouTubeAds.applies(to: host) {
                    // The shield first (stops ads being planned), then the skipper (anything that gets through).
                    // Either can be switched off remotely by the rules pack, if one ever misbehaves.
                    if RemoteRules.shared.isOn("youtubeShield"), let shield = YouTubeAds.shield.script { controller.addUserScript(shield) }
                    if RemoteRules.shared.isOn("youtubeAds"), let script = YouTubeAds.shared.script { controller.addUserScript(script) }
                }
                // uBlock Origin's scriptlets for this site (YouTube's newest ad tricks among them), before its own code.
                if Prefs.bool(Prefs.adBlockEnabled) {
                    MainActor.assumeIsolated { UBlockOrigin.shared.scripts(for: host) }.forEach(controller.addUserScript)
                }
                // Facebook's and X's ads in the feed, posts of their own that no list can stop (FeedAds).
                if Prefs.bool(Prefs.adBlockEnabled), FeedAds.applies(to: host), Live.isOn("feedAds", host: host) {
                    controller.addUserScript(FeedAds.script)
                }
                // Ad walls and "open in app" banners (see PageCleanups), each switchable remotely.
                if let cleanups = PageCleanups.script(adWall: Prefs.bool(Prefs.adWallRemover) && Live.isOn("adWall", host: host),
                                                      appBanners: Prefs.bool(Prefs.hideAppBanners) && Live.isOn("appBanners", host: host)) {
                    controller.addUserScript(cleanups)
                }
            }
        }
        // Secure connections are a privacy setting of their own, kept even when Hush Guard is off.
        // …except on a site you chose to open over plain http (it has no secure version).
        if Prefs.bool(Prefs.httpsUpgrade), !allowsPlainHTTP(hostOf.object(forKey: controller) as String?, privately: isPrivate(controller)),
           let list = compiled[BuiltInRules.httpsUpgrade.identifier] { controller.add(list) }
        if Prefs.bool(Prefs.globalPrivacyControl) { controller.addUserScript(UserScripts.globalPrivacyControl) }
        if CleanLinks.deAMPEnabled { controller.addUserScript(CleanLinks.deAMPScript) }
        // Passwords & AutoFill: kept with Force Field off, as in Ufolio2 (it fills only what you saved for this site).
        if AutofillScript.isEnabled { controller.addUserScript(AutofillScript.script) }
        // Passkeys kept in The Vault, offered when a site asks for one (see PasskeyCenter).
        if PasskeyScript.isEnabled { controller.addUserScript(PasskeyScript.script) }
        // Videos wait for a click: the site's own choice (Settings' is built into the tab when it's made).
        // Off with Force Field: a player it upset stayed paused, with no switch left to let it play.
        if shieldsOn, ShieldSettings.shared.effective(for: host, privately: privately).autoplayWaits { controller.addUserScript(SiteAutoplay.script) }
        if RemoteRules.shared.isOn("videoCodecs"), let codecs = VideoCodecs.script { controller.addUserScript(codecs) }   // hardware-decoded YouTube
        for script in Self.keptScripts where !Self.isKeptOut(script) { controller.addUserScript(script) }
        // Settings › Advanced › Style sheet. Added here, as the scripts above are set again for
        // every site a page moves to: added once when the tab was made, it was lost on the next site.
        MainActor.assumeIsolated {
            if Prefs.bool(Prefs.smoothText) { controller.addUserScript(UserStyleSheet.smoothText) }
            if let sheet = UserStyleSheet.script() { controller.addUserScript(sheet) }
        }
    }

    // MARK: Per-site shields

    static func normalize(_ host: String) -> String {
        // "example.com." (typed with its final dot) is example.com: Force Field stayed on there after being switched
        // off for the site, as site settings and PushQuick's fixes already read it.
        var bare = host.lowercased().strippingWWW
        while bare.hasSuffix(".") { bare.removeLast() }
        return bare
    }

    /// Tabs with Force Field lowered for this visit (see VisitLowering): their own pages only.
    private let lowered = NSHashTable<WKUserContentController>.weakObjects()

    func isLowered(_ controller: WKUserContentController) -> Bool { lowered.contains(controller) }

    /// Lowers or raises Force Field for one tab, and sets it up again (the window loads the page again).
    func setLowered(_ isLowered: Bool, for controller: WKUserContentController) {
        guard isLowered != lowered.contains(controller) else { return }
        if isLowered { lowered.add(controller) } else { lowered.remove(controller) }
        configure(controller)
    }

    /// `privately`: for a private window, where Force Field switched off from a private window counts too. A normal
    /// window only goes by the saved list.
    func isShieldsDown(_ host: String, privately: Bool = false) -> Bool {
        let h = Self.normalize(host)
        if !Live.isOn("forceField", host: h) { return true }   // PushQuick site fix: Force Field off here
        let covers = { (site: String) in Self.covers(site, h) }
        return shieldsDown.contains { covers($0) && !(privately && sessionShieldsUp.contains($0)) }
            || (privately && sessionShieldsDown.contains(where: covers))
    }

    /// Whether an entry of the list takes in `host`: the site itself or a subdomain. Not where everyone gets a subdomain:
    /// switched off on www.tumblr.com, it was off on every blog there, and off on www.gov.uk, on every council's site.
    private static func covers(_ site: String, _ host: String) -> Bool {
        host == site || (host.hasSuffix("." + site) && Domains.site("x." + site) != "x." + site)
    }

    /// Entries of the saved list switched back ON from a Stealth window: Stealth only, until it ends. (Switching it on
    /// there used to take the site off the saved list, for normal windows too.) The saved entries themselves, as a
    /// normal window's switch takes them off: only the page's own host was kept, so switched on from news.bbc.co.uk,
    /// the rest of bbc.co.uk stayed off in Stealth, though the card said on.
    private var sessionShieldsUp: Set<String> = []

    /// Sites Force Field was switched off for from a Stealth window: until Ufolio quits only,
    /// never written down (the saved list would otherwise record a site visited in Stealth).
    private var sessionShieldsDown: Set<String> = []

    /// The last Stealth window closed: what it changed goes with it.
    func stealthEnded() {
        SiteAllowances.shared.stealthEnded()
        privatePlainHTTPHosts = []
        guard !sessionShieldsDown.isEmpty || !sessionShieldsUp.isEmpty else { return }
        sessionShieldsDown = []
        sessionShieldsUp = []
        // Private tabs only (any still closing): a normal tab never reads these, and every one was set up again.
        reconfigure { _, privately in privately }
    }

    func setShields(_ up: Bool, for host: String, privately: Bool = false) {
        let h = Self.normalize(host)
        // Only tabs whose site this switches on or off are set up again, not every tab in every
        // window: noted before the change, compared after.
        let wasDown = Set(controllers.allObjects.filter { c in (hostOf.object(forKey: c) as String?).map { isShieldsDown($0, privately: isPrivate(c)) } ?? false }
            .map(ObjectIdentifier.init))
        if up && privately {
            sessionShieldsDown = sessionShieldsDown.filter { !Self.covers($0, h) }
            sessionShieldsUp.formUnion(shieldsDown.filter { Self.covers($0, h) })   // off in the saved list: on here only
        } else if up {
            shieldsDown.removeAll { Self.covers($0, h) }
            sessionShieldsDown = sessionShieldsDown.filter { !Self.covers($0, h) }
        } else if !isShieldsDown(h, privately: privately) {
            if privately {
                // Off again in Stealth: undoing a Stealth-only switch-on is enough when the saved list has it off.
                sessionShieldsUp = sessionShieldsUp.filter { !Self.covers($0, h) }
                if !isShieldsDown(h, privately: true) { sessionShieldsDown.insert(h) }
            } else {
                shieldsDown.append(h)
                shieldsDown.sort()
            }
        }
        UserDefaults.standard.set(shieldsDown, forKey: "shieldsDown")
        for c in controllers.allObjects {
            let now = (hostOf.object(forKey: c) as String?).map { isShieldsDown($0, privately: isPrivate(c)) } ?? false
            if wasDown.contains(ObjectIdentifier(c)) != now { configure(c) }
        }
    }

    // MARK: Filter lists

    private func jsonFile(for list: FilterList, part: Int = 0) -> URL {
        folder.appendingPathComponent(part == 0 ? "\(list.id.uuidString).json" : "\(list.id.uuidString)-p\(part + 1).json")
    }

    private func leanFile(for list: FilterList) -> URL { folder.appendingPathComponent("\(list.id.uuidString)-lean.json") }

    private func removeLean(of list: FilterList) {
        compiled[list.leanIdentifier] = nil
        store.removeContentRuleList(forIdentifier: list.leanIdentifier) { _ in }
        try? FileManager.default.removeItem(at: leanFile(for: list))
    }

    private func saveLists() {
        guard !listsUnreadable else { return }
        if let data = try? JSONEncoder().encode(lists) {
            try? data.write(to: folder.appendingPathComponent("lists.json"), options: .atomic)
        }
    }

    func importFile(_ url: URL, name customName: String? = nil) {
        let name = customName ?? url.deletingPathExtension().lastPathComponent
        // One list at a time, as for lists from the web.
        guard !isWorking else {
            status = "Another filter list is still being set up. Try again in a moment."
            statusIsError = true
            return
        }
        isWorking = true
        Task {
            do {
                // The same limit as lists from the web, so a huge file chosen by mistake isn't read in.
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size < 60_000_000 else { await report("That file is too large to be a filter list.", error: true); return }
                let data = try Data(contentsOf: url)
                await importList(data: data, name: name, source: nil)
            } catch {
                await report("Couldn’t read that file: \(error.localizedDescription)", error: true)
            }
        }
    }

    func importFromWeb(_ address: URL, name: String? = nil) {
        // Always over HTTPS: a list fetched in the clear could be swapped on the way to switch
        // blocking off (or hide parts of pages).
        var url = address
        if url.scheme?.lowercased() == "http", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            url = parts.url ?? url
        }
        guard url.scheme?.lowercased() == "https", url.host != nil else {
            // Just the message: report() would also mark Ufolio as not busy while another list may be.
            status = "Filter lists must come from a secure (https) web address."
            statusIsError = true
            return
        }
        // One list at a time: two building rules at once could overwrite each other's results.
        // Others wait their turn (several old lists can be refreshed one after another at launch).
        // The same list already downloading: a second click (or hushlist.online asking again)
        // used to queue a second full download and rebuild of all its rules.
        if url == downloading {
            // Removed, then added again: fetched afresh once the one under way has ended as removed. Its rules and files
            // went with the removal, so letting it carry on lost the list again (or kept one that was gone at the next launch).
            if removedWhileDownloading == url, !waiting.contains(where: { $0.url == url }) { waiting.append((url, name)) }
            return
        }
        guard !isWorking else {
            if !waiting.contains(where: { $0.url == url }) { waiting.append((url, name)) }
            status = "Waiting for another filter list to finish…"
            statusIsError = false
            return
        }
        isWorking = true; downloading = url; removedWhileDownloading = nil; statusIsError = false; status = "Downloading…"   // straight away, so a second click can't slip in
        Task {
            do {
                // uBlock Origin's lists come in several files, put together (and kept for its scriptlets).
                if UBlockOrigin.isUBlock(url) {
                    // Fetched on the main thread: a list brought up to date at launch could reach here first, and set
                    // UBlockOrigin up (its script world among it) on a background thread.
                    let ublock = await MainActor.run { UBlockOrigin.shared }
                    let data = try await ublock.fetchList(url)
                    await importList(data: data, name: name ?? url.lastPathComponent, source: url)
                    return
                }
                var request = URLRequest(url: url)
                request.timeoutInterval = 60
                // Read as it arrives and stopped past 60 MB: the whole answer used to be held in memory before it was
                // measured, so a server that never stopped sending kept filling it.
                let limit = 60_000_000
                let tooLarge = NSError(domain: "Ufolio", code: 413, userInfo: [NSLocalizedDescriptionKey: "That list is too large."])
                let (bytes, response) = try await Self.listSession.bytes(for: request)
                // An error page isn't read at all (it was downloaded in full first, then turned away).
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw NSError(domain: "Ufolio", code: http.statusCode, userInfo: [
                        NSLocalizedDescriptionKey: "The server answered with error \(http.statusCode).",
                    ])
                }
                if response.expectedContentLength > Int64(limit) { throw tooLarge }
                var data = Data()
                var chunk = [UInt8](); chunk.reserveCapacity(65_536)
                for try await byte in bytes {
                    chunk.append(byte)
                    if chunk.count == 65_536 {
                        data.append(contentsOf: chunk); chunk.removeAll(keepingCapacity: true)
                        if data.count > limit { throw tooLarge }
                    }
                }
                data.append(contentsOf: chunk)
                if data.count > limit { throw tooLarge }
                await importList(data: data, name: name ?? url.host ?? "Filter list", source: url)
            } catch {
                // Offline: due again at the next look, not in a day (it counted as that day's try).
                if let problem = error as? URLError, [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed].contains(problem.code) {
                    await MainActor.run {
                        if let i = self.lists.firstIndex(where: { $0.sourceURL == url }) { self.lists[i].triedAt = nil; self.saveLists() }
                    }
                }
                await report("Couldn’t download the list: \(error.localizedDescription)", error: true)
            }
        }
    }

    /// Lists are downloaded with 20 minutes in all to arrive. The request's own minute is only the wait between bytes:
    /// a server sending one now and then kept the download going for ever, and every list (and Update Now) waited
    /// behind it until Ufolio quit.
    private static let listSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 20 * 60
        // No cookies kept or sent: a list's server could set one and know each day's download (and so this Mac) again,
        // from a jar of Ufolio's own that no Shred, Forget or Reset clears (as ExtensionStore found for the Web Store).
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    /// Refreshes web lists past `freshFor`, one at a time, spaced out so nothing slows down (the Update Center asks hourly).
    func updateStaleLists() {
        guard Prefs.bool(Prefs.autoUpdateLists) else { return }
        HaGeZi.addMissing(to: self)
        // A HaGeZi level you no longer want isn't fetched again (it would only be removed).
        // A date ahead of now (the Mac's clock put back) is due too: the list wasn't updated until the clock caught up.
        func due(_ date: Date, _ source: URL?) -> Bool { !(0...Self.freshFor(source)).contains(Date().timeIntervalSince(date)) }
        let stale = lists.filter {
            // One waiting to be converted again blocks nothing meanwhile, however lately it was updated: opened offline
            // after such an update of Ufolio, its lists stayed out for up to a day.
            $0.enabled && $0.sourceURL != nil && ($0.isOutdated || due($0.updatedAt, $0.sourceURL)) && due($0.triedAt ?? .distantPast, $0.sourceURL)
                && !(HaGeZi.isManaged($0) && !HaGeZi.isWanted($0.sourceURL))
        }
        for (i, list) in stale.prefix(10).enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 45) { [weak self] in
                // Not skipped while another list is being set up: importFromWeb queues it (a big
                // list taking longer than the 45 seconds between them left the rest a day old).
                // Removed while it waited: it stays removed. Switched off while it waited: it isn't
                // fetched (it used to be downloaded once more anyway).
                guard let self, Prefs.bool(Prefs.autoUpdateLists),
                      // (Nor one fetched and converted meanwhile, by the round that converts lists again after an update.)
                      self.lists.contains(where: { $0.id == list.id && $0.enabled && ($0.isOutdated || due($0.updatedAt, $0.sourceURL)) }) else { return }
                self.update(list)
            }
        }
    }

    /// How long a web list counts as up to date: a day (it was a week, while the lists change daily), and three hours
    /// for uBlock Origin's Quick fixes, which it updates as sites change their tricks.
    static func freshFor(_ source: URL?) -> TimeInterval {
        UBlockOrigin.isQuickFixes(source) ? 3 * 3_600 : 86_400
    }

    func update(_ list: FilterList) {
        guard let source = list.sourceURL else { return }
        if let i = lists.firstIndex(where: { $0.id == list.id }) {
            lists[i].triedAt = Date()
            saveLists()
        }
        importFromWeb(source, name: list.name)
    }

    private func importList(data: Data, name: String, source: URL?) async {
        await MainActor.run { self.isWorking = true; self.statusIsError = false; self.status = "Converting rules…" }
        // UTF-16 by its first two bytes (a hosts file saved as "Unicode" on Windows): read as Latin, every other letter
        // was a zero, and its rules matched nothing.
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard let text = (utf16 ? String(data: data, encoding: .utf16) : nil)
            ?? String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            await report("That file isn’t a text filter list.", error: true)
            return
        }
        do {
            let output = try await Task.detached(priority: .userInitiated) {
                // "!#if" blocks worked out in anyone's list, as in uBlock's own: read as comments, the rules for phones,
                // and both sides of each "!#else", were all taken.
                try FilterConverter.convert(text.contains("!#if") ? UBlockCore.preprocess(text).text : text)
            }.value

            // Re-adding the same list (same web address, or a file with the same name)
            // updates it in place instead of adding a duplicate.
            let listName = output.title ?? name
            let existing = await MainActor.run {
                self.lists.first {
                    source != nil ? $0.sourceURL == source : ($0.sourceURL == nil && $0.name == listName)
                }
            }
            // An update that suddenly shrinks a big list by more than half is almost certainly a
            // wrong download (a hotel or café wifi login page, say), not the real list: keep the
            // current one rather than silently losing most of its blocking. (Not a file you chose: it's the list you want,
            // and it was turned away as a bad "download".)
            let sameAsRefused = existing?.refusedCount.map { abs(output.ruleCount - $0) <= max($0 / 10, 1) } ?? false
            if let existing, source != nil, existing.ruleCount > 1_000, output.ruleCount < existing.ruleCount / 2, !sameAsRefused {
                await MainActor.run {
                    if let i = self.lists.firstIndex(where: { $0.id == existing.id }) {
                        self.lists[i].refusedCount = output.ruleCount
                        self.saveLists()
                    }
                }
                await report("“\(existing.name)” didn’t update: the download didn’t look right, so the current list was kept.", error: true)
                return
            }
            var list = existing ?? FilterList(name: name, ruleCount: 0, skippedCount: 0, format: output.format)
            list.name = output.title ?? existing?.name ?? name
            list.sourceURL = source
            list.ruleCount = output.ruleCount
            list.skippedCount = output.skipped
            list.format = output.format
            list.updatedAt = Date()
            list.converterVersion = FilterConverter.version
            list.refusedCount = nil
            let oldIdentifiers = existing?.identifiers ?? []
            list.extraParts = output.extraParts.isEmpty ? nil : output.extraParts.count
            list.fullSites = output.leanJSON == nil ? nil : output.fullSites

            let jsons = [output.json] + output.extraParts
            // The daily check found the list as it was: nothing compiled again (every list was, a few seconds of a
            // core each, and every tab set up afresh).
            if let existing, existing.converterVersion == FilterConverter.version, existing.allIdentifiers == list.allIdentifiers,
               existing.fullSites == list.fullSites {
                let files = jsons.indices.map { try? String(contentsOf: jsonFile(for: list, part: $0), encoding: .utf8) }
                let identifiers = list.allIdentifiers   // a copy: the list itself is still being changed
                let ready = await MainActor.run { identifiers.allSatisfy { self.compiled[$0] != nil } }
                if ready, files == jsons.map(Optional.some) {
                    await MainActor.run {
                        if let i = self.lists.firstIndex(where: { $0.id == existing.id }) {
                            self.lists[i].updatedAt = Date()
                            self.lists[i].refusedCount = nil
                            self.saveLists()
                        }
                    }
                    var message = "Updated “\(list.name)” — \(counted(output.ruleCount, "rule"))"
                    if output.skipped > 0 { message += " (\(counted(output.skipped, "advanced rule")) skipped)" }
                    await report(message, error: false)   // as when compiled: nothing new to say
                    return
                }
            }
            // Through counted(): a one-rule list said "Compiling 1 rules…".
            await MainActor.run { self.status = "Compiling \(counted(output.ruleCount, "rule"))…" }
            var compiledParts: [(String, WKContentRuleList)] = []
            do {
                for (part, json) in jsons.enumerated() {
                    let id = list.identifiers[part]
                    compiledParts.append((id, try await compile(id, json: json)))
                }
            } catch {
                // A split list whose later part failed: the parts already compiled are put back as they were, from
                // the list's own rule files (kept untouched until every part had compiled). It was left with the new
                // first part and the old second, or none, from the next launch on.
                for (part, (id, _)) in compiledParts.enumerated() {
                    if oldIdentifiers.contains(id), let old = try? String(contentsOf: jsonFile(for: list, part: part), encoding: .utf8) {
                        _ = try? await compile(id, json: old)
                    } else {
                        await MainActor.run { self.store.removeContentRuleList(forIdentifier: id) { _ in } }
                    }
                }
                throw error
            }
            for (part, json) in jsons.enumerated() {
                try json.write(to: jsonFile(for: list, part: part), atomically: true, encoding: .utf8)
            }
            // The lean copy, once the list itself is in. Refused, or not written: pages get the whole list.
            if let lean = output.leanJSON {
                if let copy = try? await compile(list.leanIdentifier, json: lean),
                   (try? lean.write(to: leanFile(for: list), atomically: true, encoding: .utf8)) != nil {
                    compiledParts.append((list.leanIdentifier, copy))
                } else {
                    list.fullSites = nil
                }
            }

            let finished = list
            let parts = compiledParts
            // Removed while it was updating: leave it removed (it used to come straight back). Removed while it was
            // still downloading too: no list had its address by then, so it came back as a new one.
            let removedMeanwhile = await MainActor.run {
                (existing != nil && !self.lists.contains { $0.id == finished.id }) || (source != nil && self.removedWhileDownloading == source)
                    // uBlock Origin switched off while its list was first downloading (not in the lists yet, so there
                    // was nothing to remove): it was added anyway, and blocked with the switch off. Only a first
                    // download: an update to a uBlock list you'd added yourself had its rules and files deleted while
                    // it stayed in your lists, and it blocked nothing from the next launch.
                    || (existing == nil && UBlockOrigin.isManaged(source) && !UBlockOrigin.isOn)
            }
            if removedMeanwhile {
                let ids = parts.map(\.0)
                await MainActor.run { for id in ids { self.store.removeContentRuleList(forIdentifier: id) { _ in } } }
                for part in finished.identifiers.indices { try? FileManager.default.removeItem(at: jsonFile(for: finished, part: part)) }
                try? FileManager.default.removeItem(at: leanFile(for: finished))
                await report("“\(finished.name)” was removed.", error: false)
                return
            }
            await MainActor.run {
                for (id, compiledList) in parts { self.compiled[id] = compiledList }
                if finished.fullSites == nil, existing?.fullSites != nil { self.removeLean(of: finished) }
                // Parts a smaller update no longer needs.
                for id in oldIdentifiers where !finished.identifiers.contains(id) {
                    self.compiled[id] = nil
                    self.store.removeContentRuleList(forIdentifier: id) { _ in }
                }
                // …and their rule files (megabytes each), which were kept for good.
                for part in finished.identifiers.count..<max(finished.identifiers.count, oldIdentifiers.count) {
                    try? FileManager.default.removeItem(at: self.jsonFile(for: finished, part: part))
                }
                if let i = self.lists.firstIndex(where: { $0.id == finished.id }) {
                    // Keep the on/off switch as it is now (it may have changed while updating).
                    var updated = finished
                    // A file's list turned off for its old conversion (see prepare) is back on: imported again, as asked,
                    // it stayed off.
                    updated.enabled = self.lists[i].enabled || (source == nil && existing?.isOutdated == true)
                    self.lists[i] = updated
                } else {
                    self.lists.append(finished)
                }
                // A HaGeZi list that finished after you'd chosen another (or none) goes straight away:
                // both used to end up installed.
                // Only the lists HaGeZi's settings look after: one you added yourself stays.
                if HaGeZi.isManaged(finished), !HaGeZi.isWanted(finished.sourceURL) {
                    self.lists.removeAll { $0.id == finished.id }
                    self.fullSitesOf[finished.id] = nil   // its sites' set stayed for good
                    self.removeLean(of: finished)
                    for (part, id) in finished.identifiers.enumerated() {
                        self.compiled[id] = nil
                        self.store.removeContentRuleList(forIdentifier: id) { _ in }
                        try? FileManager.default.removeItem(at: self.jsonFile(for: finished, part: part))
                    }
                }
                self.saveLists()
                self.refresh()
            }
            var message = "\(existing == nil ? "Added" : "Updated") “\(finished.name)” — \(counted(output.ruleCount, "rule"))"
            if output.skipped > 0 { message += " (\(counted(output.skipped, "advanced rule")) skipped)" }
            await report(message, error: false)
        } catch {
            await report(error.localizedDescription, error: true)
        }
    }

    private func compile(_ identifier: String, json: String) async throws -> WKContentRuleList {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.main.async {
                self.store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
                    if let list {
                        continuation.resume(returning: list)
                    } else {
                        continuation.resume(throwing: error ?? NSError(domain: "Ufolio", code: 1, userInfo: [
                            NSLocalizedDescriptionKey: "WebKit couldn’t use this list.",
                        ]))
                    }
                }
            }
        }
    }

    /// Lists from the web waiting for the one being set up to finish.
    private var waiting: [(url: URL, name: String?)] = []

    /// Drops lists still waiting to download (a HaGeZi level you've since changed your mind about).
    func cancelWaiting(where unwanted: (URL) -> Bool) { waiting.removeAll { unwanted($0.url) } }
    /// The web list being set up right now, if any.
    private var downloading: URL?
    /// `downloading`'s list was removed before it finished: it isn't added back.
    private var removedWhileDownloading: URL?

    private func report(_ message: String, error: Bool) async {
        await MainActor.run {
            defer {
                // Next in line, if any (after this one's message has been shown).
                if !self.waiting.isEmpty {
                    let next = self.waiting.removeFirst()
                    self.importFromWeb(next.url, name: next.name)
                }
            }
            self.isWorking = false
            self.downloading = nil
            self.status = message
            self.statusIsError = error
        }
    }

    func setEnabled(_ list: FilterList, _ enabled: Bool) {
        guard let i = lists.firstIndex(where: { $0.id == list.id }) else { return }
        lists[i].enabled = enabled
        // Switched off while queued for its refresh: taken out of the queue, or it was still downloaded once.
        if !enabled, let url = list.sourceURL { waiting.removeAll { $0.url == url } }
        saveLists()
        refresh()
        // Left unconverted while it was off (see prepare): fetched again now, so it blocks once more.
        if enabled, lists[i].isOutdated, let source = lists[i].sourceURL { importFromWeb(source, name: lists[i].name) }
    }

    func remove(_ list: FilterList) {
        lists.removeAll { $0.id == list.id }
        if let url = list.sourceURL { waiting.removeAll { $0.url == url } }   // nor fetched again from the queue
        if let url = list.sourceURL, url == downloading { removedWhileDownloading = url }   // nor added back as it arrives
        for id in list.allIdentifiers { compiled[id] = nil }
        fullSitesOf[list.id] = nil   // the list's sites, kept as a set: it stayed for good once the list had gone
        saveLists()
        refresh()
        if list.fullSites != nil { removeLean(of: list) }
        for (part, id) in list.identifiers.enumerated() {
            try? FileManager.default.removeItem(at: jsonFile(for: list, part: part))
            store.removeContentRuleList(forIdentifier: id) { _ in }
        }
    }
}

// MARK: - Built-in protection

enum BuiltInRules: String, CaseIterable {
    case ads, trackers, thirdPartyCookies, httpsUpgrade, strict, allCookies, thirdPartyScripts, annoyances, chatWidgets
    case miners   // crypto-miners (see HeavyPageGuard)

    /// Named after the rules themselves, so an update that changes them compiles them afresh.
    /// (It used to be a fixed name: WebKit kept serving the first compiled copy, so new and
    /// improved rules from later updates never reached anyone who already had Ufolio.)
    /// Worked out once per build of Ufolio and remembered, so launching doesn't rebuild every
    /// rule list just to name it.
    var identifier: String {
        if let known = Self.identifiers[self] { return known }
        let id = Self.remembered[rawValue] ?? "hush-\(rawValue)-" + Self.fingerprint(json)
        Self.identifiers[self] = id
        if Self.remembered[rawValue] != id {
            Self.remembered[rawValue] = id
            UserDefaults.standard.set(Self.remembered, forKey: Self.rememberedKey)
        }
        return id
    }
    private static var identifiers: [BuiltInRules: String] = [:]

    private static let rememberedKey = "builtInRuleNames"
    /// This build: its version and the moment its program was made, plus any domains left out for
    /// measuring. A new build (or a test build) starts afresh.
    private static let build: String = {
        let info = Bundle.main.infoDictionary
        let made = Bundle.main.executableURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return [info?["CFBundleShortVersionString"] as? String, info?["CFBundleVersion"] as? String,
                made.map { String($0.timeIntervalSince1970) }, measureDropped.sorted().joined(separator: ",")]
            .map { $0 ?? "" }.joined(separator: "|")
    }()
    private static var remembered: [String: String] = {
        let saved = UserDefaults.standard.dictionary(forKey: rememberedKey) as? [String: String] ?? [:]
        return saved["build"] == build ? saved : ["build": build]
    }()

    /// A short, stable fingerprint of the rules (FNV-1a; the same on every launch).
    static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 36)
    }

    var json: String {
        let rules: [[String: Any]]
        switch self {
        case .ads:
            rules = Self.adDomains.filter { !Self.measureDropped.contains($0) }.map(Self.blockThirdParty) + (Self.measureDropped.contains("cosmetic") ? [] : [[
                "trigger": ["url-filter": ".*"],
                "action": ["type": "css-display-none", "selector": Self.adSelectors.joined(separator: ", ")],
            ]])
        case .trackers:
            rules = Self.trackerDomains.filter { !Self.measureDropped.contains($0) }.map(Self.blockThirdParty)
        case .thirdPartyCookies:
            rules = [[
                "trigger": ["url-filter": ".*", "load-type": ["third-party"]] as [String: Any],
                "action": ["type": "block-cookies"],
            ]]
        case .strict:
            // Strict: social widgets, fingerprinting services and tracking pings.
            rules = Self.strictDomains.map(Self.blockThirdParty) + [
                ["trigger": ["url-filter": ".*", "resource-type": ["ping"], "load-type": ["third-party"]] as [String: Any],
                 "action": ["type": "block"]],
            ]
        case .allCookies:
            rules = [[
                "trigger": ["url-filter": ".*"] as [String: Any],
                "action": ["type": "block-cookies"],
            ]]
        case .annoyances:
            // "Sign in with Google" pop-ups, push-notification prompts and newsletter pop-ups.
            rules = Self.annoyanceDomains.map(Self.blockThirdParty) + [[
                "trigger": ["url-filter": ".*"],
                "action": ["type": "css-display-none", "selector": Self.annoyanceSelectors.joined(separator: ", ")],
            ]]
        case .chatWidgets:
            rules = Self.chatDomains.map(Self.blockThirdParty)
        case .miners:
            rules = HeavyPageGuard.minerRules
        case .thirdPartyScripts:
            rules = [[
                "trigger": ["url-filter": ".*", "resource-type": ["script"], "load-type": ["third-party"]] as [String: Any],
                "action": ["type": "block"],
            ]]
        case .httpsUpgrade:
            // Never for devices on your own network: IP addresses (192.168.1.1), IPv6 addresses,
            // one-word names (http://router, http://nas:5000) and home-network names. Routers,
            // printers and NAS boxes rarely have https, and used to fail to open at all.
            rules = [[
                // WebKit's "*" is "this domain and its subdomains" ("*local"): "*.local" named a domain ".local" and
                // exempted nothing, so nas.local and router.lan were sent to https and didn't open.
                "trigger": ["url-filter": "^http://", "unless-domain": ["*localhost", "*local", "*test",
                                                                       "*lan", "*home", "*home.arpa", "*internal"]] as [String: Any],
                "action": ["type": "make-https"],
            ], [
                "trigger": ["url-filter": #"^http://[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+[:/]"#],
                "action": ["type": "ignore-previous-rules"],
            ], [
                "trigger": ["url-filter": #"^http://\["#],
                "action": ["type": "ignore-previous-rules"],
            ], [
                "trigger": ["url-filter": "^http://[^./:]+[:/]"],
                "action": ["type": "ignore-previous-rules"],
            ]]
        }
        // Sorted keys: otherwise the text (and so the identifier) changed on every launch, and
        // WebKit compiled every built-in list again each time Ufolio opened.
        let data = try! JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }

    /// For measuring only: domains left out of the built-in lists (UFOLIO_DROP_DOMAINS=a.com,b.com).
    static let measureDropped = Set((TestHooks.value("UFOLIO_DROP_DOMAINS") ?? "").split(separator: ",").map(String.init))

    static func blockThirdParty(_ domain: String) -> [String: Any] {
        [
            "trigger": [
                "url-filter": FilterConverter.domainFilter(domain),
                "load-type": ["third-party"],
            ] as [String: Any],
            "action": ["type": "block"],
        ]
    }

    static let adDomains = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "googletagservices.com",
        "adservice.google.com", "imasdk.googleapis.com",
        "adnxs.com", "adsrvr.org", "advertising.com", "amazon-adsystem.com", "adform.net", "adroll.com",
        "criteo.com", "criteo.net", "casalemedia.com", "openx.net", "pubmatic.com", "rubiconproject.com",
        "smartadserver.com", "taboola.com", "outbrain.com", "revcontent.com", "mgid.com", "media.net",
        "teads.tv", "triplelift.com", "sharethrough.com", "33across.com", "indexww.com", "yieldmo.com",
        "contextweb.com", "bidswitch.net", "sovrn.com", "lijit.com", "gumgum.com", "spotxchange.com",
        "spotx.tv", "springserve.com", "zedo.com", "adition.com", "adtech.com", "yieldlab.net",
        "adzerk.net", "carbonads.com", "buysellads.com", "propellerads.com", "popads.net", "popcash.net",
        "exoclick.com", "juicyads.com", "trafficjunky.net", "adsterra.com", "hilltopads.net",
        "admob.com", "applovin.com", "unityads.unity3d.com", "inmobi.com", "smaato.net", "mopub.com",
        "serving-sys.com", "flashtalking.com", "innovid.com", "moatads.com", "doubleverify.com",
        "adsafeprotected.com", "ads.yahoo.com", "advertising.yahoo.com", "ads.twitter.com",
        "ads-api.twitter.com", "ads.linkedin.com", "ads.pinterest.com", "ads.tiktok.com", "an.facebook.com",
        "zemanta.com",
    ]

    static let trackerDomains = [
        "google-analytics.com", "googletagmanager.com", "analytics.tiktok.com",
        "scorecardresearch.com", "quantserve.com", "quantcount.com", "chartbeat.com", "chartbeat.net",
        "hotjar.com", "mouseflow.com", "crazyegg.com", "fullstory.com", "luckyorange.com",
        "mixpanel.com", "segment.io", "segment.com", "amplitude.com", "heap.io", "heapanalytics.com",
        "kissmetrics.com", "nr-data.net", "optimizely.com", "branch.io",
        "bluekai.com", "krxd.net", "demdex.net", "omtrdc.net", "everesttech.net", "agkn.com",
        "rlcdn.com", "exelator.com", "eyeota.net", "tapad.com", "mathtag.com", "adsymptotic.com",
        "bounceexchange.com", "bouncex.net", "parsely.com", "statcounter.com", "clicky.com",
        "addthis.com", "sharethis.com", "yieldify.com", "liadm.com", "id5-sync.com",
        "connect.facebook.net", "pixel.facebook.com", "bat.bing.com", "clarity.ms",
        "static.ads-twitter.com", "snap.licdn.com", "px.ads.linkedin.com", "ct.pinterest.com",
        "sc-static.net", "tr.snapchat.com",
    ]

    static let strictDomains = [
        "platform.twitter.com", "platform.x.com", "syndication.twitter.com", "widgets.pinterest.com",
        "assets.pinterest.com", "platform.linkedin.com", "static.addtoany.com", "s7.addthis.com",
        "fingerprintjs.com", "fpjs.io", "fpcdn.io", "fpnpmcdn.net", "tiqcdn.com", "ensighten.com",
        "js-agent.newrelic.com", "ingest.sentry.io", "cdn.mxpnl.com", "js.hs-analytics.net",
        "googleoptimize.com", "cdn.segment.com", "cdn.heapanalytics.com", "static.hotjar.com",
        "sb.scorecardresearch.com", "cdn.taboola.com", "widgets.outbrain.com",
    ]

    /// Push-notification and newsletter pop-up services. (Google's One Tap is hidden rather than
    /// blocked, so "Sign in with Google" buttons keep working.)
    static let annoyanceDomains = [
        "cdn.onesignal.com", "onesignal.com", "pushcrew.com", "pushengage.com", "izooto.com", "webpushr.com",
        "aimtell.com", "pushowl.com", "notix.io", "subscribers.com", "truepush.com", "gravitec.net",
        "widget.privy.com", "load.sumo.com", "a.omappapi.com", "poptin.com", "loader.wisepops.com",
        "a.mailmunch.co", "my.hellobar.com", "sleeknotecustomerscripts.sleeknote.com", "l.getsitecontrol.com",
    ]
    static let annoyanceSelectors = [
        "#credential_picker_container", "#credential_picker_iframe", "iframe[src*='accounts.google.com/gsi/iframe']",
        "#onesignal-slidedown-container", "#onesignal-bell-container", "#onesignal-popover-container",
        ".pushcrew-chrome-style-notification", "#pe-subscribe-popup", ".izooto-optin",
    ]
    static let chatDomains = [
        "widget.intercom.io", "js.intercomcdn.com", "js.driftt.com", "embed.tawk.to", "client.crisp.chat",
        "wchat.freshchat.com", "cdn.livechatinc.com", "code.tidio.co", "js.usemessages.com", "static.olark.com",
    ]

    static let adSelectors = [
        "ins.adsbygoogle", ".adsbygoogle", "[id^='google_ads_iframe']", "[id^='div-gpt-ad']",
        "[data-google-query-id]", ".ad-slot", ".ad-banner", ".ad-container", ".adsbox",
        ".advertisement", "[aria-label='Advertisement']", ".taboola", "[id^='taboola-']",
        ".OUTBRAIN", "[data-widget-id^='outbrain']", ".sponsored-content",
    ]

    /// What a blocked request counts as in the statistics.
    enum Category { case ads, trackers, lists, other }

    static func category(of identifier: String) -> Category {
        // A copy that lets some companies through on a site counts as the list it was made from.
        let identifier = identifier.hasPrefix("ufolio-allow-") ? String(identifier.dropFirst("ufolio-allow-".count)) : identifier
        if identifier.hasPrefix("hush-ads") || identifier.hasPrefix("hush-annoyances") || identifier.hasPrefix("hush-chatWidgets") { return .ads }
        // Third-party scripts count as trackers (they used to fall under "other" and weren't counted), and so do
        // crypto-miners (a stopped miner showed nowhere on the card, nor in the totals).
        if identifier.hasPrefix("hush-trackers") || identifier.hasPrefix("hush-strict") || identifier.hasPrefix("hush-thirdPartyScripts")
            || identifier.hasPrefix("hush-miners") { return .trackers }
        if identifier.hasPrefix("hush-list-") { return .lists }
        if identifier.hasPrefix("ufolio-remote-") { return .ads }   // the rules pack's extra blocked domains
        return .other
    }
}

enum UserScripts {
    /// Global Privacy Control: tells sites you don't want your data sold or shared.
    static let globalPrivacyControl = WKUserScript(
        source: "try{Object.defineProperty(Navigator.prototype,'globalPrivacyControl',{get:()=>true,configurable:true})}catch(e){}",
        injectionTime: .atDocumentStart, forMainFrameOnly: false)

    static let cookieBannerSelectors = [
        "#onetrust-consent-sdk", "#onetrust-banner-sdk", "#CybotCookiebotDialog", "#CybotCookiebotDialogBodyUnderlay",
        "#qc-cmp2-container", ".qc-cmp2-container", "#didomi-host", ".fc-consent-root", "[id^='sp_message_container']",
        "#usercentrics-root", "#truste-consent-track", "#truste-consent-content", ".truste_overlay", ".truste_box_overlay",
        "#cookie-law-info-bar", ".cc-window", ".cc-banner", "#cookiescript_injected", "#cmpbox", "#cmpbox2",
        ".cmp-root", "#consent_blackbar", "#iubenda-cs-banner", ".osano-cm-window", "#termly-code-snippet-support",
        "#hs-eu-cookie-confirmation", ".evidon-banner", "#gdpr-consent-tool-wrapper", "#cookie-banner", ".cookie-banner",
    ]

    /// Closes up the gaps blocked ads leave behind, so the page lays out as if the ad was never
    /// there: empty ad slots that keep their reserved height, "Advertisement" captions and "Hide
    /// ad" links left on their own, and the wrappers (padding, grey backgrounds) left empty
    /// around them. Only touches elements that are clearly ads (by name) or hold nothing but ad
    /// labels — never anything with real content in it.
    static let collapseAdSpace = WKUserScript(source: #"""
    (function () {
      if (window.__hushCollapse) return; window.__hushCollapse = true;
      var AD_NAME = /(^|[\s_-])(ad|ads|advert|adverts|advertisement|advertising|adslot|adunit|adbox|adsbox|adcontainer|adwrapper|adholder|adspace|adzone|adblock-placeholder|banner-ad)([\s_-]|\d|$)/i;
      // What ad slots say around the ad itself: labels, and links to hide, report or remove it.
      var AD_CHROME = /advertisements?|advertising|sponsored( content)?|promoted|\b(hide|close|report|remove)( this)?( ad(vert(isement)?)?s?)?\b|ad ?feedback|why this ad\??|ads? by \w+|\bads?\b|skip/gi;
      var LABEL = /^\s*(advertisement|advertisements|advertising|ad|ads|sponsored|sponsored content|promoted|paid content|anzeige|werbung|publicit[ée]|publicidad|pubblicit[àa]|reclame|advertentie)\s*$/i;

      // The page's main structure is never hidden, however empty it looks.
      var KEEP = /^(BODY|HTML|MAIN|ARTICLE|HEADER|NAV|FOOTER|FORM|UL|OL|TABLE)$/;
      var was = new WeakMap(), spared = new WeakSet();
      function collapse(el) {
        was.set(el, [el.style.getPropertyValue('display'), el.style.getPropertyPriority('display')]);
        el.dataset.hushCollapsed = '1';
        el.style.setProperty('display', 'none', 'important');
      }
      function hide(el) {
        if (!el || KEEP.test(el.tagName) || el.dataset.hushCollapsed || spared.has(el)) return;
        collapse(el);
        closeUpAround(el);
      }
      // A box that was only empty because the page hadn't filled it yet shows again once it is (a part of the page that
      // arrived late stayed hidden for good).
      function reviveFilled() {
        var all = document.querySelectorAll('[data-hush-collapsed]');
        // Innermost first: what filled a box counts for the wrapper hidden with it only once the box itself shows.
        for (var i = all.length - 1; i >= 0; i--) {
          var el = all[i], old = was.get(el);
          // One named as an ad stays away however late the ad in it came, unless it's a form.
          if (!old || !(hasFields(el) || (!isAdNamed(el) && (hasLateText(el) || hasBigPicture(el) || hasLiveFrame(el))))) continue;
          spared.add(el);
          delete el.dataset.hushCollapsed;
          el.style.removeProperty('display');
          if (old[0]) el.style.setProperty('display', old[0], old[1]);
        }
      }
      function hasBigPicture(el) {
        var all = el.querySelectorAll('img');
        for (var i = 0; i < all.length; i++) if (all[i].naturalWidth > 100 && all[i].naturalHeight > 100 && isOwn(all[i], el)) return true;
        return false;
      }
      // In the hidden box itself, not in an ad's box hidden inside it.
      function isOwn(node, el) { return node.closest('[data-hush-collapsed]') === el; }
      function hasLateText(el) {
        if (!hasRealText(el)) return false;
        var inner = el.querySelectorAll('[data-hush-collapsed]'), all = el.querySelectorAll('*');
        if (!inner.length) return true;
        for (var i = 0, n = Math.min(all.length, 400); i < n; i++) {
          if (NOT_TEXT.test(all[i].nodeName) || !isOwn(all[i], el)) continue;
          for (var t = all[i].firstChild; t; t = t.nextSibling) {
            if (t.nodeType === 3 && t.nodeValue.trim().length > 2 && !LABEL.test(t.nodeValue.trim())) return true;
          }
        }
        return false;
      }
      // Boxes to type in: a classified site's own form ("ad-title", "ad-description") is named like an ad.
      var FIELDS = 'input:not([type="hidden"]), select, textarea';
      function hasFields(el) { return el.matches(FIELDS) || !!el.querySelector(FIELDS); }
      // A frame with something in it (a video, a map). Another site's page can't be looked into; a blocked frame is
      // left with an empty document that can. One that loads when scrolled to hasn't had its chance.
      function isLive(frame) {
        if (isAdNamed(frame)) return false;
        if (frame.tagName !== 'IFRAME' || frame.loading === 'lazy') return true;
        try { var d = frame.contentDocument; return !d || !!(d.body && d.body.childElementCount); } catch (e) { return true; }
      }
      function hasLiveFrame(el) {
        var all = el.querySelectorAll('iframe, object, embed');
        for (var i = 0; i < all.length; i++) if (isLive(all[i]) && (!el.dataset.hushCollapsed || isOwn(all[i], el))) return true;
        return false;
      }
      // What hasRealContent doesn't see, in a box that isn't an ad's own: fields, live frames, players and drawings (a
      // search box, an embedded video or a logo beside an ad went with it).
      function holdsMore(el) {
        var all = el.querySelectorAll(FIELDS + ', iframe, object, embed, audio, svg');
        for (var i = 0; i < all.length; i++) {
          var m = all[i], r = m.getBoundingClientRect();
          if (!r.width || !r.height || m.closest('[data-hush-collapsed]')) continue;
          if (m.matches(FIELDS)) return true;
          if (r.width * r.height > 1600 && (!/^(IFRAME|OBJECT|EMBED)$/.test(m.tagName) || isLive(m))) return true;
        }
        return false;
      }
      // The wrapper an ad sat in, left with only padding or a grey background: it goes too
      // (up to three levels), once nothing in it shows any more.
      function closeUpAround(el) {
        var node = el.parentElement;
        for (var depth = 0; depth < 3 && node && !KEEP.test(node.tagName); depth++, node = node.parentElement) {
          if (node.dataset.hushCollapsed || spared.has(node)) return;
          var kids = node.children, shown = false;
          for (var i = 0; i < kids.length; i++) {
            var k = kids[i];
            if (k.dataset.hushCollapsed || /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|LINK|META)$/.test(k.tagName)) continue;
            var r = k.getBoundingClientRect();
            if (r.width > 0 && r.height > 0 && hasRealContent(k)) { shown = true; break; }
          }
          if (shown || hasRealContent(node) || hasPicture(node) || holdsMore(node)) return;
          collapse(node);
        }
      }
      // A CSS background picture (a hero banner, say) is content, unless the box is named as an ad.
      function hasPicture(el) {
        var bg = getComputedStyle(el).backgroundImage;
        return bg && bg !== 'none' && bg.indexOf('url(') >= 0 && !isAdNamed(el);
      }
      // textContent, not innerText: innerText makes the page lay itself out again.
      // Read only as far as it's needed (past 160 letters is real content either way): the whole text of each
      // candidate and its wrappers was read every time, over and over on a long page.
      // Not the code of a <script> or <style> inside it: ad slots carry their own (googletag.cmd.push…), which read
      // as real content, so those slots never closed up.
      var NOT_TEXT = /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE)$/;
      var TEXT_ONLY = { acceptNode: function (n) { var p = n.parentNode; return p && NOT_TEXT.test(p.nodeName) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT; } };
      function ownText(el) {
        var walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, TEXT_ONLY), text = '', letters = 0;
        while (walker.nextNode()) {
          var value = walker.currentNode.nodeValue;
          text += value;
          letters += value.replace(/\s+/g, '').length;
          if (letters > 170) break;
        }
        text = text.replace(/\s+/g, ' ').trim();
        return text.length > 170 ? text.slice(0, 170) : text;
      }
      // "Real content": visible text that isn't just an ad label, or a loaded image/video.
      function hasRealText(el) {
        var text = ownText(el);
        if (!text || LABEL.test(text)) return false;
        return text.length > 160 || text.replace(AD_CHROME, '').replace(/[\s·|•×✕-]+/g, '').trim().length > 2;
      }
      function hasRealContent(el) {
        if (hasRealText(el)) return true;
        var media = el.querySelectorAll('img, video, picture, canvas');
        for (var i = 0; i < media.length; i++) {
          var m = media[i], r = m.getBoundingClientRect();
          if (r.width > 40 && r.height > 40 && !(m.tagName === 'IMG' && m.naturalWidth === 0)) return true;
        }
        return false;
      }
      function isAdNamed(el) {
        var name = (typeof el.className === 'string' ? el.className : '') + ' ' + (el.id || '');
        return AD_NAME.test(name) || el.hasAttribute('data-ad') || el.hasAttribute('data-ad-slot') ||
               el.hasAttribute('data-adunit') || el.hasAttribute('data-google-query-id') ||
               (el.id || '').indexOf('google_ads') === 0 || (el.id || '').indexOf('div-gpt-ad') === 0;
      }

      // Standard ad-slot heights (IAB sizes). An empty box reserving one of these (or one plus
      // room for an "Advertisement" label above it), on a page where ads were blocked, is
      // almost certainly a dead ad slot.
      var AD_HEIGHTS = [50, 60, 90, 100, 250, 280, 600];
      function reservesAdHeight(h) {
        for (var i = 0; i < AD_HEIGHTS.length; i++) if (h >= AD_HEIGHTS[i] - 2 && h <= AD_HEIGHTS[i] + 44) return true;
        return false;
      }
      // Links and buttons that are only the slot's own "Hide ad" / "Report ad" don't count.
      function hasControls(el) {
        var all = el.querySelectorAll('a[href], button, input, select, textarea, video, canvas, svg');
        for (var i = 0; i < all.length; i++) {
          var t = (all[i].textContent || '').replace(AD_CHROME, '').replace(/[\s·|•×✕-]+/g, '');
          if (t.length > 0 || /^(INPUT|SELECT|TEXTAREA|VIDEO|CANVAS)$/.test(all[i].tagName)) return true;
        }
        return false;
      }
      function isDeadSlot(el) {
        var cs = getComputedStyle(el);
        var reserved = Math.max(parseFloat(cs.minHeight) || 0, /px$/.test(el.style.height) ? parseFloat(el.style.height) : 0);
        if (!reservesAdHeight(Math.round(reserved))) return false;
        if (hasControls(el) || hasPicture(el) || hasLiveFrame(el)) return false;
        return !hasRealContent(el);
      }
      // In slices of a few milliseconds of idle time, not one pass over every box: a page with
      // thousands of them took a whole frame or more, mid-load, when you're likely scrolling.
      function sweepDeadSlots(deadline) {
        if (!window.__hushAdsBlocked) return;
        var boxes = document.querySelectorAll('div, section, aside'), i = 0;
        (function slice(d) {
          var until = Date.now() + 6;
          var left = function () { return d && d.timeRemaining ? d.timeRemaining() > 1 : Date.now() < until; };
          for (; i < boxes.length && left(); i++) {
            var el = boxes[i];
            if (!el.dataset.hushCollapsed && el.offsetParent !== null && isDeadSlot(el)) hide(el);
          }
          if (i < boxes.length) idle(slice);
        })(deadline);
      }
      // Nothing happens until Hush reports a blocked ad on this page (pages without ads pay nothing).
      var active = false, sweeps = 0;
      var idle = window.requestIdleCallback || function (f) { return setTimeout(f, 200); };
      window.__hushSweep = function () {
        if (!active) {
          active = true;
          listen();
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start); else start();
        }
        // Through the same pacing as every other scan (once every 0.8 s at most, never while you
        // scroll, 15 a page), not straight away: it ran at the 1st, 5th and 20th blocked request.
        deadToo = true;
        schedule();
      };
      // The page has finished loading on a site the Force Field protects: if it has ad slots (a
      // quick look for the markers ad code leaves), the empty ones close up even though nothing
      // was blocked. A page without any pays for one lookup.
      var SLOT_MARKERS = '[data-ad-slot], [data-ad], [data-adunit], [data-google-query-id], [id^="div-gpt-ad"], ' +
        '[id^="google_ads"], .adsbygoogle, [class*="ad-slot"], [class*="adslot"], [class*="ad-container"], [class*="advert"]';
      window.__hushEmptySlots = function () {
        if (active || !document.querySelector(SLOT_MARKERS)) return;
        window.__hushSweep();
      };
      function start() {
        if (!document.body) return;
        observer = new MutationObserver(schedule);
        observer.observe(document.body, { childList: true, subtree: true });
        window.addEventListener('load', function () { setTimeout(window.__hushSweep, 1500); });
        schedule();
      }

      // Only names where "ad" starts a word, as AD_NAME needs: "ad" anywhere matched nearly every element on a
      // page ("header", "shadow", "loading").
      var CANDIDATES = ['class', 'id'].map(function (a) {
        return '[' + a + '^="ad" i], [' + a + '*=" ad" i], [' + a + '*="-ad" i], [' + a + '*="_ad" i]';
      }).join(', ') + ', [data-ad], [data-ad-slot], [data-adunit], [data-google-query-id]';
      // In slices of idle time, as sweepDeadSlots: a long page's candidates were all looked at in one go.
      function sweep(deadline, then) {
        // 1. Containers named as ads that now hold nothing real (blocked or never filled).
        reviveFilled();
        var candidates = document.querySelectorAll(CANDIDATES), i = 0;
        (function slice(d) {
          var until = Date.now() + 6;
          var left = function () { return d && d.timeRemaining ? d.timeRemaining() > 1 : Date.now() < until; };
          for (; i < candidates.length && left(); i++) {
            var el = candidates[i];
            if (el.dataset.hushCollapsed || !isAdNamed(el)) continue;
            if (!hasRealContent(el) && !hasFields(el)) hide(el);
          }
          if (i < candidates.length) { idle(slice); return; }
          captions();
          if (then) then();
        })(deadline);
      }
      // A word set apart in a line of text ("click <b>Ads</b> to…"), not a caption: it vanished from the sentence.
      function inSentence(el) {
        for (var n = el.parentElement ? el.parentElement.firstChild : null; n; n = n.nextSibling) {
          if (n.nodeType === 3 && !LABEL.test(n.nodeValue) && n.nodeValue.replace(/[\s·|•:–—-]+/g, '').length > 0) return true;
        }
        return false;
      }
      function captions() {
        // 2. Lone "Advertisement" captions, plus the empty wrapper around them. Walking every
        // text node is the costly part, so only on the first few sweeps (captions arrive early).
        // Nor on a page with no <body> (an SVG or XML file opened on its own): the walk threw there, every sweep.
        if (sweeps > 6 || !document.body) return;
        var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
          acceptNode: function (n) { return LABEL.test(n.nodeValue) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP; }
        });
        var labels = [];
        while (walker.nextNode()) labels.push(walker.currentNode.parentElement);
        labels.forEach(function (label) {
          if (!label || label.dataset.hushCollapsed) return;
          // A link or menu item that says "Advertising" (a footer's "Advertise with us") is the site's own, not a caption.
          // Nor are a heading, a table's or list's entry, or a field's label ("Advertising" in a privacy page's headings).
          if (label.closest('a[href], button, nav, footer, [role="navigation"], [role="menu"], h1, h2, h3, h4, h5, h6, th, label, legend, option, dt, [role="heading"], [role="tab"]')
              || /^(TD|LI)$/.test(label.tagName)) return;
          // Climb to the largest ancestor (max 4 levels) that still holds nothing but the label.
          var target = label, node = label;
          for (var depth = 0; depth < 4 && node.parentElement && node.parentElement !== document.body; depth++) {
            node = node.parentElement;
            if (hasRealContent(node) || holdsMore(node)) break;
            target = node;
          }
          if (!hasRealContent(target) && !inSentence(target)) hide(target);
        });
      }

      // At most one scan every 0.8 s, in idle time, never in a background tab, never while you're
      // scrolling (it waits for a pause, so it can't cost a frame), and at most 15 per page
      // (endless feeds stop costing anything after that).
      var timer = null, lastScroll = 0, observer = null, deadToo = false;
      function scrolled() { lastScroll = Date.now(); }
      function schedule() {
        if (sweeps >= 15) {   // done with this page: nothing more is heard (scrolling was, for as long as it stayed open)
          if (observer) { observer.disconnect(); observer = null; }
          window.removeEventListener('scroll', scrolled, { capture: true });
          return;
        }
        if (!active || timer || document.hidden) return;
        timer = setTimeout(function run() {
          if (Date.now() - lastScroll < 400) { timer = setTimeout(run, 400); return; }
          timer = null; sweeps++;
          var dead = deadToo; deadToo = false;
          idle(function (d) { sweep(d, dead ? function () { sweepDeadSlots(); } : null); });
        }, 800);
      }
      // Listened for only once there's something to tidy: on every page, they were heard for nothing.
      function listen() {
        window.addEventListener('scroll', scrolled, { passive: true, capture: true });
        document.addEventListener('visibilitychange', function () { if (!document.hidden) schedule(); });
      }
    })();
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)

    /// Clicks "Reject all" on cookie-consent pop-ups (OneTrust, Cookiebot, Didomi, Quantcast,
    /// Usercentrics, Sourcepoint, TrustArc and lookalikes). It only ever clicks inside a recognised
    /// consent pop-up, and only buttons whose text clearly means reject/decline.
    static let rejectCookieBanners = WKUserScript(source: #"""
    (function () {
      if (window.__hushReject) return; window.__hushReject = true;
      // In a frame inside the page, only a consent tool's own frame (Sourcepoint, TrustArc…):
      // pages are full of ad, video and widget frames, and each one used to search itself for
      // a pop-up a dozen times.
      if (window !== window.top &&
          !/consent|cmp|privacy|cookie|gdpr|sp_message|sourcepoint|trustarc|truste|didomi|onetrust|usercentrics|quantcast|fundingchoices/i
            .test(location.href + ' ' + window.name)) return;
      // Direct "reject" buttons of the big consent tools.
      var DIRECT = [
        '#onetrust-reject-all-handler', '.ot-pc-refuse-all-handler',
        '#CybotCookiebotDialogBodyButtonDecline', '#CybotCookiebotDialogBodyLevelButtonLevelOptinDeclineAll',
        '#didomi-notice-disagree-button', '.didomi-continue-without-agreeing',
        'button[data-testid="uc-deny-all-button"]', '#truste-consent-required', '.truste-consent-required',
        '.cc-deny', '.cmpboxbtnno', '#cookiescript_reject', '.iubenda-cs-reject-btn', '.osano-cm-denyAll',
        '[data-cookiefirst-action="reject"]', '.fc-cta-do-not-consent', '#hs-eu-decline-button',
        'button[mode="secondary"][aria-label*="reject" i]', '.sp_choice_type_REJECT_ALL', '.sp_choice_type_13'
      ];
      // Where consent pop-ups live; generic text matching only happens inside these.
      var CONTAINERS = '[id*="cookie" i], [class*="cookie" i], [id*="consent" i], [class*="consent" i], ' +
        '[id*="gdpr" i], [class*="gdpr" i], [id*="cmp" i], [class*="cmp" i], [id^="sp_message"], [class*="privacy-banner" i], ' +
        '[aria-label*="cookie" i], [aria-label*="consent" i], [aria-label*="privacy" i], [role="dialog"], [aria-modal="true"]';
      var REJECT = /^\s*(reject all|reject all cookies|reject|reject non-essential( cookies)?|reject optional cookies|reject additional( cookies)?|reject unnecessary( cookies)?|decline additional( cookies)?|decline|decline all|decline optional cookies|deny|deny all|refuse|refuse all|disagree|i disagree|do not accept|don['’]t accept|necessary (cookies )?only|only necessary( cookies)?|use necessary cookies only|accept (only )?(strictly )?necessary( cookies)?|continue without (accepting|agreeing)|nur notwendige|alle ablehnen|ablehnen|tout refuser|refuser|rechazar( todo)?|rifiuta( tutto)?|weigeren|alles weigeren)\s*$/i;
      var done = false;

      function visible(el) { var r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0; }
      // Measured as the page would show it without Ufolio's hide-banners style sheet: that sheet takes the generic
      // banners (.cookie-banner, .cc-window…) off screen too, so their Reject buttons measured nothing and were never
      // pressed, leaving the choice unmade. One the site itself has put away still measures nothing.
      function shown(el) {
        if (visible(el)) return true;
        var own = document.getElementById('hush-cookie-banners'), sheet = (own && own.sheet) || window.__ufolioBannerSheet;
        if (!sheet || sheet.disabled) return false;
        sheet.disabled = true;
        try { return visible(el); } finally { sheet.disabled = false; }
      }
      function press(el) {
        if (!el || done || !shown(el)) return false;
        el.click();
        done = true;
        return true;
      }
      // A consent tool's own reject button, found by its exact id: pressed even while the tool is hidden (the
      // hide-banners style sheet takes it off screen, so it measures nothing, and it used to be skipped, leaving
      // the choice unmade: tools that count silence as yes went on tracking).
      function pressKnown(el) {
        if (!el || done || !el.isConnected || el.disabled) return false;
        el.click();
        done = true;
        return true;
      }
      function inShadow(root, sel) {
        var found = root.querySelector(sel);
        if (found) return found;
        var hosts = root.querySelectorAll('*');
        for (var i = 0; i < hosts.length; i++) {
          if (hosts[i].shadowRoot) { var f = inShadow(hosts[i].shadowRoot, sel); if (f) return f; }
        }
        return null;
      }
      function attempt() {
        if (done) return;
        // OneTrust keeps its hidden settings, Reject button and all, on pages where you've already chosen (it leaves
        // this cookie once you have): pressed there, it undid cookies you'd since allowed, on every page.
        // Cookiebot (CookieConsent) and Osano's cookieconsent (cookieconsent_status) do the same: their hidden Reject
        // was pressed on every page, turning an Allow you'd chosen back into Reject.
        var jar = '';
        try { jar = document.cookie; } catch (e) {}
        var otAnswered = /(^|;\s*)OptanonAlertBoxClosed=/.test(jar);
        var cbAnswered = /(^|;\s*)CookieConsent=/.test(jar);
        var ccAnswered = /(^|;\s*)cookieconsent_status=/.test(jar);
        for (var i = 0; i < DIRECT.length; i++) {
          var known = DIRECT[i];
          if (otAnswered && i < 2) continue;   // the first two are OneTrust's
          if (cbAnswered && known.indexOf('#CybotCookiebot') === 0) continue;
          if (ccAnswered && known === '.cc-deny') continue;
          if (pressKnown(document.querySelector(known))) return;
        }
        var uc = document.querySelector('#usercentrics-root');
        if (uc && uc.shadowRoot && pressKnown(inShadow(uc.shadowRoot, 'button[data-testid="uc-deny-all-button"]'))) return;
        var boxes = document.querySelectorAll(CONTAINERS);
        for (var b = 0; b < boxes.length; b++) {
          var box = boxes[b];
          // Only a real consent pop-up: never the whole page (a page's <body> can carry a
          // "cookie…" class), only a reasonably small box, and one that talks about cookies or
          // consent, not merely "privacy" or "tracking". Otherwise a "Decline" button in any
          // dialog (a meeting invitation, say) could have been pressed for you.
          if (box === document.body || box === document.documentElement) continue;
          var text = box.textContent || '';
          if (text.length > 6000) continue;
          // textContent, not innerText: reading innerText makes the page lay itself out again.
          if (!/cookie|consent|gdpr|datenschutz|rgpd|einwilligung|consentement/i.test(text)) continue;
          var buttons = box.querySelectorAll('button, [role="button"], a[href="#"], input[type="button"], input[type="submit"]');
          for (var k = 0; k < buttons.length; k++) {
            // Text that's only spaces (a button drawn with an icon) gives way to its value or label: it stood in for them,
            // and "Reject all" in an aria-label was never read.
            var t = ((buttons[k].textContent || '').trim() || buttons[k].value || buttons[k].getAttribute('aria-label') || '').replace(/\s+/g, ' ').trim();
            if (t.length < 40 && REJECT.test(t) && press(buttons[k])) return;
          }
        }
      }
      // Starts once the page has loaded and the browser is idle, so it never slows loading.
      // Pop-ups often appear a little late, so it looks a few more times, then stops.
      var tries = 0;
      var idle = window.requestIdleCallback || function (f) { return setTimeout(f, 150); };
      function loop() {
        if (done) return;
        // A tab opened in the background waits until you look at it (it used to give up there
        // and then, so those tabs never had their pop-up refused).
        if (document.hidden) {
          document.addEventListener('visibilitychange', function seen() {
            if (document.hidden) return;
            document.removeEventListener('visibilitychange', seen);
            loop();
          });
          return;
        }
        idle(function () {
          attempt();
          if (!done && ++tries < 12) setTimeout(loop, tries < 4 ? 400 : 1000);
        });
      }
      if (document.readyState === 'complete') loop(); else window.addEventListener('load', loop, { once: true });
    })();
    """#, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient)

    /// Hides common cookie-consent pop-ups and un-freezes page scrolling they lock.
    static let hideCookieBanners: WKUserScript = {
        let selectors = cookieBannerSelectors.joined(separator: ",")
        let source = """
        (function(){
          var sel = \(String(reflecting: selectors));
          var made = null;
          function inject(){
            var root = document.head || document.documentElement; if (!root) return false;
            var s = document.createElement('style'); s.id = 'hush-cookie-banners';
            s.textContent = sel + '{display:none!important;visibility:hidden!important}';
            root.appendChild(s);
            // A site that allows no styles written in a page leaves it without a sheet (every banner stayed): one made
            // by script does instead.
            if (!s.sheet) try {
              made = new CSSStyleSheet(); made.replaceSync(s.textContent);
              document.adoptedStyleSheets = Array.from(document.adoptedStyleSheets).concat(made);
              window.__ufolioBannerSheet = made;   // for the script that says no, which lifts it to find the buttons
            } catch (e) { made = null; }
            return true;
          }
          if (!inject()) document.addEventListener('readystatechange', inject, {once:true});
          // A banner that would have shown: there, not hidden by the site, and with something in it. An empty or
          // already-answered container (OneTrust and Cookiebot leave theirs in the page) locks nothing.
          // OneTrust leaves its boxes in the page, full, once you've chosen (it hides them with its own style sheet, and
          // leaves this cookie): read as still showing, the scroll it had locked was never handed back.
          // Each box is judged without this script's own style sheet, so a box the site has put away doesn't count.
          function showing(){
            var all = document.querySelectorAll(sel);
            if (!all.length) return false;
            var answered = false;
            try { answered = document.cookie.indexOf('OptanonAlertBoxClosed=') >= 0; } catch (e) {}
            var own = document.getElementById('hush-cookie-banners'), sheet = (own && own.sheet) || made;
            var off = !!sheet && !sheet.disabled;
            if (off) sheet.disabled = true;
            try {
              for (var i = 0; i < all.length; i++) {
                var el = all[i];
                if (answered && /onetrust/i.test(el.id)) continue;
                if (el.hidden || el.getAttribute('aria-hidden') === 'true' || el.style.display === 'none') continue;
                // Also with this script's sheet gone (removed by the page, or never added): then nothing of ours hides the box,
                // and one the site had put away counted as showing, so the scroll lock was never handed back.
                var cs = getComputedStyle(el); if (cs.display === 'none' || cs.visibility === 'hidden') continue;
                if (el.firstElementChild || (el.textContent || '').trim()) return true;
              }
              return false;
            } finally { if (off) sheet.disabled = false; }
          }
          // Only what was unlocked here, and only while the banner is there: left on for good, it broke the site's
          // own scroll lock behind its menus and pop-ups.
          var unlocked = [];
          // The click watch is only on while something is unlocked here: left on for the life of the page, every click
          // toggled the style sheet and measured the banners again.
          var watching = false;
          function watch(on){
            if (on === watching) return;
            watching = on;
            if (on) document.addEventListener('click', release, true); else document.removeEventListener('click', release, true);
          }
          function unlock(){
            if (unlocked.length || !showing()) return;
            [document.documentElement, document.body].forEach(function(el){
              if (el && getComputedStyle(el).overflow === 'hidden') { el.style.setProperty('overflow','auto','important'); unlocked.push(el); }
            });
            if (unlocked.length) watch(true);
          }
          function release(){
            if (!unlocked.length || showing()) return;
            unlocked.forEach(function(el){ el.style.removeProperty('overflow'); });
            unlocked = [];
            watch(false);
          }
          document.addEventListener('DOMContentLoaded', unlock);
          setTimeout(unlock, 1500); setTimeout(unlock, 4000); setTimeout(release, 10000);
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }()
}

// MARK: - Statistics

/// Running totals of what Hush has blocked, kept across launches.
final class BlockStats: ObservableObject {
    static let shared = BlockStats()

    @Published private(set) var ads: Int
    @Published private(set) var trackers: Int
    @Published private(set) var fromLists: Int
    @Published private(set) var since: Date
    /// Blocked in each of the last 24 hours, oldest first (the last is this hour): Force Field's chart.
    @Published private(set) var hourly: [Int]
    private var hourStamp: Int
    private var saveScheduled = false
    /// Blocked each day of the last week ("yyyy-MM-dd"): Force Field's Today and This Week.
    @Published private(set) var daily: [String: Int]
    var today: Int { Self.today(daily, now: Date()) }
    var week: Int { Self.week(daily, now: Date()) }

    private static func key(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    /// Adds a count to a day, keeping only the last 8 days.
    static func adding(_ n: Int, to daily: [String: Int], on date: Date) -> [String: Int] {
        var d = daily
        d[key(date), default: 0] += n
        let oldest = key(Calendar.current.date(byAdding: .day, value: -7, to: date) ?? date), newest = key(date)
        // Days after this one go too: counted while the clock was set ahead, they were kept until that day came round,
        // and showed as its Today and This Week.
        return d.filter { $0.key >= oldest && $0.key <= newest }
    }
    static func today(_ daily: [String: Int], now: Date) -> Int { daily[key(now)] ?? 0 }
    /// The last seven days, today included.
    static func week(_ daily: [String: Int], now: Date) -> Int {
        (0..<7).reduce(0) { sum, back in
            sum + (Calendar.current.date(byAdding: .day, value: -back, to: now).flatMap { daily[key($0)] } ?? 0)
        }
    }

    var total: Int { ads + trackers + fromLists }

    private init() {
        let d = UserDefaults.standard
        ads = d.integer(forKey: "stats.ads")
        trackers = d.integer(forKey: "stats.trackers")
        fromLists = d.integer(forKey: "stats.lists")
        let savedHours = d.array(forKey: "stats.hourly") as? [Int] ?? []
        hourly = savedHours.count == 24 ? savedHours : Array(repeating: 0, count: 24)
        hourStamp = d.integer(forKey: "stats.hourStamp")
        daily = d.dictionary(forKey: "stats.daily") as? [String: Int] ?? [:]
        if let date = d.object(forKey: "stats.since") as? Date {
            since = date
        } else {
            since = Date()
            d.set(since, forKey: "stats.since")
        }
    }

    /// Counted straight away but shown at most twice a second: on busy pages this is called for
    /// every blocked request, and each change redrew everything showing the totals.
    private var pending = (ads: 0, trackers: 0, lists: 0)
    private var publishScheduled = false

    func record(_ identifier: String) {
        switch BuiltInRules.category(of: identifier) {
        case .ads: pending.ads += 1
        case .trackers: pending.trackers += 1
        case .lists: pending.lists += 1
        case .other: return
        }
        guard !publishScheduled else { return }
        publishScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.publishPending() }
    }

    private func publishPending() {
        publishScheduled = false
        let p = pending
        pending = (0, 0, 0)
        if p.ads > 0 { ads += p.ads }
        if p.trackers > 0 { trackers += p.trackers }
        if p.lists > 0 { fromLists += p.lists }
        if p.ads + p.trackers + p.lists > 0 {
            rollHours()
            hourly[23] += p.ads + p.trackers + p.lists
            daily = Self.adding(p.ads + p.trackers + p.lists, to: daily, on: Date())
            scheduleSave()
        }
    }

    /// Moves the 24-hour window on to the current hour (hours with nothing blocked count as 0).
    func rollHours() {
        let now = Int(Date().timeIntervalSince1970 / 3600)
        let shift = now - hourStamp
        // The clock put back: stamped afresh. The chart stood still, every block piled into its last bar, until the
        // clock caught up with the hour it had been stamped with (days or years later, after a clock set far ahead).
        if shift < 0 { hourStamp = now; return }
        guard shift > 0 else { return }
        // Nothing to move (a fresh start): just the stamp, without publishing a change.
        if hourly.allSatisfy({ $0 == 0 }) { hourStamp = now; return }
        hourly = shift >= 24 ? Array(repeating: 0, count: 24) : Array(hourly.dropFirst(shift)) + Array(repeating: 0, count: shift)
        hourStamp = now
    }

    func reset() {
        pending = (0, 0, 0)
        ads = 0; trackers = 0; fromLists = 0; since = Date()
        // The chart and Today / This Week too: after a reset they still showed the old counts.
        hourly = Array(repeating: 0, count: 24)
        daily = [:]
        save()
    }

    /// Every 30 seconds at most while ads are blocked (and as Ufolio quits). Each save writes seven
    /// settings, and every window, Sync and the blocker catch up on each write: every 3 seconds
    /// that was steady background work on a busy page.
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            self?.saveScheduled = false
            self?.save()
        }
    }

    func save() {
        // Include anything counted but not shown yet (this also runs as Ufolio quits).
        if pending.ads + pending.trackers + pending.lists > 0 {
            ads += pending.ads; trackers += pending.trackers; fromLists += pending.lists
            // The chart too: these were lost from it, so the last 24 hours could read fewer than today.
            rollHours()
            hourly[23] += pending.ads + pending.trackers + pending.lists
            daily = Self.adding(pending.ads + pending.trackers + pending.lists, to: daily, on: Date())
            pending = (0, 0, 0)
        }
        let d = UserDefaults.standard
        d.set(ads, forKey: "stats.ads")
        d.set(trackers, forKey: "stats.trackers")
        d.set(fromLists, forKey: "stats.lists")
        d.set(since, forKey: "stats.since")
        d.set(hourly, forKey: "stats.hourly")
        d.set(hourStamp, forKey: "stats.hourStamp")
        d.set(daily, forKey: "stats.daily")
    }
}


// Hush Guard's state is only changed on the main thread; WebKit's compile callbacks hop back there.
extension ContentBlocker: @unchecked Sendable {}

extension Notification.Name {
    /// Settings that open pages should pick up without a reload (pop-ups, fraud warnings).
    static let ufolioLivePreferencesChanged = Notification.Name("ufolioLivePreferencesChanged")
}

/// "1 rule", "70,000 rules". Grouped as the Mac shows numbers: "Updated EasyList — 70000 rules" had none.
func counted(_ n: Int, _ noun: String) -> String { "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")" }
