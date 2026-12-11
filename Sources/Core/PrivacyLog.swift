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
        if let file, let saved = AppPaths.load([String: Day].self, from: file) { days = saved }
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func key(_ date: Date) -> String { dayFormat.string(from: date) }

    func blocked(tracker: String, on site: String, at date: Date = Date()) {
        guard !tracker.isEmpty, !site.isEmpty, tracker != site else { return }
        let k = Self.key(date)
        var day = days[k] ?? Day()
        if day.trackers[tracker]?.contains(site) == true { return }   // nothing new: no save
        guard day.trackers.values.reduce(0, { $0 + $1.count }) < Self.maxPairsPerDay else { return }
        day.trackers[tracker, default: []].insert(site)
        days[k] = day
        changed(date)
    }

    func visited(_ site: String, at date: Date = Date()) {
        guard !site.isEmpty else { return }
        let k = Self.key(date)
        var day = days[k] ?? Day()
        guard day.visited.insert(site).inserted else { return }
        days[k] = day
        changed(date)
    }

    func report(now: Date = Date()) -> Report {
        let recent = Set((0..<30).map { Self.key(now.addingTimeInterval(-Double($0) * 86_400)) })
        var trackerSites: [String: Set<String>] = [:]
        var visited: Set<String> = []
        for (k, day) in days where recent.contains(k) {
            for (tracker, sites) in day.trackers { trackerSites[tracker, default: []].formUnion(sites) }
            visited.formUnion(day.visited)
        }
        let contacting = trackerSites.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        visited.formUnion(contacting)
        let top = trackerSites.max { a, b in a.value.count == b.value.count ? a.key > b.key : a.value.count < b.value.count }
        return Report(trackers: trackerSites.count, sitesVisited: visited.count,
                      sitesContactingTrackers: contacting.count, top: top.map { ($0.key, $0.value.count) })
    }

    /// Forgets everything (Settings › Privacy › Clear History also clears this).
    func clear() { days = [:]; scheduleSave() }

    private func changed(_ date: Date) {
        let cutoff = Self.key(date.addingTimeInterval(-29 * 86_400))
        days = days.filter { $0.key >= cutoff }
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

    /// Written away from the main thread (this ran every 10 seconds while you browsed); `waiting`
    /// as Ufolio quits.
    func saveNow(waiting: Bool = false) {
        guard let file else { return }
        let snapshot = days
        let write = { if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) } }
        if waiting { saveQueue.sync(execute: write) } else { saveQueue.async(execute: write) }
    }

    private let saveQueue = DispatchQueue(label: "Ufolio.privacyLog.save", qos: .utility)
}
