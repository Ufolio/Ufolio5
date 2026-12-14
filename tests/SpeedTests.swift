import Foundation

func registerSpeedTests() {
    test("speed: most visited sites add up a site's pages over the last 30 days") {
        let now = Date()
        func entry(_ url: String, title: String = "", visits: Int, daysAgo: Double) -> HistoryEntry {
            HistoryEntry(url: URL(string: url)!, title: title, visits: visits, lastVisit: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let entries = [
            entry("https://news.example.com/a", visits: 6, daysAgo: 1),               // news: 6 + 8 = 14
            entry("https://news.example.com/b", title: "News", visits: 8, daysAgo: 2), // news's most visited page
            entry("https://mail.example.com/", visits: 10, daysAgo: 1),               // 10
            entry("https://old.example.com/", visits: 500, daysAgo: 40),              // older than 30 days
            entry("file:///Users/me/notes.html", visits: 99, daysAgo: 0),             // not a web page
            entry("https://kept.example.com/", visits: 40, daysAgo: 0),               // excluded below
            entry("https://quiet.example.com/", visits: 1, daysAgo: 1),               // 1
        ]
        let top = HistoryEntry.mostVisitedSites(entries, limit: 2, now: now, site: { $0.host ?? "" }, excluding: ["kept.example.com"])
        expect(top.map(\.page.url.absoluteString) == ["https://news.example.com/b", "https://mail.example.com/"],
               "pages summed by site, its most visited page, 30 days, web only, excluded left out: \(top.map(\.page.url))")
        expect(top.first?.lastVisit == entries[0].lastVisit, "a site's last visit is its latest page's")
        expect(HistoryEntry.mostVisitedSites(entries, limit: 0, now: now, site: { $0.host ?? "" }).isEmpty, "limit 0")
    }
    test("speed: most visited sites with equal scores keep a steady order") {
        let now = Date()
        let entries = ["b", "a", "c"].map {
            HistoryEntry(url: URL(string: "https://\($0).example/")!, title: "", visits: 3, lastVisit: now)
        }
        let top = HistoryEntry.mostVisitedSites(entries, limit: 3, now: now, site: { $0.host ?? "" })
        expect(top.map { $0.page.url.host ?? "" } == ["a.example", "b.example", "c.example"], "ties by site name: \(top.map(\.page.url))")
    }
}
