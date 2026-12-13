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
    test("Orbits: a tab keeps its Orbit and pinned page, and older session files still load") {
        let orbit = UUID(), page = UUID()
        let w = SavedSession.window(profile: Profiles.personalID, tabs: [(a, "Apple", orbit, page)], selected: 0, frame: "")
        expect(w?.tabs.first?.orbit == orbit && w?.tabs.first?.pinnedPage == page, "kept")
        let old = #"{"windows":[{"profile":"00000000-0000-0000-0000-00000000F001","tabs":[{"url":"https://apple.com","title":"Apple"}],"selected":0,"frame":""}]}"#
        let decoded = try JSONDecoder().decode(SavedSession.self, from: Data(old.utf8))
        expect(decoded.windows.first?.tabs.first?.orbit == nil, "a file from before Orbits loads, with no Orbit")
    }
}
