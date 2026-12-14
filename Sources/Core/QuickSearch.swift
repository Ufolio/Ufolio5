import Foundation

/// Quick Website Search, as in Safari: type a site's name and what to look for ("wikipedia mac")
/// and the site's own search opens. Sites are learned when you use a site's search box, and
/// can be removed in Settings › Search › Manage Websites. Kept on this Mac only.
enum QuickSearch {
    struct Site: Codable, Equatable, Identifiable {
        var host: String
        /// The search address, with `{query}` where the words go.
        var template: String
        var id: String { host }
        var name: String { QuickSearch.name(of: host) }
    }

    static let key = "quickSearch.sites"
    private static let limit = 60
    /// Query fields sites use for their search boxes.
    private static let fields = ["q", "query", "search", "search_query", "s", "k", "p", "term", "keyword", "keywords", "text", "searchTerm", "st"]
    /// Ready from the start (removable like any other).
    private static let starters: [Site] = [
        Site(host: "en.wikipedia.org", template: "https://en.wikipedia.org/w/index.php?search={query}"),
        Site(host: "www.youtube.com", template: "https://www.youtube.com/results?search_query={query}"),
        Site(host: "github.com", template: "https://github.com/search?q={query}"),
    ]

    static func all(defaults: UserDefaults = .standard) -> [Site] {
        guard let data = defaults.data(forKey: key) else { return starters }
        // Asked on every keystroke and suggestion row: decoded again only when what's saved
        // changes (here, or by Sync), which comparing the saved bytes shows.
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let cached, cached.defaults === defaults, cached.data == data { return cached.sites }
        let sites = (try? JSONDecoder().decode([Site].self, from: data)) ?? starters
        cached = (defaults, data, sites)
        return sites
    }
    private static var cached: (defaults: UserDefaults, data: Data, sites: [Site])?
    private static let cacheLock = NSLock()

    private static func save(_ sites: [Site], _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(Array(sites.prefix(limit))) { defaults.set(data, forKey: key) }
    }

    /// The word you type for a site: "en.wikipedia.org" → "wikipedia", "www.amazon.co.uk" → "amazon".
    static func name(of host: String) -> String {
        var labels = host.lowercased().split(separator: ".").map(String.init)
        while labels.count > 2, ["www", "m", "en", "uk", "search", "mobile"].contains(labels[0]) { labels.removeFirst() }
        return labels.first ?? host
    }

    /// A search made with a site's own search box (a GET form): kept as that site's search,
    /// with only the query field (other fields are often session or tracking values).
    static func learn(from url: URL, defaults: UserDefaults = .standard) {
        guard url.scheme == "https", let host = url.host?.lowercased(),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let item = parts.queryItems?.first(where: { fields.contains($0.name) && !($0.value ?? "").isEmpty }) else { return }
        parts.queryItems = [URLQueryItem(name: item.name, value: "QUERYSLOT")]
        parts.fragment = nil
        guard let template = parts.string?.replacingOccurrences(of: "QUERYSLOT", with: "{query}") else { return }
        var sites = all(defaults: defaults).filter { $0.host != host && $0.name != name(of: host) }
        sites.insert(Site(host: host, template: template), at: 0)
        save(sites, defaults)
    }

    /// The site and the words to search for, when what you typed starts with a site's name.
    static func match(_ typed: String, defaults: UserDefaults = .standard) -> (site: Site, query: String)? {
        let words = typed.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2 else { return nil }
        let first = words[0].lowercased()
        guard let site = all(defaults: defaults).first(where: { $0.name == first || $0.host == first }) else { return nil }
        return (site, words.dropFirst().joined(separator: " "))
    }

    static func url(forTyped typed: String, defaults: UserDefaults = .standard) -> URL? {
        guard let hit = match(typed, defaults: defaults),
              let words = hit.query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#/"))) else { return nil }
        return URL(string: hit.site.template.replacingOccurrences(of: "{query}", with: words))
    }

    static func remove(_ host: String, defaults: UserDefaults = .standard) {
        save(all(defaults: defaults).filter { $0.host != host }, defaults)
    }

    static func removeAll(defaults: UserDefaults = .standard) { save([], defaults) }
}
