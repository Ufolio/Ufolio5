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
        /// When you last looked at it, and how far down it was scrolled: without them every tab was "just seen" at
        /// each launch (so tabs were never closed automatically, and the wrong one came forward) and woke at the top.
        var lastSelected: Date? = nil
        var scrollY: Double? = nil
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
    static func window(profile: UUID, tabs: [Page], selected: Int, frame: String,
                       seen: [(lastSelected: Date, scrollY: Double)] = []) -> Window? {
        var kept: [Tab] = []
        var keptSelected = 0
        for (i, page) in tabs.enumerated() {
            if i == selected { keptSelected = max(0, page.url == nil ? kept.count - 1 : kept.count) }
            if var url = page.url {
                // Written to disk: never with a password in the address (user:secret@host), as History and Recently Closed.
                if var c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.user != nil || c.password != nil {
                    c.user = nil; c.password = nil
                    url = c.url ?? url
                }
                let extra = seen.indices.contains(i) ? seen[i] : nil
                // A title is whatever the page's script set: kept to a line's worth, as Recently Closed keeps it (one of
                // megabytes was encoded and written out with every save of the session).
                kept.append(Tab(url: url, title: String(page.title.prefix(300)), orbit: page.orbit, pinnedPage: page.pinnedPage,
                                lastSelected: extra?.lastSelected, scrollY: extra.map { $0.scrollY > 0 && $0.scrollY.isFinite ? $0.scrollY : nil } ?? nil))
            }
        }
        guard !kept.isEmpty else { return nil }
        return Window(profile: profile, tabs: kept, selected: min(keptSelected, kept.count - 1), frame: frame)
    }

    static func load(from file: URL = file) -> SavedSession? { AppPaths.load(SavedSession.self, from: file) }

    /// As `load`, but tells a missing file from one that's there and couldn't be opened, which
    /// must not be saved over.
    static func read(from file: URL = file) -> AppPaths.Saved<SavedSession> { AppPaths.read(SavedSession.self, from: file) }

    /// Written in the background, one save after another; `waiting` (when quitting) finishes it
    /// before returning.
    func save(to file: URL = Self.file, waiting: Bool = false) {
        let session = self
        let work = {
            do { try JSONEncoder().encode(session).write(to: file, options: .atomic) }
            catch { NSLog("Ufolio: the session couldn't be saved: \(error.localizedDescription)") }
        }
        if waiting { Self.writer.sync(execute: work) } else { Self.writer.async(execute: work) }
    }

    /// Removes the saved session, after any save still being written.
    static func erase(waiting: Bool = false) {
        let work: () -> Void = { try? FileManager.default.removeItem(at: file) }
        if waiting { writer.sync(execute: work) } else { writer.async(execute: work) }
    }

    private static let writer = DispatchQueue(label: "Ufolio.session", qos: .utility)

    /// Ufolio2 (0.66 and before) kept its tabs in its settings, not in Session.json. On the first
    /// launch after the update they come across once, as Ufolio2 brought them back: its pinned
    /// tabs always, and its other tabs if it was set to open "Tabs from last time". Web pages
    /// only, all in Personal. The old keys are removed, so it never happens twice.
    static func takeUfolio2Tabs(from defaults: UserDefaults) -> (pinned: [(url: URL, title: String)], session: SavedSession?) {
        func web(_ text: String) -> URL? {
            guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return url
        }
        let pinned = (defaults.stringArray(forKey: "pinnedTabs") ?? []).compactMap(web).map { (url: $0, title: $0.host ?? $0.absoluteString) }
        var session: SavedSession?
        if defaults.string(forKey: "launchBehavior") == "restore", let saved = defaults.stringArray(forKey: "lastSession") {
            let titles = defaults.stringArray(forKey: "lastSessionTitles") ?? []
            let pages: [Page] = saved.prefix(500).enumerated().map { index, text in
                (url: web(text), title: titles.count == saved.count ? titles[index] : "", orbit: nil, pinnedPage: nil)
            }
            let selected = defaults.object(forKey: "lastSessionSelected") as? Int ?? 0
            session = window(profile: Profiles.personalID, tabs: pages, selected: selected, frame: "").map { SavedSession(windows: [$0]) }
        }
        for key in ["lastSession", "lastSessionSpaces", "lastSessionTitles", "lastSessionSelected", "pinnedTabs", "pinnedTabSpaces"] {
            defaults.removeObject(forKey: key)
        }
        return (pinned, session)
    }
}
