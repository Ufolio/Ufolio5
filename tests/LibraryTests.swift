import Foundation

func registerLibraryTests() {
    test("bookmarks: folder names are trimmed, blank ones refused, renaming onto another doesn't list it twice") {
        let store = BookmarkStore(file: nil)
        store.addFolder("   ")
        expect(!store.folders.contains("   ") && !store.folders.contains(""), "blank refused (\(store.folders))")
        store.addFolder("  Work ")
        expect(store.folders.contains("Work"), "trimmed (\(store.folders))")
        store.addFolder("Home")
        store.renameFolder("Home", to: "Work")
        expect(store.folders.filter { $0 == "Work" }.count == 1, "once (\(store.folders))")
    }
    test("bookmarks: Favourites are unfiled ones and those in a Favourites folder; other folders stay folders") {
        let store = BookmarkStore(file: nil)
        store.remove(ids: Set(store.items.map(\.id)))
        store.add(url: URL(string: "https://a.com")!, title: "A")
        store.add(url: URL(string: "https://b.com")!, title: "B", folder: "Favorites")
        store.add(url: URL(string: "https://c.com")!, title: "C", folder: "Work")
        expect(store.favourites.map(\.title) == ["A", "B"], "favourites (\(store.favourites.map(\.title)))")
        expect(store.otherFolders == ["Work"], "folders (\(store.otherFolders))")
        expect(!store.add(url: URL(string: "https://a.com/")!, title: "A again"), "already a bookmark")
    }
    func store(_ marks: [(String, String, String?)]) -> BookmarkStore {
        let s = BookmarkStore(file: nil)
        for (title, url, folder) in marks { s.add(url: URL(string: url)!, title: title, folder: folder) }
        return s
    }

    test("bookmarks: edit a title and address") {
        let s = store([("A", "https://a.com", nil)])
        let id = s.items[0].id
        s.update(id, title: "Alpha", url: URL(string: "https://alpha.com")!)
        expect(s.items[0].title == "Alpha" && s.items[0].url.host == "alpha.com", "edited")
    }
    test("bookmarks: move to a folder and back") {
        let s = store([("A", "https://a.com", nil), ("B", "https://b.com", nil)])
        s.move([s.items[0].id], toFolder: "Work")
        expect(s.items.first { $0.title == "A" }?.folder == "Work", "in Work")
        expect(s.folders == ["Work"], "folders (\(s.folders))")
        s.move([s.items.first { $0.title == "A" }!.id], toFolder: nil)
        expect(s.items.allSatisfy { $0.folder == nil }, "back out")
    }
    test("bookmarks: reorder within a folder leaves others in place") {
        let s = store([("A", "https://a.com", "F"), ("X", "https://x.com", nil), ("B", "https://b.com", "F"), ("C", "https://c.com", "F")])
        s.reorder(in: "F", from: IndexSet(integer: 2), to: 0)   // C to the top of F
        expect(s.items.filter { $0.folder == "F" }.map(\.title) == ["C", "A", "B"], "F order (\(s.items.map(\.title)))")
        expect(s.items.filter { $0.folder == nil }.map(\.title) == ["X"], "X untouched")
    }
    test("bookmarks: reorder from a list a moment old (rows gone meanwhile) doesn't crash") {
        let s = store([("A", "https://a.com", "F"), ("B", "https://b.com", "F")])
        s.reorder(in: "F", from: IndexSet([1, 5]), to: 9)   // row 5 was removed by Sync just before the drag
        expect(s.items.filter { $0.folder == "F" }.map(\.title) == ["A", "B"], "the rows still here stay in order (\(s.items.map(\.title)))")
        s.reorder(in: "F", from: IndexSet(integer: 7), to: 0)
        expect(s.items.count == 2, "nothing moved for rows that are gone")
    }
    test("bookmarks: reorder Favourites counts those in a Favourites folder, as the window lists them") {
        let s = store([("A", "https://a.com", nil), ("W", "https://w.com", "Work"), ("B", "https://b.com", "Favorites"), ("C", "https://c.com", nil)])
        s.reorder(in: nil, from: IndexSet(integer: 2), to: 0)   // C (third in Favourites) to the top
        expect(s.favourites.map(\.title) == ["C", "A", "B"], "Favourites order (\(s.items.map(\.title)))")
        expect(s.items[1].title == "W", "Work untouched")
    }
    test("bookmarks: new, renamed and deleted folders") {
        let s = store([("A", "https://a.com", "Old")])
        s.addFolder("Empty")
        expect(s.folders.contains("Empty"), "empty folder listed")
        s.renameFolder("Old", to: "New")
        expect(s.items[0].folder == "New" && s.folders.contains("New") && !s.folders.contains("Old"), "renamed")
        s.deleteFolder("New")
        expect(s.items.isEmpty && !s.folders.contains("New"), "folder and its bookmarks gone")
    }
    test("history: clear the last hour only") {
        let h = HistoryStore(file: nil)
        h.record(URL(string: "https://old.com")!, title: "Old", at: Date(timeIntervalSinceNow: -7200))
        h.record(URL(string: "https://new.com")!, title: "New", at: Date())
        h.clear(since: Date(timeIntervalSinceNow: -3600))
        expect(h.entries.values.map(\.title) == ["Old"], "only the old page left (\(h.entries.values.map(\.title)))")
    }
    test("history: removals stay saved until Sync has written them") {
        let keys = ["hiddenFrequentHosts.syncRemovals", "history.syncRestorations"]
        let before = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, before) { UserDefaults.standard.set(value, forKey: key) } }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        let h = HistoryStore(file: nil)
        h.record(URL(string: "https://a.com")!, title: "A", at: Date())
        h.record(URL(string: "https://b.com")!, title: "B", at: Date())
        let ids = Dictionary(uniqueKeysWithValues: h.entries.values.map { ($0.title, $0.id) })
        h.remove(ids: [ids["A"]!])
        let read = h.removals   // what a Sync round reads: nothing is cleared yet
        expect(read.keys.contains(ids["A"]!) && h.removals == read, "reading leaves the removal saved")
        h.remove(ids: [ids["B"]!])   // removed while the round was working
        h.forgetSent(removals: read, restorations: [:])
        expect(Set(h.removals.keys) == [ids["B"]!], "only what was written is forgotten (\(h.removals.keys))")
        // Removed again after the round read it: the newer date still waits for the next round.
        h.forgetSent(removals: [ids["B"]!: Date.distantPast], restorations: [:])
        expect(h.removals.keys.contains(ids["B"]!), "a newer removal stays")
    }
}
