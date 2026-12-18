import Foundation

/// Tabs you closed, newest first (the start page's Recently Closed Tabs, and ⇧⌘T). Kept across
/// launches; one entry per address, at most 20. Used on the main thread, as the other stores.
final class RecentlyClosed: ObservableObject {
    static let shared = RecentlyClosed(file: AppPaths.support.appendingPathComponent("recently-closed.json"))

    struct Tab: Codable, Identifiable, Equatable {
        var url: URL
        var title: String
        var closed: Date
        /// The Orbit it was in, to go back to (it reopened in whichever Orbit you were looking at).
        var orbit: UUID? = nil
        var id: String { url.absoluteString }
    }

    @Published private(set) var tabs: [Tab] = []
    private let file: URL?
    private static let limit = 20
    /// The file is there but couldn't be opened: never saved over.
    private var unreadable = false

    init(file: URL?) {
        self.file = file
        guard let file else { return }
        switch AppPaths.read([Tab].self, from: file) {
        case .found(let saved): tabs = saved
        case .none, .damaged: break   // a damaged file is kept as a copy
        case .unreadable: unreadable = true
        }
    }

    func add(_ url: URL, title: String, closed: Date = Date(), orbit: UUID? = nil) {
        guard url.scheme == "http" || url.scheme == "https" else { return }   // not start pages or blank tabs
        // Written to disk: never with a password in the address, as History (user:secret@host).
        var url = url
        if var c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.user != nil || c.password != nil {
            c.user = nil; c.password = nil
            url = c.url ?? url
        }
        var list = tabs.filter { $0.url != url }
        list.insert(Tab(url: url, title: title.isEmpty ? (url.host ?? url.absoluteString) : title, closed: closed, orbit: orbit), at: 0)
        tabs = Array(list.prefix(Self.limit))
        save()
    }

    /// The last one closed, taken off the list (to reopen it).
    func popLatest() -> Tab? {
        guard !tabs.isEmpty else { return nil }
        let tab = tabs.removeFirst()
        save()
        return tab
    }

    func remove(_ tab: Tab) { tabs.removeAll { $0 == tab }; save() }
    func clear() { tabs = []; save() }
    /// Clear History: tabs closed since then go too (they'd still show the pages on the start page).
    func clear(since start: Date) { tabs.removeAll { $0.closed >= start }; save() }
    /// Forget a site: its tabs (its subdomains' too) go, by site as History's pages do.
    func clear(site: String) { tabs.removeAll { $0.url.host.map(Domains.site) == site }; save() }
    /// Undo of Clear History: the list as it was before.
    func restore(_ list: [Tab]) { tabs = Array(list.prefix(Self.limit)); save() }   // never past the list's length, put back with tabs closed since

    private let saveQueue = DispatchQueue(label: "Ufolio.recentlyClosed.save", qos: .utility)

    /// Quitting: waits for the last save to land (a tab closed just before ⌘Q was missing after).
    func flush() { saveQueue.sync {} }

    private func save() {
        guard let file, !unreadable else { return }
        let snapshot = tabs
        // One save at a time, in order: on a shared queue two could run at once and an older
        // list could land on disk after a newer one.
        saveQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) }
        }
    }
}
