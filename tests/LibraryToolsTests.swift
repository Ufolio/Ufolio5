import Foundation

func registerLibraryToolsTests() {
    test("history: a page visited while history loads keeps the file's visits") {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let file = HistoryEntry(url: URL(string: "https://mail.example.com")!, title: "Mail", visits: 120, lastVisit: t)
        let recent = HistoryEntry(url: URL(string: "https://mail.example.com")!, title: "", visits: 1, lastVisit: t.addingTimeInterval(60))
        let both = HistoryEntry.merged(file: file, recent: recent)
        expect(both.visits == 121 && both.title == "Mail" && both.lastVisit == recent.lastVisit, "visits added, title kept, newest visit (\(both))")
    }

    test("imported titles read numbered characters as well as named ones") {
        expect(BookmarkImport.decode("Don&#8217;t &amp; won&#x2019;t &#39;go&#39;") == "Don\u{2019}t & won\u{2019}t 'go'", BookmarkImport.decode("Don&#8217;t &amp; won&#x2019;t &#39;go&#39;"))
        expect(BookmarkImport.decode("&amp;#8217;") == "&#8217;", "an escaped ampersand stays text")
    }
    func emptyStore() -> BookmarkStore {
        let store = BookmarkStore(file: nil)
        store.remove(ids: Set(store.items.map(\.id)))
        return store
    }

    test("undo: a bookmark deletion is put back exactly, folders and order included") {
        let store = emptyStore()
        store.add(url: URL(string: "https://a.com")!, title: "A")
        store.add(url: URL(string: "https://b.com")!, title: "B", folder: "Work")
        store.add(url: URL(string: "https://c.com")!, title: "C")
        store.addFolder("Empty")
        let before = store.snapshot
        store.deleteFolder("Work")
        store.deleteFolder("Empty")
        store.remove(ids: [store.items[0].id])
        store.restore(before)
        expect(store.items.map(\.title) == ["A", "B", "C"], "items back in order (\(store.items.map(\.title)))")
        expect(store.folders == ["Work", "Empty"], "folders back (\(store.folders))")
    }

    test("undo: removed history comes back, and is no longer marked removed for Sync") {
        let history = HistoryStore(file: nil)
        let url = URL(string: "https://a.com/page")!
        history.record(url, title: "A", at: Date(timeIntervalSince1970: 1_000))
        let entry = history.entries[url.absoluteString]!
        history.remove(ids: [entry.id])
        history.restore([entry])
        expect(history.entries[entry.id] == entry, "entry back as it was")
        expect(history.removals[entry.id] == nil, "not sent to other Macs as removed")
    }

    test("forget this site: every page of the site and its subdomains, nothing else") {
        let history = HistoryStore(file: nil)
        for u in ["https://www.bbc.co.uk/news", "https://sport.bbc.co.uk/f1", "https://bbc.com/", "https://example.com/bbc.co.uk"] {
            history.record(URL(string: u)!, title: "")
        }
        let ids = history.ids(forSite: "www.bbc.co.uk")
        expect(ids == ["https://www.bbc.co.uk/news", "https://sport.bbc.co.uk/f1"], "bbc.co.uk only (\(ids.sorted()))")
    }

    test("history by site: one group per site, most recent first, pages kept in order") {
        let t = Date(timeIntervalSince1970: 10_000)
        func entry(_ u: String, _ minutes: Double) -> HistoryEntry {
            HistoryEntry(url: URL(string: u)!, title: u, visits: 1, lastVisit: t.addingTimeInterval(-minutes * 60))
        }
        let list = [entry("https://news.bbc.co.uk/a", 1), entry("https://apple.com/", 2), entry("https://www.bbc.co.uk/b", 3)]
        let groups = HistoryGroup.bySite(list)
        expect(groups.map(\.site) == ["bbc.co.uk", "apple.com"], "sites (\(groups.map(\.site)))")
        expect(groups.first?.entries.map(\.url.absoluteString) == ["https://news.bbc.co.uk/a", "https://www.bbc.co.uk/b"], "pages in order")
    }

    test("tidy up: later copies of the same page are the duplicates, the first is kept") {
        let store = emptyStore()
        store.add(url: URL(string: "https://a.com")!, title: "A")
        store.add(url: URL(string: "https://b.com")!, title: "B", folder: "Work")
        store.restore(.init(items: store.items + [Bookmark(title: "A again", url: URL(string: "https://www.a.com/")!, folder: "Work")],
                            emptyFolders: []))
        let dupes = store.duplicateIDs
        expect(dupes.count == 1 && store.items.first(where: { dupes.contains($0.id) })?.title == "A again", "only the copy")
    }

    test("import: a browser's bookmarks file (Safari, Firefox, Chrome export) keeps its folders") {
        let html = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p>
          <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Favourites Bar</H3>
          <DL><p>
            <DT><A HREF="https://apple.com/">Apple &amp; Co</A>
          </DL><p>
          <DT><H3>Work</H3>
          <DL><p>
            <DT><A HREF="https://github.com" ADD_DATE="1">GitHub</A>
            <DT><H3>Deeper</H3>
            <DL><p><DT><A HREF="https://docs.swift.org">Swift</A></DL><p>
          </DL><p>
          <DT><A HREF="javascript:alert(1)">Bookmarklet</A>
          <DT><A HREF="https://loose.com">Loose</A>
        </DL>
        """
        let marks = BookmarkImport.html(html)
        expect(marks.map(\.title) == ["Apple & Co", "GitHub", "Swift", "Loose"], "titles, no bookmarklets (\(marks.map(\.title)))")
        expect(marks.map(\.folder) == [nil, "Work", "Deeper", nil], "folders (\(marks.map(\.folder)))")
    }

    test("import: a file of unclosed links is read at once, not one long scan per link") {
        let hostile = String(repeating: "<A HREF=\"https://x.com/\">t\n", count: 20_000) + "<DT><A HREF=\"https://ok.com\">OK</A>"
        let start = Date()
        let marks = BookmarkImport.html(hostile)
        expect(Date().timeIntervalSince(start) < 2, "quick (\(Date().timeIntervalSince(start)) s)")
        expect(marks.map(\.title) == ["OK"], "the closed one still read (\(marks.map(\.title)))")
    }

    test("import: Chrome's own bookmarks file, its bar as Favourites") {
        let json = """
        {"roots": {
          "bookmark_bar": {"type": "folder", "name": "Bookmarks bar", "children": [
            {"type": "url", "name": "Apple", "url": "https://apple.com"},
            {"type": "folder", "name": "News", "children": [{"type": "url", "name": "BBC", "url": "https://bbc.co.uk"}]}]},
          "other": {"type": "folder", "name": "Other bookmarks", "children": [{"type": "url", "name": "Swift", "url": "https://swift.org"}]}
        }}
        """
        let marks = BookmarkImport.chrome(Data(json.utf8))
        expect(marks.map(\.title) == ["Apple", "BBC", "Swift"], "titles (\(marks.map(\.title)))")
        expect(marks.map(\.folder) == [nil, "News", "Other bookmarks"], "folders (\(marks.map(\.folder)))")
    }

    test("import adds only pages not bookmarked yet; export reads back the same") {
        let store = emptyStore()
        store.add(url: URL(string: "https://apple.com")!, title: "Apple")
        let added = store.importing([ImportedBookmark(title: "Apple", url: URL(string: "https://www.apple.com/")!, folder: nil),
                                     ImportedBookmark(title: "Swift <3", url: URL(string: "https://swift.org")!, folder: "Code")])
        expect(added == 1, "one new (\(added))")
        let back = BookmarkImport.html(BookmarkExport.html(store.items))
        expect(back.map(\.title) == ["Apple", "Swift <3"] && back.map(\.folder) == [nil, "Code"], "round trip (\(back))")
    }
    test("tidy up: only pages that are gone, or sites that don't exist, count as dead links") {
        expect(LinkHealth.isDead(status: 404, errorCode: nil) && LinkHealth.isDead(status: 410, errorCode: nil), "404 and 410")
        expect(!LinkHealth.isDead(status: 403, errorCode: nil) && !LinkHealth.isDead(status: 500, errorCode: nil), "refused or broken today: alive")
        expect(LinkHealth.isDead(status: nil, errorCode: NSURLErrorCannotFindHost), "no such site")
        expect(!LinkHealth.isDead(status: nil, errorCode: NSURLErrorTimedOut), "slow: alive")
        expect(!LinkHealth.isDead(status: nil, errorCode: NSURLErrorNotConnectedToInternet), "offline: can't tell, alive")
    }
    test("tidy up: sites only your own network knows are never checked, so never called dead") {
        expect(LinkHealth.canCheck(URL(string: "https://apple.com/mac")!), "a public site")
        for home in ["http://nas.home", "https://intranet.corp/wiki", "http://printer.local", "http://router",
                     "http://192.168.1.1", "https://wiki.internal", "http://media.lan", "http://localhost:8080"] {
            expect(!LinkHealth.canCheck(URL(string: home)!), "\(home): yours alone")
        }
        expect(!LinkHealth.canCheck(URL(string: "file:///Users/me/notes.html")!), "not a web page")
    }
    test("a Chrome folder called Favorites becomes Ufolio's Favourites") {
        let json = """
        {"roots": {"bookmark_bar": {"type": "folder", "name": "Bookmarks bar", "children": [
            {"type": "folder", "name": "Favorites", "children": [{"type": "url", "name": "BBC", "url": "https://bbc.co.uk"}]}]}}}
        """
        expect(BookmarkImport.chrome(Data(json.utf8)).map(\.folder) == [nil], "Favourites, not a folder of that name")
    }
}
