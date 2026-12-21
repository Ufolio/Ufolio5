import ObjectiveC
import WebKit

/// The one place a web view's configuration is made, and where the ad blocker and the
/// Settings that apply to every page (Advanced, Privacy) hook in.
@MainActor
enum WebViewFactory {
    /// `store`: a private window's own website data, kept in memory and gone when it closes.
    /// `extensions` false: a page never shown (the cache warmer's) runs no extension scripts.
    static func make(configuration: WKWebViewConfiguration? = nil, store: WKWebsiteDataStore? = nil, extensions: Bool = true) -> WKWebView {
        let config = configuration ?? WKWebViewConfiguration()
        if configuration == nil { PagePool.join(config) }   // a page's own comes with its opener's
        // A page opened by a private page already carries its opener's store.
        if let store, configuration == nil { config.websiteDataStore = store }
        let isPrivate = !config.websiteDataStore.isPersistent
        // Websites are told this is the Mac's current Safari (it is the same engine). Without it,
        // Google and others served their old basic pages, with grey 2000s-style buttons, and some
        // sites turned the browser away.
        config.applicationNameForUserAgent = "Version/\(safariVersion) Safari/605.1.15"
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        // Pages get the Mac's own fonts, not ones you've installed, as in Safari. Handing every new page
        // process your installed fonts held the window up about 33 ms each time (Project Butter's profile),
        // and the list of them is a fingerprint sites can read.
        setPrivate("_setShouldAllowUserInstalledFonts:", false, on: config.preferences)
        // Text in a page's own layers (fixed headers, anything animated) is smoothed like the rest
        // of the page: WebKit leaves it off by default, and it looked thin and grey beside it.
        if TestHooks.value("UFOLIO_SCROLL_VARIANT") != "nosubpixel" {   // scripts/measure-scroll.sh
            setPrivate("_setSubpixelAntialiasedLayerTextEnabled:", true, on: config.preferences)
        }
        // Back and Forward instant: the page you've just left is kept whole in memory (WebKit's back-forward cache), so
        // going back shows it at once, scrolled where you were, rather than loading it again.
        setPrivate("_setUsesPageCache:", true, on: config.preferences)
        config.preferences.isElementFullscreenEnabled = true
        config.allowsAirPlayForMediaPlayback = true
        // Videos wait for a click (Settings › Force Field, or one site's own choice) is Force Field's page script,
        // set as each site loads (SiteAutoplay): built into the tab here, it couldn't be turned off for one site.
        config.mediaTypesRequiringUserActionForPlayback = []
        apply(config.preferences)
        ContentBlocker.shared.attach(config.userContentController, privately: isPrivate)
        LocationBridge.shared.attach(config.userContentController)   // pages may ask for your location
        FeedAdCounter.shared.attach(config.userContentController)   // Facebook's and X's feed ads, counted as they're hidden
        LinkWarmupHandler.shared.attach(config.userContentController)   // links' sites connected ahead of a click
        if TestHooks.value("UFOLIO_SCROLL_VARIANT") != "nosmooth" {   // scripts/measure-scroll.sh
            TextSmoothing.attach(config.userContentController)   // text keeps the Mac's own smoothing
        }
        // Extensions stay out of Private Browsing (as in Safari) and, for now, run in Personal only.
        if #available(macOS 15.4, *), extensions, !isPrivate, store == nil { if config.webExtensionController == nil { ExtensionEvents.attach(config) } }
        let webView = BrowserWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = Prefs.bool(Prefs.developerFeatures)
        let zoom = Prefs.double(Prefs.defaultZoom)
        if zoom > 0 { webView.pageZoom = zoom }
        SpellingSettings.adopt(webView)   // Settings › Advanced › Spelling
        return webView
    }

    /// The Safari on this Mac ("26.1"), read once, so the browser keeps up as macOS updates.
    private static let safariVersion: String = {
        let info = NSDictionary(contentsOfFile: "/Applications/Safari.app/Contents/Info.plist")
        let parts = (info?["CFBundleShortVersionString"] as? String ?? "").split(separator: ".").prefix(2)
        return parts.count == 2 ? parts.joined(separator: ".") : "26.1"
    }()

    /// One of WKPreferences' own switches that isn't public, if this WebKit has it.
    private static func setPrivate(_ name: String, _ on: Bool, on preferences: WKPreferences) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: preferences), selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(preferences, selector, on)
    }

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
        // Pages a site itself marks as your likely next step (speculation rules) fetched ahead, as in Chrome.
        WebKitExtras.setFeature("SpeculationRulesPrefetchEnabled", mode.prefetches, in: preferences)
        WebKitExtras.setFeature("ForceWebGLUsesLowPower", mode.savesEnergy, in: preferences)
        WebKitExtras.setFeature("HiddenPageDOMTimerThrottlingAutoIncreases", mode.savesEnergy, in: preferences)
    }
}
