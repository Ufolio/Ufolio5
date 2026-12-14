import Foundation

func registerPrivacyReportTests() {
    let now = Date()
    let day: TimeInterval = 86_400

    test("privacy report: trackers, share of sites and the most contacted tracker") {
        let log = PrivacyLog(file: nil)
        log.visited("news.com", at: now); log.visited("shop.com", at: now); log.visited("quiet.org", at: now)
        log.blocked(tracker: "doubleclick.net", on: "news.com", at: now)
        log.blocked(tracker: "doubleclick.net", on: "shop.com", at: now)
        log.blocked(tracker: "doubleclick.net", on: "shop.com", at: now)   // same pair twice counts once
        log.blocked(tracker: "facebook.net", on: "news.com", at: now)
        let r = log.report(now: now)
        expect(r.trackers == 2, "two trackers (\(r.trackers))")
        expect(r.sitesVisited == 3 && r.sitesContactingTrackers == 2, "2 of 3 sites (\(r.sitesContactingTrackers)/\(r.sitesVisited))")
        expect(r.top?.tracker == "doubleclick.net" && r.top?.sites == 2, "top tracker (\(String(describing: r.top)))")
    }
    test("privacy report: only the last 30 days count, and older days are dropped") {
        let log = PrivacyLog(file: nil)
        log.blocked(tracker: "old.net", on: "a.com", at: now - 31 * day)
        log.visited("a.com", at: now - 31 * day)
        log.blocked(tracker: "new.net", on: "b.com", at: now - 29 * day)
        log.visited("b.com", at: now - 29 * day)
        let r = log.report(now: now)
        expect(r.trackers == 1 && r.top?.tracker == "new.net", "only new.net (\(r.trackers))")
        expect(log.dayCount <= 30, "old days pruned (\(log.dayCount))")
    }
    test("privacy report: saved and read back") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("privacy-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let log = PrivacyLog(file: file)
        log.visited("a.com", at: now)
        log.blocked(tracker: "t.net", on: "a.com", at: now)
        log.saveNow(waiting: true)
        let again = PrivacyLog(file: file)
        expect(again.report(now: now).trackers == 1, "read back")
    }
    test("privacy report: many blocked requests count as before, the daily cap included") {
        let log = PrivacyLog(file: nil)
        var pairs: [String: Set<String>] = [:], visited: Set<String> = []
        var rng = SystemRandomNumberGenerator()
        for i in 0..<20_000 {
            let tracker = "t\(Int.random(in: 0..<300, using: &rng)).net", site = "s\(Int.random(in: 0..<200, using: &rng)).com"
            log.blocked(tracker: tracker, on: site, at: now)
            if pairs.values.reduce(0, { $0 + $1.count }) < 5_000 { pairs[tracker, default: []].insert(site) }
            if i % 50 == 0 { log.visited(site, at: now); visited.insert(site) }
        }
        let r = log.report(now: now)
        let contacting = pairs.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        let top = pairs.max { a, b in a.value.count == b.value.count ? a.key > b.key : a.value.count < b.value.count }
        expect(pairs.values.reduce(0, { $0 + $1.count }) == 5_000, "the cap was reached")
        expect(r.trackers == pairs.count && r.sitesContactingTrackers == contacting.count
                   && r.sitesVisited == visited.union(contacting).count,
               "counts (\(r.trackers)/\(pairs.count), \(r.sitesContactingTrackers)/\(contacting.count))")
        expect(r.top?.tracker == top?.key && r.top?.sites == top?.value.count, "top tracker")
        log.blocked(tracker: "new.net", on: "a.com", at: now)
        expect(log.report(now: now) == r, "nothing more once the day is full")
        log.blocked(tracker: "new.net", on: "a.com", at: now + day)
        expect(log.report(now: now + day).trackers == r.trackers + (pairs["new.net"] == nil ? 1 : 0), "a new day counts again")
        log.clear()
        expect(log.report(now: now).trackers == 0, "cleared")
    }
}
