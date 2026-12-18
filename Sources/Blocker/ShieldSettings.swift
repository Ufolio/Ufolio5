import SwiftUI

/// Scripts: run everything, stop scripts from other companies, or turn JavaScript off.
enum ScriptPolicy: String, CaseIterable, Identifiable {
    case allow, blockThirdParty, blockAll
    var id: String { rawValue }
    var label: String {
        switch self {
        case .allow: return "Allow"
        case .blockThirdParty: return "Block third-party"
        case .blockAll: return "Block all"
        }
    }
    var detail: String {
        switch self {
        case .allow: return "Pages run all their scripts."
        case .blockThirdParty: return "Only the site’s own scripts run, not ones from other companies."
        case .blockAll: return "No JavaScript at all. Fast and private, but many sites won’t work."
        }
    }
}

enum FingerprintLevel: String, CaseIterable, Identifiable {
    case off, standard, strict
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum CookiePolicy: String, CaseIterable, Identifiable {
    case allowAll, blockThirdParty, blockAll
    var id: String { rawValue }
    var label: String {
        switch self {
        case .allowAll: return "Allow all"
        case .blockThirdParty: return "Block third-party"
        case .blockAll: return "Block all"
        }
    }
}

/// The protection a page actually gets: your defaults, with any site's own changes on top.
struct Shields: Equatable {
    var blocking: BlockingMode
    var scripts: ScriptPolicy
    var fingerprinting: FingerprintLevel
    var cookies: CookiePolicy
    /// Its cookies and data cleared once its last tab closes (see ForgetOnClose).
    var forgetOnClose: Bool
    /// Videos and sound wait for a click before they play (see SiteAutoplay).
    var autoplayWaits = false
}

/// One site's changes (nil = use the default).
struct SiteOverrides: Codable, Equatable {
    var blocking: String?
    var scripts: String?
    var fingerprinting: String?
    var cookies: String?
    var forgetOnClose: String?   // "on" or "off"
    var autoplayWaits: String?   // "on" or "off"
    var isEmpty: Bool { blocking == nil && scripts == nil && fingerprinting == nil && cookies == nil && forgetOnClose == nil && autoplayWaits == nil }
}

/// Hush Guard's settings: defaults for every site (Settings › Hush Guard) and per-site
/// changes (the Hush Guard panel). Sites are grouped by domain, so mail.example.com and
/// www.example.com share example.com's settings.
final class ShieldSettings: ObservableObject {
    static let shared = ShieldSettings()
    static let sitesKey = "siteShields"

    @Published private(set) var sites: [String: SiteOverrides] = [:]

    /// The saved settings are there but couldn't be read: never saved over, so one bad read doesn't lose every
    /// site's settings.
    private var unreadable = false

    private init() {
        // "" is what's saved for no sites at all.
        if let text = UserDefaults.standard.string(forKey: Self.sitesKey), !text.isEmpty {
            if let saved = try? JSONDecoder().decode([String: SiteOverrides].self, from: Data(text.utf8)) {
                sites = saved
            } else {
                unreadable = true
            }
        }
    }

    // MARK: Defaults

    static var defaults: Shields {
        let d = UserDefaults.standard
        let scripts = d.string(forKey: Prefs.scriptPolicy).flatMap(ScriptPolicy.init(rawValue:)) ?? .allow
        // Older versions had simple on/off switches for these; carry their answers over.
        let fingerprint = d.string(forKey: Prefs.fingerprintMode).flatMap(FingerprintLevel.init(rawValue:))
            ?? (Prefs.bool(Prefs.fingerprintProtection) ? .strict : .off)   // Strict by default
        let cookies = d.string(forKey: Prefs.cookiePolicy).flatMap(CookiePolicy.init(rawValue:))
            ?? (Prefs.bool(Prefs.blockThirdPartyCookies) ? .blockThirdParty : .allowAll)
        return Shields(blocking: BlockingMode.current, scripts: scripts, fingerprinting: fingerprint, cookies: cookies,
                       forgetOnClose: Prefs.bool(Prefs.forgetOnClose), autoplayWaits: Prefs.bool(Prefs.autoplayWaits))
    }

    // MARK: Per site

    static func key(for host: String) -> String { Domains.site(host) }

    /// `privately`: for a private window, whose own changes win while it lasts. A normal window always gets what's
    /// saved: a site's settings changed in a private window never reach it.
    func overrides(for host: String, privately: Bool = false) -> SiteOverrides {
        let key = Self.key(for: host)
        return (privately ? sessionSites[key] : nil) ?? sites[key] ?? SiteOverrides()
    }

    /// Changes made from a Stealth window: until Ufolio quits only, never written down.
    @Published private(set) var sessionSites: [String: SiteOverrides] = [:]
    /// The last Stealth window closed: the site settings it changed go with it.
    /// Private tabs only: every tab in every window was set up again.
    func stealthEnded() { if !sessionSites.isEmpty { sessionSites = [:]; ContentBlocker.shared.reconfigure { _, privately in privately } } }

    func effective(for host: String?, privately: Bool = false) -> Shields {
        var result = Self.defaults
        guard let host, !host.isEmpty else { return result }
        let o = overrides(for: host, privately: privately)
        if let v = o.blocking.flatMap(BlockingMode.init(rawValue:)) { result.blocking = v }
        if let v = o.scripts.flatMap(ScriptPolicy.init(rawValue:)) { result.scripts = v }
        if let v = o.fingerprinting.flatMap(FingerprintLevel.init(rawValue:)) { result.fingerprinting = v }
        if let v = o.cookies.flatMap(CookiePolicy.init(rawValue:)) { result.cookies = v }
        if let v = o.forgetOnClose { result.forgetOnClose = v == "on" }
        if let v = o.autoplayWaits { result.autoplayWaits = v == "on" }
        return result
    }

    func update(_ host: String, privately: Bool = false, _ change: (inout SiteOverrides) -> Void) {
        let key = Self.key(for: host)
        // As SiteAllowances: a normal window changes what's saved, never a private window's
        // settings for the site (which win while it lasts, and were written down with it).
        var o = privately ? overrides(for: host, privately: true) : (sites[key] ?? SiteOverrides())
        let before = o
        change(&o)
        // Nothing changed (a switch set to what it was): nothing saved, and no tab set up again.
        if o == before { return }
        if privately {
            // All back to Default: kept as such while there are saved settings to stand in front of (dropping it let
            // the saved "Off" come back, so the switch snapped back and the site couldn't be protected in Stealth).
            sessionSites[key] = (o.isEmpty && sites[key] == nil) ? nil : o
            // Nothing saved, so nothing else re-applies the rules: this site's private tabs only (every tab in every
            // window was set up again).
            Self.reconfigurePrivate(key)
            return
        }
        sites[key] = o.isEmpty ? nil : o
        save()
        Self.reconfigure(key)
    }

    /// Back to Settings for this site; from a private window, only what was changed there.
    func reset(_ host: String, privately: Bool = false) {
        let key = Self.key(for: host)
        // From a private window, a site with saved settings gets an empty set standing in front of them, as
        // update() keeps one. Dropping the private set let the saved ones show through, so Use Settings for This
        // Site did nothing there and stayed on screen.
        // From a normal window, only what's saved: a private window's own settings for the site were wiped too.
        guard !privately else {
            sessionSites[key] = sites[key] != nil ? SiteOverrides() : nil
            Self.reconfigurePrivate(key)
            return
        }
        sites[key] = nil
        save()
        Self.reconfigure(key)
    }

    /// Sets up again the site's tabs now: the rules re-applied from the saved setting wait a moment, so closing the
    /// card and loading the page again at once got the old ones.
    private static func reconfigure(_ key: String) {
        ContentBlocker.shared.siteSettingsApplied()
        ContentBlocker.shared.reconfigure { host, _ in host.map(Self.key) == key }
    }

    /// Sets up again the private tabs on one site (by its key).
    private static func reconfigurePrivate(_ key: String) {
        ContentBlocker.shared.reconfigure { host, privately in privately && host.map(Self.key) == key }
    }

    private func save() {
        guard !unreadable else { return }
        // Saved as text: Hush Guard watches this setting and re-applies rules when it changes.
        let text = (try? JSONEncoder().encode(sites)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        UserDefaults.standard.set(sites.isEmpty ? "" : text, forKey: Self.sitesKey)
    }
}
