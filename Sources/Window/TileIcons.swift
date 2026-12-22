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
        // Small images: a long History list scrolls on memory. A miss reads the file on the main
        // thread, and some callers (the sidebar, site art, notices) have no way to be told when an
        // icon turns up later, so rather than load misses in the background the cache is made big
        // enough that a list rarely misses twice: about 64 KB each drawn, 32 MB at most.
        cache.countLimit = 512
        cache.totalCostLimit = 32 * 1_048_576
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Marks left by the old icon search ("no icon", ".none"): those sites are looked at again,
        // as the manifest and favicon may now find one.
        let folder = self.folder
        Task.detached(priority: .utility) {
            let old = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.filter { $0.pathExtension == "none" } ?? []
            for file in old { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// One 128 × 128 icon, drawn: what the cache counts it as.
    private static let cost = 128 * 128 * 4

    /// Pure, so it can be called from any thread.
    nonisolated static func host(_ url: URL) -> String {
        let h = url.host?.lowercased() ?? ""
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// A host that can name a file in the folder. Foundation decodes a host's escapes ("http://a%2F..%2F..%2Fx/" has
    /// the host "a/../../x"), and a bookmark or imported address like that read, wrote and deleted icon files outside it.
    nonisolated private static func fileSafe(_ host: String) -> Bool {
        !host.isEmpty && !host.hasPrefix(".") && !host.contains("/") && !host.contains("\0")
    }

    /// The icon if known (memory, then disk). Nil: not fetched yet, or the site has none (a letter tile).
    func icon(for url: URL) -> NSImage? {
        let host = Self.host(url)
        if let image = cache.object(forKey: host as NSString) { return image }
        guard Self.fileSafe(host), !notOnDisk.contains(host) else { return nil }
        let file = folder.appendingPathComponent("\(host).png")
        if let image = NSImage(contentsOf: file) { cache.setObject(image, forKey: host as NSString, cost: Self.cost); return image }
        notOnDisk.insert(host)
        return nil
    }

    /// The icon if it's in memory. Not there: if it's on disk, it's read off the main thread, and `then` runs once
    /// it's cached (a list of sites read each row's PNG on the main thread as it scrolled). Nil until then.
    func icon(for url: URL, then done: @escaping @MainActor () -> Void) -> NSImage? {
        let host = Self.host(url)
        if let image = cache.object(forKey: host as NSString) { return image }
        guard Self.fileSafe(host), !notOnDisk.contains(host) else { return nil }
        readers[host, default: []].append(done)
        guard readers[host]?.count == 1 else { return nil }   // one read, however many rows asked
        let file = folder.appendingPathComponent("\(host).png")
        let asked = generation
        Self.disk.async {
            let data = try? Data(contentsOf: file)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let waiting = self.readers.removeValue(forKey: host) ?? []
                // Cleared meanwhile: this read isn't kept, but the rows are still told, so they ask again (a site forgotten
                // left every other site's row read at that moment showing its letter until the list was next drawn).
                guard asked == self.generation else { waiting.forEach { $0() }; return }
                if let data, let image = NSImage(data: data) { self.cache.setObject(image, forKey: host as NSString, cost: Self.cost) }
                else { self.notOnDisk.insert(host) }
                waiting.forEach { $0() }
            }
        }
        return nil
    }
    /// Looked for on disk and not there: `icon(for:then:)` won't call back, so it's fetched straight away.
    func knownMissing(_ url: URL) -> Bool { notOnDisk.contains(Self.host(url)) }
    /// Rows waiting on a disk read, by host.
    private var readers: [String: [@MainActor () -> Void]] = [:]

    /// Moves on with each Clear History or Forget: an icon still being fetched then is let go, not kept (it was
    /// written back to disk after the clear, and the folder listed the site again).
    private var generation = 0
    /// Of the icons being fetched, those of sites forgotten since: let go as they arrive. (All of them were, and the other
    /// sites' tiles kept their letters.)
    private var letGo: Set<String> = []
    private var clears = 0
    /// Disk work in the order it was asked for: a write queued before a clear could otherwise land after it.
    nonisolated private static let disk = DispatchQueue(label: "ufolio.tile-icons.disk", qos: .utility)

    /// Fetches the site's icon if it isn't known (at most once a week for a site without one).
    /// `keep` false (a Private window): held in memory only, so the sites you visit there leave
    /// no icon, nor a mark, in the Tile Icons folder.
    func load(_ url: URL, keep: Bool = true, done: @escaping @MainActor () -> Void) {
        let host = Self.host(url)
        guard Self.fileSafe(host), cache.object(forKey: host as NSString) == nil else { return }
        // Not looked for on disk yet: that's done first, off the main thread (each favourite's PNG was read on it as the
        // start page opened), and fetched only if it isn't there.
        if !notOnDisk.contains(host) {
            _ = icon(for: url) { [weak self] in
                guard let self else { return }
                if self.cache.object(forKey: host as NSString) != nil { done(); return }
                // Either way it's asked again: not found, so fetched; or the read was reset (a site forgotten) and
                // nobody heard, the tile kept its letter.
                self.load(url, keep: keep, done: done)
            }
            return
        }
        // Already being fetched: told as well once it's in (a second tile for the site never heard, and kept its letter).
        guard loading.insert(host).inserted else { fetchers[host, default: []].append(done); return }
        let none = folder.appendingPathComponent("\(host).noicon")
        // A site with no icon is remembered: its mark was looked up on disk, on the main thread, for every tile of it on
        // every new tab. (One dated ahead of the clock, set back since, is old too, as Favicons has it.)
        if let date = noIcon[host] ?? ((try? FileManager.default.attributesOfItem(atPath: none.path))?[.modificationDate] as? Date),
           (0..<7 * 86_400).contains(Date().timeIntervalSince(date)) { noIcon[host] = date; loading.remove(host); return }
        noIcon[host] = nil
        let asked = clears
        Task { @MainActor in
            defer { loading.remove(host) }
            let (found, answered) = await fetch(host)
            let waiting = fetchers.removeValue(forKey: host) ?? []
            let forgotten = letGo.remove(host) != nil
            // Cleared meanwhile: not kept, but the tiles waiting are still told, so they ask again (they kept their letter).
            guard asked == clears, !forgotten else { waiting.forEach { $0() }; return }
            guard let image = found else {
                // Only a site that answered and has no icon is left alone for a week: offline,
                // or a site that's down, it's tried again next time.
                if answered, keep { FileManager.default.createFile(atPath: none.path, contents: nil); noIcon[host] = Date() }
                return
            }
            cache.setObject(image, forKey: host as NSString, cost: Self.cost)
            notOnDisk.remove(host)
            if keep, let drawn = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {   // kept for next launch, written off the main thread
                let file = folder.appendingPathComponent("\(host).png")
                Self.disk.async {
                    guard let png = NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:]) else { return }
                    do { try png.write(to: file, options: .atomic) }
                    catch { NSLog("Ufolio: a site icon couldn't be kept: \(error.localizedDescription)") }
                }
            }
            done()
            waiting.forEach { $0() }
            // Every tile of the site that's showing its letter (one that wasn't asking: its icon was looked for on disk
            // and wasn't there, so nothing told it, and it kept the letter until something else redrew it).
            NotificationCenter.default.post(name: Self.arrived, object: host)
        }
    }
    /// Posted with the host when a site's icon has been fetched.
    static let arrived = Notification.Name("ufolio.tile-icons.arrived")
    /// Sites found to have no icon, and when (their .noicon marks, read once).
    private var noIcon: [String: Date] = [:]
    /// Others asking for an icon already being fetched, by host.
    private var fetchers: [String: [@MainActor () -> Void]] = [:]

    /// Clear History: the icons kept for sites go too, so the folder doesn't list where you've been.
    func removeAll() {
        generation += 1
        clears += 1
        cache.removeAllObjects()
        notOnDisk = []
        noIcon = [:]
        let folder = self.folder
        Self.disk.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Forget a site: its icons (and its subdomains') go from memory and disk.
    func remove(site: String) {
        let site = site.lowercased()
        guard !site.isEmpty else { return }
        notOnDisk = notOnDisk.filter { $0 != site && !$0.hasSuffix("." + site) }
        noIcon = noIcon.filter { $0.key != site && !$0.key.hasSuffix("." + site) }
        // The cache can't be listed for the site's subdomains: it's emptied (the rest come back from disk).
        generation += 1
        letGo.formUnion(loading.filter { $0 == site || $0.hasSuffix("." + site) })
        cache.removeAllObjects()
        let folder = self.folder
        Self.disk.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files {
                let host = file.deletingPathExtension().lastPathComponent
                if host == site || host.hasSuffix("." + site) { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    /// Clear History for a time span: the icons of these hosts exactly (not their subdomains', which may still be in
    /// History), in one pass. Each host went through remove(site:), which listed the whole folder and emptied the cache
    /// once per host, and took the icons of subdomains still in History with it.
    func remove(hosts: Set<String>) {
        let hosts = Set(hosts.map { $0.lowercased() }.filter(Self.fileSafe))
        guard !hosts.isEmpty else { return }
        notOnDisk.subtract(hosts)
        noIcon = noIcon.filter { !hosts.contains($0.key) }
        generation += 1   // an icon still being fetched for one of them isn't kept
        letGo.formUnion(loading.intersection(hosts))
        for host in hosts { cache.removeObject(forKey: host as NSString) }
        let folder = self.folder
        Self.disk.async {
            for host in hosts {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(host).png"))
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(host).noicon"))
            }
        }
    }

    /// The largest icon the home page names (apple-touch-icon first), else /apple-touch-icon.png.
    /// `answered`: the home page came back with a page (not offline, nor a server error).
    private func fetch(_ host: String) async -> (NSImage?, answered: Bool) {
        guard let home = URL(string: "https://\(host)/") else { return (nil, false) }
        var candidates: [URL] = []
        var manifestURL: URL?
        var answered = false
        // Only the first 400 KB of the page is read (all that's searched): read whole, a page that never ended
        // filled memory until Ufolio closed.
        if let (data, response) = await Favicons.smallFile(home, limit: 400_000, session: session, start: true) {
            answered = ((response as? HTTPURLResponse)?.statusCode ?? 0) < 500
            // Decoding the page and searching it happens off the main thread.
            let base = response.url ?? home
            (candidates, manifestURL) = await Task.detached(priority: .utility) { () -> ([URL], URL?) in
                guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return ([], nil) }
                return (Self.iconLinks(in: html, base: base), Self.manifestLink(in: html, base: base))
            }.value
        }
        // The web app manifest: where most sites keep their official logo, at 192 or 512 pixels.
        if let manifest = manifestURL, let icons = await manifestIcons(manifest) { candidates.insert(contentsOf: icons.prefix(2), at: 0) }
        candidates.append(URL(string: "https://\(host)/apple-touch-icon.png")!)
        candidates.append(URL(string: "https://\(host)/favicon.ico")!)   // small: set on a tile of its own colour
        for candidate in candidates.prefix(7) {
            if let image = await download(candidate) { return (image, true) }
        }
        return (nil, answered)
    }

    // The page searches' patterns, compiled once (they were compiled again for every page and
    // every tag). Fixed patterns, so try! can't fail; NSRegularExpression is safe across threads.
    // A tag is read only so far ({0,4000}): a page of "<link <link <link…" that never closed one had each search run to
    // the end of the page from every "<link", and the search went on for minutes.
    nonisolated private static let manifestTag = try! NSRegularExpression(pattern: "<link\\b[^>]{0,4000}?rel\\s*=\\s*[\"']?manifest[^>]{0,4000}>", options: .caseInsensitive)
    nonisolated private static let quotedHref = try! NSRegularExpression(pattern: "\\bhref\\s*=\\s*[\"']([^\"']+)[\"']", options: .caseInsensitive)
    nonisolated private static let linkTag = try! NSRegularExpression(pattern: "<link\\b[^>]{0,4000}>", options: .caseInsensitive)
    nonisolated private static let imageMeta = try! NSRegularExpression(pattern: "<meta\\b[^>]{0,4000}?itemprop\\s*=\\s*[\"']?image[^>]{0,4000}>", options: .caseInsensitive)
    nonisolated private static let attributes: [String: NSRegularExpression] = Dictionary(uniqueKeysWithValues: ["rel", "href", "sizes", "content"].map { name in
        (name, try! NSRegularExpression(pattern: "\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", options: .caseInsensitive))
    })

    /// `<link rel="manifest" href=…>` in the page.
    nonisolated static func manifestLink(in html: String, base: URL) -> URL? {
        let tag = manifestTag, href = quotedHref
        guard let m = tag.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let r = Range(m.range, in: html) else { return nil }
        let link = String(html[r])
        guard let h = href.firstMatch(in: link, range: NSRange(link.startIndex..., in: link)),
              let hr = Range(h.range(at: 1), in: link),
              let url = URL(string: link[hr].replacingOccurrences(of: "&amp;", with: "&"), relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme ?? "") else { return nil }
        return url
    }

    /// A manifest's icons, biggest first: full-bleed ("maskable") ones before the rest, as they
    /// fill a tile the way an iPhone's do. SVGs left out.
    private func manifestIcons(_ manifest: URL) async -> [URL]? {
        guard let (data, response) = await Favicons.smallFile(manifest, limit: 500_000, session: session),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let base = response.url ?? manifest
        return await Task.detached(priority: .utility) { Self.manifestIcons(in: data, base: base) }.value
    }

    nonisolated static func manifestIcons(in data: Data, base: URL) -> [URL] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let icons = json["icons"] as? [[String: Any]] else { return [] }
        let found: [(url: URL, size: Int, maskable: Bool)] = icons.compactMap { icon in
            guard let src = icon["src"] as? String, let url = URL(string: src, relativeTo: base)?.absoluteURL,
                  ["http", "https"].contains(url.scheme ?? ""), !url.path.lowercased().hasSuffix(".svg") else { return nil }
            let size = (icon["sizes"] as? String)?.lowercased().split(separator: " ").compactMap { Int($0.split(separator: "x").first ?? "") }.max() ?? 0
            guard size >= 96 else { return nil }
            return (url, size, (icon["purpose"] as? String)?.contains("maskable") == true)
        }
        return found.sorted { $0.maskable != $1.maskable ? $0.maskable : $0.size > $1.size }.map(\.url)
    }

    /// `<link rel="apple-touch-icon" | "icon" sizes=…>` in the page, biggest first (SVGs left out).
    nonisolated static func iconLinks(in html: String, base: URL) -> [URL] {
        let tag = linkTag
        func attribute(_ name: String, _ text: String) -> String? {
            guard let re = attributes[name],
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
        if found.isEmpty, let m = imageMeta.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)), let r = Range(m.range, in: html),
           let content = attribute("content", String(html[r])), let url = URL(string: content, relativeTo: base)?.absoluteURL,
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),   // not a javascript: or file: "image"
           !url.path.lowercased().hasSuffix(".svg") {
            found.append((url, 128))
        }
        return found.sorted { $0.size > $1.size }.map(\.url)
    }

    /// Downloads one, and redraws it at 128×128 pixels (64 points at 2x), off the main thread.
    private func download(_ url: URL) async -> NSImage? {
        guard let (data, response) = await Favicons.smallFile(url, limit: 2_000_000, session: session),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        guard let drawn = await Task.detached(priority: .utility, operation: { Self.redraw(data) }).value else { return nil }
        return NSImage(cgImage: drawn, size: NSSize(width: 64, height: 64))
    }

    /// A square icon, at 128 × 128; nil for anything else (a banner). A big one fills the tile; a
    /// small one (a favicon) sits in the middle of a tile in a soft wash of its own colour, as
    /// iPhone home-screen icons do, rather than being blown up blurry.
    nonisolated private static func redraw(_ data: Data) -> CGImage? {
        // Decoded no larger than the tile, and not at all if it claims a vast size (a picture
        // built to use up memory).
        guard let source = Favicons.safeImage(data, side: 128),
              let rep = source.representations.max(by: { $0.pixelsWide < $1.pixelsWide }), rep.pixelsWide >= 32,
              abs(rep.pixelsWide - rep.pixelsHigh) <= rep.pixelsWide / 10 else { return nil }
        if rep.pixelsWide >= 96 { return Favicons.draw(source, side: 128) }
        return onTile(source, side: 128)
    }

    /// A small icon centred on a tile washed in its own colour.
    nonisolated private static func onTile(_ source: NSImage, side: Int) -> CGImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let wash = averageColour(source).map { $0.blended(withFraction: 0.82, of: .white) ?? .white } ?? .white
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        wash.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        let inner = CGFloat(side) * 0.56, inset = (CGFloat(side) - inner) / 2
        source.draw(in: NSRect(x: inset, y: inset, width: inner, height: inner), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    /// The icon's colour: the average of its solid pixels, nil when it has hardly any colour (grey).
    nonisolated private static func averageColour(_ source: NSImage) -> NSColor? {
        let side = 12
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        source.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for x in 0..<side { for y in 0..<side {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.6 else { continue }
            r += c.redComponent; g += c.greenComponent; b += c.blueComponent; n += 1
        } }
        guard n > 0 else { return nil }
        let colour = NSColor(deviceRed: r / n, green: g / n, blue: b / n, alpha: 1)
        return colour.saturationComponent > 0.15 ? colour : nil
    }
}
