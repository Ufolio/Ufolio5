import WebKit

/// The one place a web view's configuration is made. The ad blocker hooks in here (Task 5).
@MainActor
enum WebViewFactory {
    static func make(configuration: WKWebViewConfiguration? = nil) -> WKWebView {
        let config = configuration ?? WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = true
        config.allowsAirPlayForMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.customUserAgent = nil
        return webView
    }
}
