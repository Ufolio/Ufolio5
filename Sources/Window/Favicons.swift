import AppKit
import WebKit

/// Site icons for tabs: one small picture per site, kept in memory only (a few KB each, at most
/// 300 sites), fetched without cookies so a site can't use its icon to follow you.
@MainActor
final class Favicons {
    static let shared = Favicons()

    private let cache = NSCache<NSString, NSImage>()
    /// Sites with no icon, and when that was found: asked again after a few minutes (one failed
    /// while offline, or on an error page, left the site without its icon until Ufolio quit).
    private var missing: [String: Date] = [:]
    private var loading: Set<String> = []
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 8
        return URLSession(configuration: config)
    }()

    private init() { cache.countLimit = 300 }

    /// The placeholder: a plain globe, as Safari shows for a site without an icon.
    static let placeholder: NSImage = {
        let image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))!
        image.isTemplate = true
        return image
    }()

    private static func key(_ url: URL?) -> String? {
        guard let host = url?.host?.lowercased(), ["http", "https"].contains(url?.scheme?.lowercased() ?? "") else { return nil }
        // With its port, if it has one: localhost:3000 and localhost:8080 are two sites, and shared whichever icon came first.
        return url?.port.map { "\(host):\($0)" } ?? host
    }

    func icon(for url: URL?) -> NSImage? { Self.key(url).flatMap { cache.object(forKey: $0 as NSString) } }

    /// After a page loads: its icon, if this site's isn't known yet. `done` runs when one arrives.
    func load(from webView: WKWebView, done: @escaping @MainActor () -> Void) {
        // A miss "from the future" (the clock set back since) is old too: it kept the site without its icon until the
        // clock caught up.
        guard let pageURL = webView.url, let key = Self.key(pageURL), cache.object(forKey: key as NSString) == nil,
              (missing[key].map { !(0...300).contains(Date().timeIntervalSince($0)) } ?? true) else { return }
        // Already being fetched (two tabs of one site loading together): told as well once it's in (the second tab
        // kept the globe).
        guard loading.insert(key).inserted else { waiting[key, default: []].append(done); return }
        // The page's own icon (the one nearest 32 pixels), else the site's /favicon.ico.
        let script = """
        // Only icons meant for now (sites give separate light and dark icons with media queries).
        const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')]
            .filter(l => !l.media || matchMedia(l.media).matches);
        const size = l => { const m = (l.sizes && l.sizes.value || '').match(/(\\d+)x/); return m ? +m[1] : (l.rel.includes('apple') ? 180 : 16); };
        const svg = l => (l.type || '').includes('svg') || /\\.svg(\\?|$)/.test(l.href);
        links.sort((a, b) => Math.abs(size(a) - 32) - Math.abs(size(b) - 32));
        const best = links.find(l => !svg(l)) || links[0];
        // Nothing longer than an icon written into the page can be: a page's tens of megabytes of "address" came
        // across whole and were read on the main thread, holding up every window at each of its page loads.
        return best && best.href.length < 400000 ? best.href : null;
        """
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient) { [weak self, weak webView] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The icon the page named only while the tab is still on the site it was asked for: one that had moved
                // on to another site by the time the script ran answered with that site's icon, kept as this one's (in
                // every tab of it, a bank's tabs wearing another site's icon). Its /favicon.ico is asked for instead.
                let sameSite = webView.flatMap { Self.key($0.url) } == key
                let href = sameSite ? (try? result.get()) as? String : nil
                let fallback = URL(string: "/favicon.ico", relativeTo: pageURL)?.absoluteURL
                // An icon written into the page itself (data:image/png;base64,…): read as it is. It used to be
                // dropped, leaving such sites with no icon at all.
                // Decoded and shrunk off the main thread, as fetched ones are: a large one held up the window.
                if let href, href.hasPrefix("data:image/"), !href.hasPrefix("data:image/svg"), href.count < 400_000,
                   let url = URL(string: href) {
                    Task { @MainActor in
                        let small = await Task.detached(priority: .utility) { () -> CGImage? in
                            guard let data = try? Data(contentsOf: url) else { return nil }
                            return Self.shrink(data, side: 32)
                        }.value
                        let others = self.finished(key)
                        // One that can't be read is left alone for a while, as a fetched one is (it was tried again
                        // on every page of the site).
                        guard let small else { self.missing[key] = Date(); return }
                        self.cache.setObject(NSImage(cgImage: small, size: NSSize(width: 16, height: 16)), forKey: key as NSString)
                        done()
                        others.forEach { $0() }
                    }
                    return
                }
                // Only a web address is fetched; anything else (a blob:, an SVG written into the page) falls back to
                // /favicon.ico (it was given up on, and the site had no icon).
                let web = { (url: URL) in ["http", "https"].contains(url.scheme?.lowercased() ?? "") }
                guard let target = href.flatMap(URL.init(string:)).flatMap({ web($0) ? $0 : nil }) ?? fallback,
                      web(target) else { _ = self.finished(key); return }
                Task { @MainActor in
                    let image = await self.fetch(target)
                    let others = self.finished(key)
                    if let image { self.cache.setObject(image, forKey: key as NSString); done(); others.forEach { $0() } } else {
                        // Old misses go (they're retried after 5 minutes anyway): the list grew by every site without an icon.
                        if self.missing.count > 500 { self.missing = self.missing.filter { Date().timeIntervalSince($0.value) < 300 } }
                        self.missing[key] = Date()
                    }
                }
            }
        }
    }

    /// Others waiting on a site's icon already being fetched, by site.
    private var waiting: [String: [@MainActor () -> Void]] = [:]

    /// The site's fetch is over: whoever else was waiting on it.
    private func finished(_ key: String) -> [@MainActor () -> Void] {
        loading.remove(key)
        return waiting.removeValue(forKey: key) ?? []
    }

    /// Downloads and shrinks it to 32×32 pixels (16 points at 2x), so hundreds of tabs cost almost
    /// nothing. Decoding and shrinking happen off the main thread.
    private func fetch(_ url: URL) async -> NSImage? {
        guard let (data, response) = await Self.smallFile(url, limit: 1_000_000, session: session),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        guard let small = await Task.detached(priority: .utility, operation: { Self.shrink(data, side: 32) }).value else { return nil }
        return NSImage(cgImage: small, size: NSSize(width: 16, height: 16))
    }

    /// A small file from the web, read as it arrives: nil once it passes `limit` bytes, or with `start`, only its
    /// first `limit` bytes. It used to be read whole before it was measured, and an icon a page names can be anything:
    /// one that never stopped coming filled memory until Ufolio closed, every tab with it.
    nonisolated static func smallFile(_ url: URL, limit: Int, session: URLSession, start: Bool = false) async -> (Data, URLResponse)? {
        guard let (bytes, response) = try? await session.bytes(from: url) else { return nil }
        defer { bytes.task.cancel() }
        if !start, response.expectedContentLength > Int64(limit) { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < limit else {
                    if start { break }
                    return nil
                }
                data.append(byte)
            }
        } catch { return nil }
        return (data, response)
    }

    /// The picture drawn into `side` × `side` pixels, or nil if it isn't one.
    nonisolated static func shrink(_ data: Data, side: Int) -> CGImage? {
        guard let source = safeImage(data, side: side) else { return nil }
        return draw(source, side: side, whole: true)
    }

    /// The most pixels a site's picture may claim before it's decoded: a small file can claim
    /// enormous ones, and decoding it whole would take gigabytes of memory.
    nonisolated static let maxPixels = 4096 * 4096

    /// The picture in `data`, decoded no larger than `side` × `side` pixels (or as it is, if
    /// smaller), nil if it isn't one or it claims too many pixels. One that ImageIO can't read (a
    /// vector picture) is opened as before: it's drawn at the size asked for, not decoded whole.
    nonisolated static func safeImage(_ data: Data, side: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetType(source) != nil,
              CGImageSourceGetCount(source) > 0 else {
            guard let image = NSImage(data: data), image.isValid else { return nil }
            return image
        }
        // An .ico holds several sizes: the smallest at least `side` across, else the largest.
        var pick: (index: Int, width: Int, height: Int)?
        for index in 0..<min(CGImageSourceGetCount(source), 16) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, w * h <= maxPixels else { continue }
            if let p = pick {
                let better = p.width < side ? w > p.width : (w >= side && w < p.width)
                if better { pick = (index, w, h) }
            } else { pick = (index, w, h) }
        }
        guard let pick else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(max(pick.width, pick.height), side)]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, pick.index, options as CFDictionary) else { return nil }
        // One representation at the size decoded, so callers that judge a picture by its pixels still can.
        let rep = NSBitmapImageRep(cgImage: image)
        let result = NSImage(size: NSSize(width: image.width, height: image.height))
        result.addRepresentation(rep)
        return result
    }

    /// Draws a picture into `side` × `side` pixels. Safe off the main thread (its own context).
    /// `whole`: one that isn't square keeps its shape, in the middle (a wide icon was squashed into the square).
    nonisolated static func draw(_ source: NSImage, side: Int, whole: Bool = false) -> CGImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        var place = NSRect(x: 0, y: 0, width: side, height: side)
        let longest = max(source.size.width, source.size.height)
        if whole, longest > 0 {
            let w = place.width * source.size.width / longest, h = place.height * source.size.height / longest
            place = NSRect(x: (place.width - w) / 2, y: (place.height - h) / 2, width: w, height: h)
        }
        source.draw(in: place, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
