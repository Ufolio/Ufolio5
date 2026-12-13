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
    /// Vertical layout with the tabs showing: the sidebar's own inset is the gap on the card's left.
    var sidebarShown = false { didSet { if sidebarShown != oldValue { needsLayout = true } } }

    var isCard = false { didSet { if isCard != oldValue { needsLayout = true; styleFrame() } } }
    /// The window's content area (below the toolbar, tab bar and Favourites bar): the card's top
    /// follows it. Showing or hiding a bar changes it without changing this view's size, which
    /// left the card a bar's height too high (over the Favourites bar) or too low.
    private var contentAreaWatch: NSKeyValueObservation?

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

    /// The card's corners follow the window's (concentric, as Apple's own inset content does):
    /// the window's radius less the margin between them.
    static let margin: CGFloat = 8
    private var cardRadius: CGFloat {
        var windowRadius: CGFloat = 10   // macOS 15
        if #available(macOS 26.0, *) { windowRadius = 26 }
        if let window, window.responds(to: NSSelectorFromString("_cornerRadius")),
           let r = window.value(forKey: "_cornerRadius") as? CGFloat, r > 0 { windowRadius = r }
        return max(windowRadius - Self.margin, 6)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        styleFrame()
        contentAreaWatch = window?.observe(\.contentLayoutRect) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
    }

    private func styleFrame() {
        frameView.layer?.cornerRadius = isCard ? cardRadius : 0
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
        // On whole pixels, wherever the sidebar's edge falls: a page half a pixel off draws every
        // word soft (on a standard-resolution display).
        frameView.frame = backingAlignedRect(isCard
            ? NSRect(x: sidebarShown ? 0 : Self.margin, y: Self.margin,
                     width: bounds.width - Self.margin - (sidebarShown ? 0 : Self.margin),
                     height: bounds.height - safeAreaInsets.top - Self.margin)
            : bounds, options: .alignAllEdgesNearest)
    }

    /// The start page, over the page area while an empty tab is selected.
    private weak var overlay: NSView?
    var overlayShown: Bool { overlay != nil }

    func setOverlay(_ view: NSView?) {
        guard view !== overlay else { return }
        overlay?.removeFromSuperview()
        if let view {
            view.frame = frameView.bounds
            view.autoresizingMask = [.width, .height]
            frameView.addSubview(view, positioned: .above, relativeTo: nil)
        }
        overlay = view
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

    /// Compact Mode: the page on screen keeps its place as the toolbar comes and goes.
    var pageUnderToolbar = false {
        didSet { if pageUnderToolbar != oldValue, let shown { WebKitExtras.keepPageUnderToolbar(shown, pageUnderToolbar) } }
    }

    func show(_ id: TabID?) {
        let next = id.flatMap { webViews[$0] }
        guard next !== shown else { return }
        shown?.removeFromSuperview()
        if let shown, pageUnderToolbar { WebKitExtras.keepPageUnderToolbar(shown, false) }
        if let next {
            if pageUnderToolbar { WebKitExtras.keepPageUnderToolbar(next, true) }
            next.frame = frameView.bounds
            next.autoresizingMask = [.width, .height]
            if let overlay { frameView.addSubview(next, positioned: .below, relativeTo: overlay) } else { frameView.addSubview(next) }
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

/// The frosted sheet behind the whole browser window: the system's sidebar material, blurring
/// what's behind the window (never the page, which stays solid, so scrolling costs nothing extra).
/// Plain when the window isn't in front and solid with Reduce Transparency, as Finder's sidebar.
final class WindowFrost: NSVisualEffectView {
    /// `tint`: a colour laid over the frost (Private Browsing's purple).
    init(tint: NSColor? = nil) {
        super.init(frame: .zero)
        material = .sidebar
        blendingMode = .behindWindow
        state = .followsWindowActiveState
        if let tint {
            veil.wantsLayer = true
            veil.layer?.backgroundColor = tint.cgColor
            addSubview(veil)
        }
    }

    private let veil = NSView()

    override func layout() {
        super.layout()
        veil.frame = bounds
    }

    override convenience init(frame: NSRect) { self.init(tint: nil) }
    required init?(coder: NSCoder) { fatalError() }
}

/// The browser's split view, with no line between the tabs and the page: the card makes its own edge.
final class PlainSplitView: NSSplitView {
    override var dividerColor: NSColor { .clear }
}
