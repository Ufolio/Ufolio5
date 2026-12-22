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
    test("the same page bookmarked twice on a Mac keeps both after syncing") {
        var a = SyncFile()
        var copy = Bookmark(title: "Example (work)", url: x.url); copy.folder = "Work"
        let mine = [x, copy]
        SyncEngine.collectBookmarks(mine, into: &a, now: Date(), joining: false)
        let after = SyncEngine.bookmarks(from: a, current: mine)
        expect(after.count == 2, "both kept (\(after.count))")
        expect(after.map(\.id) == mine.map(\.id), "in place, as they were")
        SyncEngine.collectBookmarks(after, into: &a, now: Date(), joining: false)
        expect(SyncEngine.bookmarks(from: a, current: after).count == 2, "and still both a round later")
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
    test("a clock that ran ahead costs no history") {
        let now = Date(), url = URL(string: "https://example.com/")!, id = url.absoluteString
        let page = HistoryEntry(url: url, title: "T", visits: 1, lastVisit: now.addingTimeInterval(-60))
        var a = SyncFile()
        SyncEngine.collectHistory([id: page], removals: [:], clearedAt: now.addingTimeInterval(30 * 86_400), into: &a, now: now)
        expect(SyncEngine.history(from: a, now: now)[id] != nil, "a clear dated next month takes nothing yet")
        var b = SyncFile()
        let ahead = HistoryEntry(url: url, title: "T", visits: 1, lastVisit: now.addingTimeInterval(30 * 86_400))
        SyncEngine.collectHistory([id: ahead], removals: [:], clearedAt: nil, into: &b, now: now)
        var c = SyncFile()
        SyncEngine.collectHistory([id: page], removals: [:], clearedAt: nil, into: &c, now: now)
        SyncEngine.collectHistory([:], removals: [id: now], clearedAt: nil, into: &c, now: now)
        SyncEngine.collectHistory([:], removals: [:], clearedAt: now.addingTimeInterval(1), into: &c, now: now.addingTimeInterval(1))
        expect(c.history?[id] == nil, "Clear History takes the names of pages removed before it too")
        let far = now.addingTimeInterval(3 * 86_400)
        expect(SyncFile.repairedOwn(far, now: now) == now && SyncFile.repaired(far, now: now) < Date(timeIntervalSinceReferenceDate: 0), "this Mac's own counts as now, another's as old")
        expect(SyncFile.repaired(page.lastVisit, now: now) == page.lastVisit, "a good date comes back untouched")
        expect(SyncEngine.history(from: b, now: now)[id].map { abs($0.lastVisit.timeIntervalSince(now)) < 5 } == true, "a visit dated next month counts as now")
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
    test("a page put back with Undo after another Mac cleared its history stays; one put back before goes") {
        let now = Date(), url = URL(string: "https://example.com/")!, id = url.absoluteString
        let page = HistoryEntry(url: url, title: "T", visits: 1, lastVisit: now.addingTimeInterval(-3600))
        var cleared = SyncFile()
        SyncEngine.collectHistory([:], removals: [:], clearedAt: now.addingTimeInterval(-600), into: &cleared, now: now)
        for (undone, stays) in [(now.addingTimeInterval(-60), true), (now.addingTimeInterval(-1200), false)] {
            var mine = SyncFile()
            SyncEngine.collectHistory([id: page], removals: [:], restorations: [id: undone], clearedAt: nil, into: &mine, now: now)
            SyncEngine.merge([cleared], into: &mine, kinds: [.history], now: now)
            expect((SyncEngine.history(from: mine, now: now)[id] != nil) == stays, "undone \(undone)")
        }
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
        expect(SyncLock.open(plain, with: key) == nil, "a plain file is refused once paired")
        expect(SyncLock.open(plain, with: nil) == plain, "and read only with no key yet")
        expect(SyncLock.normalized("k7qd 3mxp-9wta-hf2r") == "K7QD-3MXP-9WTA-HF2R", "typed code tidied")
        expect(SyncLock.normalized("short") == nil, "wrong length")
    }
}

func registerSyncSafetyTests() {
    let url = URL(string: "https://example.com/")!
    test("a history clear dated in the future doesn't wipe history visited since") {
        let now = Date()
        var mine = SyncFile(), planted = SyncFile()
        SyncEngine.collectHistory([url.absoluteString: .init(url: url, title: "T", visits: 1, lastVisit: now.addingTimeInterval(60))],
                                  removals: [:], clearedAt: nil, into: &mine, now: now)
        planted.historyCleared = now.addingTimeInterval(47 * 3600)
        SyncEngine.merge([planted.repairingDates(now: now)], into: &mine, kinds: [.history], now: now)
        SyncEngine.merge([planted], into: &mine, kinds: [.history], now: now)   // and straight into merge
        expect(SyncEngine.history(from: mine, now: now)[url.absoluteString] != nil, "still there")
        expect((mine.historyCleared ?? .distantPast) <= now, "no clear in the future: \(String(describing: mine.historyCleared))")
    }
    test("a change dated in the future doesn't beat a real one; a little clock skew is fine") {
        let now = Date()
        expect(abs(SyncFile.repaired(now.addingTimeInterval(60), now: now).timeIntervalSince(now) - 60) < 0.01, "a minute ahead is kept")
        expect(SyncFile.repaired(now.addingTimeInterval(47 * 3600), now: now) == SyncFile.beginning, "two days ahead counts as old")
        let fast = now.addingTimeInterval(6 * 3600)
        expect(abs(SyncFile.repaired(fast, now: now).timeIntervalSince(fast)) < 0.01, "a Mac hours fast keeps its changes")
        expect(SyncFile.repaired(now.addingTimeInterval(25 * 3600), now: now) == SyncFile.beginning, "over a day ahead counts as old")
        var mine = SyncFile(), planted = SyncFile()
        mine.settings = [Prefs.fraudWarning: .init(value: .init(text: "b:1"), modified: now.addingTimeInterval(-60))]
        planted.settings = [Prefs.fraudWarning: .init(value: .init(text: "b:0"), modified: now.addingTimeInterval(47 * 3600))]
        SyncEngine.merge([planted], into: &mine, kinds: [.settings], now: now)
        expect(mine.settings?[Prefs.fraudWarning]?.value.text == "b:1", "the real change stays")
    }
    test("only web addresses come from another Mac: homepage and bookmarks") {
        let now = Date()
        let defaults = UserDefaults(suiteName: "ufolio.test.syncsafety")!
        defaults.set("https://home.example/", forKey: Prefs.homepage)
        for bad in ["javascript:alert(1)", "data:text/html,<b>hi</b>", "file:///etc/passwd"] {
            var mine = SyncFile(), theirs = SyncFile()
            SyncEngine.collectSettings(defaults, chosen: [Prefs.homepage], into: &mine, now: now)
            theirs.settings = [Prefs.homepage: .init(value: .init(text: "s:" + bad), modified: now)]
            SyncEngine.merge([theirs], into: &mine, kinds: [.settings], now: now)
            expect(SyncEngine.settingsToApply(from: mine, defaults: defaults)[Prefs.homepage] == nil, "\(bad) not taken")
        }
        for good in ["https://news.example/", "example.org", "example.org:8080/home", ""] {
            var mine = SyncFile(), theirs = SyncFile()
            theirs.settings = [Prefs.homepage: .init(value: .init(text: "s:" + good), modified: now)]
            SyncEngine.merge([theirs], into: &mine, kinds: [.settings], now: now)
            expect(SyncEngine.settingsToApply(from: mine, defaults: defaults)[Prefs.homepage] as? String == good, "\(good) taken")
        }
        var mine = SyncFile(), theirs = SyncFile()
        theirs.bookmarks = [
            "a": .init(title: "Fine", url: URL(string: "https://fine.example/")!, folder: nil, modified: now),
            "b": .init(title: "Bad", url: URL(string: "javascript:alert(1)")!, folder: nil, modified: now),
        ]
        theirs.history = ["javascript:x": .init(url: URL(string: "javascript:x")!, title: "Bad", visits: 1, last: now)]
        SyncEngine.merge([theirs], into: &mine, kinds: [.bookmarks, .history], now: now)
        expect(SyncEngine.bookmarks(from: mine, current: []).map(\.title) == ["Fine"], "only the web bookmark")
        expect(SyncEngine.history(from: mine, now: now).isEmpty, "no script in history")
        defaults.removePersistentDomain(forName: "ufolio.test.syncsafety")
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
    test("A new Mac waits a while on an empty folder before making a pairing of its own") {
        let f = folder(), codeFile = f.appendingPathComponent("code")
        let t0 = Date()
        if case .waiting = SyncLock.state(in: f, codeFile: codeFile, now: t0) {} else { expect(false, "waits at first") }
        if case .waiting = SyncLock.state(in: f, codeFile: codeFile, now: t0.addingTimeInterval(30)) {} else { expect(false, "still waits") }
        let later = SyncLock.state(in: f, codeFile: codeFile, now: t0.addingTimeInterval(SyncLock.firstPairingWait + 1))
        if case .ready = later {} else { expect(false, "makes the first pairing in the end") }
        expect(FileManager.default.fileExists(atPath: f.appendingPathComponent("pairing.json").path), "pairing written")
    }
    test("A Mac without a code never makes a second pairing beside other Macs' files; one with a code doesn't wait") {
        let f = folder(), codeFile = f.appendingPathComponent("code")
        try? Data("x".utf8).write(to: f.appendingPathComponent(".A.json.icloud"))
        let t0 = Date()
        for later: TimeInterval in [0, SyncLock.firstPairingWait + 1, 86_400 * 30] {
            if case .waitingForMacs = SyncLock.state(in: f, codeFile: codeFile, now: t0.addingTimeInterval(later)) {} else { expect(false, "waits for their pairing") }
        }
        expect(!FileManager.default.fileExists(atPath: f.appendingPathComponent("pairing.json").path), "no pairing of its own")
        expect(!FileManager.default.fileExists(atPath: codeFile.path), "no code of its own")
        // You start afresh: Set Up New Sync.
        SyncLock.startOver(in: f, codeFile: codeFile)
        if case .ready = SyncLock.state(in: f, codeFile: codeFile) {} else { expect(false, "set up afresh: no wait") }
        let g = folder(), gCode = g.appendingPathComponent("code")
        try? Data(SyncLock.newCode().utf8).write(to: gCode)
        if case .ready = SyncLock.state(in: g, codeFile: gCode) {} else { expect(false, "has a code (Set Up New Sync): no wait") }
    }
    test("A paired Mac whose pairing vanishes waits for the new one, rather than undoing Set Up New Sync") {
        let f = folder(), codeFile = f.appendingPathComponent("code")
        try? Data(SyncLock.newCode().utf8).write(to: codeFile)
        guard case .ready(let key) = SyncLock.state(in: f, codeFile: codeFile) else { expect(false, "paired"); return }
        let pairing = f.appendingPathComponent("pairing.json")
        try? FileManager.default.removeItem(at: pairing)   // another Mac's Set Up New Sync cleared the folder
        let t0 = Date()
        if case .waiting = SyncLock.state(in: f, codeFile: codeFile, now: t0) {} else { expect(false, "waits") }
        if case .waiting = SyncLock.state(in: f, codeFile: codeFile, now: t0.addingTimeInterval(120)) {} else { expect(false, "still waits") }
        expect(!FileManager.default.fileExists(atPath: pairing.path), "doesn't put the old pairing back")
        let later = SyncLock.state(in: f, codeFile: codeFile, now: t0.addingTimeInterval(SyncLock.pairingGoneWait + 1))
        if case .ready(let same) = later { expect(same == key, "with the same key, so the files already there still open") } else { expect(false, "puts its own back if no new one comes") }
        // The Mac that started over doesn't wait for its own old pairing.
        let g = folder(), gCode = g.appendingPathComponent("code")
        try? Data(SyncLock.newCode().utf8).write(to: gCode)
        _ = SyncLock.state(in: g, codeFile: gCode)
        SyncLock.startOver(in: g, codeFile: gCode)
        if case .ready = SyncLock.state(in: g, codeFile: gCode) {} else { expect(false, "starting over: no wait") }
    }
    test("A damaged pairing file doesn't stop Sync; a real new pairing still asks for its code") {
        let f = folder(), codeFile = f.appendingPathComponent("code")
        try? Data(SyncLock.newCode().utf8).write(to: codeFile)
        guard case .ready(let key) = SyncLock.state(in: f, codeFile: codeFile) else { expect(false, "paired"); return }
        let pairing = f.appendingPathComponent("pairing.json")
        for junk in ["not json", #"{"version":1,"salt":"","check":""}"#] {
            try? Data(junk.utf8).write(to: pairing)
            if case .ready(let still) = SyncLock.state(in: f, codeFile: codeFile) {
                expect(still == key, "the same key")
            } else { expect(false, "carries on with \(junk)") }
        }
        // Another Mac's Set Up New Sync: a real pairing with a code this Mac doesn't have.
        let g = folder(), gCode = g.appendingPathComponent("code")
        try? Data(SyncLock.newCode().utf8).write(to: gCode)
        _ = SyncLock.state(in: g, codeFile: gCode)
        try? FileManager.default.removeItem(at: pairing)
        try? FileManager.default.copyItem(at: g.appendingPathComponent("pairing.json"), to: pairing)
        if case .needsCode = SyncLock.state(in: f, codeFile: codeFile) {} else { expect(false, "asks for the new code") }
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
