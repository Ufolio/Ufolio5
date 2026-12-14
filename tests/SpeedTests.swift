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
    test("speed: top sites picked from the best few match a full sort, ties included") {
        let now = Date()
        var rng = SystemRandomNumberGenerator()
        for round in 0..<40 {
            // Few hosts and few distinct scores, so pages share sites and tie often.
            let entries = (0..<Int.random(in: 0...400, using: &rng)).map { i in
                HistoryEntry(url: URL(string: "\(Bool.random(using: &rng) ? "https" : "ftp")://h\(Int.random(in: 0..<30, using: &rng)).example/\(i)")!,
                             title: "", visits: Int.random(in: 1...6, using: &rng),
                             lastVisit: now.addingTimeInterval(-Double([0, 10, 20, 50, 200].randomElement(using: &rng)!) * 86_400))
            }
            let excluding = Set((0..<Int.random(in: 0...12, using: &rng)).map { _ in "h\(Int.random(in: 0..<30, using: &rng)).example" })
            let limit = Int.random(in: 1...12, using: &rng)
            // As it was: every page sorted.
            var seen = excluding, expected: [HistoryEntry] = []
            for (entry, _) in entries.filter({ ["http", "https"].contains($0.url.scheme ?? "") })
                .map({ (entry: $0, score: $0.score(at: now)) }).sorted(by: { $0.score > $1.score })
                where seen.insert(entry.url.host ?? "").inserted {
                expected.append(entry)
                if expected.count == limit { break }
            }
            let top = HistoryEntry.top(entries, limit: limit, now: now, site: { $0.host ?? "" }, excluding: excluding)
            expect(top == expected, "round \(round): \(top.map(\.url)) vs \(expected.map(\.url))")
        }
    }
}
