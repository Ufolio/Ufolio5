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
    test("privacy report: a forgotten site goes from every day, as visited and as tracked on") {
        let log = PrivacyLog(file: nil)
        log.visited("gone.com", at: now - 2 * day); log.visited("kept.com", at: now)
        log.blocked(tracker: "t.net", on: "gone.com", at: now - 2 * day)
        log.blocked(tracker: "t.net", on: "kept.com", at: now)
        log.blocked(tracker: "only.net", on: "gone.com", at: now)
        _ = log.report(now: now)   // totals worked out first: they must be thrown away too
        log.forget(site: "gone.com")
        let r = log.report(now: now)
        expect(r.sitesVisited == 1 && r.sitesContactingTrackers == 1, "only kept.com (\(r.sitesVisited), \(r.sitesContactingTrackers))")
        expect(r.trackers == 1 && r.top?.tracker == "t.net", "only.net went with it (\(r.trackers))")
    }
    test("privacy report: clearing history since a time drops those days and keeps older ones") {
        let log = PrivacyLog(file: nil)
        log.visited("old.com", at: now - 3 * day); log.visited("new.com", at: now)
        log.blocked(tracker: "t.net", on: "new.com", at: now)
        _ = log.report(now: now)
        log.clear(since: now - 60)
        let r = log.report(now: now)
        expect(r.sitesVisited == 1 && r.trackers == 0, "only the older day left (\(r.sitesVisited), \(r.trackers))")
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
    registerPrivacyReportIncrementalTests()
}

func registerPrivacyReportIncrementalTests() {
    let now = Date()
    let day: TimeInterval = 86_400

    test("privacy report: kept up to date as pairs come in, the same as worked out afresh") {
        let log = PrivacyLog(file: nil)
        var events: [(tracker: String?, site: String, at: Date)] = []
        // A log given the same events and asked only once works its report out from scratch.
        func afresh(_ now: Date) -> PrivacyLog.Report {
            let fresh = PrivacyLog(file: nil)
            for e in events { if let t = e.tracker { fresh.blocked(tracker: t, on: e.site, at: e.at) } else { fresh.visited(e.site, at: e.at) } }
            return fresh.report(now: now)
        }
        var rng = SystemRandomNumberGenerator()
        _ = log.report(now: now)   // totals exist from the start, so the pairs below update them in place
        for i in 0..<3_000 {
            let when = now - Double(Int.random(in: 0..<3, using: &rng)) * day
            let tracker = "t\(Int.random(in: 0..<40, using: &rng)).net", site = "s\(Int.random(in: 0..<60, using: &rng)).com"
            log.blocked(tracker: tracker, on: site, at: when); events.append((tracker, site, when))
            if i % 7 == 0 {
                let visited = "v\(Int.random(in: 0..<80, using: &rng)).org"
                log.visited(visited, at: when); events.append((nil, visited, when))
            }
            if i % 300 == 0 { expect(log.report(now: now) == afresh(now), "matches a full count at step \(i)") }
        }
        expect(log.report(now: now) == afresh(now), "final totals match")
        expect(log.report(now: now + day) == afresh(now + day), "the next day: worked out again")
        expect(log.report(now: now) == afresh(now), "and back")
    }
}
