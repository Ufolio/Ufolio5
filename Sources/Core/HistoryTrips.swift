import Foundation

/// Pages you visited together, for one reason: "Lisbon", 11 pages over 35 minutes. Worked out on this Mac from the pages'
/// titles and when you were on them; nothing is kept beyond History itself.
///
/// A sitting is a run of pages with no long gap. Within one, pages sharing a telling word in their titles are a trip,
/// then pages of one site are; whatever is left stands by itself (a trip of one page).
struct HistoryTrip: Identifiable, Equatable {
    let name: String
    /// Newest first.
    let entries: [HistoryEntry]
    /// Named for what its pages are about, not for the one site they're on.
    let isTopic: Bool
    /// The word its pages share, whatever the trip is called just now ("Lisbon Hotels" one day, "Lisbon" the next).
    var subject = ""

    /// By its oldest page, so a trip keeps its place (and stays open in the list) as more pages join it.
    var id: String { name + "\u{0}" + (entries.last?.id ?? "") }
    var latest: Date { entries.first?.lastVisit ?? .distantPast }
    /// From the first page to the last; nil under a minute.
    var minutes: Int? {
        guard let last = entries.last else { return nil }
        let minutes = Int((latest.timeIntervalSince(last.lastVisit) / 60).rounded())
        return minutes > 0 ? minutes : nil
    }
    /// "11 pages · 35 minutes".
    var summary: String {
        let pages = entries.count == 1 ? "1 page" : "\(entries.count.formatted()) pages"
        guard let minutes else { return pages }
        let hours = minutes / 60
        let time = minutes < 60 ? (minutes == 1 ? "1 minute" : "\(minutes) minutes") : hours == 1 ? "over an hour" : "over \(hours) hours"
        return pages + " · " + time
    }

    /// The most pages opened at once: a trip of 60 isn't 60 tabs.
    static let mostOpened = 8
    /// What opening it opens: its latest pages, newest first.
    var openable: [URL] { entries.prefix(Self.mostOpened).map(\.url) }

    /// A break longer than this starts another sitting.
    static let gap: TimeInterval = 45 * 60
    /// Fewer pages than this aren't a trip.
    static let fewest = 3

    /// Trips in `entries` (newest first), newest trip first.
    static func trips(in entries: some Sequence<HistoryEntry>) -> [HistoryTrip] {
        var out: [HistoryTrip] = [], sitting: [HistoryEntry] = []
        for entry in entries {
            if let last = sitting.last, last.lastVisit.timeIntervalSince(entry.lastVisit) > gap {
                out += split(sitting)
                sitting = []
            }
            sitting.append(entry)
        }
        return out + split(sitting)
    }

    /// What you were in the middle of: the latest trips about something, over the last three days, each subject once.
    static func unfinished(in entries: some Sequence<HistoryEntry>, limit: Int, now: Date = Date(), hidden: Set<String> = []) -> [HistoryTrip] {
        let since = now.addingTimeInterval(-3 * 86_400)
        let recent = entries.filter { $0.lastVisit >= since && $0.lastVisit <= now }.sorted { $0.lastVisit > $1.lastVisit }
        var seen = hidden, out: [HistoryTrip] = []
        for trip in trips(in: recent.prefix(1_500)) where trip.isTopic && out.count < limit {
            if seen.insert(trip.subject).inserted { out.append(trip) }
        }
        return out
    }

    // MARK: One sitting

    private struct Page {
        let entry: HistoryEntry
        let site: String
        /// The title's telling words in order, as written, with the form they're compared by.
        let words: [(key: String, shown: String)]
    }

    private static func split(_ sitting: [HistoryEntry]) -> [HistoryTrip] {
        guard sitting.count >= fewest else { return sitting.map(single) }
        var left = sitting.map { entry -> Page in
            let host = entry.url.host?.lowercased() ?? ""
            return Page(entry: entry, site: Domains.site(host), words: words(in: entry.title, host: host))
        }
        var out: [HistoryTrip] = []
        while let (word, pages) = subject(of: left) {
            out.append(HistoryTrip(name: name(for: word, in: pages), entries: pages.map(\.entry), isTopic: true, subject: word))
            let taken = Set(pages.map(\.entry.id))
            left.removeAll { taken.contains($0.entry.id) }
        }
        var bySite: [String: [HistoryEntry]] = [:]
        for page in left where !page.site.isEmpty { bySite[page.site, default: []].append(page.entry) }
        for (site, pages) in bySite where pages.count >= fewest { out.append(HistoryTrip(name: site, entries: pages, isTopic: false)) }
        for page in left where (bySite[page.site]?.count ?? 0) < fewest { out.append(single(page.entry)) }
        return out.sorted { $0.latest != $1.latest ? $0.latest > $1.latest : $0.id < $1.id }
    }

    /// A page by itself.
    static func single(_ entry: HistoryEntry) -> HistoryTrip {
        HistoryTrip(name: entry.title.isEmpty ? (entry.url.host ?? entry.id) : entry.title, entries: [entry], isTopic: false)
    }

    /// The word the most pages share. One that's on every page of the only site it's on is that site's own name for
    /// itself, not a subject.
    private static func subject(of pages: [Page]) -> (String, [Page])? {
        guard pages.count >= fewest else { return nil }
        var count: [String: Int] = [:], sites: [String: Set<String>] = [:], perSite: [String: Int] = [:]
        for page in pages {
            perSite[page.site, default: 0] += 1
            for key in Set(page.words.map(\.key)) {
                count[key, default: 0] += 1
                sites[key, default: []].insert(page.site)
            }
        }
        let best = count.filter { key, n in
            guard n >= fewest, let on = sites[key] else { return false }
            return on.count > 1 || on.first.map { perSite[$0] != n } == true
        }.max { a, b in
            // Most pages, then the longer word, then by the alphabet, so the same pages always give the same name.
            (a.value, a.key.count, b.key) < (b.value, b.key.count, a.key)
        }
        guard let best else { return nil }
        return (best.key, pages.filter { page in page.words.contains { $0.key == best.key } })
    }

    /// The word as most pages write it, with the one beside it when most have both ("Desk Lamps").
    private static func name(for word: String, in pages: [Page]) -> String {
        var alone: [String: Int] = [:], pairs: [String: Int] = [:], pairShown: [String: String] = [:]
        for page in pages {
            var seen: Set<String> = []
            for (i, w) in page.words.enumerated() where w.key == word {
                alone[w.shown, default: 0] += 1
                for (a, b) in [(i - 1, i), (i, i + 1)] where a >= 0 && b < page.words.count {
                    let pair = page.words[a].key + " " + page.words[b].key
                    guard page.words[a].key != page.words[b].key, seen.insert(pair).inserted else { continue }
                    pairs[pair, default: 0] += 1
                    if pairShown[pair] == nil { pairShown[pair] = page.words[a].shown + " " + page.words[b].shown }
                }
            }
        }
        func most(_ counts: [String: Int]) -> (key: String, value: Int)? {
            counts.max { ($0.value, $1.key) < ($1.value, $0.key) }
        }
        let shown: String
        if let pair = most(pairs), pair.value * 5 >= pages.count * 3, let words = pairShown[pair.key] { shown = words }
        else { shown = most(alone)?.key ?? word }
        // Each word's first letter up, the rest as written ("iPhone" stays itself).
        return shown.split(separator: " ").map { w in
            w.contains(where: \.isUppercase) ? String(w) : w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    /// A title's telling words: not the site's own name, nor words any page might have.
    private static func words(in title: String, host: String) -> [(key: String, shown: String)] {
        let label = Domains.site(host).split(separator: ".").first.map(String.init) ?? ""
        // "Lisbon hotels - Google Search", "Alfama | BBC News": the part that names the site goes.
        var parts = [title]
        for mark in [" - ", " | ", " – ", " — ", " · ", " • "] { parts = parts.flatMap { $0.components(separatedBy: mark) } }
        if parts.count > 1, label.count >= 3 {
            let kept = parts.filter { part in
                let packed = part.lowercased().filter { $0.isLetter || $0.isNumber }
                return !(packed.contains(label) && part.split(separator: " ").count <= 3)
            }
            if !kept.isEmpty { parts = kept }
        }
        var out: [(key: String, shown: String)] = []
        for part in parts {
            for raw in part.prefix(300).split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }) {
                var lower = raw.lowercased()
                for end in ["'s", "’s"] where lower.hasSuffix(end) { lower.removeLast(2) }
                guard lower.count >= 3, lower.contains(where: \.isLetter), lower != label, !common.contains(lower) else { continue }
                // "lamp" and "lamps" are one subject; "glass" isn't "glas".
                let key = lower.count > 4 && lower.hasSuffix("s") && !lower.hasSuffix("ss") ? String(lower.dropLast()) : lower
                let shown = raw.hasSuffix("'s") || raw.hasSuffix("’s") ? String(raw.dropLast(2)) : String(raw)
                out.append((key, shown))
            }
        }
        return out
    }

    private static let common: Set<String> = [
        "the", "and", "for", "you", "your", "our", "with", "from", "that", "this", "are", "was", "were", "not", "but", "has", "have", "had",
        "all", "any", "can", "will", "how", "what", "when", "where", "which", "who", "why", "into", "out", "over", "about", "more", "most",
        "new", "now", "get", "its", "it's", "his", "her", "their", "they", "them", "than", "then", "there", "here", "just", "also", "per",
        "best", "top", "free", "buy", "shop", "sale", "price", "prices", "deals", "review", "reviews", "guide", "list", "great", "good",
        "home", "homepage", "page", "pages", "site", "website", "web", "online", "official", "welcome", "index", "search", "results", "result",
        "login", "log", "sign", "signin", "account", "settings", "profile", "dashboard", "inbox", "menu", "help", "support", "contact", "terms",
        "privacy", "policy", "cookie", "cookies", "error", "found", "loading", "untitled", "news", "latest", "today", "blog", "article", "video",
        "videos", "watch", "read", "view", "open", "download", "app", "com", "www", "http", "https", "html", "pdf", "one", "two", "first", "day",
        "days", "year", "years", "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]
}
