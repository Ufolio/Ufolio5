import AppKit
import WebKit

/// Holds the web views of tabs that aren't suspended and shows the selected one. In Vertical
/// layout the page sits in a rounded card inset from the window, beside the sidebar.
@MainActor
final class WebContainer: NSView {
    private(set) var webViews: [TabID: WKWebView] = [:]
    private weak var shown: WKWebView?
    /// Clips the page to the card's rounded corners.
    private let frameView = NSView()

    var isCard = false { didSet { if isCard != oldValue { needsLayout = true; styleFrame() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        frameView.wantsLayer = true
        frameView.layer?.masksToBounds = true
        frameView.layer?.cornerCurve = .continuous
        addSubview(frameView)
        styleFrame()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func styleFrame() {
        frameView.layer?.cornerRadius = isCard ? 12 : 0
        frameView.layer?.borderWidth = isCard ? 1 : 0
        frameView.layer?.borderColor = NSColor.separatorColor.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { frameView.layer?.borderColor = NSColor.separatorColor.cgColor }
    }

    override func layout() {
        super.layout()
        // Card: below the toolbar, a small margin on the other sides (the window shows round it).
        frameView.frame = isCard
            ? NSRect(x: 0, y: 8, width: bounds.width - 8, height: bounds.height - safeAreaInsets.top - 8)
            : bounds
    }

    func webView(for id: TabID) -> WKWebView? { webViews[id] }

    func add(_ webView: WKWebView, for id: TabID) { webViews[id] = webView }

    /// Puts a different web view in a tab's place (a page loaded ahead by Head Start).
    func replace(_ id: TabID, with webView: WKWebView) {
        let wasShown = webViews[id] === shown && shown != nil
        remove(id)
        webViews[id] = webView
        if wasShown { show(id) }
    }

    func show(_ id: TabID?) {
        let next = id.flatMap { webViews[$0] }
        guard next !== shown else { return }
        shown?.removeFromSuperview()
        if let next {
            next.frame = frameView.bounds
            next.autoresizingMask = [.width, .height]
            frameView.addSubview(next)
        }
        shown = next
    }

    /// Lets a tab's web view go (closing or suspending the tab).
    func remove(_ id: TabID) {
        guard let webView = webViews.removeValue(forKey: id) else { return }
        if webView === shown { shown = nil }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
        // End the page now, as Safari does when a tab closes, so WebKit never keeps a page whose
        // view has gone (with 250 tabs, a GPU restart then crashed resetting such a page).
        WebKitExtras.close(webView)
    }
}
