import CryptoKit
import Foundation

func registerSyncTests() {
    let x = Bookmark(title: "Example", url: URL(string: "https://example.com/a")!)
    let starters = BookmarkStore.starters.map { Bookmark(title: $0.title, url: $0.url) }

    test("a joining Mac takes the others' bookmarks, not its own starters") {
        var a = SyncFile(), b = SyncFile()
        let t0 = Date()
        SyncEngine.collectBookmarks(starters + [x], into: &a, now: t0, joining: false)
        SyncEngine.collectBookmarks(starters, into: &b, now: t0, joining: true)
        SyncEngine.merge([a], into: &b, kinds: Set(SyncKind.allCases))
        let onB = SyncEngine.bookmarks(from: b, current: starters)
        expect(onB.contains { $0.url == x.url }, "B has A's bookmark")
        expect(onB.count == starters.count + 1, "no duplicates (\(onB.count))")
    }
    test("a bookmark removed on one Mac goes from the other, and stays gone") {
        var a = SyncFile(), b = SyncFile()
        let t0 = Date(timeIntervalSinceNow: -60)
        SyncEngine.collectBookmarks([x], into: &a, now: t0, joining: false)
        SyncEngine.merge([a], into: &b, kinds: [.bookmarks])
        SyncEngine.collectBookmarks([], into: &a, now: Date(), joining: false)   // removed on A
        SyncEngine.merge([a], into: &b, kinds: [.bookmarks])
        expect(SyncEngine.bookmarks(from: b, current: [x]).isEmpty, "gone on B")
        SyncEngine.merge([b], into: &a, kinds: [.bookmarks])
        expect(SyncEngine.bookmarks(from: a, current: []).isEmpty, "not brought back to A")
    }
    test("history from two Macs: most visits, newest visit and title") {
        var a = SyncFile(), b = SyncFile()
        let url = URL(string: "https://example.com/")!
        let old = Date(timeIntervalSinceNow: -3600), new = Date(timeIntervalSinceNow: -60)
        SyncEngine.collectHistory([url.absoluteString: .init(url: url, title: "Old", visits: 5, lastVisit: old)], removals: [:], clearedAt: nil, into: &a, now: Date())
        SyncEngine.collectHistory([url.absoluteString: .init(url: url, title: "New", visits: 2, lastVisit: new)], removals: [:], clearedAt: nil, into: &b, now: Date())
        SyncEngine.merge([b], into: &a, kinds: [.history])
        let entry = SyncEngine.history(from: a, now: Date())[url.absoluteString]
        expect(entry?.visits == 5 && entry?.title == "New", "merged \(String(describing: entry))")
    }
    test("history cleared on one Mac is cleared on the other") {
        var a = SyncFile(), b = SyncFile()
        let url = URL(string: "https://example.com/")!
        SyncEngine.collectHistory([url.absoluteString: .init(url: url, title: "T", visits: 1, lastVisit: Date(timeIntervalSinceNow: -60))], removals: [:], clearedAt: nil, into: &b, now: Date())
        SyncEngine.collectHistory([:], removals: [:], clearedAt: Date(), into: &a, now: Date())
        SyncEngine.merge([a], into: &b, kinds: [.history])
        expect(SyncEngine.history(from: b, now: Date()).isEmpty, "cleared")
    }
    test("a page put back with Undo after Sync saw it removed stays, here and on the other Mac") {
        var a = SyncFile(), b = SyncFile()
        let url = URL(string: "https://example.com/")!, id = url.absoluteString
        let page = HistoryEntry(url: url, title: "T", visits: 1, lastVisit: Date(timeIntervalSinceNow: -3600))
        SyncEngine.collectHistory([id: page], removals: [:], clearedAt: nil, into: &a, now: Date())
        SyncEngine.collectHistory([:], removals: [id: Date(timeIntervalSinceNow: -60)], clearedAt: nil, into: &a, now: Date())
        SyncEngine.merge([a], into: &b, kinds: [.history])
        expect(SyncEngine.history(from: b, now: Date()).isEmpty, "removed on B first")
        SyncEngine.collectHistory([id: page], removals: [:], restorations: [id: Date()], clearedAt: nil, into: &a, now: Date())
        expect(SyncEngine.history(from: a, now: Date())[id] != nil, "kept here")
        SyncEngine.merge([a], into: &b, kinds: [.history])
        expect(SyncEngine.history(from: b, now: Date())[id] != nil, "back on B")
    }
    test("a setting you chose beats one never touched on a new Mac") {
        let one = UserDefaults(suiteName: "ufolio.test.sync1")!, two = UserDefaults(suiteName: "ufolio.test.sync2")!
        one.set("duckduckgo", forKey: Prefs.searchEngine); two.set("google", forKey: Prefs.searchEngine)
        var a = SyncFile(), b = SyncFile()
        SyncEngine.collectSettings(one, chosen: [Prefs.searchEngine], into: &a, now: Date())
        SyncEngine.collectSettings(two, chosen: [], into: &b, now: Date())
        SyncEngine.merge([a], into: &b, kinds: [.settings])
        expect(SyncEngine.settingsToApply(from: b, defaults: two)[Prefs.searchEngine] as? String == "duckduckgo", "chosen wins")
        one.removePersistentDomain(forName: "ufolio.test.sync1"); two.removePersistentDomain(forName: "ufolio.test.sync2")
    }
    test("sync files are sealed, and Ufolio2's format still reads") {
        let key = SymmetricKey(size: .bits256)
        var file = SyncFile()
        file.name = "Test Mac"
        let plain = try SyncEngine.encoder.encode(file)
        let sealed = try SyncLock.seal(plain, with: key)
        expect(SyncLock.isSealed(sealed) && !sealed.contains(Data("Test Mac".utf8)), "sealed")
        expect(SyncLock.open(sealed, with: key) == plain, "opens with the key")
        expect(SyncLock.open(sealed, with: SymmetricKey(size: .bits256)) == nil, "not with another")
        expect(SyncLock.open(plain, with: key) == plain, "a plain file from an older Ufolio reads")
        expect(SyncLock.normalized("k7qd 3mxp-9wta-hf2r") == "K7QD-3MXP-9WTA-HF2R", "typed code tidied")
        expect(SyncLock.normalized("short") == nil, "wrong length")
    }
}

func registerSyncStartOverTests() {
    func folder() -> URL {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID())", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }
    test("The Macs already syncing are listed, newest first, without this Mac or the pairing file") {
        let f = folder()
        for (name, age) in [("A", 3600.0), ("B", 60.0), ("ME", 10.0)] {
            let url = f.appendingPathComponent(name + ".json")
            try? Data("x".utf8).write(to: url)
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        }
        try? Data("{}".utf8).write(to: f.appendingPathComponent("pairing.json"))
        let macs = SyncLock.macs(in: f, except: "ME")
        expect(macs.count == 2, "two other Macs")
        expect(macs.first.map { $0 > Date(timeIntervalSinceNow: -120) } == true, "the newest first")
    }
    test("Setting up a new Sync clears the old sealed files and makes a new code") {
        let f = folder()
        let codeFile = f.appendingPathComponent("code")
        try? Data("OLD".utf8).write(to: codeFile)
        for name in ["pairing.json", "A.json", "B.json"] { try? Data("x".utf8).write(to: f.appendingPathComponent(name)) }
        SyncLock.startOver(in: f, codeFile: codeFile)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: f.path)) ?? []
        expect(left == ["code"], "only the new code is left: \(left)")
        expect((try? String(contentsOf: codeFile, encoding: .utf8)).flatMap(SyncLock.normalized) != nil, "a new code")
    }
}
