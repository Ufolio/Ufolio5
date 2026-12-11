import WebKit

/// The one place a web view's configuration is made, and where the ad blocker hooks in.
@MainActor
enum WebViewFactory {
    static func make(configuration: WKWebViewConfiguration? = nil) -> WKWebView {
        let config = configuration ?? WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = true
        config.allowsAirPlayForMediaPlayback = true
        ContentBlocker.shared.attach(config.userContentController)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.customUserAgent = nil
        return webView
    }
}
