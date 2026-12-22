import Foundation

/// Every setting's storage key and default. The key strings are Ufolio2's, so an updated Mac
/// keeps its settings and Sync still matches Macs on Ufolio2.
enum Prefs {
    // Browsing
    static let searchEngine = "searchEngine"
    static let searchSuggestions = "searchSuggestions"
    /// Private Browsing's own search engine, unless "also use in Private Browsing" is on.
    static let privateSearchEngine = "privateSearchEngine"
    static let privateSearchSame = "privateSearchSame"
    static let defaultZoom = "defaultZoom"
    static let tabLayout = "tabLayout"
    static let sideTabsWidth = "sideTabsWidth"
    /// Split View's left side's share of the width, as you last left the divider.
    static let splitRatio = "splitRatio"
    static let tabSleepMinutes = "tabSleepMinutes"
    /// Memory Saver: Ufolio keeps itself under a memory limit (see MemoryLimit).
    static let memorySaver = "memorySaver"
    /// Memory Saver's limit in GB; 0 is automatic (a quarter of this Mac's memory).
    static let memoryLimitGB = "memoryLimitGB"
    /// Warp, Cruise or Glide (see PerformanceMode). Each Mac its own: not synced.
    static let performanceMode = "performanceMode"
    static let reduceMotion = "reduceMotion"
    static let javaScript = "javaScriptEnabled"   // Ufolio2's key
    // AutoFill
    static let autofillPasswords = "autofillPasswords"
    static let autofillCards = "autofillCards"
    static let autofillContact = "autofillContact"
    /// When filling a saved login or card asks for Touch ID or your Mac password ("never" by default).
    static let passwordFillLock = "passwordFillLock"
    /// Settings › Passwords › Keep The Vault unlocked (VaultUnlockPeriod).
    static let vaultUnlockPeriod = "vaultUnlockPeriod"
    /// Sites you said never to save passwords for (Ufolio2's key).
    static let neverSavePasswordHosts = "neverSavePasswordHosts"
    // Updates
    static let autoInstallUpdates = "autoInstallUpdates"
    static let betaUpdates = "betaUpdates"
    // Ad blocker and privacy
    static let adBlockEnabled = "adBlockEnabled"
    static let trackerBlockEnabled = "trackerBlockEnabled"
    static let hideCookieBanners = "hideCookieBanners"
    static let collapseAdSpace = "collapseAdSpace"
    static let autoRejectCookies = "autoRejectCookies"
    static let blockThirdPartyCookies = "blockThirdPartyCookies"
    static let httpsUpgrade = "httpsUpgrade"
    static let globalPrivacyControl = "globalPrivacyControl"
    static let fraudWarning = "fraudWarning"
    static let blockPopups = "blockPopups"
    static let blockAnnoyances = "blockAnnoyances"
    static let blockChatWidgets = "blockChatWidgets"
    static let autoUpdateLists = "autoUpdateLists"
    /// Settings › Force Field › uBlock Origin: its filter lists and scriptlets, straight from its GitHub (on by default).
    static let uBlockOrigin = "uBlockOrigin"
    static let fingerprintProtection = "fingerprintProtection"
    static let deAMP = "deAMP"
    static let cleanLinks = "cleanLinks"
    static let historyRetention = "historyRetention"
    static let debounceLinks = "debounceLinks"
    static let blockingMode = "blockingMode"
    static let scriptPolicy = "scriptPolicy"
    static let fingerprintMode = "fingerprintMode"
    static let cookiePolicy = "cookiePolicy"
    static let forgetOnClose = "forgetOnClose"
    /// How long after a site's last tab closes its data is cleared, in seconds; -1 is when Ufolio quits.
    static let forgetAfter = "forgetAfter"
    /// Page cleanups (see PageCleanups): "turn off your ad blocker" walls and "open in app" banners.
    static let adWallRemover = "adWallRemover"
    static let hideAppBanners = "hideAppBanners"
    /// Heavy-page guard (see HeavyPageGuard): crypto-miners blocked, and busy background tabs named.
    static let blockMiners = "blockMiners"
    static let heavyPageWarning = "heavyPageWarning"
    /// Offers as a page says a free trial has started, or an order has gone through (see PurchaseSpotter).
    static let offerTrials = "offerTrials"
    static let offerReceipts = "offerReceipts"
    static let autoplayWaits = "autoplayWaits"
    /// Empty a tab's window.name when it moves to another site (session tracking).
    static let sessionTrackingGuard = "sessionTrackingGuard"
    /// Shred every site's data, except the sites you keep, when Ufolio quits.
    static let autoShredOnQuit = "autoShredOnQuit"
    static let lookalikeWarning = "lookalikeWarning"
    static let warnHTTP = "warnHTTP"
    static let minimumFontSize = "minimumFontSize"
    static let smoothText = "smoothText"
    static let autoCloseTabs = "autoCloseTabs"
    static let profilesEnabled = "profilesEnabled"
    static let showWebsiteColor = "showWebsiteColor"
    /// Off: white and graphite (Brand.accent). On: the Mac's accent colour.
    static let useMacAccent = "useMacAccent"
    static let headStartNotices = "headStartNotices"
    /// The notice when Force Field passes 1,000, 10,000… ads and trackers.
    static let milestoneNotices = "milestoneNotices"
    /// The Setup Guide has been through on this Mac (Ufolio2's own key: people updating from it
    /// have seen its guide and don't get this one). Not synced: each Mac is set up on its own.
    static let hasOnboarded = "hasOnboarded"
    /// Off: with tabs along the top, the tab bar shows only once there are two tabs.
    static let alwaysShowTabBar = "alwaysShowTabBar"
    /// Compact Mode (tabs along the top): the toolbar and tabs step aside until the pointer
    /// reaches the top of the window.
    static let compactMode = "compactMode"
    static let tabHighlightsLinks = "tabHighlightsLinks"
    static let styleSheet = "styleSheet"
    static let developerFeatures = "developerFeatures"
    // Appearance, tabs and speed
    static let showFullAddress = "showFullAddress"
    static let autoPictureInPicture = "autoPictureInPicture"
    static let autoPictureInPictureAway = "autoPictureInPictureAway"
    static let preloadPages = "preloadPages"
    static let pauseBackgroundMedia = "pauseBackgroundMedia"
    static let freeMemoryAutomatically = "freeMemoryAutomatically"
    static let clearCacheOnQuit = "clearCacheOnQuit"
    /// Settings › Performance › Auto Optimiser.
    static let autoOptimiser = "autoOptimiser"
    /// The arrival sound as Ufolio opens (Ufolio2's key, so its choice carries over).
    static let arrivalSound = "launchSound"
    static let commandClickTabs = "commandClickTabs"
    /// Glance: ⌥-click a link and its page floats over the one you're on.
    static let optionClickGlances = "optionClickGlances"
    static let newTabsActive = "newTabsActive"
    static let commandNumberTabs = "commandNumberTabs"
    // Settings › Tabs: opening, closing and shortcuts; Advanced › Spelling; full screen's Esc
    static let newTabsNextToCurrent = "newTabsNextToCurrent"
    static let closeGoesToLastUsed = "closeGoesToLastUsedTab"
    static let commandZReopensTab = "commandZReopensTab"
    static let confirmClosePinned = "confirmClosePinnedTab"
    static let bookmarksInNewTabs = "bookmarksInNewTabs"
    static let commandOptionNumberFavourites = "commandOptionNumberFavourites"
    static let confirmClosePictureInPicture = "confirmClosePictureInPicture"
    static let escapeKeepsFullScreen = "escapeKeepsFullScreen"
    static let checkSpellingWhileTyping = "checkSpellingWhileTyping"
    static let correctSpellingAutomatically = "correctSpellingAutomatically"
    /// Their defaults, registered with the rest (kept apart so the main list stays as it was).
    static let tabDefaults: [String: Any] = [
        newTabsNextToCurrent: true, closeGoesToLastUsed: false, commandZReopensTab: true, confirmClosePinned: false,
        bookmarksInNewTabs: false, commandOptionNumberFavourites: true, confirmClosePictureInPicture: true,
        escapeKeepsFullScreen: false, checkSpellingWhileTyping: true, correctSpellingAutomatically: false,
    ]
    static let pagesInTabs = "pagesInTabs"
    static let homepage = "homepage"
    static let newTabPage = "newTabPage"
    static let newWindowPage = "newWindowPage"
    /// What closing the last tab shows: "startPage" or "homepage" (the window stays open).
    static let lastTabPage = "lastTabPage"
    /// "lastSession" (all windows from last session) or "newWindow".
    static let opensWith = "opensWith"
    static let showBookmarkBar = "showBookmarkBar"   // Ufolio2's key
    // Suggestion sources, downloads, appearance (Settings › Search, General, Appearance)
    /// Address bar suggestions from your history, bookmarks and open tabs.
    static let suggestHistory = "suggestHistory"
    static let suggestBookmarks = "suggestBookmarks"
    static let suggestOpenTabs = "suggestOpenTabs"
    /// Where downloads go: "" for the Downloads folder, "ask", or a folder's path (see DownloadsFolder).
    static let downloadsFolder = "downloadsFolder"
    /// When finished downloads leave the list: "manually", "day" or "quit" (see DownloadAutoRemove).
    static let removeDownloads = "removeDownloads"
    /// "system", "light" or "dark" (see AppearanceChoice).
    static let appearance = "appearance"

    /// Ufolio2's defaults for the settings v5 still uses.
    static let defaults: [String: Any] = [
        historyRetention: HistoryRetention.year.rawValue,
        searchEngine: SearchEngine.google.rawValue, searchSuggestions: true, defaultZoom: 1.0,
        tabLayout: TabLayout.top.rawValue, sideTabsWidth: 253.5, splitRatio: 0.5, tabSleepMinutes: 60, memorySaver: true, memoryLimitGB: 0.0, performanceMode: PerformanceMode.cruise.rawValue, reduceMotion: false, javaScript: true,
        autofillPasswords: true, autofillCards: true, autofillContact: true, passwordFillLock: "never", vaultUnlockPeriod: "away",
        smoothText: true, privateSearchSame: true, autoCloseTabs: "manually", profilesEnabled: false, showWebsiteColor: true, useMacAccent: false, headStartNotices: true, milestoneNotices: true, hasOnboarded: false, alwaysShowTabBar: false, compactMode: false,
        autoInstallUpdates: true, betaUpdates: false,
        adBlockEnabled: true, trackerBlockEnabled: true, hideCookieBanners: true, collapseAdSpace: true,
        autoRejectCookies: true, blockThirdPartyCookies: true, httpsUpgrade: true, globalPrivacyControl: true,
        fraudWarning: true, blockPopups: true, blockAnnoyances: true, blockChatWidgets: false,
        autoUpdateLists: true, uBlockOrigin: true, fingerprintProtection: true, deAMP: true, cleanLinks: true, debounceLinks: true, forgetOnClose: false, sessionTrackingGuard: true, autoShredOnQuit: false, blockingMode: "strict",
        forgetAfter: 600, adWallRemover: true, hideAppBanners: true, blockMiners: true, heavyPageWarning: true, offerTrials: true, offerReceipts: true,
        lookalikeWarning: true, warnHTTP: false, minimumFontSize: 0, tabHighlightsLinks: false, styleSheet: "", developerFeatures: false,
        showFullAddress: false, autoPictureInPicture: true, autoPictureInPictureAway: true, preloadPages: true,
        pauseBackgroundMedia: false, freeMemoryAutomatically: true, clearCacheOnQuit: true, autoOptimiser: true, arrivalSound: true,
        commandClickTabs: true, optionClickGlances: true, newTabsActive: false, commandNumberTabs: true, pagesInTabs: "automatic", homepage: "", newTabPage: "startPage", newWindowPage: "startPage", lastTabPage: "startPage", opensWith: "lastSession",
        showBookmarkBar: true,
        suggestHistory: true, suggestBookmarks: true, suggestOpenTabs: true, downloadsFolder: "", removeDownloads: "manually", appearance: "system",
    ]

    static func register(_ store: UserDefaults = .standard) { store.register(defaults: defaults.merging(tabDefaults) { old, _ in old }) }
    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }
    static func double(_ key: String) -> Double { UserDefaults.standard.double(forKey: key) }

    static func searchURL(for query: String) -> URL {
        SearchEngine.current.searchURL(query) ?? SearchEngine.google.searchURL(query)!
    }

    /// A search from a private window: Private Browsing's engine.
    static func privateSearchURL(for query: String) -> URL {
        SearchEngine.currentPrivate.searchURL(query) ?? searchURL(for: query)
    }
}

/// Tabs along the top of the window (Original), or in a column down the side (Vertical).
enum TabLayout: String, CaseIterable, Identifiable {
    case top, side
    var id: String { rawValue }
    static func current(_ store: UserDefaults = .standard) -> TabLayout {
        TabLayout(rawValue: store.string(forKey: Prefs.tabLayout) ?? "") ?? .top
    }
}

enum SearchEngine: String, CaseIterable, Identifiable {
    case google, duckduckgo, bing, brave, ecosia
    var id: String { rawValue }
    var name: String {
        switch self {
        case .google: return "Google"
        case .duckduckgo: return "DuckDuckGo"
        case .bing: return "Bing"
        case .brave: return "Brave Search"
        case .ecosia: return "Ecosia"
        }
    }
    static var current: SearchEngine { SearchEngine(rawValue: Prefs.string(Prefs.searchEngine)) ?? .google }
    /// Private Browsing's engine: the same one, unless Settings › Search gives it its own.
    static var currentPrivate: SearchEngine {
        Prefs.bool(Prefs.privateSearchSame) ? current : SearchEngine(rawValue: Prefs.string(Prefs.privateSearchEngine)) ?? current
    }

    /// The engine's public suggestion endpoint (answers in the OpenSearch list format).
    func suggestionURL(_ query: String) -> URL? {
        if let pushed = LivePack.shared.suggestionURL(engine: rawValue, query: query) { return pushed }   // PushQuick
        let (base, items): (String, [URLQueryItem]) = switch self {
        case .google: ("https://suggestqueries.google.com/complete/search", [.init(name: "client", value: "firefox"), .init(name: "q", value: query)])
        case .duckduckgo: ("https://duckduckgo.com/ac/", [.init(name: "q", value: query), .init(name: "type", value: "list")])
        case .bing: ("https://api.bing.com/osjson.aspx", [.init(name: "query", value: query), .init(name: "form", value: "OSDJAS")])
        case .brave: ("https://search.brave.com/api/suggest", [.init(name: "q", value: query)])
        case .ecosia: ("https://ac.ecosia.org/autocomplete", [.init(name: "q", value: query), .init(name: "type", value: "list")])
        }
        var c = URLComponents(string: base)
        c?.queryItems = items
        // A "+" left as it is reads as a space to the server.
        let query = c?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        c?.percentEncodedQuery = query
        return c?.url
    }

    /// `["query", ["one", "two"], …]` → `["one", "two"]`; anything else → none.
    static func parseSuggestions(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [Any], json.count > 1,
              let list = json[1] as? [String] else { return [] }
        return list
    }

    func searchURL(_ query: String) -> URL? {
        let base: String
        switch self {
        case .google: base = "https://www.google.com/search"
        case .duckduckgo: base = "https://duckduckgo.com/"
        case .bing: base = "https://www.bing.com/search"
        case .brave: base = "https://search.brave.com/search"
        case .ecosia: base = "https://www.ecosia.org/search"
        }
        var components = URLComponents(string: base)
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        // A "+" left as it is reads as a space, so "c++" would search for "c".
        let encoded = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = encoded
        return components?.url
    }
}

/// How hard Force Field works: Standard for everyday browsing, Strict for more protection
/// (a few sites may need it turned down), or Off.
enum BlockingMode: String, CaseIterable, Identifiable {
    case standard, strict, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: return "Standard"
        case .strict: return "Strict"
        case .off: return "Off"
        }
    }
    var detail: String {
        switch self {
        case .standard: return "Blocks ads and trackers without breaking sites."
        case .strict: return "Also blocks social widgets, fingerprinting services and tracking pings. A few sites may not work."
        case .off: return "No ad or tracker blocking. Not recommended."
        }
    }
    static var current: BlockingMode { BlockingMode(rawValue: Prefs.string(Prefs.blockingMode)) ?? .strict }   // Ufolio's default (an unknown value fell to Standard)
}
