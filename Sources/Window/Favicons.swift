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
        return host
    }

    func icon(for url: URL?) -> NSImage? { Self.key(url).flatMap { cache.object(forKey: $0 as NSString) } }

    /// After a page loads: its icon, if this site's isn't known yet. `done` runs when one arrives.
    func load(from webView: WKWebView, done: @escaping @MainActor () -> Void) {
        guard let pageURL = webView.url, let key = Self.key(pageURL), cache.object(forKey: key as NSString) == nil,
              (missing[key].map { Date().timeIntervalSince($0) > 300 } ?? true), loading.insert(key).inserted else { return }
        // The page's own icon (the one nearest 32 pixels), else the site's /favicon.ico.
        let script = """
        // Only icons meant for now (sites give separate light and dark icons with media queries).
        const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')]
            .filter(l => !l.media || matchMedia(l.media).matches);
        const size = l => { const m = (l.sizes && l.sizes.value || '').match(/(\\d+)x/); return m ? +m[1] : (l.rel.includes('apple') ? 180 : 16); };
        const svg = l => (l.type || '').includes('svg') || /\\.svg(\\?|$)/.test(l.href);
        links.sort((a, b) => Math.abs(size(a) - 32) - Math.abs(size(b) - 32));
        const best = links.find(l => !svg(l)) || links[0];
        return best ? best.href : null;
        """
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                let href = (try? result.get()) as? String
                let fallback = URL(string: "/favicon.ico", relativeTo: pageURL)?.absoluteURL
                // An icon written into the page itself (data:image/png;base64,…): read as it is. It used to be
                // dropped, leaving such sites with no icon at all.
                if let href, href.hasPrefix("data:image/"), !href.hasPrefix("data:image/svg"), href.count < 400_000,
                   let url = URL(string: href), let data = try? Data(contentsOf: url), let image = NSImage(data: data) {
                    self.loading.remove(key); self.cache.setObject(image, forKey: key as NSString); done(); return
                }
                guard let target = href.flatMap(URL.init(string:)) ?? fallback,
                      ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { self.loading.remove(key); return }
                Task { @MainActor in
                    let image = await self.fetch(target)
                    self.loading.remove(key)
                    if let image { self.cache.setObject(image, forKey: key as NSString); done() } else {
                        // Old misses go (they're retried after 5 minutes anyway): the list grew by every site without an icon.
                        if self.missing.count > 500 { self.missing = self.missing.filter { Date().timeIntervalSince($0.value) < 300 } }
                        self.missing[key] = Date()
                    }
                }
            }
        }
    }

    /// Downloads and shrinks it to 32×32 pixels (16 points at 2x), so hundreds of tabs cost almost
    /// nothing. Decoding and shrinking happen off the main thread.
    private func fetch(_ url: URL) async -> NSImage? {
        guard let (data, response) = try? await session.data(from: url), data.count < 1_000_000,
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        guard let small = await Task.detached(priority: .utility, operation: { Self.shrink(data, side: 32) }).value else { return nil }
        return NSImage(cgImage: small, size: NSSize(width: 16, height: 16))
    }

    /// The picture drawn into `side` × `side` pixels, or nil if it isn't one.
    nonisolated static func shrink(_ data: Data, side: Int) -> CGImage? {
        guard let source = NSImage(data: data), source.isValid else { return nil }
        return draw(source, side: side)
    }

    /// Draws a picture into `side` × `side` pixels. Safe off the main thread (its own context).
    nonisolated static func draw(_ source: NSImage, side: Int) -> CGImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
