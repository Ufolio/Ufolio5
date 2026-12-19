import Foundation

func registerOrbitTests() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let url = { (s: String) in URL(string: "https://\(s)/")! }

    test("orbits: always one, Personal with a house") {
        let store = OrbitStore(file: nil)
        expect(store.orbits.count == 1, "one Orbit")
        expect(store.orbits[0].id == OrbitStore.firstID && store.orbits[0].icon == "house.fill", "Personal")
        expect(!store.inUse, "nothing shows with one Orbit")
        expect(store.delete(OrbitStore.firstID) == nil, "the last one can't go")
    }
    test("orbits: add, rename, limit of 12") {
        let store = OrbitStore(file: nil)
        let work = store.add(name: "  Work  ")!
        expect(work.name == "Work", "trimmed")
        expect(store.inUse, "shows with two")
        store.rename(work.id, to: "   ")
        expect(store.orbit(work.id)?.name == "Work", "a blank name is ignored")
        for i in 0..<20 { store.add(name: "O\(i)") }
        expect(store.orbits.count == OrbitStore.limit, "at most 12")
        expect(store.add(name: "More") == nil, "none past 12")
    }
    test("orbits: delete hands back the next one, and next/previous go round") {
        let store = OrbitStore(file: nil)
        let a = store.orbits[0].id, b = store.add(name: "B")!.id, c = store.add(name: "C")!.id
        expect(store.neighbour(of: c, offset: 1) == a, "after the last comes the first")
        expect(store.neighbour(of: a, offset: -1) == c, "before the first comes the last")
        // The delete warning names where the tabs will go: the same Orbit delete hands back.
        expect(store.heir(of: c) == b, "the last one's heir is the one before (not the first)")
        expect(store.heir(of: b) == c, "otherwise the next")
        expect(store.delete(b) == c, "B's tabs go to C")
        expect(store.delete(c) == a, "the last one's go to the one before")
    }
    test("orbits: saved and read back") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("orbits-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = OrbitStore(file: file)
        let work = store.add(name: "Work", icon: "💼", colour: .orange)!
        store.pin(url("mail.example"), title: "Mail", to: work.id)
        let again = OrbitStore(file: file)
        expect(again.orbits.count == 2 && again.orbit(work.id)?.icon == "💼", "kept")
        expect(again.orbit(work.id)?.pinned.first?.title == "Mail", "pinned page kept")
        expect(again.orbit(work.id)!.iconIsEmoji && !again.orbits[0].iconIsEmoji, "emoji told from symbols")
    }
    test("orbits: pinned pages, limit and order") {
        let store = OrbitStore(file: nil)
        let id = store.orbits[0].id
        let first = store.pin(url("a.example"), title: "A", to: id)!
        let second = store.pin(url("b.example"), title: "B", to: id)!
        store.movePinned(second.id, to: 0)
        expect(store.orbits[0].pinned.map(\.id) == [second.id, first.id], "reordered")
        store.unpin(first.id)
        expect(store.orbits[0].pinned.count == 1, "unpinned")
        for i in 0..<30 { store.pin(url("p\(i).example"), title: "", to: id) }
        expect(store.orbits[0].pinned.count == OrbitStore.pinnedLimit, "at most 24")
    }
    test("orbits: merging an import skips pages pinned already and returns the overflow") {
        let store = OrbitStore(file: nil)
        let work = store.add(name: "Work")!.id
        store.pin(url("a.example"), title: "A", to: work)
        let pages = (0..<30).map { PinnedPage(url: url("p\($0).example"), title: "") } + [PinnedPage(url: url("a.example"), title: "A")]
        let result = store.merge(name: "work", icon: nil, colour: nil, pinned: pages)
        expect(result.orbit == work, "same name, any case: the same Orbit")
        expect(store.orbit(work)?.pinned.count == 24, "filled to 24")
        expect(result.overflow.count == 7, "30 new, 23 fitted, 7 over (the duplicate skipped)")
        let fresh = store.merge(name: "Study", icon: "📚", colour: .green, pinned: [])
        expect(store.orbit(fresh.orbit!)?.icon == "📚", "a new Orbit for a new name")
    }

    test("tabs: each Orbit shows its own, pinned first in the Orbit's order") {
        let store = OrbitStore(file: nil)
        let home = store.orbits[0].id, work = store.add(name: "Work")!.id
        let list = TabList()
        let a = list.open(url("a.example"), after: nil, select: true, now: t0)
        let w = list.open(url("w.example"), after: a, select: false, now: t0, orbit: work)
        let p1 = store.pin(url("p1.example"), title: "P1", to: home)!
        let p2 = store.pin(url("p2.example"), title: "P2", to: home)!
        let made = list.ensurePinned(store.orbit(home)!, now: t0)
        expect(made.count == 2, "a tab for each pinned page")
        expect(list.tabs.filter { made.contains($0.id) }.allSatisfy(\.isSuspended), "made asleep")
        store.movePinned(p2.id, to: 0)
        let shown = list.visible(in: store.orbit(home)!)
        expect(shown.map(\.pinnedPage) == [p2.id, p1.id, nil], "pinned first, in the Orbit's order")
        expect(!shown.contains { $0.id == w }, "Work's tab isn't shown")
        expect(list.visible(in: store.orbit(work)!).map(\.id) == [w], "Work shows only its own")
        expect(list.ensurePinned(store.orbit(home)!, now: t0).isEmpty, "not made twice")
    }
    test("tabs: unpinned elsewhere, an untouched pinned tab goes and an opened one stays") {
        let store = OrbitStore(file: nil)
        let home = store.orbits[0].id
        let list = TabList()
        let page = store.pin(url("p.example"), title: "P", to: home)!
        let id = list.ensurePinned(store.orbit(home)!, now: t0)[0]
        store.unpin(page.id)
        list.ensurePinned(store.orbit(home)!, now: t0)
        expect(list.tabs.first { $0.id == id } == nil, "never opened here: it goes")
        let opened = store.pin(url("q.example"), title: "Q", to: home)!
        let q = list.ensurePinned(store.orbit(home)!, now: t0)[0]
        list.select(q, now: t0)
        store.unpin(opened.id)
        list.ensurePinned(store.orbit(home)!, now: t0)
        expect(list.tabs.first { $0.id == q }?.pinnedPage == nil, "opened here: stays, as an ordinary tab")
    }
    test("tabs: Pin This Page Instead in another window reaches a tab not opened here, never an opened one") {
        let store = OrbitStore(file: nil)
        let home = store.orbits[0].id
        let list = TabList()
        let a = store.pin(url("a.example"), title: "A", to: home)!, b = store.pin(url("b.example"), title: "B", to: home)!
        let made = list.ensurePinned(store.orbit(home)!, now: t0)
        list.select(made[1], now: t0)
        store.setPinned(a.id, url: url("a2.example"), title: "A2")
        store.setPinned(b.id, url: url("b2.example"), title: "B2")
        list.ensurePinned(store.orbit(home)!, now: t0)
        let untouched = list.tabs.first { $0.id == made[0] }, opened = list.tabs.first { $0.id == made[1] }
        expect(untouched?.url == url("a2.example") && untouched?.title == "A2", "not opened here: the new page")
        expect(opened?.url == url("b.example"), "opened here: the page you left it on")
    }
    test("tabs: a pinned tab shown in Split View, never selected, isn't removed when unpinned") {
        let store = OrbitStore(file: nil)
        let home = store.orbits[0].id
        let list = TabList()
        let front = list.open(url("a.example"), after: nil, select: true, now: t0)
        let page = store.pin(url("p.example"), title: "P", to: home)!
        let pinned = list.ensurePinned(store.orbit(home)!, now: t0)[0]
        expect(list.openSplit(with: pinned, now: t0), "split opens")
        expect(list.tabs.first { $0.id == pinned }?.lastSelected == t0, "shown beside: it's been seen")
        store.unpin(page.id)
        list.ensurePinned(store.orbit(home)!, now: t0)
        expect(list.tabs.contains { $0.id == pinned }, "still open: it's on screen")
        expect(list.split == SplitPair(left: front, right: pinned), "the split stays")
    }
    test("orbits: a file that's there but can't be opened is never saved over") {
        let fm = FileManager.default
        let file = fm.temporaryDirectory.appendingPathComponent("orbits-\(UUID()).json")
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path); try? fm.removeItem(at: file) }
        let original = try JSONEncoder().encode([OrbitStore.first, Orbit(id: OrbitID(), name: "Work", icon: "star.fill", colour: .blue)])
        try original.write(to: file)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let store = OrbitStore(file: file)
        expect(store.unreadable, "known as unreadable")
        store.add(name: "New")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        expect(try Data(contentsOf: file) == original, "left as it was")
    }
    test("bookmarks: a file that's there but can't be opened isn't usable (Sync leaves it out)") {
        let fm = FileManager.default
        let file = fm.temporaryDirectory.appendingPathComponent("bookmarks-\(UUID()).json")
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path); try? fm.removeItem(at: file) }
        let original = try JSONEncoder().encode([Bookmark(title: "Apple", url: URL(string: "https://apple.com")!)])
        try original.write(to: file)
        expect(BookmarkStore(file: file).isUsable, "a readable file is usable")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let store = BookmarkStore(file: file)
        expect(!store.isUsable && store.items.isEmpty, "unreadable: not usable")
        expect(BookmarkStore(file: nil).isUsable, "no file: usable")
    }
    test("folders: made, filled, reordered, renamed and removed") {
        let store = OrbitStore(file: nil)
        let home = store.orbits[0].id
        let news = store.addFolder(name: "  News ", to: home)!, work = store.addFolder(name: "", to: home)!
        expect(news.name == "News" && work.name == "Folder", "names cleaned, never blank")
        let tile = store.pin(url("t.example"), title: "T", to: home)!
        let a = store.pin(url("a.example"), title: "A", to: home, folder: news.id)!
        let b = store.pin(url("b.example"), title: "B", to: home, folder: news.id)!
        let c = store.pin(url("c.example"), title: "C", to: home, folder: work.id)!
        expect(store.orbits[0].tiles.map(\.id) == [tile.id], "a folder's pages aren't tiles")
        expect(store.orbits[0].arranged.map(\.id) == [tile.id, a.id, b.id, c.id], "tiles, then folder by folder")
        store.placePinned(c.id, in: news.id, at: 0)
        expect(store.orbits[0].pages(in: news.id).map(\.id) == [c.id, a.id, b.id], "into another folder, first")
        store.placePinned(c.id, in: news.id, at: 9)
        expect(store.orbits[0].pages(in: news.id).map(\.id) == [a.id, b.id, c.id], "past the end: last")
        store.placePinned(a.id, in: nil, at: 0)
        expect(store.orbits[0].tiles.map(\.id) == [a.id, tile.id], "out, as the first tile")
        store.moveFolder(work.id, to: 0)
        expect(store.orbits[0].folders.map(\.id) == [work.id, news.id], "folders reordered")
        store.renameFolder(news.id, to: " ")
        store.setFolder(news.id, open: false)
        expect(store.folder(news.id)?.name == "News" && store.folder(news.id)?.isOpen == false, "a blank name is ignored")
        store.removeFolder(news.id)
        expect(store.orbits[0].pinned.map(\.id).sorted(by: { $0.uuidString < $1.uuidString })
               == [a.id, tile.id].sorted(by: { $0.uuidString < $1.uuidString }), "its pages go with it")
        expect(store.pin(url("x.example"), title: "", to: home, folder: news.id) == nil, "nothing pinned into a folder that's gone")
    }
    test("folders: limits, and tiles keep their own") {
        let store = OrbitStore(file: nil)
        let home = store.orbits[0].id
        let folder = store.addFolder(name: "F", to: home)!
        for i in 0..<30 { store.pin(url("p\(i).example"), title: "", to: home, folder: folder.id) }
        expect(store.orbits[0].pages(in: folder.id).count == 30, "more than 24 in a folder")
        for i in 0..<30 { store.pin(url("t\(i).example"), title: "", to: home) }
        expect(store.orbits[0].tiles.count == 24, "24 tiles as before")
        let inside = store.orbits[0].pages(in: folder.id)[0]
        expect(!store.placePinned(inside.id, in: nil, at: 0), "no room among the tiles")
        expect(store.orbits[0].pages(in: folder.id).count == 30, "and it stays where it was")
        for i in 0..<40 { store.addFolder(name: "\(i)", to: home) }
        expect(store.orbits[0].folders.count == OrbitStore.folderLimit, "at most 20 folders")
    }
    test("folders: Orbits saved before folders still load, and folders are saved") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("orbits-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let old = """
        [{"id":"00000000-0000-0000-0000-0000000000B1","name":"Personal","icon":"house.fill","colour":"blue",
          "pinned":[{"id":"00000000-0000-0000-0000-0000000000C1","url":"https://a.example/","title":"A"}]}]
        """
        try Data(old.utf8).write(to: file)
        let store = OrbitStore(file: file)
        expect(store.orbits[0].pinned.map(\.title) == ["A"], "its pinned tab kept")
        let folder = store.addFolder(name: "News", to: store.orbits[0].id)!
        store.placePinned(store.orbits[0].pinned[0].id, in: folder.id, at: 0)
        let again = OrbitStore(file: file)
        expect(again.orbits == store.orbits && again.orbits[0].pages(in: folder.id).count == 1, "kept")
    }
    test("glance: in no list, on screen with the tab under it, a tab once gone to") {
        let store = OrbitStore(file: nil)
        let home = store.orbits[0]
        let list = TabList()
        let under = list.open(url("a.example"), after: nil, select: true, now: t0)
        let float = list.open(url("g.example"), after: under, select: false, now: t0)
        let other = list.open(url("b.example"), after: float, select: false, now: t0)
        list.setGlance(.init(tab: float, over: under))
        expect(list.visible(in: home).map(\.id) == [under, other], "not among the tabs")
        expect(list.isOnScreen(float), "on screen: it never sleeps there")
        list.select(other, now: t0)
        expect(!list.isOnScreen(float) && list.glance != nil, "out of sight with its tab, and kept")
        expect(list.lastSelected(in: home.id) != float, "never the tab to go back to")
        list.select(under, now: t0)
        expect(list.close(under) == other, "closing the tab under it goes to the next tab, not the page that was over it")
        list.setGlance(.init(tab: float, over: other))
        list.select(float, now: t0)
        expect(list.glance == nil && list.visible(in: home).map(\.id) == [float, other], "gone to: an ordinary tab")
    }
    test("tabs: auto-close never closes a pinned tab") {
        let store = OrbitStore(file: nil)
        let list = TabList()
        let front = list.open(url("a.example"), after: nil, select: true, now: t0)
        store.pin(url("p.example"), title: "P", to: store.orbits[0].id)
        list.ensurePinned(store.orbits[0], now: t0)
        let old = list.open(url("b.example"), after: front, select: false, now: t0)
        expect(list.unseenTabs(now: t0.addingTimeInterval(9999), after: 60) == [old], "only the ordinary tab")
    }
    test("tabs: switching back finds the tab you last had in that Orbit") {
        let list = TabList()
        let work = OrbitID()
        let a = list.open(url("a.example"), after: nil, select: true, now: t0, orbit: work)
        let b = list.open(url("b.example"), after: a, select: false, now: t0, orbit: work)
        list.select(b, now: t0.addingTimeInterval(5))
        list.select(a, now: t0.addingTimeInterval(10))
        _ = list.open(nil, after: a, select: true, now: t0.addingTimeInterval(20))   // another Orbit
        expect(list.lastSelected(in: work) == a, "A was the last in front in Work")
        expect(list.lastSelected(in: OrbitID()) == nil, "nothing in an empty Orbit")
    }
    test("tabs: a deleted Orbit's tabs move, unpinned") {
        let list = TabList()
        let old = OrbitID(), new = OrbitID()
        let a = list.open(url("a.example"), after: nil, select: true, now: t0, orbit: old)
        list.update(a) { $0.pinnedPage = UUID() }
        list.moveTabs(from: old, to: new)
        expect(list.tabs[0].orbit == new && list.tabs[0].pinnedPage == nil, "moved and unpinned")
    }
    test("tabs: closing picks the neighbour in the order shown") {
        let a = TabID(), b = TabID(), c = TabID(), d = TabID()
        expect(TabList.neighbour(of: b, in: [a, b, c], closing: [b]) == c, "right neighbour")
        expect(TabList.neighbour(of: c, in: [a, b, c], closing: [c]) == b, "left when last")
        expect(TabList.neighbour(of: b, in: [a, b, c, d], closing: [b, c]) == d, "skips others closing")
        expect(TabList.neighbour(of: a, in: [a], closing: [a]) == nil, "none left")
    }
}

func registerArcImportTests() {
    let data = try! Data(contentsOf: URL(fileURLWithPath: "tests/fixtures/arc-sidebar.json"))

    test("arc: Spaces, pinned tabs in order, folders flattened, Today tabs left out") {
        guard let arc = ArcSidebar.read(data) else { expect(false, "reads"); return }
        expect(arc.spaces.map(\.title) == ["Work", "Home"], "both Spaces")
        let work = arc.spaces[0]
        expect(work.emoji == "💼", "the Space's emoji")
        expect(work.pinned.map(\.title) == ["Mail", "Docs"], "in Arc's order; an untitled tab takes its saved title")
        expect(work.folders.map(\.name) == ["Projects"], "one folder")
        expect(work.folders[0].pages.map(\.title) == ["Tracker", "Archive"], "a folder within it is flattened in")
        expect(!work.pinned.contains { $0.title == "Today tab" }, "unpinned Today tabs aren't brought over")
        expect(arc.spaces[1].pinned.map(\.title) == ["News"], "arc:// pages left out")
        expect(arc.spaces[1].emoji == nil, "no emoji: none")
        expect(arc.favourites.map(\.title) == ["Music"], "the Favourites row")
        expect(ArcSidebar.read(Data("{}".utf8)) == nil, "not Arc's file")
    }
    test("arc: applied once, then again changes nothing") {
        let arc = ArcSidebar.read(data)!
        let orbits = OrbitStore(file: nil), marks = BookmarkStore(file: nil)
        let summary = arc.apply(to: orbits, bookmarks: marks)
        expect(summary == ArcImportSummary(orbits: 2, pinned: 3, folders: 1, favourites: 1, overflow: 0), "counted: \(summary)")
        expect(orbits.orbits.map(\.name) == ["Personal", "Work", "Home"], "an Orbit per Space")
        expect(orbits.orbits[1].icon == "💼", "Work keeps its emoji")
        let work = orbits.orbits[1]
        expect(work.folders.map(\.name) == ["Projects"], "Arc's folder is a folder")
        expect(work.pages(in: work.folders[0].id).map(\.title) == ["Tracker", "Archive"], "with its tabs")
        expect(work.tiles.count == 2 && !work.folders[0].isOpen, "beside its pinned tabs, closed to begin with")
        expect(!marks.items.contains { $0.folder != nil }, "none of it as bookmarks")
        expect(marks.favourites.map(\.title) == ["Music"], "Favourites")
        expect(summary.message == "Brought over 2 Orbits, 3 pinned tabs, 1 folder and 1 Favourite from Arc.", summary.message)
        let again = arc.apply(to: orbits, bookmarks: marks)
        expect(again.isEmpty, "nothing new the second time: \(again)")
        expect(again.message == "You have everything from Arc already.", again.message)
    }
    test("arc: tabs past an Orbit's 24 alone aren't reported as nothing new") {
        let only = ArcImportSummary(overflow: 3)
        expect(only.message == "3 pinned tabs from Arc are in a bookmark folder, as an Orbit holds 24.", only.message)
        expect(ArcImportSummary(overflow: 1).message.hasPrefix("1 pinned tab from Arc is"), "one")
    }
    test("arc: a folder inside itself, or two inside each other, doesn't loop forever") {
        // "top" is its own parent; "x" sits in "top" and in "y", which sits in "x".
        let json = """
        { "sidebar": { "containers": [ { "global": {} }, {
          "topAppsContainerIDs": [ { "default": true }, "top" ],
          "spaces": [],
          "items": [
            "top", { "id": "top", "parentID": "top", "data": { "list": {} } },
            "x", { "id": "x", "parentID": "top", "data": { "list": {} } },
            "y", { "id": "y", "parentID": "x", "data": { "list": {} } },
            "x", { "id": "x", "parentID": "y", "data": { "list": {} } },
            "m", { "id": "m", "parentID": "y", "title": "Music", "data": { "tab": { "savedURL": "https://music.example/" } } }
          ] } ] } }
        """
        let arc = ArcSidebar.read(Data(json.utf8))
        expect(arc?.favourites.map(\.title) == ["Music"], "each page once: \(String(describing: arc?.favourites))")
    }
    test("arc: a Space named with spaces around it joins the Orbit made last time") {
        let orbits = OrbitStore(file: nil)
        _ = orbits.merge(name: "  Work  ", icon: nil, colour: nil, pinned: [])
        _ = orbits.merge(name: "  Work  ", icon: nil, colour: nil, pinned: [])
        expect(orbits.orbits.map(\.name) == ["Personal", "Work"], "one Work: \(orbits.orbits.map(\.name))")
        let long = String(repeating: "L", count: 50)
        _ = orbits.merge(name: long, icon: nil, colour: nil, pinned: [])
        _ = orbits.merge(name: long, icon: nil, colour: nil, pinned: [])
        expect(orbits.orbits.count == 3, "a name past 40 matches its shortened self")
    }
}
