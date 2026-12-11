import Foundation

func registerRecentlyClosedTests() {
    test("recently closed: newest first, one per address, at most 20") {
        let r = RecentlyClosed(file: nil)
        r.add(URL(string: "https://a.com")!, title: "A")
        r.add(URL(string: "https://b.com")!, title: "B")
        r.add(URL(string: "https://a.com")!, title: "A again")
        expect(r.tabs.map(\.title) == ["A again", "B"], "order (\(r.tabs.map(\.title)))")
        for i in 0..<30 { r.add(URL(string: "https://s\(i).com")!, title: "\(i)") }
        expect(r.tabs.count == 20, "capped (\(r.tabs.count))")
    }
    test("recently closed: reopening takes it off, start pages aren't kept") {
        let r = RecentlyClosed(file: nil)
        r.add(URL(string: "https://a.com")!, title: "A")
        r.add(URL(string: "about:blank")!, title: "")
        expect(r.tabs.count == 1, "blank not kept")
        let tab = r.popLatest()
        expect(tab?.title == "A" && r.tabs.isEmpty, "popped")
    }
    test("recently closed: clearing history since a time forgets tabs closed since then") {
        let r = RecentlyClosed(file: nil)
        r.add(URL(string: "https://old.com")!, title: "Old", closed: Date(timeIntervalSinceNow: -7200))
        r.add(URL(string: "https://new.com")!, title: "New")
        r.clear(since: Date(timeIntervalSinceNow: -3600))
        expect(r.tabs.map(\.title) == ["Old"], "kept the older one (\(r.tabs.map(\.title)))")
    }
}
