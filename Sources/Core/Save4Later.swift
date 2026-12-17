import Foundation
import Combine

/// Save4Later: pages kept to read later (Safari's Reading List, by Ufolio's name). Each keeps its address, title, site,
/// a line of what it's about, when it was saved, and whether you've read it. Kept in one small file of your own
/// (Save4Later.json), written whole and atomically each time; never in a private window.
@MainActor
final class Save4Later: ObservableObject {
    struct Item: Codable, Identifiable, Equatable {
        var id = UUID()
        var url: URL
        var title: String
        var summary: String?
        var added: Date
        var read: Bool = false
    }

    static let shared = Save4Later(file: AppPaths.support.appendingPathComponent("Save4Later.json"))

    /// Newest first.
    @Published private(set) var items: [Item] = []
    private let file: URL

    init(file: URL) {
        self.file = file
        // A file that couldn't be read was saved over with the next page you kept, and every saved page was lost:
        // a damaged one is kept as a copy first, and one that couldn't be opened is never written over.
        switch AppPaths.read([Item].self, from: file, decoder: .iso) {
        case .found(let saved): items = saved.sorted { $0.added > $1.added }
        case .none, .damaged: break
        case .unreadable: unreadable = true
        }
    }
    /// The file is there but couldn't be opened: never saved over.
    private var unreadable = false

    var unreadCount: Int { items.lazy.filter { !$0.read }.count }

    func contains(_ url: URL) -> Bool { items.contains { Self.same($0.url, url) } }

    /// Saves a page (or, if it's there already, moves it back to the top as unread with its newer title).
    func add(_ url: URL, title: String, summary: String? = nil) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        guard let clean = HistoryStore.key(url) else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let about = summary?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)
        items.removeAll { Self.same($0.url, clean) }
        items.insert(Item(url: clean, title: name.isEmpty ? (clean.host ?? clean.absoluteString) : name,
                          summary: about.flatMap { $0.isEmpty ? nil : String($0) }, added: Date()), at: 0)
        save()
    }

    func remove(_ id: Item.ID) {
        items.removeAll { $0.id == id }
        save()
    }

    func setRead(_ id: Item.ID, _ read: Bool = true) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].read != read else { return }
        items[i].read = read
        save()
    }

    /// A page you saved, opened again from anywhere: counted as read.
    func opened(_ url: URL) {
        guard let i = items.firstIndex(where: { Self.same($0.url, url) }), !items[i].read else { return }
        items[i].read = true
        save()
    }

    func clearRead() {
        items.removeAll { $0.read }
        save()
    }

    private func save() {
        guard !unreadable, let data = try? JSONEncoder.iso.encode(items) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// The same page: scheme, host (without www.), path and query, ignoring a trailing slash and the #fragment.
    nonisolated static func same(_ a: URL, _ b: URL) -> Bool {
        func key(_ u: URL) -> String {
            var c = URLComponents(url: u, resolvingAgainstBaseURL: false)
            c?.fragment = nil
            c?.user = nil; c?.password = nil
            let host = c?.host?.lowercased().replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
            c?.host = host
            var s = c?.string ?? u.absoluteString
            if s.hasSuffix("/") { s.removeLast() }
            return s.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
        }
        return key(a) == key(b)
    }
}

private extension JSONDecoder {
    static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
private extension JSONEncoder {
    static var iso: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted]; return e }
}
