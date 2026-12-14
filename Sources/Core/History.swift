import Foundation

struct HistoryEntry: Codable, Identifiable, Equatable {
    var url: URL
    var title: String
    var visits: Int
    var lastVisit: Date
    var id: String { url.absoluteString }

    /// Visits weighted by how recent they are ("frecency").
    var score: Double { score(at: Date()) }

    func score(at now: Date) -> Double {
        let age = now.timeIntervalSince(lastVisit) / 86_400
        let weight: Double = age < 4 ? 1 : age < 14 ? 0.7 : age < 31 ? 0.5 : age < 90 ? 0.3 : 0.1
        return Double(visits) * weight
    }

    /// Your most-visited web pages, best first, one per site (`site` names it), leaving out sites
    /// in `excluding`. Each page is scored once, and only the best few are kept in order rather
    /// than sorting all of them (this runs for every new tab, over up to 10,000 pages, for 6).
    static func top<S: Sequence>(_ entries: S, limit: Int, now: Date = Date(), site: (URL) -> String,
                                 excluding: Set<String> = []) -> [HistoryEntry] where S.Element == HistoryEntry {
        guard limit > 0 else { return [] }
        let scored = entries
            .filter { ["http", "https"].contains($0.url.scheme ?? "") }
            .map { (entry: $0, score: $0.score(at: now)) }
        // Room for pages of the same site and left-out sites; asked again with more if that wasn't enough.
        var room = max(limit * 4, limit + excluding.count + 8)
        while true {
            let ranked = best(scored, room)
            var seen = excluding
            var top: [HistoryEntry] = []
            for (entry, _) in ranked where seen.insert(site(entry.url)).inserted {
                top.append(entry)
                if top.count == limit { return top }
            }
            if ranked.count == scored.count { return top }
            room *= 2
        }
    }

    /// The `count` highest scores, best first; equal scores keep their order (as a stable sort would).
    private static func best(_ scored: [(entry: HistoryEntry, score: Double)], _ count: Int) -> [(entry: HistoryEntry, score: Double)] {
        guard count < scored.count else { return scored.sorted { $0.score > $1.score } }
        var kept: [(entry: HistoryEntry, score: Double)] = []
        kept.reserveCapacity(count + 1)
        for item in scored {
            if kept.count == count, let last = kept.last, item.score <= last.score { continue }
            // After every kept page scoring the same or more, so ties stay in order.
            let at = kept.firstIndex { $0.score < item.score } ?? kept.count
            kept.insert(item, at: at)
            if kept.count > count { kept.removeLast() }
        }
        return kept
    }
}

/// How long history is kept (Ufolio2's setting and values).
enum HistoryRetention: String, CaseIterable, Identifiable {
    case day, week, twoWeeks, month, year, manually
    var id: String { rawValue }
    var label: String {
        switch self {
        case .day: "After one day"
        case .week: "After one week"
        case .twoWeeks: "After two weeks"
        case .month: "After one month"
        case .year: "After one year"
        case .manually: "Manually"
        }
    }
    var maxAge: TimeInterval? {
        let day: TimeInterval = 86_400
        switch self {
        case .day: return day
        case .week: return 7 * day
        case .twoWeeks: return 14 * day
        case .month: return 31 * day
        case .year: return 365 * day
        case .manually: return nil
        }
    }
    static var current: HistoryRetention { HistoryRetention(rawValue: Prefs.string(Prefs.historyRetention)) ?? .year }
}

/// Browsing history, in Ufolio2's file (Hush Browser/history.json), read in the background so it
/// never holds up the first window. The History window comes with Plan 2.
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore(file: AppPaths.support.appendingPathComponent("history.json"))
    static let maxEntries = 10_000

    @Published private(set) var entries: [String: HistoryEntry] = [:]
    /// Whether history has been read from disk yet (nothing is written over it before then).
    private(set) var isLoaded = false
    private let file: URL?
    private let saveQueue = DispatchQueue(label: "ufolio.history.save", qos: .utility)
    private var saveWork: DispatchWorkItem?
    private var titleUpdated: [String: Date] = [:]
    private var lastPrune = Date()
    /// Ufolio2's keys for what Sync still has to send (kept so nothing is lost across the update).
    private let removalsKey = "hiddenFrequentHosts.syncRemovals", clearedKey = "hiddenFrequentHosts.syncClearedAt"
    private let restorationsKey = "history.syncRestorations"

    /// `file` nil: in memory only, loaded at once (tests).
    init(file: URL?) {
        self.file = file
        guard let file else { isLoaded = true; return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let read = AppPaths.read([HistoryEntry].self, from: file)
            let saved: [HistoryEntry] = if case .found(let list) = read { list } else { [] }
            var loaded = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            DispatchQueue.main.async {
                guard let self else { return }
                // There but couldn't be opened: left as it is, never saved over (isLoaded stays false).
                if case .unreadable = read { self.unreadable = true; return }
                // Pages removed, or history cleared, while it was being read stay gone.
                if self.clearedBeforeLoad { loaded = [:] }
                for id in self.removedBeforeLoad { loaded[id] = nil }
                self.clearedBeforeLoad = false
                self.removedBeforeLoad = []
                // Pages visited while it was being read win over the file.
                if !loaded.isEmpty { self.entries = loaded.merging(self.entries) { _, recent in recent } }
                self.isLoaded = true
                self.prune()
            }
        }
    }
    /// What was removed before the file was read, so the file doesn't bring it back.
    private var removedBeforeLoad: Set<String> = []
    private var clearedBeforeLoad = false
    /// The file is there but couldn't be read, so saving would wipe the history in it.
    private var unreadable = false

    static func key(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.fragment = nil
        return components.url
    }

    func record(_ url: URL, title: String, at now: Date = Date()) {
        guard let url = Self.key(url) else { return }
        if now.timeIntervalSince(lastPrune) > 3600 { prune() }
        var entry = entries[url.absoluteString] ?? HistoryEntry(url: url, title: title, visits: 0, lastVisit: now)
        entry.visits += 1
        entry.lastVisit = now
        if !title.isEmpty { entry.title = title }
        entries[url.absoluteString] = entry
        scheduleSave()
    }

    /// Mail and chat sites change their title every few seconds ("(3) Inbox"): at most once a
    /// minute per page, unless it had no title yet.
    func updateTitle(_ url: URL, title: String) {
        guard !title.isEmpty, let url = Self.key(url), let entry = entries[url.absoluteString], entry.title != title else { return }
        let key = url.absoluteString, now = Date()
        if !entry.title.isEmpty, let last = titleUpdated[key], now.timeIntervalSince(last) < 60 { return }
        titleUpdated[key] = now
        if titleUpdated.count > 500 { titleUpdated = titleUpdated.filter { now.timeIntervalSince($0.value) < 60 } }
        entries[key]?.title = title
        scheduleSave()
    }

    /// History matching what's typed, best first, worked out away from the main thread.
    func search(_ query: String, limit: Int) async -> [HistoryEntry] {
        let q = query.lowercased()
        guard q.count >= 2 else { return [] }
        let snapshot = entries
        return await Task.detached(priority: .userInitiated) {
            snapshot.values
                .filter { $0.title.lowercased().contains(q) || $0.url.absoluteString.lowercased().contains(q) }
                .map { (entry: $0, score: $0.score) }
                .sorted { $0.score > $1.score }
                .prefix(limit)
                .map(\.entry)
        }.value
    }

    // MARK: Removing (noted for Sync, so a page removed here goes from your other Macs too)

    private(set) var removals: [String: Date] {
        get { Self.forSync(removalsKey) }
        set { Self.setForSync(newValue, removalsKey) }
    }
    /// Pages Undo put back, so Sync brings them back on your other Macs too.
    private(set) var restorations: [String: Date] {
        get { Self.forSync(restorationsKey) }
        set { Self.setForSync(newValue, restorationsKey) }
    }
    private static func forSync(_ key: String) -> [String: Date] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Date]) ?? [:]
    }
    private static func setForSync(_ value: [String: Date], _ key: String) {
        // Kept with Sync off too: a page deleted meanwhile must stay deleted once Sync is back on.
        let keep = value
        let trimmed = keep.count > 5_000
            ? Dictionary(uniqueKeysWithValues: keep.sorted { $0.value > $1.value }.prefix(5_000).map { ($0.key, $0.value) }) : keep
        UserDefaults.standard.set(trimmed.isEmpty ? nil : trimmed, forKey: key)
    }
    private(set) var clearedAt: Date? {
        get { UserDefaults.standard.object(forKey: clearedKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: clearedKey) }
    }
    /// A Sync round that stopped part-way hands back what it took, so the next round sends it.
    func giveBack(removals taken: [String: Date], restorations returned: [String: Date]) {
        if !taken.isEmpty { removals.merge(taken) { max($0, $1) } }
        if !returned.isEmpty { restorations.merge(returned) { max($0, $1) } }
    }
    func takeRemovals() -> [String: Date] {
        let taken = removals
        if !taken.isEmpty { removals = [:] }
        return taken
    }
    func takeRestorations() -> [String: Date] {
        let taken = restorations
        if !taken.isEmpty { restorations = [:] }
        return taken
    }

    func remove(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let now = Date()
        var gone = removals, back = restorations, kept = entries
        for id in ids where kept.removeValue(forKey: id) != nil { gone[id] = now; back[id] = nil }
        if !isLoaded { removedBeforeLoad.formUnion(ids) }
        removals = gone
        restorations = back
        entries = kept
        scheduleSave()
    }

    /// Undo: puts removed pages back, here and on your other Macs.
    func restore(_ restored: [HistoryEntry]) {
        guard !restored.isEmpty else { return }
        let now = Date()
        var gone = removals, back = restorations, kept = entries
        for entry in restored { kept[entry.id] = entry; gone[entry.id] = nil; back[entry.id] = now; removedBeforeLoad.remove(entry.id) }
        removals = gone
        restorations = back
        entries = kept
        scheduleSave()
    }

    /// Every page of a site, its subdomains included (Forget This Site).
    func ids(forSite host: String) -> Set<String> {
        let site = Domains.site(host)
        return Set(entries.values.filter { $0.url.host.map(Domains.site) == site }.map(\.id))
    }

    /// Clear History for a time span (the last hour, today…): pages last visited since then.
    func clear(since start: Date) {
        remove(ids: Set(entries.values.filter { $0.lastVisit >= start }.map(\.id)))
    }

    func clear() {
        clearedAt = Date()
        if !isLoaded { clearedBeforeLoad = true; removedBeforeLoad = [] }
        removals = [:]; restorations = [:]
        entries = [:]
        save()
    }

    /// Removes pages older than the chosen limit.
    func prune() {
        lastPrune = Date()
        guard let maxAge = HistoryRetention.current.maxAge else { return }
        let cutoff = Date().addingTimeInterval(-maxAge)
        let kept = entries.filter { $0.value.lastVisit >= cutoff }
        guard kept.count != entries.count else { return }
        entries = kept
        scheduleSave()
    }

    /// Ufolio Sync: puts the merged history in place.
    func replaceFromSync(_ new: [String: HistoryEntry]) {
        guard isLoaded else { return }
        entries = new
        scheduleSave()
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// Writes history (`waiting`: before Ufolio quits). Never before it's been read: that would
    /// replace the saved history with only today's pages.
    func save(waiting: Bool = false) {
        saveWork?.cancel()
        guard let file, !unreadable else { return }
        guard isLoaded else { if !waiting { scheduleSave() }; return }
        var list = Array(entries.values)
        if list.count > Self.maxEntries {
            list = list.map { (entry: $0, score: $0.score) }.sorted { $0.score > $1.score }.prefix(Self.maxEntries).map(\.entry)
            if entries.count > Self.maxEntries + Self.maxEntries / 10 {
                entries = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            }
        }
        let snapshot = list
        let write = { if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) } }
        if waiting { saveQueue.sync(execute: write) } else { saveQueue.async(execute: write) }
    }
}
