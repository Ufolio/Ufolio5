import Foundation

/// One Mac's file in iCloud Drive: its records of everything that syncs.
struct SyncFile: Codable {
    var format = 1
    var device = ""
    var name = ""
    var laptop = false
    var app = ""
    var updated: Date?

    var bookmarks: [String: BookmarkRecord]?
    var bookmarkOrder: [String]?
    var bookmarkOrderModified: Date?
    var history: [String: HistoryRecord]?
    var historyCleared: Date?
    var settings: [String: Setting]?
    var tabs: [Tab]?

    /// "Older than anything": what a Mac already had before it first synced.
    static let beginning = Date(timeIntervalSince1970: 0)
    /// Older still: a setting never changed from Ufolio's own default.
    static let untouched = Date(timeIntervalSince1970: -1)
    /// Deletions are remembered for 90 days (a Mac away for longer may bring something back).
    static let keepDeletions: TimeInterval = 90 * 86_400

    /// How far ahead of this Mac's clock another Mac's times may be. A day: a Mac whose clock was
    /// set by hand, or is on the wrong time zone, is often minutes or hours out, and with only five
    /// minutes everything it changed was thrown away as "from the future".
    static let clockSkew: TimeInterval = 86_400

    /// Undoes the old launch bug: a time saved in milliseconds since 1970 was read back as seconds
    /// since 2001, so each launch moved it about a thousand times further on. Undone a step at a
    /// time until it's no longer in the future (one that started out "old" ends up in 2001, still
    /// older than any real change).
    ///
    /// Then a time still ahead of this Mac's clock by more than `clockSkew` counts as older than
    /// anything. It isn't brought down to "now": that would move on with the clock, so a file dated
    /// days ahead would win every merge (and a future "history cleared" would wipe history every
    /// round) until that day came.
    static func repaired(_ date: Date, now: Date = Date()) -> Date {
        let limit = now.timeIntervalSince1970 + 2 * 86_400
        var t = date.timeIntervalSince1970
        var steps = 0
        while t > limit, t.isFinite, steps < 40 {
            t = (t - Date.timeIntervalBetween1970AndReferenceDate) / 1000
            steps += 1
        }
        if t > now.timeIntervalSince1970 + clockSkew || !t.isFinite { return beginning }
        // Nothing to put right: the very same date. Made again from seconds since 1970 it lost its last bit, so history
        // never quite matched what was here, and all of it was put in place again after nearly every round.
        return steps == 0 ? date : Date(timeIntervalSince1970: t)
    }

    /// As `repaired`, for something done on this Mac: made while its clock ran ahead, it counts as made now. Counted as
    /// older than anything, a page visited then went from History, a bookmark changed then went back to how your other
    /// Macs had it, and one deleted then came back. (One the old launch bug moved comes back as 2001 or later.)
    static func repairedOwn(_ date: Date, now: Date) -> Date {
        let fixed = repaired(date, now: now)
        return date > now && fixed < Date(timeIntervalSinceReferenceDate: 0) ? now : fixed
    }

    /// This file with any time from the old launch bug brought back, and none in the future
    /// (see `repaired`). `own`: this Mac's own records (see `repairedOwn`).
    func repairingDates(now: Date = Date(), own: Bool = false) -> SyncFile {
        func fix(_ d: Date) -> Date { own ? Self.repairedOwn(d, now: now) : Self.repaired(d, now: now) }
        var file = self
        // When it last synced is only shown, so a time ahead of the clock just reads as now.
        file.updated = updated.map { let d = fix($0); return d == Self.beginning ? min($0, now) : d }
        file.bookmarkOrderModified = bookmarkOrderModified.map(fix)
        file.historyCleared = historyCleared.map { Self.repaired($0, now: now) }   // this Mac's own is dated afresh by HistoryStore
        file.bookmarks = bookmarks?.mapValues { var r = $0; r.modified = fix(r.modified); return r }
        file.history = history?.mapValues { var r = $0; r.last = fix(r.last); r.deleted = r.deleted.map(fix); r.restored = r.restored.map(fix); return r }
        file.settings = settings?.mapValues { var r = $0; r.modified = fix(r.modified); return r }
        return file
    }

    /// Whether a change beats another: the newer one, or (made at the same moment) the same pick
    /// on every Mac.
    static func newer(_ a: Date, _ aTieBreak: String, than b: Date, _ bTieBreak: String) -> Bool {
        a != b ? a > b : aTieBreak > bTieBreak
    }

    struct BookmarkRecord: Codable, Equatable {
        var title: String
        var url: URL
        var folder: String?
        var modified: Date
        var deleted: Bool?

        /// Every field, for breaking a tie: by title alone, two Macs with the same title in different folders
        /// (or one deleted) each kept their own, and never agreed.
        var tieBreak: String {
            [title, url.absoluteString, folder ?? "", deleted == true ? "1" : "0"].joined(separator: "\u{0}")
        }
    }

    struct HistoryRecord: Codable, Equatable {
        var url: URL
        var title: String
        var visits: Int
        var last: Date
        /// When it was removed (a visit after that brings it back).
        var deleted: Date?
        /// When Undo put it back after it was removed: that beats the removal, as a visit would.
        var restored: Date? = nil

        /// When it last changed: removed, visited or put back.
        var changed: Date { deleted ?? max(last, restored ?? .distantPast) }

        static func newer(_ a: HistoryRecord, _ b: HistoryRecord) -> HistoryRecord {
            if a.deleted != nil || b.deleted != nil { return a.changed >= b.changed ? a : b }
            var merged = a.last >= b.last ? a : b
            merged.visits = max(a.visits, b.visits)
            merged.restored = [a.restored, b.restored].compactMap { $0 }.max()
            return merged
        }
    }

    struct Setting: Codable, Equatable {
        var value: Value
        var modified: Date

        /// A setting's value as text with its kind ("b:1", "i:2", "d:1.5", "s:google").
        struct Value: Codable, Equatable {
            var text: String
            var decoded: Any? {
                let body = String(text.dropFirst(2))
                switch text.prefix(2) {
                case "b:": return body == "1"
                case "i:": return Int(body)
                case "d:": return Double(body)
                case "s:": return body
                default: return nil
                }
            }
        }

        static func encode(_ object: Any?) -> Value? {
            switch object {
            case let number as NSNumber:
                if CFGetTypeID(number) == CFBooleanGetTypeID() { return Value(text: "b:" + (number.boolValue ? "1" : "0")) }
                if CFNumberIsFloatType(number) { return Value(text: "d:\(number.doubleValue)") }
                return Value(text: "i:\(number.intValue)")
            case let string as String:
                return Value(text: "s:" + string)
            default:
                return nil
            }
        }
    }

    struct Tab: Codable, Hashable {
        var title: String
        var url: URL
        /// The name of the tab's Orbit (left out with one Orbit; older versions ignore it).
        var orbit: String? = nil
    }
}

/// What syncs (each can be switched off in Settings › Sync).
enum SyncKind: String, CaseIterable, Identifiable {
    case bookmarks, history, tabs, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bookmarks: "Bookmarks"
        case .history: "History"
        case .tabs: "Open Tabs"
        case .settings: "Settings"
        }
    }
    var detail: String {
        switch self {
        case .bookmarks: "Every bookmark and folder, in the same order."
        case .history: "Pages you’ve visited, for suggestions and History."
        case .tabs: "See what’s open on your other Macs, and pick up where you left off."
        case .settings: "Your layout, search engine and privacy choices."
        }
    }
}

/// Ufolio Sync's records, merging and putting in place: the same rules as Ufolio2, so Macs on
/// either version sync with each other. Each thing is merged one by one, the newest change wins,
/// and deletions are remembered (90 days) so they don't come back from another Mac.
enum SyncEngine {
    /// Settings that sync: Ufolio2's that v5 still has, plus v5's own. Nothing tied to one Mac.
    static let settings: [String] = [
        Prefs.showFullAddress, Prefs.tabLayout, Prefs.searchEngine, Prefs.searchSuggestions,
        Prefs.cleanLinks, Prefs.lookalikeWarning, Prefs.httpsUpgrade, Prefs.globalPrivacyControl,
        Prefs.hideCookieBanners, Prefs.autoRejectCookies, Prefs.collapseAdSpace, Prefs.historyRetention,
        Prefs.warnHTTP, Prefs.fraudWarning, Prefs.blockPopups, Prefs.deAMP, Prefs.debounceLinks,
        Prefs.preloadPages, Prefs.autoPictureInPicture, Prefs.homepage, Prefs.newTabPage, Prefs.newWindowPage, Prefs.lastTabPage, Prefs.opensWith,
        Prefs.smoothText, Prefs.privateSearchEngine, Prefs.privateSearchSame, Prefs.autoCloseTabs, Prefs.showWebsiteColor, Prefs.useMacAccent, Prefs.headStartNotices, Prefs.milestoneNotices, Prefs.alwaysShowTabBar,
        Prefs.appearance, Prefs.suggestHistory, Prefs.suggestBookmarks, Prefs.suggestOpenTabs,
    ]

    // MARK: This Mac → records

    /// When a change made now counts from: always after the one it replaces. A change from a Mac whose clock runs
    /// ahead was "newer" than whatever you did about it here, so a bookmark deleted (or a setting changed) came back
    /// at the same round, for as long as the other clock was ahead.
    static func after(_ previous: Date?, now: Date) -> Date {
        guard let previous, previous >= now else { return now }
        return previous.addingTimeInterval(0.001)
    }

    static func collectBookmarks(_ local: [Bookmark], into mine: inout SyncFile, now: Date, joining: Bool) {
        let first = mine.bookmarks == nil
        var records = mine.bookmarks ?? [:]
        var local = local
        // Joining Macs already syncing: untouched starter bookmarks don't come along.
        if first && joining {
            let starters = Set(BookmarkStore.starters.map { "\($0.title)|\(BookmarkStore.key($0.url))" })
            local.removeAll { $0.folder == nil && starters.contains("\($0.title)|\(BookmarkStore.key($0.url))") }
        }
        var here = Set<String>()
        for bookmark in local {
            let key = BookmarkStore.key(bookmark.url)
            guard here.insert(key).inserted else { continue }   // the same page twice counts once
            // The address too: with a "www." or last slash put right it has the same key, so it was never sent, and the
            // next round put the old address back.
            if let r = records[key], r.deleted != true, r.title == bookmark.title, r.folder == bookmark.folder, r.url == bookmark.url { continue }
            records[key] = .init(title: bookmark.title, url: bookmark.url, folder: bookmark.folder,
                                 modified: first ? SyncFile.beginning : after(records[key]?.modified, now: now), deleted: nil)
        }
        for (key, r) in records where r.deleted != true && !here.contains(key) {
            records[key]?.deleted = true
            records[key]?.modified = after(r.modified, now: now)
        }
        mine.bookmarks = records.filter { $0.value.deleted != true || now.timeIntervalSince($0.value.modified) < SyncFile.keepDeletions }
        var listed = Set<String>()
        let order = local.map { BookmarkStore.key($0.url) }.filter { listed.insert($0).inserted }
        // Looking past pages in the kept order that aren't here: another Mac's bookmark of a file on its disk never comes
        // across, so the two orders never matched and both Macs sent a "new" one, whole file and all, every round for good.
        if mine.bookmarkOrder == nil || order != mine.bookmarkOrder?.filter(listed.contains) {
            mine.bookmarkOrder = order
            mine.bookmarkOrderModified = first ? SyncFile.beginning : after(mine.bookmarkOrderModified, now: now)
        }
    }

    static func collectHistory(_ local: [String: HistoryEntry], removals: [String: Date], restorations: [String: Date] = [:], clearedAt: Date?,
                               into mine: inout SyncFile, now: Date) {
        var records = mine.history ?? [:]
        // A clear dated ahead of the clock (made while it ran fast, since put right) counts for nothing: it took away
        // everything visited since, every round, until its time came. HistoryStore dates it afresh.
        let soon = now.addingTimeInterval(5 * 60)
        if let ahead = mine.historyCleared, ahead > soon { mine.historyCleared = nil }
        if let cleared = clearedAt, cleared <= soon, cleared > (mine.historyCleared ?? .distantPast) {
            mine.historyCleared = cleared
            records = records.filter { $0.value.changed > cleared }   // (removals before it too: see the end of `merge`)
        }
        for (id, entry) in local {
            let last = SyncFile.repairedOwn(entry.lastVisit, now: now)
            if let r = records[id], r.deleted == nil, r.last == last, r.title == entry.title, r.visits == entry.visits { continue }
            // Undo counts from after the removal it undoes: that can be dated a little ahead (after a visit on a Mac with a
            // fast clock), and the page put back went again at the next round.
            let undone = restorations[id].map { after(records[id]?.deleted, now: $0) }
            let back = [undone, records[id]?.restored].compactMap { $0 }.max()
            if let r = records[id], let gone = r.deleted, max(last, back ?? .distantPast) <= gone { continue }   // removed elsewhere since
            records[id] = .init(url: entry.url, title: entry.title, visits: entry.visits, last: last, deleted: nil, restored: back)
        }
        for (id, when) in removals where local[id] == nil {
            // After its last visit, not at the same moment: a tie is kept by a Mac that still has the page, so one
            // visited on a Mac with a fast clock was never removed there.
            if let r = records[id], r.deleted == nil { records[id]?.deleted = after(r.changed, now: when) }
        }
        let cutoff = HistoryRetention.current.maxAge.map { now.addingTimeInterval(-$0) } ?? .distantPast
        records = records.filter { $0.value.deleted.map { now.timeIntervalSince($0) < SyncFile.keepDeletions } ?? ($0.value.last >= cutoff) }
        let live = records.filter { $0.value.deleted == nil }
        if live.count > HistoryStore.maxEntries {
            for (id, _) in live.sorted(by: { $0.value.last > $1.value.last }).dropFirst(HistoryStore.maxEntries) { records[id] = nil }
        }
        mine.history = records
    }

    static func collectSettings(_ defaults: UserDefaults, chosen: Set<String>, into mine: inout SyncFile, now: Date) {
        var records = mine.settings ?? [:]
        for key in settings {
            guard let value = SyncFile.Setting.encode(defaults.object(forKey: key)) else { continue }
            if records[key]?.value == value { continue }
            // The first time, a setting you chose counts as old, one never touched as older still. So does one this
            // Mac has never sent (new in this version): sent as changed now, the last Mac to update put every
            // other Mac's choice back to the default.
            let known = records[key].map { after($0.modified, now: now) }
            records[key] = .init(value: value, modified: known ?? (chosen.contains(key) ? SyncFile.beginning : SyncFile.untouched))
        }
        mine.settings = records
    }

    // MARK: Other Macs → records

    /// Only web pages come from another Mac: a bookmark, tab or homepage that runs script
    /// (javascript:) or carries a page of its own (data:) could be planted to fool you.
    static func isWeb(_ url: URL?) -> Bool { ["http", "https"].contains(url?.scheme?.lowercased() ?? "") }

    /// Settings that hold an address, and whether another Mac's value for one is safe to take:
    /// none, or a web page (homepage is typed text, like the address bar: "example.com" is fine).
    static let addressSettings: Set<String> = [Prefs.homepage]
    static func acceptable(_ key: String, _ value: SyncFile.Setting.Value) -> Bool {
        guard addressSettings.contains(key) else { return true }
        guard let text = (value.decoded as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        if text.isEmpty { return true }
        // Any other scheme is refused outright (javascript:, data:, file:), even one the address
        // bar would read as a search; a port ("example.org:8080") isn't a scheme.
        if let colon = text.firstIndex(of: ":"), let scheme = URL(string: text)?.scheme, !isWeb(URL(string: scheme + ":")),
           text[text.index(after: colon)...].first?.isNumber != true { return false }
        return isWeb(AddressInput.resolve(text, search: { _ in URL(string: "https://search.invalid/")! }))
    }

    static func merge(_ files: [SyncFile], into mine: inout SyncFile, kinds: Set<SyncKind>, now: Date = Date()) {
        // Another Mac's times: none far ahead of this Mac's clock (see `SyncFile.repaired`).
        func fix(_ d: Date) -> Date { SyncFile.repaired(d, now: now) }
        for file in files {
            if kinds.contains(.bookmarks), let theirs = file.bookmarks {
                var records = mine.bookmarks ?? [:]
                for (key, theirs) in theirs where isWeb(theirs.url) {
                    var r = theirs
                    r.modified = fix(r.modified)
                    // Kept to the length this Mac keeps a title to: another Mac's (or an older version's) could be
                    // megabytes, drawn in every list and sent on again from here.
                    r.title = HistoryStore.keptTitle(r.title)
                    if records[key].map({ SyncFile.newer(r.modified, r.tieBreak, than: $0.modified, $0.tieBreak) }) ?? true { records[key] = r }
                }
                mine.bookmarks = records
                if let order = file.bookmarkOrder, let when = file.bookmarkOrderModified.map(fix),
                   SyncFile.newer(when, order.joined(separator: " "), than: mine.bookmarkOrderModified ?? .distantPast, (mine.bookmarkOrder ?? []).joined(separator: " ")) {
                    mine.bookmarkOrder = order
                    mine.bookmarkOrderModified = when
                }
            }
            if kinds.contains(.history) {
                // Not one from more than a few minutes ahead of this Mac's clock: a Mac whose clock ran fast wiped the
                // history visited since, on every Mac, round after round until its time came.
                if let cleared = file.historyCleared.map(fix), cleared <= now.addingTimeInterval(5 * 60),
                   cleared > (mine.historyCleared ?? .distantPast) { mine.historyCleared = cleared }
                if let theirs = file.history {
                    var records = mine.history ?? [:]
                    for (id, theirs) in theirs where isWeb(theirs.url) {
                        var r = theirs
                        r.last = fix(r.last); r.deleted = r.deleted.map(fix); r.restored = r.restored.map(fix)
                        r.title = HistoryStore.keptTitle(r.title)   // searched at every keystroke: kept in bounds, as bookmarks'
                        records[id] = records[id].map { SyncFile.HistoryRecord.newer($0, r) } ?? r
                    }
                    mine.history = records
                }
            }
            if kinds.contains(.settings), let theirs = file.settings {
                var records = mine.settings ?? [:]
                // An address setting that isn't a web page is left out: this Mac keeps its own.
                for (key, theirs) in theirs where settings.contains(key) && acceptable(key, theirs.value) {
                    var r = theirs
                    r.modified = fix(r.modified)
                    if records[key].map({ SyncFile.newer(r.modified, r.value.text, than: $0.modified, $0.value.text) }) ?? true { records[key] = r }
                }
                mine.settings = records
            }
        }
        if let cleared = mine.historyCleared, let records = mine.history {
            // Put back with Undo since counts as a visit since: by its last visit alone, the next round took it away again.
            // Pages removed before the clear go too: it covers them, and their addresses and titles stayed in Sync's
            // records for up to 90 days after Clear History.
            mine.history = records.filter { $0.value.changed > cleared }
        }
    }

    // MARK: Records → this Mac

    static func bookmarks(from mine: SyncFile, current: [Bookmark]) -> [Bookmark] {
        let live = (mine.bookmarks ?? [:]).filter { $0.value.deleted != true }
        let keys = ordered(live.mapValues(\.modified), order: mine.bookmarkOrder)
        let keyed = current.map { (key: BookmarkStore.key($0.url), mark: $0) }   // each worked out once
        let ids = Dictionary(keyed.map { ($0.key, $0.mark.id) }, uniquingKeysWith: { a, _ in a })
        // Sync keeps one record per page; your other bookmarks of the same page (in another folder, say) stay here,
        // each after the synced one, rather than being dropped by the next round.
        var seen = Set<String>(), extras: [String: [Bookmark]] = [:]
        for (key, bookmark) in keyed {
            if !seen.insert(key).inserted, live[key] != nil { extras[key, default: []].append(bookmark) }
        }
        return keys.flatMap { key -> [Bookmark] in
            guard let r = live[key] else { return [] }
            return [Bookmark(id: ids[key] ?? UUID(), title: r.title, url: r.url, folder: r.folder)] + (extras[key] ?? [])
        }
    }

    static func history(from mine: SyncFile, now: Date) -> [String: HistoryEntry] {
        let cutoff = HistoryRetention.current.maxAge.map { now.addingTimeInterval(-$0) } ?? .distantPast
        var wanted: [String: HistoryEntry] = [:]
        for (id, r) in mine.history ?? [:] where r.deleted == nil && r.last >= cutoff {
            wanted[id] = HistoryEntry(url: r.url, title: r.title, visits: r.visits, lastVisit: r.last)
        }
        if wanted.count > HistoryStore.maxEntries {
            let keep = wanted.sorted { $0.value.lastVisit > $1.value.lastVisit }.prefix(HistoryStore.maxEntries)
            wanted = Dictionary(keep.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        }
        return wanted
    }

    /// Settings to change here (key → value), where the merged record differs.
    static func settingsToApply(from mine: SyncFile, defaults: UserDefaults) -> [String: Any] {
        var changes: [String: Any] = [:]
        for (key, record) in mine.settings ?? [:] where settings.contains(key) && acceptable(key, record.value) {
            guard SyncFile.Setting.encode(defaults.object(forKey: key)) != record.value, let value = record.value.decoded else { continue }
            changes[key] = value
        }
        return changes
    }

    /// Live keys in the newest order, then any it doesn't mention (each once).
    static func ordered(_ live: [String: Date], order: [String]?) -> [String] {
        var seen = Set<String>()
        var result = (order ?? []).filter { live[$0] != nil && seen.insert($0).inserted }
        for key in live.keys.sorted(by: { (live[$0]!, $0) < (live[$1]!, $1) }) where !seen.contains(key) {
            result.append(key)
            seen.insert(key)
        }
        return result
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}
