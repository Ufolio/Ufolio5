import WebKit

/// Settings › Appearance › Show website colour (on unless you turn it off), as Safari 26 does it: the window's frost
/// takes on the colour of the site you're on. The frost stays frost (it still blurs what's behind the window); a
/// see-through layer of the site's colour lies over it (WindowFrost.siteColor), and the toolbar's icons and text turn
/// light or dark to stay readable on it. Pages keep their own light or dark look.
///
/// The colour is the site's own theme colour where it names one; else the colour along the top of the page, where the
/// top is mostly one plain colour (a header bar, or the page's background), looking past a logo or an icon in it. A top
/// that's a picture or several colours gives none, and the frost stays as it is.
@MainActor
enum WebsiteColor {
    /// The colour for the window while this page is in front, or nil for the plain frost.
    static func color(of webView: WKWebView) -> NSColor? {
        guard Prefs.bool(Prefs.showWebsiteColor), !PageError.isShowing(webView) else { return nil }
        if let theme = webView.themeColor.flatMap(solid) { return theme }
        // Kept per site, not per address: the next page on the same site keeps the colour while it loads.
        guard let found = sampled[ObjectIdentifier(webView)], found.host == webView.url?.host else { return nil }
        return found.color
    }

    /// For a tab coming to the front: reads its colour now if it hasn't been read for the site it's on (tabs loaded
    /// behind aren't read as they load; only the one you look at). Calls `done` if it changed.
    static func ensureSampled(_ webView: WKWebView, done: @escaping () -> Void) {
        guard !webView.isLoading, webView.themeColor.flatMap(solid) == nil else { return }
        if let found = sampled[ObjectIdentifier(webView)], found.host == webView.url?.host { return }
        sample(webView, done: done)
    }

    /// Reads the colour along the top of a page that has just loaded (only needed without a theme colour), then calls
    /// `done` if it changed.
    static func sample(_ webView: WKWebView, done: @escaping () -> Void) {
        let id = ObjectIdentifier(webView)
        guard Prefs.bool(Prefs.showWebsiteColor), webView.themeColor.flatMap(solid) == nil,
              let url = webView.url, ["http", "https"].contains(url.scheme ?? ""), !PageError.isShowing(webView) else {
            if sampled.removeValue(forKey: id) != nil { done() }
            return
        }
        reading[id, default: 0] += 1
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak webView] result in
            MainActor.assumeIsolated {
                // The tab closed or slept meanwhile (forget has run): nothing is kept for a page that's gone. Its entry
                // stayed for good, ready for the next web view made at the same address. And the same page still: a new
                // web view made at the old one's address took its colour.
                guard let webView, ObjectIdentifier(webView) == id, webView.url?.host == url.host, let count = reading[id] else { return }
                reading[id] = count > 1 ? count - 1 : nil
                let answer = try? result.get() as? String
                // Scrolled down (back to a page, or a tab woken): the top isn't in view, so what was read stays.
                if answer == "keep" { return }
                let color = answer.flatMap(parse)
                let before = sampled[id]
                // "No colour" is kept too, so a site with none isn't read again each time its tab comes to the front.
                sampled[id] = (url.host, color)
                if before?.color != color || before?.host != url.host { done() }
            }
        }
    }

    /// A tab's web view has gone: its colour goes too.
    static func forget(_ webView: WKWebView) {
        sampled.removeValue(forKey: ObjectIdentifier(webView))
        reading.removeValue(forKey: ObjectIdentifier(webView))
    }

    /// Reads under way, by page: an answer for a page forgotten since is dropped.
    private static var reading: [ObjectIdentifier: Int] = [:]

    /// The colour last read along the top of each page, and the site it was read on.
    private static var sampled: [ObjectIdentifier: (host: String?, color: NSColor?)] = [:]

    /// Seven points along the top edge: each one's colour is the first solid background up from the element there, or the
    /// page's own. The colour most of them agree on is the site's. A logo, an avatar or an icon sprite counts as what's
    /// behind it, and a big picture gives none (with three points that all had to agree, a header's logo or avatar
    /// gave none, so Amazon and most big sites kept the plain frost).
    private static let script = """
    (() => {
      if (scrollY > 0) return 'keep';
      // Any CSS colour (oklch(), lab(), display-p3 too) as the browser draws it in sRGB: "r,g,b", or null if it's
      // see-through.
      const ctx = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
      const solid = c => {
        if (!c || c === 'transparent') return null;
        ctx.clearRect(0, 0, 1, 1); ctx.fillStyle = '#000'; ctx.fillStyle = c; ctx.fillRect(0, 0, 1, 1);
        const d = ctx.getImageData(0, 0, 1, 1).data;
        return d[3] >= 230 ? d[0] + ',' + d[1] + ',' + d[2] : null;
      };
      // No background of its own: the browser's, white, or dark for a page drawn in dark (then none is guessed).
      const page = () => {
        const own = solid(getComputedStyle(document.documentElement).backgroundColor)
          || (document.body && solid(getComputedStyle(document.body).backgroundColor));
        if (own) return own;
        const scheme = getComputedStyle(document.documentElement).colorScheme || '';
        const dark = scheme.includes('dark') && (!scheme.includes('light') || matchMedia('(prefers-color-scheme: dark)').matches);
        return dark ? null : '255,255,255';
      };
      const w = innerWidth;
      const small = el => { const r = el.getBoundingClientRect(); return r.width < w / 3 && r.height < 160; };
      const at = x => {
        let el = document.elementFromPoint(x, 1);
        const pic = el && el.closest('img,video,canvas,iframe,svg,picture');
        if (pic) { if (!small(pic)) return null; el = pic.parentElement; }
        for (; el; el = el.parentElement) {
          const s = getComputedStyle(el), c = solid(s.backgroundColor), drawn = s.backgroundImage && s.backgroundImage !== 'none';
          if (drawn && !small(el)) return null;
          if (c && !drawn) return c;
        }
        return page();
      };
      const seen = [0.05, 0.2, 0.35, 0.5, 0.65, 0.8, 0.95].map(f => at(w * f)), count = {};
      seen.forEach(c => { if (c) count[c] = (count[c] || 0) + 1; });
      const best = Object.keys(count).sort((a, b) => count[b] - count[a])[0];
      return best && count[best] >= 4 ? best : null;
    })()
    """

    /// "12,34,56", as the script gives it (sRGB, 0–255).
    private static func parse(_ css: String) -> NSColor? {
        let parts = css.split { !"0123456789.".contains($0) }.compactMap { Double($0) }
        guard parts.count >= 3 else { return nil }
        return NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
    }

    /// A theme colour that's mostly see-through says nothing about the site.
    private static func solid(_ color: NSColor) -> NSColor? {
        guard let c = color.usingColorSpace(.sRGB), c.alphaComponent >= 0.5 else { return nil }
        return c.withAlphaComponent(1)
    }

    /// How much of the site's colour lies over the frost: half, so it still reads as the site's and the desktop shows
    /// through it. (At 0.85 it was all but a solid wall of colour.)
    static let strength: CGFloat = 0.5

    /// Whether this colour wants a dark window (so the toolbar's icons and text go light). The site's colour alone
    /// decides: the frost under it turns dark or light with the window, so the two always match. (Reckoned over the
    /// frost as it was, a dark site in light mode came out mid-grey, with black text on it.)
    static func isDark(_ color: NSColor) -> Bool {
        guard let c = color.usingColorSpace(.sRGB) else { return false }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let seen = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        return seen < 0.18   // about mid-grey to the eye
    }
}
