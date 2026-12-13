import Foundation

func registerSpeedTests() {
    test("speed: top sites are the highest-scoring, one per site, web pages only") {
        let now = Date()
        func entry(_ url: String, visits: Int, daysAgo: Double) -> HistoryEntry {
            HistoryEntry(url: URL(string: url)!, title: "", visits: visits, lastVisit: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let entries = [
            entry("https://news.example.com/a", visits: 10, daysAgo: 1),    // 10
            entry("https://news.example.com/b", visits: 50, daysAgo: 100),  // 5, same site as above
            entry("https://mail.example.com/", visits: 4, daysAgo: 1),      // 4
            entry("https://old.example.com/", visits: 30, daysAgo: 20),     // 15
            entry("file:///Users/me/notes.html", visits: 99, daysAgo: 0),   // not a web page
            entry("https://kept.example.com/", visits: 40, daysAgo: 0),     // excluded below
        ]
        let top = HistoryEntry.top(entries, limit: 3, now: now, site: { $0.host ?? "" }, excluding: ["kept.example.com"])
        expect(top.map(\.url.absoluteString) == ["https://old.example.com/", "https://news.example.com/a", "https://mail.example.com/"],
               "by score, one per site, web only, excluded left out: \(top.map(\.url.absoluteString))")
        expect(HistoryEntry.top(entries, limit: 0, now: now, site: { $0.host ?? "" }).isEmpty, "limit 0")
    }
}
