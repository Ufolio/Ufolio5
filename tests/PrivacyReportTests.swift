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
}
