import Foundation

/// Every setting's storage key and default. The key strings are Ufolio2's, so an updated Mac
/// keeps its settings and Sync still matches Macs on Ufolio2.
enum Prefs {
    // Browsing
    static let searchEngine = "searchEngine"
    static let searchSuggestions = "searchSuggestions"
    static let defaultZoom = "defaultZoom"
    static let tabLayout = "tabLayout"
    static let sideTabsWidth = "sideTabsWidth"
    static let tabSleepMinutes = "tabSleepMinutes"
    static let memorySaver = "memorySaver"
    // AutoFill
    static let autofillPasswords = "autofillPasswords"
    static let autofillCards = "autofillCards"
    static let autofillContact = "autofillContact"
    // Updates
    static let autoCheckUpdates = "autoCheckUpdates"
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
    static let fingerprintProtection = "fingerprintProtection"
    static let deAMP = "deAMP"
    static let blockingMode = "blockingMode"
    static let scriptPolicy = "scriptPolicy"
    static let fingerprintMode = "fingerprintMode"
    static let cookiePolicy = "cookiePolicy"

    /// Ufolio2's defaults for the settings v5 still uses.
    static let defaults: [String: Any] = [
        searchEngine: SearchEngine.google.rawValue, searchSuggestions: true, defaultZoom: 1.0,
        tabLayout: TabLayout.top.rawValue, sideTabsWidth: 250.0, tabSleepMinutes: 60, memorySaver: true,
        autofillPasswords: true, autofillCards: true, autofillContact: true,
        autoCheckUpdates: true, autoInstallUpdates: true, betaUpdates: false,
        adBlockEnabled: true, trackerBlockEnabled: true, hideCookieBanners: true, collapseAdSpace: true,
        autoRejectCookies: true, blockThirdPartyCookies: true, httpsUpgrade: true, globalPrivacyControl: true,
        fraudWarning: true, blockPopups: true, blockAnnoyances: true, blockChatWidgets: false,
        autoUpdateLists: true, fingerprintProtection: true, deAMP: true, blockingMode: "strict",
    ]

    static func register(_ store: UserDefaults = .standard) { store.register(defaults: defaults) }
    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }
    static func double(_ key: String) -> Double { UserDefaults.standard.double(forKey: key) }

    static func searchURL(for query: String) -> URL {
        SearchEngine.current.searchURL(query) ?? SearchEngine.google.searchURL(query)!
    }
}

/// Tabs along the top of the window (Original), or in a column down the side (Vertical).
enum TabLayout: String, CaseIterable, Identifiable {
    case top, side
    var id: String { rawValue }
    var label: String { self == .top ? "Original" : "Vertical" }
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
        return components?.url
    }
}
