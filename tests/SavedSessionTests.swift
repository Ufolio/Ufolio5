import Foundation

func registerSavedSessionTests() {
    let a = URL(string: "https://apple.com")!, b = URL(string: "https://bbc.co.uk")!
    test("A window's tabs are kept in order; empty tabs are left out and the selection follows") {
        let w = SavedSession.window(profile: Profiles.personalID, tabs: [(a, "Apple"), (nil, ""), (b, "BBC")], selected: 2, frame: "f")
        expect(w?.tabs.map(\.url) == [a, b], "only tabs with a page, in order")
        expect(w?.selected == 1, "the selected tab is still the BBC one")
        let blankSelected = SavedSession.window(profile: Profiles.personalID, tabs: [(a, "Apple"), (nil, "")], selected: 1, frame: "")
        expect(blankSelected?.selected == 0, "an empty selected tab falls back to its neighbour")
        expect(SavedSession.window(profile: Profiles.personalID, tabs: [(nil, "")], selected: 0, frame: "") == nil, "a window with no pages isn't kept")
    }
    test("A saved session reads back the same") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let session = SavedSession(windows: [SavedSession.window(profile: Profiles.personalID, tabs: [(a, "Apple")], selected: 0, frame: "0 0 800 600")!])
        session.save(to: file)
        expect(SavedSession.load(from: file) == session, "round trip")
    }
}
