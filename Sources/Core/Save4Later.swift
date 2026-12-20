import AppKit
import Combine
import ImageIO

/// Save4Later: pages and photos kept for later (Safari's Reading List, by Ufolio's name). Each keeps its address,
/// title, site, a line of what it's about, when it was saved, and whether you've read it; a photo also keeps a small
/// copy to show in the list (Save4Later Photos). Kept in one small file of your own (Save4Later.json), written whole
/// and atomically each time; never in a private window.
@MainActor
final class Save4Later: ObservableObject {
    struct Item: Codable, Identifiable, Equatable {
        var id = UUID()
        var url: URL
        var title: String
        var summary: String?
        var added: Date
        var read: Bool = false
        /// A photo (its address is the picture's own), not a page.
        var photo: Bool? = nil
        var isPhoto: Bool { photo == true }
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

    func contains(_ url: URL) -> Bool { let target = Self.key(url); return items.contains { Self.key($0.url) == target } }

    /// Saves a page or a photo (or, if it's there already, moves it back to the top as unread with its newer title).
    /// `picture`: the photo itself, when it came with it (dragged off a page), so it isn't fetched again.
    func add(_ url: URL, title: String, summary: String? = nil, photo: Bool = false, picture: Data? = nil) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        guard let clean = HistoryStore.key(url) else { return }
        // A page's title is whatever its script set: kept to a line's worth, as the summary is (one of megabytes was
        // written out whole with every change, and drawn in the list).
        let name = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        let about = summary?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)
        let last = clean.lastPathComponent   // "/" for a picture at a site's root, not ""
        let fallback = photo ? (last.isEmpty || last == "/" ? "Photo" : last) : (clean.host ?? clean.absoluteString)
        let target = Self.key(clean)
        for old in items where Self.key(old.url) == target { Save4LaterPhotos.forget(old.id) }
        items.removeAll { Self.key($0.url) == target }
        let item = Item(url: clean, title: name.isEmpty ? fallback : name,
                        summary: about.flatMap { $0.isEmpty ? nil : String($0) }, added: Date(), photo: photo ? true : nil)
        items.insert(item, at: 0)
        save()
        if photo { Save4LaterPhotos.keep(picture.map { .data($0) } ?? .url(url), for: item.id) }
    }

    func remove(_ id: Item.ID) {
        items.removeAll { $0.id == id }
        Save4LaterPhotos.forget(id)
        save()
    }

    func setRead(_ id: Item.ID, _ read: Bool = true) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].read != read else { return }
        items[i].read = read
        save()
    }

    /// A page you saved, opened again from anywhere: counted as read.
    func opened(_ url: URL) {
        // Asked as every page opens: the address's key is worked out once, not again against each saved page.
        let target = Self.key(url)
        guard let i = items.firstIndex(where: { Self.key($0.url) == target }), !items[i].read else { return }
        items[i].read = true
        save()
    }

    func clearRead() {
        for item in items where item.read { Save4LaterPhotos.forget(item.id) }
        items.removeAll { $0.read }
        save()
    }

    /// One write at a time, in order, off the main thread (the whole file was written there with each page opened
    /// that counted as read).
    private let saveQueue = DispatchQueue(label: "Ufolio.save4Later.save", qos: .utility)

    /// Quitting or resetting: waits for the last write to land.
    func flush() { saveQueue.sync {} }

    private func save() {
        guard !unreadable else { return }
        // Encoded on the queue too: the whole list was still turned into pretty-printed JSON on the main thread.
        let items = self.items, file = self.file
        saveQueue.async { if let data = try? JSONEncoder.iso.encode(items) { try? data.write(to: file, options: .atomic) } }
    }

    /// The same page has the same key: host (without www.), path and query, ignoring the scheme, a trailing slash and the
    /// #fragment. Plain string work: two regular expressions per saved page ran as every page opened.
    nonisolated static func key(_ u: URL) -> String {
        var c = URLComponents(url: u, resolvingAgainstBaseURL: false)
        c?.fragment = nil
        c?.user = nil; c?.password = nil
        let host = c?.host?.lowercased().strippingWWW
        c?.host = host
        var s = c?.string ?? u.absoluteString
        if s.hasSuffix("/") { s.removeLast() }
        for scheme in ["https://", "http://"] where s.hasPrefix(scheme) { s.removeFirst(scheme.count); break }
        return s
    }
}

/// The small copies of the photos in Save4Later, one JPEG each (by the item's id), so the list shows them at once and
/// without going back to the site. Made once, as the photo is saved.
@MainActor
enum Save4LaterPhotos {
    static let folder = AppPaths.support.appendingPathComponent("Save4Later Photos", isDirectory: true)
    private static let cache: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 100   // up to 230 KB each drawn: a long list kept every one it had shown
        return cache
    }()
    /// Photos with no small copy yet (still on their way, or never made): asked again only once one is saved, not on
    /// every redraw, each a file read on the main thread.
    private static var missing = Set<UUID>()

    static func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".jpg") }

    /// The small copy, once it's been made.
    static func image(_ id: UUID) -> NSImage? {
        if let kept = cache.object(forKey: id as NSUUID) { return kept }
        guard !missing.contains(id) else { return nil }
        guard let image = NSImage(contentsOf: file(id)) else { missing.insert(id); return nil }
        cache.setObject(image, forKey: id as NSUUID)
        return image
    }

    enum Source: Sendable { case url(URL), data(Data) }

    /// Fetched as the tile icons are, with no cookies sent or kept: through URLSession.shared each photo's site could
    /// keep cookies in a jar of Ufolio's own, which no Shred, Forget or Reset ever cleared, and have them back next time.
    nonisolated private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    /// Keeps a copy of the photo 240 pixels on its longer side (fetching it first if need be); the list redraws as
    /// it arrives.
    static func keep(_ source: Source, for id: UUID) {
        Task.detached(priority: .utility) {
            let data: Data
            switch source {
            case .data(let given): data = given
            case .url(let url):
                // At most 30 MB, read as it comes: an address that never stopped sending filled memory until Ufolio quit.
                let most = 30_000_000
                guard let (bytes, response) = try? await session.bytes(from: url), response.expectedContentLength <= most else { return }
                var fetched = Data()
                do {
                    for try await byte in bytes {
                        fetched.append(byte)
                        if fetched.count > most { return }
                    }
                } catch { return }
                data = fetched
            }
            guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(image, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                             kCGImageSourceThumbnailMaxPixelSize: 240,
                                                                             kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary),
                  let jpeg = NSBitmapImageRep(cgImage: thumb).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
            else { return }
            await MainActor.run {
                // Removed while it was on its way: nothing to keep.
                guard Save4Later.shared.items.contains(where: { $0.id == id }) else { return }
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? jpeg.write(to: file(id), options: .atomic)
                cache.removeObject(forKey: id as NSUUID)
                missing.remove(id)
                Save4Later.shared.objectWillChange.send()
            }
        }
    }

    static func forget(_ id: UUID) {
        cache.removeObject(forKey: id as NSUUID)
        missing.remove(id)
        try? FileManager.default.removeItem(at: file(id))
    }
}

private extension JSONDecoder {
    static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
private extension JSONEncoder {
    static var iso: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted]; return e }
}
