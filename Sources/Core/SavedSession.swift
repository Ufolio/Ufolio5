import Foundation

/// The windows and tabs open when Ufolio last quit (private windows aside), for Settings ›
/// General › Ufolio opens with: All windows from last session.
struct SavedSession: Codable, Equatable {
    struct Tab: Codable, Equatable {
        var url: URL
        var title: String
        /// The tab's Orbit and pinned page. Optional, so session files from before Orbits still
        /// load (their tabs belong to the first Orbit).
        var orbit: UUID?
        var pinnedPage: UUID?
    }
    struct Window: Codable, Equatable {
        var profile: UUID
        var tabs: [Tab]
        var selected: Int
        /// NSWindow.frameDescriptor: where the window was, and its size.
        var frame: String
    }
    var windows: [Window]

    static var file: URL { AppPaths.support.appendingPathComponent("Session.json") }

    /// A tab as the window has it: its page (nil when empty), title, Orbit and pinned page.
    typealias Page = (url: URL?, title: String, orbit: UUID?, pinnedPage: UUID?)

    /// One window's tabs in order. Empty tabs are left out; nil if none had a page.
    static func window(profile: UUID, tabs: [Page], selected: Int, frame: String) -> Window? {
        var kept: [Tab] = []
        var keptSelected = 0
        for (i, page) in tabs.enumerated() {
            if i == selected { keptSelected = max(0, page.url == nil ? kept.count - 1 : kept.count) }
            if let url = page.url { kept.append(Tab(url: url, title: page.title, orbit: page.orbit, pinnedPage: page.pinnedPage)) }
        }
        guard !kept.isEmpty else { return nil }
        return Window(profile: profile, tabs: kept, selected: min(keptSelected, kept.count - 1), frame: frame)
    }

    static func load(from file: URL = file) -> SavedSession? { AppPaths.load(SavedSession.self, from: file) }

    func save(to file: URL = Self.file) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        do { try data.write(to: file, options: .atomic) }
        catch { NSLog("Ufolio: the session couldn't be saved: \(error.localizedDescription)") }
    }
}
