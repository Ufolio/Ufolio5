import Foundation

/// A tab already open in some window: where "Switch to tab" takes you.
struct OpenTabRef: Hashable {
    /// The window's number (NSWindow.windowNumber).
    let window: Int
    let tab: TabID
}

/// A page suggested from this Mac as you type: an open tab, a bookmark or a page from history.
struct LocalPage: Equatable {
    enum Source: Int { case openTab, bookmark, history }
    let source: Source
    let url: URL
    let title: String
    /// Open tabs only: the tab to switch to.
    var tab: OpenTabRef? = nil
}

/// Matching and ranking for the address bar's suggestions from this Mac (Settings › Search ›
/// History, Bookmarks and Open tabs). Nothing here leaves the Mac.
enum LocalSuggestions {
    /// An open tab, as the windows describe it.
    struct Tab {
        let ref: OpenTabRef
        let url: URL
        let title: String
        let lastSelected: Date
    }

    /// How well a page matches what's typed: 0 is best, nil is no match. The site's name
    /// starting with it beats the title starting with it, then a word of either, then anywhere.
    static func matchRank(_ query: String, title: String, url: URL) -> Int? {
        guard let q = normalised(query) else { return nil }
        return rank(q, title: title, url: url)
    }

    /// What's typed, as it's compared: nil when too short to suggest anything.
    private static func normalised(_ query: String) -> String? {
        // Typed with "www." or a scheme, as the address it's compared with is kept without them ("www.app" found no tab).
        var q = query.trimmingCharacters(in: .whitespaces).lowercased()
        for scheme in ["https://", "http://"] where q.hasPrefix(scheme) { q.removeFirst(scheme.count) }
        q = q.strippingWWW
        while q.hasSuffix("/") { q.removeLast() }   // the pages' own are left off too ("github.com/" found no home page)
        return q.count >= 2 ? q : nil
    }

    /// `matchRank` for a query already normalised: worked out once per keystroke, not again for every bookmark and tab.
    private static func rank(_ q: String, title: String, url: URL) -> Int? {
        // As it's read, not as it travels: an international site ("bücher.de") is kept as "xn--bcher-kva.de",
        // and typing its name never found it.
        var host = (url.host ?? "").lowercased().strippingWWW
        if host.contains("xn--") { host = Punycode.decodeHost(host).lowercased() }
        let name = title.lowercased()
        if host.hasPrefix(q) { return 0 }
        if name.hasPrefix(q) { return 1 }
        let inName = name.containsBytes(q), inHost = host.containsBytes(q)
        if inName || inHost {
            if startsWord(q, in: name, after: { !$0.isLetter && !$0.isNumber }) || startsWord(q, in: host, after: { $0 == "." }) { return 2 }
            return 3
        }
        // The address without "https://www.": typing "ht" or "ww" matched every tab and bookmark. Taken apart last, and
        // only when it could match: what's in the page key is in the address itself, unless it spans a "?" (the key
        // drops a slash before it). With 4,000 bookmarks each keystroke took 89 ms (stress test, 19 December 2026).
        if !q.contains("?") {
            let raw = url.absoluteString.lowercased()
            if !raw.containsBytes(q),
               !raw.utf8.contains(UInt8(ascii: "%")) || !(raw.removingPercentEncoding ?? raw).containsBytes(q) { return nil }
        }
        return key(url).lowercased().containsBytes(q) ? 3 : nil
    }

    /// Whether `q` begins a word of `text`: at its start, or just after a separator.
    private static func startsWord(_ q: String, in text: String, after separator: (Character) -> Bool) -> Bool {
        var from = text.startIndex
        while let r = text.range(of: q, range: from..<text.endIndex) {
            if r.lowerBound == text.startIndex || separator(text[text.index(before: r.lowerBound)]) { return true }
            from = text.index(after: r.lowerBound)
        }
        return false
    }

    /// Only web pages are suggested (not the Start Page or a file).
    private static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    /// The same page however it was written: no scheme, "www.", fragment or trailing slash.
    static func key(_ url: URL) -> String {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.fragment = nil
        // With its port: localhost:3000 and localhost:5173 are different pages (only one was suggested).
        let host = (c?.host ?? "").lowercased().strippingWWW + (c?.port.map { ":\($0)" } ?? "")
        var path = c?.path ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        let query = c?.query.map { "?" + $0 } ?? ""
        return host + path + query
    }

    /// A candidate and how well it matched (lower is better), with what breaks a tie.
    private struct Ranked<T> {
        let item: T
        let rank: Int
        let page: LocalPage
    }

    /// The best `limit` pages, each page once: ties go to `before`.
    private static func best<T>(_ ranked: [Ranked<T>], limit: Int, before: (T, T) -> Bool) -> [LocalPage] {
        // The best picked out one at a time (only two or so are wanted): sorting every match by title, as it did, took
        // most of 60 ms a keystroke with thousands of bookmarks.
        var pool = ranked
        var seen = Set<String>()
        var result: [LocalPage] = []
        while result.count < limit, let i = pool.indices.min(by: { a, b in
            pool[a].rank != pool[b].rank ? pool[a].rank < pool[b].rank : before(pool[a].item, pool[b].item)
        }) {
            let candidate = pool.remove(at: i)
            if seen.insert(key(candidate.page.url)).inserted { result.append(candidate.page) }
        }
        return result
    }

    /// Open tabs matching what's typed: best match first, then the one you used last. Two tabs on
    /// the same page count once (the one used last).
    static func openTabs(_ query: String, in tabs: [Tab], limit: Int = 2) -> [LocalPage] {
        guard let q = normalised(query) else { return [] }
        var ranked: [Ranked<Tab>] = []
        for tab in tabs where isWeb(tab.url) {
            guard let rank = Self.rank(q, title: tab.title, url: tab.url) else { continue }
            ranked.append(Ranked(item: tab, rank: rank, page: LocalPage(source: .openTab, url: tab.url, title: tab.title, tab: tab.ref)))
        }
        return best(ranked, limit: limit) { $0.lastSelected > $1.lastSelected }
    }

    /// Bookmarks matching what's typed, best match first (then by title).
    static func bookmarks(_ query: String, in marks: [Bookmark], limit: Int = 2) -> [LocalPage] {
        guard let q = normalised(query) else { return [] }
        var ranked: [Ranked<Bookmark>] = []
        for mark in marks where isWeb(mark.url) {
            guard let rank = Self.rank(q, title: mark.title, url: mark.url) else { continue }
            ranked.append(Ranked(item: mark, rank: rank, page: LocalPage(source: .bookmark, url: mark.url, title: mark.title)))
        }
        return best(ranked, limit: limit) { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// One list: open tabs first (they're already there), then bookmarks, then history, each page
    /// once, under the source that comes first (a page in history that's open is a tab to switch to).
    static func merge(openTabs: [LocalPage], bookmarks: [LocalPage], history: [LocalPage], limit: Int = 5) -> [LocalPage] {
        var seen = Set<String>()
        var result: [LocalPage] = []
        for page in openTabs + bookmarks + history where seen.insert(key(page.url)).inserted {
            result.append(page)
            if result.count == limit { break }
        }
        return result
    }
}
