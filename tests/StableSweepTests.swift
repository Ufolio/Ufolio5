import Foundation

/// The Core faults the final sweeps before the stable release fixed, each kept fixed.
func registerStableSweepTests() {
    let search: (String) -> URL = { URL(string: "https://search.example/?q=" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))! }

    test("Stable sweep: a name and password before the host open as an address, never a search") {
        let typed = AddressInput.resolve("admin:secret@192.168.1.1", search: search)?.absoluteString ?? ""
        expect(!typed.hasPrefix("https://search.example"), "router login not sent to the search engine (\(typed))")
        expect(typed.contains("192.168.1.1"), "opens the router (\(typed))")
        let bare = AddressInput.resolve("a:b@nas", search: search)?.absoluteString ?? ""
        expect(bare.hasPrefix("https://search.example"), "a bare name after the @ is still searched (\(bare))")
    }

    test("Stable sweep: 0.0.0.0 counts as this Mac, a public address doesn't") {
        expect(AddressInput.isLocal("0.0.0.0"), "0.0.0.0 is local")
        expect(!AddressInput.isLocal("8.8.8.8"), "8.8.8.8 isn't")
        expect(!AddressInput.isLocal("100.0.0.1"), "100.x isn't")
    }

    test("Stable sweep: Ufolio's GitHub page can't be walked out of") {
        expect(Signing.isOwnPage(URL(string: "https://github.com/Ufolio/Ufolio5/releases")), "own releases page")
        expect(!Signing.isOwnPage(URL(string: "https://github.com/Ufolio/Ufolio5/../../someone/else")), "../ refused")
        expect(!Signing.isOwnPage(URL(string: "https://github.com/Ufolio/Ufolio5/%2e%2e/%2e%2e/someone/else")), "%2e%2e refused")
        expect(!Signing.isOwnPage(URL(string: "https://github.com/someone/else")), "anyone else's")
    }

    test("Stable sweep: a site's pattern escapes every special character") {
        let pattern = FilterConverter.domainFilter("odd(name)+x*.example")
        let regex = try? NSRegularExpression(pattern: pattern)
        expect(regex != nil, "compiles (\(pattern))")
        let url = "https://odd(name)+x*.example/page"
        let hit = regex?.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
        expect(hit, "matches the site itself")
        let other = "https://oddnamex.example/page"
        expect(regex?.firstMatch(in: other, range: NSRange(other.startIndex..., in: other)) == nil, "and not another site")
        expect(FilterConverter.domainFilter("google-analytics.com").contains("google-analytics\\.com"), "plain hosts as before")
    }

    test("Stable sweep: a download name never comes out hidden or empty") {
        let heavy = "e" + String(repeating: "\u{301}", count: 300) + ".command"
        let name = DownloadNames.safe(heavy)
        expect(!name.hasPrefix(".") && !name.isEmpty, "not hidden (\(name.prefix(20)))")
        expect(name == "Download.command", "falls back to Download (\(name.prefix(20)))")
    }

    test("Stable sweep: an oversized recently-closed file loads only what the list holds") {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ufolio-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "RecentlyClosed.json")
        let many = (0..<500).map { RecentlyClosed.Tab(url: URL(string: "https://s\($0).example")!, title: "\($0)", closed: Date()) }
        try? JSONEncoder().encode(many).write(to: file)
        let r = RecentlyClosed(file: file)
        expect(r.tabs.count == 20, "capped at 20 (\(r.tabs.count))")
        expect(r.tabs.first?.title == "0", "the newest kept")
    }

    test("Stable sweep: www on a shared host stays one customer's site") {
        expect(Domains.site("www.github.io") == "www.github.io", "www.github.io")
        expect(Domains.site("www.example.com") == "example.com", "ordinary sites lose www as before")
    }

    test("Stable sweep: plain-http bookmarks are never called fine or dead by Tidy Up") {
        expect(!LinkHealth.canCheck(URL(string: "http://example.com")!), "http isn't checked (ATS refuses it)")
        expect(!LinkHealth.isDead(status: nil, errorCode: NSURLErrorAppTransportSecurityRequiresSecureConnection), "refused by ATS: can't tell")
        expect(LinkHealth.canCheck(URL(string: "https://example.com")!), "https still checked")
    }

    test("Stable sweep: Stable never takes an unflagged test build") {
        let releases: [[String: Any]] = [
            ["tag_name": "v5.0.1-rc.1", "prerelease": false, "draft": false],
            ["tag_name": "v5.0.0", "prerelease": false, "draft": false],
        ]
        let data = try! JSONSerialization.data(withJSONObject: releases)
        expect((try? UpdateReleases.fromAPI(data, beta: false))??.version == "5.0.0", "stable gets 5.0.0")
        expect((try? UpdateReleases.fromAPI(data, beta: true))??.version == "5.0.1-rc.1", "beta gets the rc")
    }

    test("Stable sweep: a saved 'allow every site' default isn't taken") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("perm-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SitePermissionStore(file: file)
        store.defaults[.camera] = .allow
        store.defaults[.microphone] = .deny
        let again = SitePermissionStore(file: file)
        expect(again.defaults[.camera] == nil, "allow for every site dropped")
        expect(again.defaults[.microphone] == .deny, "deny kept")
    }

    test("Stable sweep: leaving a tab keeps the Glance open over it counted as seen") {
        let list = TabList()
        let start = Date(timeIntervalSinceNow: -7200)
        let reading = list.open(URL(string: "https://a.example")!, after: nil, select: true, now: start)
        let glance = list.open(URL(string: "https://b.example")!, after: reading, select: false, now: start)
        let other = list.open(URL(string: "https://c.example")!, after: glance, select: false, now: start)
        list.setGlance(TabList.Glance(tab: glance, over: reading))
        let now = Date()
        list.select(other, now: now)
        let seen = list.tabs.first { $0.id == glance }?.lastSelected ?? .distantPast
        expect(seen > now.addingTimeInterval(-1), "the Glance's clock moved on (\(seen))")
    }
}
