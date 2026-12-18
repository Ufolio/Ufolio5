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
    test("recently closed: forgetting a site takes its tabs and its subdomains', nothing else") {
        let r = RecentlyClosed(file: nil)
        for u in ["https://www.bbc.co.uk/news", "https://sport.bbc.co.uk/f1", "https://notbbc.co.uk/", "https://example.com/bbc.co.uk"] {
            r.add(URL(string: u)!, title: u)
        }
        r.clear(site: "bbc.co.uk")
        expect(r.tabs.map(\.title) == ["https://example.com/bbc.co.uk", "https://notbbc.co.uk/"], "others kept (\(r.tabs.map(\.title)))")
    }
    test("recently closed and site permissions: a file that can't be opened is never saved over") {
        let fm = FileManager.default
        for name in ["recent", "permissions"] {
            let file = fm.temporaryDirectory.appendingPathComponent("\(name)-\(UUID()).json")
            defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path); try? fm.removeItem(at: file) }
            let original = Data("{\"kept\": true}".utf8)
            try original.write(to: file)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            if name == "recent" {
                let r = RecentlyClosed(file: file)
                r.add(URL(string: "https://a.com")!, title: "A")
                r.clear()
            } else {
                let store = SitePermissionStore(file: file)
                store.defaults[.camera] = .deny
            }
            Thread.sleep(forTimeInterval: 0.2)   // RecentlyClosed saves on a queue
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            expect(try Data(contentsOf: file) == original, "\(name): left as it was")
        }
    }
}
