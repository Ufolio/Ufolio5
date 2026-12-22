import Foundation

/// Faults found reading all of Ufolio's code after Beta 20.
func registerBugHuntTests() {
    let url = { (s: String) in URL(string: "https://\(s)/")! }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    test("undo merge: only what the step did is taken back") {
        expect(UndoMerge.list(before: [1, 2], after: [1, 2, 3], now: [1, 2, 3, 4], key: { $0 }) == [1, 2, 4], "added since: kept")
        expect(UndoMerge.list(before: [1, 2], after: [1, 2, 3], now: [2, 3], key: { $0 }) == [2], "deleted since: stays deleted")
        expect(UndoMerge.list(before: [1, 2], after: [1], now: [1], key: { $0 }) == [1, 2], "what the step deleted comes back")
        // Undo, then Redo.
        let undone = UndoMerge.list(before: [1], after: [1, 3], now: [1, 3, 4], key: { $0 })
        expect(undone == [1, 4], "undone")
        expect(Set(UndoMerge.list(before: [1, 3, 4], after: undone, now: undone, key: { $0 })) == [1, 3, 4], "redone")
    }
    test("undo merge: an Arc import, with changes made since") {
        let old = Bookmark(title: "Old", url: url("old.example")), came = Bookmark(title: "Arc", url: url("arc.example"), folder: "Work")
        let mine = Bookmark(title: "Mine", url: url("mine.example"))
        let marks = UndoMerge.bookmarks(before: .init(items: [old], emptyFolders: ["Empty"]), after: .init(items: [old, came], emptyFolders: ["Empty"]),
                                        now: .init(items: [old, came, mine], emptyFolders: ["Empty", "New"]))
        expect(marks.items.map(\.title) == ["Old", "Mine"] && marks.emptyFolders == ["Empty", "New"], "bookmarks and folders added since stay")
        // A deletion undone, with another bookmark renamed and moved meanwhile.
        var edited = old; edited.title = "Renamed"; edited.folder = "Work"
        let back = UndoMerge.bookmarks(before: .init(items: [old, mine], emptyFolders: []), after: .init(items: [old], emptyFolders: []),
                                       now: .init(items: [edited], emptyFolders: []))
        expect(back.items == [edited, mine], "what you've changed since stays changed")

        let store = OrbitStore(file: nil)
        let before = store.snapshot
        store.merge(name: "Personal", icon: nil, colour: nil, pinned: [PinnedPage(url: url("a.example"), title: "A")])
        let gone = store.merge(name: "Gone", icon: nil, colour: nil, pinned: [PinnedPage(url: url("b.example"), title: "B")]).orbit
        let kept = store.merge(name: "Kept", icon: nil, colour: nil, pinned: [PinnedPage(url: url("c.example"), title: "C")]).orbit
        let after = store.snapshot
        store.merge(name: "Personal", icon: nil, colour: nil, pinned: [PinnedPage(url: url("mine.example"), title: "Mine")])
        store.merge(name: "Kept", icon: nil, colour: nil, pinned: [PinnedPage(url: url("mine2.example"), title: "Mine 2")])
        let result = UndoMerge.orbits(before: before, after: after, now: store.snapshot)
        expect(result.first?.pinned.map(\.title) == ["Mine"], "your own pin stays, Arc's goes")
        expect(!result.contains { $0.id == gone }, "an imported Orbit goes")
        expect(result.first { $0.id == kept }?.pinned.map(\.title) == ["Mine 2"], "unless you've pinned something in it")
    }
    test("bookmarks: one that isn't ours, dropped on an empty folder, leaves the folder") {
        let store = BookmarkStore(file: nil)
        store.restore(.init(items: [], emptyFolders: ["Empty"]))
        store.move([UUID()], toFolder: "Empty")
        expect(store.emptyFolders == ["Empty"], "still there")
    }
    test("import: a folder with no name adds no blank folder") {
        let html = "<DL><DT><H3>Work</H3><DL><DT><H3></H3><DL><DT><A HREF=\"https://a.example/\">A</A></DL></DL></DL>"
        expect(BookmarkImport.html(html).map(\.folder) == ["Work"], "in the folder around it")
    }

    test("sync: what you do here counts after another Mac's change, though its clock is ahead") {
        let ahead = now.addingTimeInterval(3600)
        expect(SyncEngine.after(ahead, now: now) > ahead, "after it")
        expect(SyncEngine.after(now.addingTimeInterval(-5), now: now) == now, "otherwise now")
        var mine = SyncFile()
        let mark = Bookmark(title: "A", url: url("a.example"))
        SyncEngine.collectBookmarks([mark], into: &mine, now: now, joining: false)
        let key = BookmarkStore.key(mark.url)
        mine.bookmarks?[key]?.modified = ahead
        let theirs = mine
        SyncEngine.collectBookmarks([], into: &mine, now: now, joining: false)
        SyncEngine.merge([theirs], into: &mine, kinds: [.bookmarks], now: now)
        expect(mine.bookmarks?[key]?.deleted == true, "a bookmark deleted here stays deleted")
    }
    test("sync: a changed address is sent, and a bookmark that never crosses doesn't change the order") {
        var mine = SyncFile()
        SyncEngine.collectBookmarks([Bookmark(title: "A", url: URL(string: "https://www.a.example/")!)], into: &mine, now: now, joining: false)
        let better = URL(string: "https://a.example/")!
        SyncEngine.collectBookmarks([Bookmark(title: "A", url: better)], into: &mine, now: now.addingTimeInterval(9), joining: false)
        expect(mine.bookmarks?[BookmarkStore.key(better)]?.url == better, "the new address")
        let stamp = mine.bookmarkOrderModified
        mine.bookmarkOrder?.append("file:///theirs.html")
        SyncEngine.collectBookmarks([Bookmark(title: "A", url: better)], into: &mine, now: now.addingTimeInterval(20), joining: false)
        expect(mine.bookmarkOrderModified == stamp, "no new order")
    }
    test("sync: a setting new in this version isn't sent as changed now") {
        let name = "test.bughunt.\(UUID())", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let key = SyncEngine.settings.first { SyncFile.Setting.encode(true) != nil && SyncEngine.acceptable($0, SyncFile.Setting.encode(true)!) }
        guard let key else { expect(false, "a switch that syncs"); return }
        defaults.set(true, forKey: key)
        var mine = SyncFile()
        mine.settings = [:]   // synced before, without this one
        SyncEngine.collectSettings(defaults, chosen: [], into: &mine, now: now)
        expect(mine.settings?[key]?.modified == SyncFile.untouched, "untouched: older than any choice")
        defaults.set(false, forKey: key)
        SyncEngine.collectSettings(defaults, chosen: [key], into: &mine, now: now)
        expect(mine.settings?[key]?.modified == now, "changed since: now")
    }

    test("vault import: an old Bitwarden password merely renamed doesn't replace a newer one") {
        let json = #"{"encrypted":false,"items":[{"type":1,"name":"A","creationDate":"2020-01-01T00:00:00Z","revisionDate":"2026-12-01T00:00:00Z","login":{"username":"me","password":"old","uris":[{"uri":"https://a.example"}]}}]}"#
        let saved = Vault.Login(host: "a.example", account: "me", password: "new", modified: Date(timeIntervalSince1970: 1_700_000_000))
        let plan = try VaultImport.plan(data: Data(json.utf8), existing: Vault.Contents(logins: [saved]))
        expect(!plan.logins.contains { $0.password == "old" }, "the newer one is kept")
    }
    test("vault import: what stays only in the file is counted, and an email stands in for a username") {
        let csv = "name,url,email,username,password,note,totp\nA,https://a.example,me@a.example,,secret,remember this,\n"
        let plan = try VaultImport.plan(data: Data(csv.utf8), existing: Vault.Contents())
        expect(plan.logins.first?.account == "me@a.example", "the email")
        expect(plan.leftOut == 1, "its note")
    }
    test("vault import: KeePass usernames, and Bitwarden's custom fields") {
        let csv = "\"Account\",\"Login Name\",\"Password\",\"Web Site\",\"Comments\"\n\"My Bank\",\"dan\",\"secret\",\"https://bank.example\",\"\"\n"
        expect(try VaultImport.plan(data: Data(csv.utf8), existing: Vault.Contents()).logins.first?.account == "dan", "the login name, not the title")
        let json = #"{"encrypted":false,"items":[{"type":2,"name":"Safe","fields":[{"name":"Combination","value":"12-34","type":1}]},{"type":3,"name":"Visa","card":{"number":"4111111111111111","code":"123"}}]}"#
        let plan = try VaultImport.plan(data: Data(json.utf8), existing: Vault.Contents())
        expect(plan.items.first?.fields.first?.value == "12-34" && plan.items.first?.fields.first?.secret == true, "a hidden field comes too")
        expect(plan.leftOut == 1, "the card's security code stays in the file")
    }
    test("codes: non-breaking spaces, and codes written G-482913") {
        let secret = OneTimeCodes.base32Decode("JBSWY3DPEHPK3PXP")   // one under 80 bits is turned down whatever its spaces
        expect(secret != nil && OneTimeCodes.base32Decode("JBSW\u{a0}Y3DP\u{a0}EHPK\u{a0}3PXP") == secret, "any space")
        expect(EmailAliases.confirmationCode(in: "G-482913 is your verification code") == "482913", "Google's")
        expect(EmailAliases.confirmationCode(in: "Your code:482913") == "482913", "after a colon")
    }
    test("password health: never a perfect score beside a warning") {
        let bad = PasswordHealth.Report(host: "a.example", account: "", issues: [.breached], strength: .strong, sharedWith: [], timesBreached: 1)
        expect(PasswordHealth.score([bad], total: 250) == 99, "99")
        expect(PasswordHealth.score([], total: 250) == 100, "100 with none")
    }

    test("filter lists: headings, unusable sites and unusable selectors") {
        let hosts = try FilterConverter.convert("## Video\n#### Ads ####\n0.0.0.0 ads.example ## ads\n0.0.0.0 more.example")
        expect(!hosts.json.lowercased().contains("css-display-none"), "a heading hides nothing")
        expect(hosts.json.contains("ads") && hosts.json.contains("more"), "both hosts")
        let rules = try FilterConverter.convert("[Adblock Plus 2.0]\ngoogle.*,news.example##.advert\n##.gone {remove: true;}\n||a.example^$script,from=b.example")
        expect(rules.json.contains(#"news\\.example"#) && rules.json.contains(".advert"), "the site named beside google.*")
        expect(!rules.json.contains("{remove") && rules.skipped >= 1, "left out, and counted")
        expect(rules.json.contains("b.example"), "from= is domain=")
    }
    test("uBlock arguments: quotes that are part of the text stay") {
        expect(UBlockCore.arguments(#"trusted-rpnt, script, "isPro":false, "isPro":true"#) == ["trusted-rpnt", "script", #""isPro":false"#, #""isPro":true"#], "kept")
    }
    test("redirects: Disqus's signature goes, href.li's section stays") {
        UserDefaults.standard.register(defaults: [Prefs.debounceLinks: true])   // as Prefs registers it (it leaned on another test's)
        let disqus = URL(string: "https://disq.us/url?url=https%3A%2F%2Fnews.example%2Fpage%3AoI3vQabcdefghij&cuid=1")!
        expect(CleanLinks.skipRedirect(disqus)?.absoluteString == "https://news.example/page", "no signature")
        expect(CleanLinks.skipRedirect(URL(string: "https://href.li/?https://news.example/page#part")!)?.absoluteString == "https://news.example/page#part", "the section")
    }

    test("sites: everyone on uk.com is their own") {
        expect(Domains.site("www.shop-a.uk.com") == "shop-a.uk.com", "a shop")
        expect(Domains.site("me.duckdns.org") == "me.duckdns.org", "a home server")
    }
    test("profiles: never two called Profile 3") {
        let name = "test.profiles.\(UUID())", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let a = Profiles.add(name: "", symbol: "person", color: .blue, defaults: defaults)
        let b = Profiles.add(name: "", symbol: "person", color: .blue, defaults: defaults)
        Profiles.remove(a.id, defaults: defaults)
        let c = Profiles.add(name: "", symbol: "person", color: .blue, defaults: defaults)
        expect(b.name != c.name, "two names")
    }
    test("orbits: keycap emoji count as emoji, plain characters don't") {
        expect(Orbit.isEmoji("1️⃣") && Orbit.isEmoji("🚀"), "emoji")
        expect(!Orbit.isEmoji("1") && !Orbit.isEmoji("a"), "not")
    }
}
