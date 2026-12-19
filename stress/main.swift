import Foundation

// Stress test for the parts with no window (scripts/stress-core.sh): history, bookmarks, suggestions, the filter
// converter and the live pack, each pushed far past normal use. Prints how long each step took, and the worst.

@MainActor func time(_ name: String, budget: Double, _ body: () throws -> Void) rethrows {
    let start = Date()
    try body()
    let ms = Date().timeIntervalSince(start) * 1000
    let flag = ms > budget ? "  ← over \(Int(budget)) ms" : ""
    print(String(format: "%-52@ %9.1f ms%@", name as NSString, ms, flag as NSString))
}
@MainActor func timeAsync(_ name: String, budget: Double, _ body: () async -> Void) async {
    let start = Date()
    await body()
    let ms = Date().timeIntervalSince(start) * 1000
    print(String(format: "%-52@ %9.1f ms%@", name as NSString, ms, (ms > budget ? "  ← over \(Int(budget)) ms" : "") as NSString))
}

let words = ["mars", "rover", "news", "swift", "apple", "music", "weather", "recipe", "football", "train", "budget",
             "garden", "photo", "travel", "london", "paris", "code", "review", "design", "glass"]
func title(_ i: Int) -> String { (0..<6).map { words[($0 * 7 + i * 13 + $0 * i) % words.count] }.joined(separator: " ") + " \(i)" }
func url(_ i: Int) -> URL { URL(string: "https://site\(i % 900).example.com/\(words[i % words.count])/page-\(i)?q=\(i)")! }

@MainActor func run() async {
    print("Ufolio stress test (Core) · \(ProcessInfo.processInfo.processorCount) cores\n")

    // History: 10,000 pages (the most kept), each visited, then searched as you type.
    let history = HistoryStore(file: nil)
    let now = Date()
    time("history: record 10,000 pages", budget: 500) {
        for i in 0..<10_000 { history.record(url(i), title: title(i), at: now) }
    }
    time("history: 1,000 visits to pages already there", budget: 50) {
        for i in 0..<1_000 { history.record(url(i * 7), title: title(i * 7), at: now) }
    }
    _ = await history.search("xq", limit: 8)   // the first search learns each address
    var worst = 0.0
    for q in ["ma", "mar", "mars", "mars r", "mars ro", "news lo", "zzzz", "page-99", "site12"] {
        let start = Date()
        _ = await history.search(q, limit: 8)
        worst = max(worst, Date().timeIntervalSince(start) * 1000)
        print("   search \(q): \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }
    print(String(format: "%-52@ %9.1f ms%@", "history: worst search while typing (10,000 pages)" as NSString, worst,
                 (worst > 16 ? "  ← over 16 ms" : "") as NSString))
    time("history: 200 title updates", budget: 20) {
        for i in 0..<200 { history.updateTitle(url(i), title: "(\(i)) Inbox") }
    }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("ufolio-stress-history.json")
    time("history: encode 10,000 pages to a file", budget: 150) {
        let data = try! JSONEncoder().encode(Array(history.entries.values))
        try! data.write(to: file, options: .atomic)
    }
    time("history: read them back", budget: 150) {
        _ = try! JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: file))
    }
    time("history: top sites from 10,000 pages", budget: 30) {
        _ = HistoryEntry.mostVisitedSites(history.entries.values, limit: 12, site: { $0.host ?? "" })
    }

    // Bookmarks: 5,000 in 50 folders.
    let marks = BookmarkStore(file: nil)
    time("bookmarks: add 5,000", budget: 300) {
        for i in 0..<5_000 { _ = marks.add(url: url(i + 50_000), title: title(i), folder: "Folder \(i % 50)") }
    }
    time("bookmarks: move 1,000 to another folder", budget: 50) {
        marks.move(Set(marks.items.prefix(1_000).map(\.id)), toFolder: "Folder 0")
    }
    time("bookmarks: remove 1,000", budget: 50) { marks.remove(ids: Set(marks.items.suffix(1_000).map(\.id))) }

    // Address bar suggestions from 4,000 bookmarks and 500 open tabs' worth of pages.
    worst = 0
    for q in ["m", "ma", "mar", "mars rover", "site3", "zzzz"] {
        let start = Date()
        _ = LocalSuggestions.bookmarks(q, in: marks.items, limit: 2)
        worst = max(worst, Date().timeIntervalSince(start) * 1000)
        print("   suggest \(q): \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }
    print(String(format: "%-52@ %9.1f ms%@", "suggestions: worst bookmark match (4,000)" as NSString, worst,
                 (worst > 8 ? "  ← over 8 ms" : "") as NSString))

    // The filter converter: a 100,000-line list, as the biggest lists are.
    var lines: [String] = []
    for i in 0..<60_000 { lines.append("||ads\(i).tracker\(i % 300).example^") }
    for i in 0..<20_000 { lines.append("site\(i % 2_000).example##.ad-\(i)") }
    for i in 0..<10_000 { lines.append("##.banner-\(i)") }
    for i in 0..<10_000 { lines.append("@@||ok\(i).example^$script") }
    let list = lines.joined(separator: "\n")
    try? time("filters: convert a 100,000-line list", budget: 3_000) { _ = try FilterConverter.convert(list) }

    // A hosts list of 300,000 names.
    let hosts = (0..<300_000).map { "0.0.0.0 h\($0).blocked.example" }.joined(separator: "\n")
    try? time("filters: convert a 300,000-name hosts file", budget: 5_000) { _ = try FilterConverter.convert(hosts) }
}

Task { @MainActor in await run(); exit(0) }
RunLoop.main.run()
