import WebKit

/// The one place a web view's configuration is made, and where the ad blocker and the
/// Settings that apply to every page (Advanced, Privacy) hook in.
@MainActor
enum WebViewFactory {
    static func make(configuration: WKWebViewConfiguration? = nil) -> WKWebView {
        let config = configuration ?? WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = true
        config.allowsAirPlayForMediaPlayback = true
        apply(config.preferences)
        ContentBlocker.shared.attach(config.userContentController)
        if #available(macOS 15.4, *) { if config.webExtensionController == nil { ExtensionEvents.attach(config) } }
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = Prefs.bool(Prefs.developerFeatures)
        let zoom = Prefs.double(Prefs.defaultZoom)
        if zoom > 0 { webView.pageZoom = zoom }
        return webView
    }

    /// Settings › Privacy & Security and Advanced, for a page's preferences (new and open pages).
    static func apply(_ preferences: WKPreferences) {
        preferences.isFraudulentWebsiteWarningEnabled = Prefs.bool(Prefs.fraudWarning)
        preferences.minimumFontSize = CGFloat(Prefs.double(Prefs.minimumFontSize))
        preferences.tabFocusesLinks = Prefs.bool(Prefs.tabHighlightsLinks)
        preferences.javaScriptCanOpenWindowsAutomatically = !Prefs.bool(Prefs.blockPopups)
    }

    /// Settings › Advanced › Style sheet: your own CSS file on every page.
    /// Read from the file once, and again only when you choose another or edit it.
    private static var sheetCache: (key: String, script: WKUserScript?)?

    static func userStyleSheet() -> WKUserScript? {
        let path = Prefs.string(Prefs.styleSheet)
        guard !path.isEmpty else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        if let sheetCache, sheetCache.key == key { return sheetCache.script }
        let script = makeStyleSheet(path)
        sheetCache = (key, script)
        return script
    }

    private static func makeStyleSheet(_ path: String) -> WKUserScript? {
        guard let css = try? String(contentsOfFile: path, encoding: .utf8),
              let json = try? JSONSerialization.data(withJSONObject: [css]),
              let literal = String(data: json, encoding: .utf8) else { return nil }
        let source = "(()=>{const s=document.createElement('style');s.textContent=\(literal)[0];(document.head||document.documentElement).appendChild(s)})()"
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }
}
