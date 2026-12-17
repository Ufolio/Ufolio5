import Foundation

func registerSavedSessionTests() {
    let a = URL(string: "https://apple.com")!, b = URL(string: "https://bbc.co.uk")!
    test("A window's tabs are kept in order; empty tabs are left out and the selection follows") {
        let w = SavedSession.window(profile: Profiles.personalID, tabs: [(a, "Apple", nil, nil), (nil, "", nil, nil), (b, "BBC", nil, nil)], selected: 2, frame: "f")
        expect(w?.tabs.map(\.url) == [a, b], "only tabs with a page, in order")
        expect(w?.selected == 1, "the selected tab is still the BBC one")
        let blankSelected = SavedSession.window(profile: Profiles.personalID, tabs: [(a, "Apple", nil, nil), (nil, "", nil, nil)], selected: 1, frame: "")
        expect(blankSelected?.selected == 0, "an empty selected tab falls back to its neighbour")
        expect(SavedSession.window(profile: Profiles.personalID, tabs: [(nil, "", nil, nil)], selected: 0, frame: "") == nil, "a window with no pages isn't kept")
    }
    test("A saved session reads back the same") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let session = SavedSession(windows: [SavedSession.window(profile: Profiles.personalID, tabs: [(a, "Apple", nil, nil)], selected: 0, frame: "0 0 800 600")!])
        session.save(to: file, waiting: true)
        expect(SavedSession.load(from: file) == session, "round trip")
    }
    test("A session file that's there but can't be opened reads as unreadable, not missing") {
        let fm = FileManager.default
        let file = fm.temporaryDirectory.appendingPathComponent("session-\(UUID()).json")
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path); try? fm.removeItem(at: file) }
        if case .none = SavedSession.read(from: file) {} else { expect(false, "no file: none") }
        SavedSession(windows: []).save(to: file, waiting: true)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        if case .unreadable = SavedSession.read(from: file) {} else { expect(false, "there but locked: unreadable") }
    }
    test("A damaged file that can't be copied aside isn't offered up to be written over") {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("damaged-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Session.json")
        try Data("not json".utf8).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)   // no room for the copy
        if case .unreadable = SavedSession.read(from: file) {} else { expect(false, "no copy kept: unreadable, not damaged") }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        if case .damaged = SavedSession.read(from: file) {} else { expect(false, "copied aside: damaged") }
    }
    test("Orbits: a tab keeps its Orbit and pinned page, and older session files still load") {
        let orbit = UUID(), page = UUID()
        let w = SavedSession.window(profile: Profiles.personalID, tabs: [(a, "Apple", orbit, page)], selected: 0, frame: "")
        expect(w?.tabs.first?.orbit == orbit && w?.tabs.first?.pinnedPage == page, "kept")
        let old = #"{"windows":[{"profile":"00000000-0000-0000-0000-00000000F001","tabs":[{"url":"https://apple.com","title":"Apple"}],"selected":0,"frame":""}]}"#
        let decoded = try JSONDecoder().decode(SavedSession.self, from: Data(old.utf8))
        expect(decoded.windows.first?.tabs.first?.orbit == nil, "a file from before Orbits loads, with no Orbit")
    }
    test("Updating from Ufolio2: its pinned tabs always come across, its other tabs only if it brought them back") {
        let suite = "ufolio2-tabs-\(UUID())"
        guard let d = UserDefaults(suiteName: suite) else { expect(false, "suite"); return }
        defer { d.removePersistentDomain(forName: suite) }
        d.set(["https://apple.com", "file:///etc/hosts", "https://bbc.co.uk"], forKey: "lastSession")
        d.set(["Apple", "Hosts", "BBC"], forKey: "lastSessionTitles")
        d.set(2, forKey: "lastSessionSelected")
        d.set(["https://github.com"], forKey: "pinnedTabs")
        let startPage = SavedSession.takeUfolio2Tabs(from: d)
        expect(startPage.pinned.map(\.url) == [URL(string: "https://github.com")!], "the pinned tab")
        expect(startPage.session == nil, "set to open the start page: no other tabs")
        expect(d.object(forKey: "lastSession") == nil && d.object(forKey: "pinnedTabs") == nil, "read once, then gone")

        d.set(["https://apple.com", "file:///etc/hosts", "https://bbc.co.uk"], forKey: "lastSession")
        d.set(["Apple", "Hosts", "BBC"], forKey: "lastSessionTitles")
        d.set(2, forKey: "lastSessionSelected")
        d.set("restore", forKey: "launchBehavior")
        let window = SavedSession.takeUfolio2Tabs(from: d).session?.windows.first
        expect(window?.tabs.map(\.title) == ["Apple", "BBC"], "web pages only, with their titles")
        expect(window?.selected == 1, "the tab you were on (BBC)")
        expect(window?.profile == Profiles.personalID, "in Personal")
        expect(SavedSession.takeUfolio2Tabs(from: d).session == nil, "never twice")
    }
}
