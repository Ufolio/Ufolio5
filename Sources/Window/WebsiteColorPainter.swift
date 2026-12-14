import WebKit

/// Settings › Appearance › Show website colour in toolbar, as Safari 26 does it. With tabs along
/// the top the page already runs under the toolbar's glass; the strip under the glass (above the
/// page's first line, and where it bounces) is the page's "under page" colour. Giving it the
/// site's theme colour puts that colour in the toolbar, tab bar and Favourites bar, and macOS
/// turns the toolbar's icons and text light or dark to stay readable on it. No views are added
/// and nothing runs while you scroll: WebKit draws it.
@MainActor
enum WebsiteColorPainter {
    static func paint(_ webView: WKWebView) {
        let wanted: NSColor? = Prefs.bool(Prefs.showWebsiteColor) ? webView.themeColor.flatMap(solid) : nil
        // nil puts back WebKit's own (the page's background).
        if wanted != nil || painted.contains(ObjectIdentifier(webView)) {
            webView.underPageBackgroundColor = wanted
            if wanted == nil { painted.remove(ObjectIdentifier(webView)) } else { painted.insert(ObjectIdentifier(webView)) }
        }
    }

    /// Web views given a colour (so one is only reset when it was changed).
    private static var painted = Set<ObjectIdentifier>()

    /// A tab's web view has gone: its entry goes too.
    static func forget(_ webView: WKWebView) { painted.remove(ObjectIdentifier(webView)) }

    /// A theme colour that's mostly see-through says nothing about the site.
    private static func solid(_ color: NSColor) -> NSColor? {
        guard let c = color.usingColorSpace(.sRGB), c.alphaComponent >= 0.5 else { return nil }
        return c.withAlphaComponent(1)
    }
}
