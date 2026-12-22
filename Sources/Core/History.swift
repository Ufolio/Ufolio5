import Combine
import Foundation

struct HistoryEntry: Codable, Identifiable, Equatable {
    var url: URL
    var title: String
    var visits: Int
    var lastVisit: Date
    var id: String { url.absoluteString }

    /// A page visited while history was still being read, put together with what the file had:
    /// its visits added to the file's (the recent entry alone counted 1, and a page visited 120
    /// times fell to the bottom of suggestions), the newest title and visit.
    static func merged(file: HistoryEntry, recent: HistoryEntry) -> HistoryEntry {
        var both = recent
        both.visits += file.visits
        if both.title.isEmpty { both.title = file.title }
        both.lastVisit = max(file.lastVisit, recent.lastVisit)
        return both
    }

    /// Visits weighted by how recent they are ("frecency").
    var score: Double { score(at: Date()) }

    func score(at now: Date) -> Double {
        let age = now.timeIntervalSince(lastVisit) / 86_400
        let weight: Double = age < 4 ? 1 : age < 14 ? 0.7 : age < 31 ? 0.5 : age < 90 ? 0.3 : 0.1
        return Double(visits) * weight
    }

    /// The sites you've visited most over the last `days`, best first: a site's web pages (`site`
    /// names it) counted together, recent visits counting for more, each with its most visited page
    /// and when you were last there; sites in `excluding` left out. One pass, so it's quick over
    /// 10,000 pages for every new tab.
    static func mostVisitedSites<S: Sequence>(_ entries: S, days: Int = 30, limit: Int, now: Date = Date(),
                                              site: (URL) -> String, excluding: Set<String> = [])
        -> [(page: HistoryEntry, lastVisit: Date)] where S.Element == HistoryEntry {
        guard limit > 0 else { return [] }
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        var sites: [String: (score: Double, page: HistoryEntry, last: Date)] = [:]
        for entry in entries where entry.lastVisit >= since && ["http", "https"].contains(entry.url.scheme ?? "") {
            let name = site(entry.url)
            guard !excluding.contains(name) else { continue }
            let score = entry.score(at: now)
            if let found = sites[name] {
                sites[name] = (found.score + score, entry.visits > found.page.visits ? entry : found.page, max(found.last, entry.lastVisit))
            } else {
                sites[name] = (score, entry, entry.lastVisit)
            }
        }
        return sites.sorted { $0.value.score != $1.value.score ? $0.value.score > $1.value.score : $0.key < $1.key }
            .prefix(limit).map { ($0.value.page, $0.value.last) }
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

    /// Not @Published: through the wrapper, every visit and title change copied all 10,000 pages (2 ms each on the main
    /// thread, stress test 19 December 2026). A plain property changes in place; views are told after the change.
    private(set) var entries: [String: HistoryEntry] = [:] { didSet { changeCount &+= 1; objectWillChange.send(); entriesChanged.send() } }
    /// After each change to `entries` (what `$entries` was: a publisher holding the pages would keep a second copy
    /// alive, and the next change would copy them all again).
    let entriesChanged = PassthroughSubject<Void, Never>()
    /// Once, as history has been read from disk.
    let loaded = PassthroughSubject<Void, Never>()
    /// Each page's address as it reads (`readable`), worked out once: its id is its address, so it never changes.
    private var readableCache: [String: String] = [:]
    /// Goes up with every change to `entries`: Sync compares this instead of all of history.
    private(set) var changeCount = 0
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

    /// Only Personal's history is synced, so only it keeps Sync's notes (what was removed, put back or cleared). They
    /// live in shared settings: another profile clearing its history used to clear Personal's on every Mac.
    private let syncs: Bool

    /// `file` nil: in memory only, loaded at once (tests).
    init(file: URL?) {
        self.file = file
        syncs = file.map { $0.standardizedFileURL == AppPaths.support.appendingPathComponent("history.json").standardizedFileURL } ?? true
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
                if let start = self.clearedSinceBeforeLoad {
                    let gone = loaded.values.filter { $0.lastVisit >= start }.map(\.id)
                    for id in gone { loaded[id] = nil }
                    // Noted for Sync, as any cleared page is. Not through remove(ids:): these were never in `entries`, so
                    // nothing was noted, and a page visited again since the clear lost that visit.
                    let now = Date()
                    var removed = self.removals, back = self.restorations
                    for id in gone where self.entries[id] == nil { removed[id] = now; back[id] = nil }
                    self.removals = removed
                    self.restorations = back
                }
                for id in self.removedBeforeLoad { loaded[id] = nil }
                self.clearedBeforeLoad = false
                self.clearedSinceBeforeLoad = nil
                self.removedBeforeLoad = []
                // Pages visited while it was being read win over the file.
                if !loaded.isEmpty { self.entries = loaded.merging(self.entries, uniquingKeysWith: HistoryEntry.merged) }
                self.isLoaded = true
                self.prune()
                self.loaded.send()
            }
        }
    }
    /// What was removed before the file was read, so the file doesn't bring it back.
    private var removedBeforeLoad: Set<String> = []
    private var clearedBeforeLoad = false
    /// Clear History for a time span asked for before the file was read: from when.
    private var clearedSinceBeforeLoad: Date?
    /// The file is there but couldn't be read, so saving would wipe the history in it.
    private var unreadable = false

    static func key(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.fragment = nil
        // Never a password in the address (https://user:secret@host/): it was kept in History, and synced.
        components.user = nil; components.password = nil
        return components.url
    }

    /// A page's title as kept: a page sets its own, and one a megabyte long was saved, synced and searched at every
    /// keystroke in full.
    static func keptTitle(_ title: String) -> String { title.utf8.count <= 1_000 ? title : String(title.prefix(1_000)) }

    func record(_ url: URL, title: String, at now: Date = Date()) {
        guard let url = Self.key(url) else { return }
        let title = Self.keptTitle(title)
        if abs(now.timeIntervalSince(lastPrune)) > 3600 { prune() }   // (a clock put back held pruning off until it caught up)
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
        let title = Self.keptTitle(title)
        guard !title.isEmpty, let url = Self.key(url), let entry = entries[url.absoluteString], entry.title != title else { return }
        let key = url.absoluteString, now = Date()
        // Either way round: with the clock put back, a page's title stayed as it was until the clock caught up.
        if !entry.title.isEmpty, let last = titleUpdated[key], abs(now.timeIntervalSince(last)) < 60 { return }
        titleUpdated[key] = now
        if titleUpdated.count > 500 { titleUpdated = titleUpdated.filter { abs(now.timeIntervalSince($0.value)) < 60 } }
        entries[key]?.title = title
        scheduleSave()
    }

    /// History matching what's typed, best first, worked out away from the main thread.
    /// On the main actor: the store isn't an actor, so as a plain async function this ran on a background thread and
    /// read `entries` there while the main thread could be changing it (a page arriving as you typed).
    @MainActor
    func search(_ query: String, limit: Int) async -> [HistoryEntry] {
        let q = query.lowercased()
        guard q.count >= 2 else { return [] }
        let snapshot = entries, known = readableCache
        // Each page's address is decoded once and kept (it was decoded again for all 10,000 pages at every keystroke).
        let (found, learned) = await Task.detached(priority: .userInitiated) { () -> ([HistoryEntry], [String: String]) in
            var learned: [String: String] = [:]
            let now = Date()
            let found = snapshot.values
                .filter { entry in
                    if entry.title.lowercased().containsBytes(q) { return true }
                    if let text = known[entry.id] { return text.containsBytes(q) }
                    let text = Self.readable(entry.url)
                    learned[entry.id] = text
                    return text.containsBytes(q)
                }
                .map { (entry: $0, score: $0.score(at: now)) }
                .sorted { $0.score > $1.score }
                .prefix(limit)
                .map(\.entry)
            return (found, learned)
        }.value
        if !learned.isEmpty {
            if readableCache.count > Self.maxEntries * 2 { readableCache = [:] }   // pages long gone
            readableCache.merge(learned) { a, _ in a }
        }
        return found
    }

    /// The address as it reads, lower-cased: an international site's name and the words in its path as written
    /// ("bücher.de/müller"), not as they travel ("xn--bcher-kva.de/m%C3%BCller"), where typing them never found the page.
    static func readable(_ url: URL) -> String {
        var text = url.absoluteString
        if let host = url.host, host.contains("xn--") { text = text.replacingOccurrences(of: host, with: Punycode.decodeHost(host)) }
        return (text.removingPercentEncoding ?? text).lowercased()
    }

    // MARK: Removing (noted for Sync, so a page removed here goes from your other Macs too)

    private(set) var removals: [String: Date] {
        get { syncs ? Self.forSync(removalsKey) : [:] }
        set { if syncs { Self.setForSync(newValue, removalsKey) } }
    }
    /// Pages Undo put back, so Sync brings them back on your other Macs too.
    private(set) var restorations: [String: Date] {
        get { syncs ? Self.forSync(restorationsKey) : [:] }
        set { if syncs { Self.setForSync(newValue, restorationsKey) } }
    }
    private static func forSync(_ key: String) -> [String: Date] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Date]) ?? [:]
    }
    private static func setForSync(_ value: [String: Date], _ key: String) {
        // Kept with Sync off too: a page deleted meanwhile must stay deleted once Sync is back on.
        let trimmed = value.count > 5_000
            ? Dictionary(uniqueKeysWithValues: value.sorted { $0.value > $1.value }.prefix(5_000).map { ($0.key, $0.value) }) : value
        UserDefaults.standard.set(trimmed.isEmpty ? nil : trimmed, forKey: key)
    }
    /// Before this version was made: the Mac's clock has lost its place (a flat battery starts it years back).
    static var clockIsLost: Bool { Date().timeIntervalSince1970 < 1_796_083_200 }   // 1 December 2026
    /// Also read as Ufolio opens and as the clock is changed (UfolioSync), for the date to be put right there and then:
    /// with Sync off it was put right only once Sync was turned on, and took every page visited until then, on all your Macs.
    private(set) var clearedAt: Date? {
        get {
            guard syncs, let at = UserDefaults.standard.object(forKey: clearedKey) as? Date else { return nil }
            // Cleared while the clock ran ahead, and it's since been put right: dated now, once, and kept. Left ahead, Sync
            // took away every page visited since, over and over, until that time came.
            let now = Date()
            guard at > now.addingTimeInterval(5 * 60), !Self.clockIsLost else { return at }
            UserDefaults.standard.set(now, forKey: clearedKey)
            return now
        }
        set { if syncs { UserDefaults.standard.set(newValue, forKey: clearedKey) } }
    }
    /// Sync has written these to iCloud Drive: they're no longer waiting to be sent. Sync only
    /// reads them before that, so a round cut short (or a quit) never loses them. One removed or
    /// put back again since (a later date) still waits for the next round.
    func forgetSent(removals sent: [String: Date], restorations sentBack: [String: Date]) {
        if !sent.isEmpty { removals = removals.filter { id, at in sent[id].map { at > $0 } ?? true } }
        if !sentBack.isEmpty { restorations = restorations.filter { id, at in sentBack[id].map { at > $0 } ?? true } }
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
        // Merged with a visit since (the page opened again before ⌘Z): that visit's count and time stay.
        for entry in restored { kept[entry.id] = kept[entry.id].map { HistoryEntry.merged(file: entry, recent: $0) } ?? entry; gone[entry.id] = nil; back[entry.id] = now; removedBeforeLoad.remove(entry.id) }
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
        // Before the file is read too: its pages from then on came back once it had been read.
        if !isLoaded { clearedSinceBeforeLoad = min(clearedSinceBeforeLoad ?? start, start) }
        remove(ids: Set(entries.values.filter { $0.lastVisit >= start }.map(\.id)))
    }

    /// All of a profile's history was cleared (what else keeps pages you visited lets them go too).
    static let clearedAll = Notification.Name("UfolioHistoryClearedAll")

    func clear() {
        NotificationCenter.default.post(name: Self.clearedAll, object: self)
        clearedAt = Date()
        if !isLoaded { clearedBeforeLoad = true; removedBeforeLoad = [] }
        removals = [:]; restorations = [:]
        entries = [:]
        // A file that couldn't be read is never saved over, so it kept every page cleared: they all came back once it
        // could be read again. All of it is what's asked to go now.
        if unreadable, let file, (try? FileManager.default.removeItem(at: file)) != nil {
            unreadable = false
            isLoaded = true
        }
        // And the copies kept of it when it was once damaged (history.damaged-….json): every page in them stayed.
        if let file {
            let folder = file.deletingLastPathComponent()
            let present = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            // Sync's records hold history too: a damaged copy of those kept it as well.
            for name in ResetPlan.damagedCopies(of: [file.lastPathComponent] + (syncs ? ["sync-state.json"] : []), among: present) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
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

    /// The `maxEntries` pages worth keeping, best first.
    private static func best(_ list: [HistoryEntry], now: Date) -> [HistoryEntry] {
        list.map { (entry: $0, score: $0.score(at: now)) }.sorted { $0.score > $1.score }.prefix(maxEntries).map(\.entry)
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
        let now = Date()
        // Well over the limit (rare: once per thousand or so new pages): trimmed here too.
        if entries.count > Self.maxEntries + Self.maxEntries / 10 {
            entries = Dictionary(Self.best(Array(entries.values), now: now).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        // Just over it: the same trim for the file, sorted on the save queue rather than on the
        // main thread (it used to sort all 10,000 pages on every save).
        let all = Array(entries.values)
        let write = {
            let snapshot = all.count > Self.maxEntries ? Self.best(all, now: now) : all
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) }
        }
        if waiting { saveQueue.sync(execute: write) } else { saveQueue.async(execute: write) }
    }
}
