import Foundation

struct Bookmark: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var url: URL
    /// The folder it's in (nil = not in a folder).
    var folder: String?
}

/// Bookmarks, in Ufolio2's file (Hush Browser/bookmarks.json), so they're there after the update
/// and Macs on either version sync. The bookmarks window and bar come with Plan 2.
final class BookmarkStore: ObservableObject {
    static let shared = BookmarkStore(file: AppPaths.support.appendingPathComponent("bookmarks.json"))

    @Published private(set) var items: [Bookmark] = []
    private let file: URL?

    /// `file` nil: kept in memory only (tests).
    init(file: URL?) {
        self.file = file
        guard let file else { return }
        if FileManager.default.fileExists(atPath: file.path) {
            items = AppPaths.load([Bookmark].self, from: file) ?? []   // an unreadable file is kept as a copy
        } else {
            items = Self.starters.map { Bookmark(title: $0.title, url: $0.url) }   // first launch only
            save()
        }
    }

    /// The bookmarks a new Ufolio starts with (as Ufolio2: Sync leaves them out when joining).
    static let starters: [(title: String, url: URL)] = [
        ("Google", URL(string: "https://www.google.com")!),
        ("YouTube", URL(string: "https://www.youtube.com")!),
        ("Wikipedia", URL(string: "https://www.wikipedia.org")!),
        ("GitHub", URL(string: "https://github.com")!),
    ]

    func add(url: URL, title: String, folder: String? = nil) {
        guard !items.contains(where: { Self.key($0.url) == Self.key(url) }) else { return }
        items.append(Bookmark(title: title, url: url, folder: folder))
        save()
    }

    func remove(_ bookmark: Bookmark) {
        items.removeAll { $0.id == bookmark.id }
        save()
    }

    /// Ufolio Sync: puts the merged bookmarks in place.
    func replaceFromSync(_ new: [Bookmark]) {
        items = new
        save()
    }

    /// The same page, however it was written (Ufolio2's rule, so Sync matches across versions).
    static func key(_ u: URL) -> String {
        guard var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u.absoluteString }
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased().strippingWWW
        var s = c.string ?? u.absoluteString
        if s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private var saveWork: DispatchWorkItem?
    private let saveQueue = DispatchQueue(label: "ufolio.bookmarks.save", qos: .utility)

    private func save() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes straight away (also as Ufolio quits, `waiting`).
    func saveNow(waiting: Bool = false) {
        saveWork?.cancel()
        saveWork = nil
        guard let file else { return }
        let snapshot = items
        let write = {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            if let data = try? encoder.encode(snapshot) { try? data.write(to: file, options: .atomic) }
        }
        if waiting { saveQueue.sync(execute: write) } else { saveQueue.async(execute: write) }
    }
}
