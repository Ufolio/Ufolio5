import AppKit

/// The large site icons on the start page (Safari's Favourites tiles): the site's own touch icon,
/// shrunk to 128 pixels and kept on disk, so the start page shows them at once next time. A site
/// without one gets a tile with its first letter, as Safari does. Fetched without cookies.
@MainActor
final class TileIcons {
    static let shared = TileIcons()

    private let cache = NSCache<NSString, NSImage>()
    private var loading: Set<String> = []
    /// Sites already looked for on disk and not there: a list scrolling past them doesn't open
    /// files on every row it draws.
    private var notOnDisk: Set<String> = []
    private let folder = AppPaths.support.appendingPathComponent("Tile Icons", isDirectory: true)
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 8
        config.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15"]
        return URLSession(configuration: config)
    }()

    private init() {
        cache.countLimit = 256   // small images: a long History list scrolls on memory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static func host(_ url: URL) -> String {
        let h = url.host?.lowercased() ?? ""
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// The icon if known (memory, then disk). Nil: not fetched yet, or the site has none (a letter tile).
    func icon(for url: URL) -> NSImage? {
        let host = Self.host(url)
        if let image = cache.object(forKey: host as NSString) { return image }
        guard !notOnDisk.contains(host) else { return nil }
        let file = folder.appendingPathComponent("\(host).png")
        if let image = NSImage(contentsOf: file) { cache.setObject(image, forKey: host as NSString); return image }
        notOnDisk.insert(host)
        return nil
    }

    /// Fetches the site's icon if it isn't known (at most once a week for a site without one).
    func load(_ url: URL, done: @escaping @MainActor () -> Void) {
        let host = Self.host(url)
        guard !host.isEmpty, icon(for: url) == nil, loading.insert(host).inserted else { return }
        let none = folder.appendingPathComponent("\(host).none")
        if let date = (try? FileManager.default.attributesOfItem(atPath: none.path))?[.modificationDate] as? Date,
           Date().timeIntervalSince(date) < 7 * 86_400 { loading.remove(host); return }
        Task { @MainActor in
            defer { loading.remove(host) }
            let (found, answered) = await fetch(host)
            guard let image = found else {
                // Only a site that answered and has no icon is left alone for a week: offline,
                // or a site that's down, it's tried again next time.
                if answered { FileManager.default.createFile(atPath: none.path, contents: nil) }
                return
            }
            cache.setObject(image, forKey: host as NSString)
            notOnDisk.remove(host)
            if let drawn = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {   // kept for next launch, written off the main thread
                let file = folder.appendingPathComponent("\(host).png")
                Task.detached(priority: .utility) {
                    guard let png = NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:]) else { return }
                    do { try png.write(to: file, options: .atomic) }
                    catch { NSLog("Ufolio: a site icon couldn't be kept: \(error.localizedDescription)") }
                }
            }
            done()
        }
    }

    /// The largest icon the home page names (apple-touch-icon first), else /apple-touch-icon.png.
    /// `answered`: the home page came back with a page (not offline, nor a server error).
    private func fetch(_ host: String) async -> (NSImage?, answered: Bool) {
        guard let home = URL(string: "https://\(host)/") else { return (nil, false) }
        var candidates: [URL] = []
        var answered = false
        if let (data, response) = try? await session.data(from: home) {
            answered = ((response as? HTTPURLResponse)?.statusCode ?? 0) < 500
            if data.count < 3_000_000,
               let html = String(data: data.prefix(400_000), encoding: .utf8) ?? String(data: data.prefix(400_000), encoding: .isoLatin1) {
                candidates = Self.iconLinks(in: html, base: response.url ?? home)
            }
        }
        candidates.append(URL(string: "https://\(host)/apple-touch-icon.png")!)
        for candidate in candidates.prefix(4) {
            if let image = await download(candidate) { return (image, true) }
        }
        return (nil, answered)
    }

    /// `<link rel="apple-touch-icon" | "icon" sizes=…>` in the page, biggest first (SVGs left out).
    static func iconLinks(in html: String, base: URL) -> [URL] {
        guard let tag = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: .caseInsensitive) else { return [] }
        func attribute(_ name: String, _ text: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: "\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", options: .caseInsensitive),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            for i in 2...4 { if let r = Range(m.range(at: i), in: text) { return String(text[r]) } }
            return nil
        }
        var found: [(url: URL, size: Int)] = []
        for m in tag.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let r = Range(m.range, in: html) else { continue }
            let text = String(html[r])
            guard let rel = attribute("rel", text)?.lowercased(), let href = attribute("href", text),
                  let url = URL(string: href.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: base)?.absoluteURL,
                  ["http", "https"].contains(url.scheme ?? ""), !url.path.lowercased().hasSuffix(".svg") else { continue }
            let touch = rel.contains("apple-touch-icon")
            guard touch || rel.split(separator: " ").contains("icon") else { continue }
            let size = attribute("sizes", text).flatMap { Int($0.lowercased().split(separator: "x").first ?? "") } ?? (touch ? 180 : 16)
            if size >= 48 { found.append((url, size)) }
        }
        // Google and others name no large icon, only their logo as the page's image (`itemprop="image"`).
        if found.isEmpty, let meta = try? NSRegularExpression(pattern: "<meta\\b[^>]*itemprop\\s*=\\s*[\"']?image[^>]*>", options: .caseInsensitive),
           let m = meta.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)), let r = Range(m.range, in: html),
           let content = attribute("content", String(html[r])), let url = URL(string: content, relativeTo: base)?.absoluteURL,
           !url.path.lowercased().hasSuffix(".svg") {
            found.append((url, 128))
        }
        return found.sorted { $0.size > $1.size }.map(\.url)
    }

    /// Downloads one, and redraws it at 128×128 pixels (64 points at 2x), off the main thread.
    private func download(_ url: URL) async -> NSImage? {
        guard let (data, response) = try? await session.data(from: url), data.count < 2_000_000,
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        guard let drawn = await Task.detached(priority: .utility, operation: { Self.redraw(data) }).value else { return nil }
        return NSImage(cgImage: drawn, size: NSSize(width: 64, height: 64))
    }

    /// A square icon at least 48 pixels across, at 128 × 128; nil for anything else (a banner).
    nonisolated private static func redraw(_ data: Data) -> CGImage? {
        guard let source = NSImage(data: data), source.isValid,
              let rep = source.representations.max(by: { $0.pixelsWide < $1.pixelsWide }), rep.pixelsWide >= 48,
              abs(rep.pixelsWide - rep.pixelsHigh) <= rep.pixelsWide / 10 else { return nil }
        return Favicons.draw(source, side: 128)
    }
}
