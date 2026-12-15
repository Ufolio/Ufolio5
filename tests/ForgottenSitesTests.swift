import Foundation

func registerForgottenSitesTests() {
    test("one site forgotten is named; several cleared together share one notice") {
        var group = ForgottenSites()
        let now = Date(timeIntervalSince1970: 1_000_000)
        let one = Notice.sitesForgotten(group.add(["example.com"], at: now))
        expect(one.title == "example.com forgotten", "named")
        expect(one.detail == "Its cookies and website data were cleared after you closed it.", "its")
        expect(one.kind == .siteForgotten(count: 1), "kind")
        let three = Notice.sitesForgotten(group.add(["bbc.co.uk", "example.com", "news.com"], at: now.addingTimeInterval(3)))
        expect(three.title == "3 sites forgotten", "counted, not stacked, and not counted twice")
        expect(three.detail == "Their cookies and website data were cleared after you closed them.", "their")
        expect(three.id == one.id, "the same card, updated")
    }
    test("a clear after the notice has gone, or after it was closed, starts afresh") {
        var group = ForgottenSites()
        let now = Date(timeIntervalSince1970: 1_000_000)
        _ = group.add(["a.com", "b.com"], at: now)
        expect(group.add(["c.com"], at: now.addingTimeInterval(11)) == ["c.com"], "after 10 seconds")
        group.reset()
        expect(group.add(["d.com"], at: now.addingTimeInterval(12)) == ["d.com"], "after closing it")
        expect(group.add([""], at: now.addingTimeInterval(13)) == ["d.com"], "no empty site")
    }
}
