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
}
