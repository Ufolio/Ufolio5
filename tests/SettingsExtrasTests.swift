import Foundation

/// Settings › Search's suggestion sources, General's downloads, Appearance, Force Field's list
/// status and Reset Ufolio.
func registerSettingsExtrasTests() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func tab(_ url: String, _ title: String, ago: TimeInterval, window: Int = 1) -> LocalSuggestions.Tab {
        LocalSuggestions.Tab(ref: OpenTabRef(window: window, tab: TabID()), url: URL(string: url)!, title: title,
                             lastSelected: now.addingTimeInterval(-ago))
    }

    test("Open tabs match on the site, the title or the address, best match first") {
        let tabs = [
            tab("https://news.ycombinator.com/", "Hacker News", ago: 10),
            tab("https://www.github.com/apple/swift", "apple/swift: The Swift Programming Language", ago: 500),
            tab("https://developer.apple.com/documentation/swiftui", "SwiftUI | Apple Developer Documentation", ago: 5),
            tab("file:///Users/me/swift.txt", "swift.txt", ago: 1),
        ]
        let swift = LocalSuggestions.openTabs("swift", in: tabs)
        expect(swift.map(\.title) == ["SwiftUI | Apple Developer Documentation", "apple/swift: The Swift Programming Language"],
               "title prefix before a word in the title; files never suggested")
        expect(swift.allSatisfy { $0.source == .openTab && $0.tab != nil }, "they carry the tab to switch to")
        expect(LocalSuggestions.openTabs("github", in: tabs).first?.url.host == "www.github.com", "the site's name, without www.")
        expect(LocalSuggestions.openTabs("news", in: tabs).first?.title == "Hacker News", "the site starting with it")
        expect(LocalSuggestions.openTabs("s", in: tabs).isEmpty, "one letter suggests nothing")
        expect(LocalSuggestions.openTabs("nothing-like-it", in: tabs).isEmpty, "no match, no tab")
    }

    test("Two tabs on the same page show once: the one used last") {
        let older = tab("https://apple.com/mac/", "Mac - Apple", ago: 600, window: 1)
        let newer = tab("http://www.apple.com/mac#top", "Mac - Apple", ago: 3, window: 2)
        let found = LocalSuggestions.openTabs("mac", in: [older, newer], limit: 5)
        expect(found.count == 1 && found.first?.tab == newer.ref, "the same page however it's written, newest tab kept")
    }

    test("Equal matches rank the tab you used last first") {
        let a = tab("https://a.example/wiki", "Wiki one", ago: 900)
        let b = tab("https://b.example/wiki", "Wiki two", ago: 30)
        expect(LocalSuggestions.openTabs("wiki", in: [a, b]).first?.title == "Wiki two", "most recent first")
    }

    test("Bookmarks match like tabs, and open tabs and bookmarks take a page's place from history") {
        let marks = [Bookmark(title: "Swift Forums", url: URL(string: "https://forums.swift.org/")!),
                     Bookmark(title: "Weather", url: URL(string: "https://weather.example/")!)]
        let fromMarks = LocalSuggestions.bookmarks("swift", in: marks)
        expect(fromMarks.map(\.title) == ["Swift Forums"], "only the match")
        let open = LocalSuggestions.openTabs("swift", in: [tab("https://swift.org/", "Swift.org", ago: 1)])
        let history = [LocalPage(source: .history, url: URL(string: "https://www.swift.org")!, title: "Swift.org - Welcome"),
                       LocalPage(source: .history, url: URL(string: "https://forums.swift.org")!, title: "Swift Forums"),
                       LocalPage(source: .history, url: URL(string: "https://swiftpackageindex.com/")!, title: "Swift Package Index")]
        let merged = LocalSuggestions.merge(openTabs: open, bookmarks: fromMarks, history: history)
        expect(merged.map(\.source) == [.openTab, .bookmark, .history], "tab, then bookmark, then the history page left")
        expect(merged.last?.url.host == "swiftpackageindex.com", "history keeps what isn't already shown")
        let capped = LocalSuggestions.merge(openTabs: open, bookmarks: fromMarks, history: history, limit: 2)
        expect(capped.count == 2, "at most the limit")
    }

    test("A suggestion source switched off adds nothing, and they're on by default") {
        expect(Prefs.defaults[Prefs.suggestHistory] as? Bool == true, "history on")
        expect(Prefs.defaults[Prefs.suggestBookmarks] as? Bool == true, "bookmarks on")
        expect(Prefs.defaults[Prefs.suggestOpenTabs] as? Bool == true, "open tabs on")
        let history = [LocalPage(source: .history, url: URL(string: "https://a.example")!, title: "A")]
        expect(LocalSuggestions.merge(openTabs: [], bookmarks: [], history: history) == history, "history alone")
    }

    test("Suggestions don't match the address's https://www.") {
        let page = URL(string: "https://www.example.com/news")!
        expect(LocalSuggestions.matchRank("ht", title: "Example", url: page) == nil, "\"ht\" isn't in the page's name or address")
        expect(LocalSuggestions.matchRank("ww", title: "Example", url: page) == nil, "nor \"ww\"")
        expect(LocalSuggestions.matchRank("news", title: "Example", url: page) == 3, "the path still matches")
        expect(LocalSuggestions.matchRank("github.com/", title: "GitHub", url: URL(string: "https://github.com/")!) == 0, "a slash typed at the end still finds the home page")
    }

    test("An international site is found by its name as you'd type it") {
        let page = URL(string: "https://xn--bcher-kva.de/m%C3%BCller")!
        expect(LocalSuggestions.matchRank("büch", title: "Books", url: page) == 0, "its own name, not its punycode")
        expect(HistoryStore.readable(page).contains("bücher.de/müller"), "History reads it as written: \(HistoryStore.readable(page))")
    }

    test("Download location and removal read their settings, with today's defaults") {
        expect(DownloadLocation(stored: "") == .downloads, "Downloads by default")
        expect(DownloadLocation(stored: "ask") == .ask, "ask each time")
        expect(DownloadLocation(stored: "/Volumes/Disk/Files") == .folder("/Volumes/Disk/Files"), "a folder")
        expect(DownloadLocation(stored: "relative/path") == .downloads, "never a relative path")
        expect(DownloadLocation.folder("/tmp/x").stored == "/tmp/x", "round trip")
        expect(Prefs.defaults[Prefs.removeDownloads] as? String == DownloadAutoRemove.manually.rawValue, "manually by default")
        let ended = now.addingTimeInterval(-86_401)
        expect(DownloadAutoRemove.day.isDue(endedAt: ended, now: now), "a day old goes")
        expect(!DownloadAutoRemove.day.isDue(endedAt: now.addingTimeInterval(-3600), now: now), "an hour old stays")
        expect(!DownloadAutoRemove.manually.isDue(endedAt: ended, now: now) && !DownloadAutoRemove.quit.isDue(endedAt: ended, now: now),
               "only After one day removes by age")
    }

    test("Appearance is System unless chosen") {
        let store = UserDefaults(suiteName: "test.appearance.\(UUID())")!
        expect(AppearanceChoice.current(store) == .system, "System by default")
        store.set("dark", forKey: Prefs.appearance)
        expect(AppearanceChoice.current(store) == .dark, "Dark when chosen")
        store.set("purple", forKey: Prefs.appearance)
        expect(AppearanceChoice.current(store) == .system, "anything else is System")
        expect(SyncEngine.settings.contains(Prefs.appearance), "synced like the accent colour")
    }

    test("Force Field's list status counts the lists in use") {
        let old = Date(timeIntervalSince1970: 1_700_000_000), recent = Date(timeIntervalSince1970: 1_750_000_000)
        var web = FilterList(name: "EasyList", sourceURL: URL(string: "https://easylist.to/easylist.txt"), ruleCount: 40_000, skippedCount: 0, format: "abp")
        web.updatedAt = old
        web.converterVersion = FilterConverter.version
        var file = FilterList(name: "Mine", ruleCount: 1, skippedCount: 0, format: "abp")
        file.updatedAt = recent
        file.converterVersion = FilterConverter.version
        var off = FilterList(name: "Off", sourceURL: URL(string: "https://example.com/l.txt"), ruleCount: 999, skippedCount: 0, format: "abp")
        off.enabled = false
        let summary = BlockListSummary(lists: [web, file, off])
        expect(summary.activeRules == 40_001 && summary.activeLists == 2, "lists switched off don't count")
        expect(summary.lastUpdated == old, "the web lists' download, not a file's import")
        expect(summary.rulesLine == "\((40_001).formatted()) active rules from 2 lists", "the line")
        expect(BlockListSummary(lists: [file]).rulesLine == "1 active rule from 1 list", "singular")
        expect(BlockListSummary(lists: []).updatedLine() == nil, "no lists, no date")
        var stale = FilterList(name: "Old build", ruleCount: 500, skippedCount: 0, format: "abp")
        stale.converterVersion = nil   // built by an old converter: not loaded until converted again
        expect(BlockListSummary(lists: [file, stale]).activeRules == 1, "a list waiting to be converted again isn't counted")
        expect(BlockListSummary.refreshable([web, file, off]).map(\.name) == ["EasyList"], "Update Now fetches web lists in use")
    }

    test("Reset Ufolio lists everything, and passwords only when ticked") {
        let without = ResetPlan.items(includingPasswords: false)
        expect(without == [.history, .websiteData, .settings, .session, .bookmarks, .orbits, .extensions], "everything but passwords")
        expect(ResetPlan.items(includingPasswords: true).last == .passwords, "passwords when ticked")
        let summary = ResetPlan.summary(includingPasswords: false)
        for word in ["History", "Website data and cookies", "Settings", "Open tabs", "Bookmarks", "Orbits", "Extensions"] {
            expect(summary.contains(word), "lists \(word)")
        }
        expect(!summary.contains("passwords"), "passwords aren't listed unless chosen")
    }

    test("Reset Ufolio only removes files inside Ufolio's own folder") {
        let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support/Hush Browser", isDirectory: true)
        let files = ResetPlan.files(for: ResetPlan.Item.allCases, in: support)
        expect(!files.isEmpty, "something to remove")
        expect(files.allSatisfy { $0.deletingLastPathComponent().path == support.standardizedFileURL.path }, "all directly inside it")
        let names = Set(files.map(\.lastPathComponent))
        for kept in ["Passwords.vault", "Vault.key", "Previous Version.noindex", "Previous Version", "forcefield.json"] {
            expect(!names.contains(kept), "\(kept) is kept")
        }
        expect(ResetPlan.files(for: [.passwords], in: support).isEmpty, "passwords are emptied in the vault, not deleted as files")
    }

    test("Reset Ufolio removes the copies kept of its damaged files, and nothing else") {
        let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support/Hush Browser", isDirectory: true)
        let present = ["history.json", "history.damaged-1765432100.json", "bookmarks.damaged-1765432101.json",
                       "history.damaged-1765432103-1A2B3C4D.json", "history.damaged-1765432104-x.json",
                       "forcefield.damaged-1765432102.json", "history.damaged-old.json", "Passwords.vault"]
        let names = Set(ResetPlan.files(for: ResetPlan.Item.allCases, in: support, present: present).map(\.lastPathComponent))
        expect(names.contains("history.damaged-1765432100.json") && names.contains("bookmarks.damaged-1765432101.json"), "copies go")
        expect(names.contains("history.damaged-1765432103-1A2B3C4D.json"), "copies named as AppPaths names them now go too")
        expect(!names.contains("history.damaged-1765432104-x.json"), "a name that isn't a copy's is kept")
        expect(!names.contains("forcefield.damaged-1765432102.json") && !names.contains("history.damaged-old.json"), "others kept")
    }

    test("Reset Ufolio keeps the update channel and the updater's state") {
        for key in [Prefs.betaUpdates, "updates.lastChecked", "updates.skipVersion", "launch.failures", "launch.version", "minimumVersionIssued", "livePackNewestVersion"] {
            expect(ResetPlan.keepsSetting(key), "\(key) kept")
        }
        for key in [Prefs.searchEngine, Prefs.homepage, Prefs.appearance, Prefs.hasOnboarded, Prefs.autoInstallUpdates] {
            expect(!ResetPlan.keepsSetting(key), "\(key) reset")
        }
    }
}
