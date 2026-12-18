import WebKit

/// Watches a WebKit property that has no Swift key path (`_isPlayingAudio`); nil if this macOS
/// hasn't got it.
final class KeyWatcher: NSObject {
    private weak var object: NSObject?
    private let key: String
    private let onChange: () -> Void

    init?(_ object: NSObject, key: String, onChange: @escaping () -> Void) {
        guard object.responds(to: NSSelectorFromString(key)) else { return nil }
        self.object = object
        self.key = key
        self.onChange = onChange
        super.init()
        object.addObserver(self, forKeyPath: key, options: [], context: nil)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        onChange()
    }

    deinit { object?.removeObserver(self, forKeyPath: key) }
}

/// Small WebKit switches that Safari uses but that aren't in the public API. Every call
/// checks the method exists first, so if a future macOS removes one, the feature simply
/// stops working instead of crashing.
enum WebKitExtras {
    private static func bool(_ webView: WKWebView, _ name: String) -> Bool {
        let selector = NSSelectorFromString(name)
        guard webView.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(webView.method(for: selector), to: Getter.self)(webView, selector)
    }

    /// Compact Mode: the page stays where it is, under the toolbar, instead of WebKit moving it
    /// down whenever the toolbar comes back (as Safari's page does in full screen).
    static func keepPageUnderToolbar(_ webView: WKWebView, _ keep: Bool) {
        let automatic = NSSelectorFromString("_setAutomaticallyAdjustsContentInsets:")
        let top = NSSelectorFromString("_setTopContentInset:")
        guard webView.responds(to: automatic), webView.responds(to: top) else { return }
        typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
        typealias SetFloat = @convention(c) (AnyObject, Selector, CGFloat) -> Void
        unsafeBitCast(webView.method(for: automatic), to: SetBool.self)(webView, automatic, !keep)
        if keep { unsafeBitCast(webView.method(for: top), to: SetFloat.self)(webView, top, 0) }
    }

    private static func call(_ webView: WKWebView, _ name: String) {
        let selector = NSSelectorFromString(name)
        guard webView.responds(to: selector) else { return }
        typealias Action = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(webView.method(for: selector), to: Action.self)(webView, selector)
    }

    static func isPlayingAudio(_ webView: WKWebView) -> Bool { bool(webView, "_isPlayingAudio") }

    /// Mutes or unmutes everything the page plays.
    static func setMuted(_ muted: Bool, _ webView: WKWebView) {
        let selector = NSSelectorFromString("_setPageMuted:")
        guard webView.responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(webView.method(for: selector), to: Setter.self)(webView, selector, muted ? 1 : 0)  // 1 = audio muted
    }

    static func canPictureInPicture(_ webView: WKWebView) -> Bool { bool(webView, "_canTogglePictureInPicture") }
    static func togglePictureInPicture(_ webView: WKWebView) { call(webView, "_togglePictureInPicture") }
    static func isPictureInPictureActive(_ webView: WKWebView) -> Bool { bool(webView, "_isPictureInPictureActive") }
    /// Ends the page straight away (what Safari does when a tab closes): its memory and web
    /// process are given back even if something still holds on to the web view.
    static func close(_ webView: WKWebView) { call(webView, "_close") }


    /// Light Sleep: the page gives back the memory it can rebuild (caches, decoded images) and
    /// carries on as it was. WebKit's own call for this, guarded like the others.
    static func releaseMemory(_ webView: WKWebView) {
        let suspend = NSSelectorFromString("_processWillSuspendForTesting:")
        let resume = NSSelectorFromString("_processDidResumeForTesting")
        guard webView.responds(to: suspend), webView.responds(to: resume) else { return }
        typealias WithBlock = @convention(c) (AnyObject, Selector, Any) -> Void
        // Held strongly until it's done: other tabs can share this page's process, so if the tab
        // closed in between, skipping the resume would leave them paused.
        let done: @convention(block) () -> Void = { call(webView, "_processDidResumeForTesting") }
        unsafeBitCast(webView.method(for: suspend), to: WithBlock.self)(webView, suspend, done)
    }

    /// One of WebKit's own feature switches (the ones Safari's Develop menu shows), if it has it.
    static func setFeature(_ key: String, _ enabled: Bool, in preferences: WKPreferences) {
        let selector = NSSelectorFromString("_setEnabled:forFeature:")
        guard let feature = features[key], preferences.responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        unsafeBitCast(preferences.method(for: selector), to: Setter.self)(preferences, selector, enabled, feature)
    }

    private static let features: [String: NSObject] = {
        let selector = NSSelectorFromString("_features")
        guard WKPreferences.responds(to: selector),
              let list = WKPreferences.perform(selector)?.takeUnretainedValue() as? [NSObject] else { return [:] }
        var byKey: [String: NSObject] = [:]
        for feature in list where feature.responds(to: NSSelectorFromString("key")) {
            if let key = feature.value(forKey: "key") as? String { byKey[key] = feature }
        }
        return byKey
    }()

    /// The page's web process (0 if it hasn't one yet).
    static func processID(_ webView: WKWebView) -> pid_t {
        let selector = NSSelectorFromString("_webProcessIdentifier")
        guard webView.responds(to: selector) else { return 0 }
        typealias Getter = @convention(c) (AnyObject, Selector) -> pid_t
        return unsafeBitCast(webView.method(for: selector), to: Getter.self)(webView, selector)
    }
}

extension WKSecurityOrigin {
    /// The origin as an address ("https://example.com:8443"), or nil for one that has none: a sandboxed page or frame
    /// (CSP sandbox, <iframe sandbox>) has an opaque origin with an empty scheme, and putting that in URLComponents
    /// stopped Ufolio with a fatal error, so any page could close it by asking for your location or camera.
    var address: URL? {
        guard let first = self.protocol.unicodeScalars.first, CharacterSet.letters.contains(first),
              self.protocol.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "+-.".unicodeScalars.contains($0) }),
              !host.isEmpty else { return nil }
        var parts = URLComponents()
        parts.scheme = self.protocol
        parts.host = host
        if port != 0 { parts.port = port }
        return parts.url
    }
}
