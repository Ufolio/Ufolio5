import ObjectiveC
import WebKit

/// The one place a web view's configuration is made, and where the ad blocker and the
/// Settings that apply to every page (Advanced, Privacy) hook in.
@MainActor
enum WebViewFactory {
    /// `store`: a private window's own website data, kept in memory and gone when it closes.
    static func make(configuration: WKWebViewConfiguration? = nil, store: WKWebsiteDataStore? = nil) -> WKWebView {
        let config = configuration ?? WKWebViewConfiguration()
        // A page opened by a private page already carries its opener's store.
        if let store, configuration == nil { config.websiteDataStore = store }
        let isPrivate = !config.websiteDataStore.isPersistent
        // Websites are told this is the Mac's current Safari (it is the same engine). Without it,
        // Google and others served their old basic pages, with grey 2000s-style buttons, and some
        // sites turned the browser away.
        config.applicationNameForUserAgent = "Version/\(safariVersion) Safari/605.1.15"
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        // Pages get the Mac's own fonts, not ones you installed, as in Safari: installed fonts are a
        // fingerprint, and handing them to each new page process froze the window as tabs opened.
        let noUserFonts = NSSelectorFromString("_setShouldAllowUserInstalledFonts:")
        if let method = class_getInstanceMethod(type(of: config.preferences), noUserFonts) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(method_getImplementation(method), to: Setter.self)(config.preferences, noUserFonts, false)
        }
        config.preferences.isElementFullscreenEnabled = true
        config.allowsAirPlayForMediaPlayback = true
        apply(config.preferences)
        ContentBlocker.shared.attach(config.userContentController)
        // Extensions stay out of Private Browsing (as in Safari) and, for now, run in Personal only.
        if #available(macOS 15.4, *), !isPrivate, store == nil { if config.webExtensionController == nil { ExtensionEvents.attach(config) } }
        let webView = BrowserWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = Prefs.bool(Prefs.developerFeatures)
        let zoom = Prefs.double(Prefs.defaultZoom)
        if zoom > 0 { webView.pageZoom = zoom }
        return webView
    }

    /// The Safari on this Mac ("26.1"), read once, so the browser keeps up as macOS updates.
    private static let safariVersion: String = {
        let info = NSDictionary(contentsOfFile: "/Applications/Safari.app/Contents/Info.plist")
        let parts = (info?["CFBundleShortVersionString"] as? String ?? "").split(separator: ".").prefix(2)
        return parts.count == 2 ? parts.joined(separator: ".") : "26.1"
    }()

    /// Settings › Privacy & Security and Advanced, for a page's preferences (new and open pages).
    static func apply(_ preferences: WKPreferences) {
        preferences.isFraudulentWebsiteWarningEnabled = Prefs.bool(Prefs.fraudWarning)
        preferences.minimumFontSize = CGFloat(Prefs.double(Prefs.minimumFontSize))
        preferences.tabFocusesLinks = Prefs.bool(Prefs.tabHighlightsLinks)
        preferences.javaScriptCanOpenWindowsAutomatically = !Prefs.bool(Prefs.blockPopups)
        // The Performance mode's page settings.
        let mode = PerformanceMode.current
        WebKitExtras.setFeature("PreferPageRenderingUpdatesNear60FPSEnabled", !mode.fullFrameRate, in: preferences)
        WebKitExtras.setFeature("DNSPrefetchingEnabled", mode.prefetches, in: preferences)
        WebKitExtras.setFeature("LinkPrefetchEnabled", mode.prefetches, in: preferences)
        WebKitExtras.setFeature("ForceWebGLUsesLowPower", mode.savesEnergy, in: preferences)
        WebKitExtras.setFeature("HiddenPageDOMTimerThrottlingAutoIncreases", mode.savesEnergy, in: preferences)
    }
}
