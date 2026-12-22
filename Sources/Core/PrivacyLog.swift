import Foundation

/// Force Field's last 30 days, for the start page's Privacy Report (as Safari's): which trackers
/// were stopped on which sites, and which sites you visited. Kept on this Mac only, as site names
/// (never addresses or pages), a day at a time, and never synced.
final class PrivacyLog {
    static let shared = PrivacyLog(file: AppPaths.support.appendingPathComponent("privacy-report.json"))

    struct Report: Equatable {
        /// Different trackers stopped from profiling you.
        var trackers = 0
        var sitesVisited = 0
        /// Of the sites you visited, how many tried to contact a tracker.
        var sitesContactingTrackers = 0
        /// The tracker seen on the most sites.
        var top: (tracker: String, sites: Int)?
        var share: Double { sitesVisited == 0 ? 0 : min(1, Double(sitesContactingTrackers) / Double(sitesVisited)) }

        static func == (a: Report, b: Report) -> Bool {
            a.trackers == b.trackers && a.sitesVisited == b.sitesVisited && a.sitesContactingTrackers == b.sitesContactingTrackers
                && a.top?.tracker == b.top?.tracker && a.top?.sites == b.top?.sites
        }
    }

    private struct Day: Codable {
        /// Tracker site → the sites it was stopped on.
        var trackers: [String: Set<String>] = [:]
        var visited: Set<String> = []
    }

    private var days: [String: Day] = [:]   // "2026-12-11" → that day
    private let file: URL?
    private var saveScheduled = false
    /// A busy day can't grow the file without end.
    private static let maxPairsPerDay = 5_000

    var dayCount: Int { days.count }

    /// `file` nil: kept in memory only (tests).
    init(file: URL?) {
        self.file = file
        // A file that couldn't be opened just now isn't overwritten with nothing (the month's report was lost).
        if let file {
            switch AppPaths.read([String: Day].self, from: file) {
            case .found(let saved): days = saved
            case .none, .damaged: break
            case .unreadable: unreadable = true
            }
        }
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func key(_ date: Date) -> String { dayFormat.string(from: date) }

    /// A page load can block hundreds of requests: the day's key is worked out once a day,
    /// not for each of them.
    private var dayKey: (key: String, day: DateInterval)?
    private var cutoffKey: (key: String, day: DateInterval)?
    private static let dayCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = dayFormat.timeZone
        return c
    }()

    private static func key(_ date: Date, cached: inout (key: String, day: DateInterval)?) -> String {
        if let cached, cached.day.start <= date, date < cached.day.end { return cached.key }
        let k = key(date)
        if let day = dayCalendar.dateInterval(of: .day, for: date) { cached = (k, day) }
        return k
    }
    private func key(_ date: Date) -> String { Self.key(date, cached: &dayKey) }

    /// Pairs kept each day, counted as they're added (not by adding up the whole day each time).
    private var pairCounts: [String: Int] = [:]
    /// Older days are dropped when the oldest day kept moves on (once a day), not on every change.
    private var prunedTo: String?
    /// The 30 days' totals, kept up to date as pairs and visits come in: the start page asks on
    /// every new tab, and adding up 30 days of trackers again after nearly every page load was
    /// needless work. Worked out afresh only when the 30 days move on or older days are dropped.
    private struct Totals {
        var recent: Set<String>
        var trackerSites: [String: Set<String>] = [:]
        var contacting: Set<String> = []
        /// Sites visited or contacting a tracker.
        var sites: Set<String> = []
        var top: (tracker: String, sites: Int)?

        var report: Report {
            Report(trackers: trackerSites.count, sitesVisited: sites.count, sitesContactingTrackers: contacting.count, top: top)
        }

        /// The tracker seen on the most sites, ties going to the first name, as `report` picks it.
        static func isAbove(_ a: (tracker: String, sites: Int), _ b: (tracker: String, sites: Int)?) -> Bool {
            guard let b else { return true }
            return a.sites == b.sites ? a.tracker < b.tracker : a.sites > b.sites
        }

        mutating func add(tracker: String, site: String) {
            trackerSites[tracker, default: []].insert(site)
            let count = trackerSites[tracker]?.count ?? 0
            contacting.insert(site); sites.insert(site)
            // Counts only grow, so the top is this tracker or stays as it was.
            if top?.tracker == tracker || Self.isAbove((tracker, count), top) { top = (tracker, count) }
        }
    }
    private var totals: Totals?
    /// The last 30 days' keys, and the times they hold for (a day, give or take clock changes).
    private var recentKeys: (keys: Set<String>, from: Date, until: Date)?

    func blocked(tracker: String, on site: String, at date: Date = Date()) {
        guard !tracker.isEmpty, !site.isEmpty, tracker != site else { return }
        let k = key(date)
        if days[k]?.trackers[tracker]?.contains(site) == true { return }   // nothing new: no save
        let pairs = pairCounts[k] ?? days[k].map { $0.trackers.values.reduce(0) { $0 + $1.count } } ?? 0
        guard pairs < Self.maxPairsPerDay else { return }
        days[k, default: Day()].trackers[tracker, default: []].insert(site)   // in place, no copies
        pairCounts[k] = pairs + 1
        if totals?.recent.contains(k) == true { totals?.add(tracker: tracker, site: site) } else { totals = nil }
        changed(date)
    }

    func visited(_ site: String, at date: Date = Date()) {
        guard !site.isEmpty else { return }
        let k = key(date)
        guard days[k, default: Day()].visited.insert(site).inserted else { return }
        if totals?.recent.contains(k) == true { totals?.sites.insert(site) } else { totals = nil }
        changed(date)
    }

    func report(now: Date = Date()) -> Report {
        let recent = recentDays(now)
        if let totals, totals.recent == recent { return totals.report }
        var trackerSites: [String: Set<String>] = [:]
        var visited: Set<String> = []
        for (k, day) in days where recent.contains(k) {
            for (tracker, sites) in day.trackers { trackerSites[tracker, default: []].formUnion(sites) }
            visited.formUnion(day.visited)
        }
        let contacting = trackerSites.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        visited.formUnion(contacting)
        let top = trackerSites.max { a, b in a.value.count == b.value.count ? a.key > b.key : a.value.count < b.value.count }
        let fresh = Totals(recent: recent, trackerSites: trackerSites, contacting: contacting, sites: visited,
                           top: top.map { ($0.key, $0.value.count) })
        totals = fresh
        return fresh.report
    }

    /// The keys of `now`'s day and the 29 before it (30 steps of 24 hours back), worked out once
    /// a day rather than formatting 30 dates for each new tab. Kept for exactly the times that
    /// give the same 30 keys, so a clock change in the month can't make it differ.
    private func recentDays(_ now: Date) -> Set<String> {
        if let recentKeys, recentKeys.from <= now, now < recentKeys.until { return recentKeys.keys }
        // By calendar days, not 24-hour steps: just after the spring clock change those skipped a day.
        var keys: Set<String> = []
        for i in 0..<30 {
            if let date = Self.dayCalendar.date(byAdding: .day, value: -i, to: now) { keys.insert(Self.key(date)) }
        }
        if let today = Self.dayCalendar.dateInterval(of: .day, for: now) {
            recentKeys = (keys, today.start, today.end)   // the same 30 keys all today
        } else { recentKeys = nil }
        return keys
    }

    /// Forgets everything (Settings › Privacy › Clear History also clears this).
    func clear() {
        days = [:]; pairCounts = [:]; prunedTo = nil; totals = nil
        // Cleared on purpose: written down even if the file couldn't be read (it never was, so the old log came back).
        unreadable = false
        scheduleSave()
    }

    /// A site forgotten (Library › Forget This Site): its name goes from every day, as a site you visited and as one
    /// a tracker was stopped on. It stayed for a month, and in the Privacy Report.
    func forget(site: String) {
        guard !site.isEmpty else { return }
        var changed = false
        for (k, var day) in days {
            var dayChanged = day.visited.remove(site) != nil
            for (tracker, sites) in day.trackers where sites.contains(site) {
                var left = sites; left.remove(site)
                day.trackers[tracker] = left.isEmpty ? nil : left
                dayChanged = true
            }
            if dayChanged { days[k] = day; pairCounts[k] = nil; changed = true }
        }
        guard changed else { return }
        totals = nil
        unreadable = false
        scheduleSave()
    }

    /// History cleared from `start` on (the last hour, today…): the days it touches go from the report too.
    func clear(since start: Date) {
        let from = Self.key(start)
        let before = days.count
        days = days.filter { $0.key < from }
        guard days.count != before else { return }
        pairCounts = pairCounts.filter { $0.key < from }
        totals = nil
        unreadable = false
        scheduleSave()
    }

    /// Days added since the last prune are all after its cutoff, so pruning again to the same
    /// cutoff would drop nothing.
    private func changed(_ date: Date) {
        let cutoff = Self.key(Self.dayCalendar.date(byAdding: .day, value: -29, to: date) ?? date.addingTimeInterval(-29 * 86_400), cached: &cutoffKey)
        if prunedTo != cutoff {
            totals = nil   // days it counted may go
            days = days.filter { $0.key >= cutoff }
            pairCounts = pairCounts.filter { $0.key >= cutoff }
            prunedTo = cutoff
        }
        scheduleSave()
    }

    private func scheduleSave() {
        guard file != nil, !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.saveScheduled = false
            self?.saveNow()
        }
    }

    /// The file is there but couldn't be opened: not saved over (see init).
    private var unreadable = false

    /// Written away from the main thread (this ran every 10 seconds while you browsed); `waiting`
    /// as Ufolio quits.
    func saveNow(waiting: Bool = false) {
        guard let file, !unreadable else { return }
        let snapshot = days
        let write = { if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) } }
        if waiting { saveQueue.sync(execute: write) } else { saveQueue.async(execute: write) }
    }

    private let saveQueue = DispatchQueue(label: "Ufolio.privacyLog.save", qos: .utility)
}
