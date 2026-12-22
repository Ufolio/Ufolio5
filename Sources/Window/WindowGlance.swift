import AppKit
import WebKit

/// Glance: ⌥-click a link and its page floats over the one you're on, as Zen's does. Close it, open it as a tab, or put
/// it beside the page in Split View. It's a tab of its own all along (see `TabList.glance`), so Force Field, warnings,
/// AutoFill and downloads treat it as any page.
extension BrowserWindowController {
    /// The page floating over the tab in front, if there is one.
    var shownGlance: TabList.Glance? { tabs.glance.flatMap { tabs.isOnScreen($0.tab) ? $0 : nil } }

    func openGlance(_ url: URL, over parent: TabID) {
        guard tabs.index(of: parent) != nil else { return }
        hideFindBar()   // its matches were the page's underneath
        if let old = tabs.glance { closeTabs([old.tab], remembering: false) }
        openGlancePage(url, over: parent)
        showPages()
        if let g = tabs.glance, let page = webView(for: g.tab) { window?.makeFirstResponder(page) }
    }

    /// Puts the floating page on screen, or away, as the tab under it comes and goes. Before the window's own pages are
    /// shown: one being opened as a tab leaves here first.
    func refreshGlance() {
        guard let g = shownGlance else {
            guard let view = container.glance else { return }
            // Its tab only out of sight: hidden, its page kept in the window, so coming back shows it at once (taken
            // out, WebKit waited for its page to draw again, as tab switching did). Gone once the Glance closes.
            if tabs.glance != nil, view.superview != nil {
                // The keyboard leaves it first: a hidden page kept it, and typing went to a page you couldn't see.
                if let w = view.window, let r = w.firstResponder as? NSView, r === view || r.isDescendant(of: view) { w.makeFirstResponder(nil) }
                if !view.isHidden { view.isHidden = true; refreshFront() }
                return
            }
            // Fades away (it vanished in one frame, the only card of its size with no motion): put back for the fade
            // once the container has let it go, then taken out.
            let fades = !Motion.contentStill && view.window != nil && !view.isHidden
            if let w = view.window, let r = w.firstResponder as? NSView, r.isDescendant(of: view) { w.makeFirstResponder(nil) }
            container.glance = nil
            refreshFront()
            if fades {
                view.leaving = true
                container.addSubview(view, positioned: .above, relativeTo: nil)
                Motion.animate(0.14) { view.animator().alphaValue = 0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { MainActor.assumeIsolated { view.removeFromSuperview() } }
            }
            return
        }
        wake(g.tab)   // asleep while its tab was out of sight
        guard let page = webView(for: g.tab) else { return }
        let fresh = container.glance == nil
        let view = container.glance ?? {
            let view = GlanceView()
            view.onClose = { [weak self] in self?.closeGlance() }
            // A slide-out over it goes first.
            view.takesEsc = { [weak self] in
                guard let container = self?.container else { return false }
                return container.libraryCard?.isOpen != true && container.forceFieldCard?.isOpen != true && container.emailCard?.isOpen != true
                    && container.downloadsCard?.isOpen != true
            }
            view.onOpen = { [weak self] in self?.openGlanceAsTab() }
            view.onSplit = { [weak self] in self?.openGlanceInSplit() }
            container.glance = view
            return view
        }()
        let isNew = view.page !== page || view.isHidden
        view.isHidden = false
        view.show(page)
        // Opening, it fades in (coming back to its tab, it's there at once, as the page under it is).
        if fresh, !Motion.contentStill {
            view.alphaValue = 0
            Motion.animate(0.2, timing: Motion.glide) { view.animator().alphaValue = 1 }
        }
        updateGlanceTitle()
        if isNew { refreshFront() }
    }

    /// The site's name above the page: the same address rules as the toolbar's, so a page can't dress as another while it loads.
    func updateGlanceTitle() {
        guard let g = shownGlance, let view = container.glance else { return }
        let page = webView(for: g.tab), url = shownURL(page) ?? tab(g.tab)?.url
        // The toolbar's own padlock: a site whose certificate had failed was shown as secure.
        view.setSite(url.map(TileIcons.host) ?? "", security: pageSecurity(page))
    }

    func closeGlance(remembering: Bool = true) {
        guard let g = tabs.glance else { return }
        hideFindBar()
        closeTabs([g.tab], remembering: remembering)
        if let target = frontReader ?? selectedWebView { window?.makeFirstResponder(target) }
    }

    func openGlanceAsTab() { if let g = tabs.glance { select(g.tab) } }

    func openGlanceInSplit() {
        guard let g = tabs.glance else { return }
        hideFindBar()
        tabs.setGlance(nil)
        refreshGlance()
        // Beside the page it was opened from: from the other side of Split View, it took that page's place instead.
        if g.over != tabs.selectedID, tabs.index(of: g.over) != nil { select(g.over) }
        openSplitView(with: g.tab)
    }
}

/// The floating page: a card over the dimmed page under it, with the site's name and its buttons along the top.
@MainActor
final class GlanceView: NSView {
    /// Fading away once closed: clicks go through it to the page.
    var leaving = false
    override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }
    var onClose: () -> Void = {}
    var onOpen: () -> Void = {}
    var onSplit: () -> Void = {}
    var takesEsc: () -> Bool = { true }
    private var keyMonitor: Any?
    /// The page area's own corners, for the dimming.
    var pageRadius: CGFloat = 0 { didSet { layer?.cornerRadius = pageRadius } }

    private let shade = NSView()
    private let card = NSView()
    private let bar = NSView()
    private let lock = NSImageView()
    private let site = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let close = HoverIconButton(symbol: "xmark", label: "Close (Esc)", pointSize: 11, weight: .semibold)
    private let split = HoverIconButton(symbol: "rectangle.split.2x1", label: "Open in Split View", pointSize: 13)
    private let open = HoverIconButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Open as Tab", pointSize: 11.5, weight: .semibold)
    private(set) weak var page: WKWebView?
    private var loading: NSKeyValueObservation?
    private static let barHeight: CGFloat = 42, radius = Design.Radius.panel

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
        shade.wantsLayer = true
        shade.layer?.cornerRadius = Self.radius
        shade.layer?.cornerCurve = .continuous
        shade.shadow = NSShadow()
        shade.layer?.shadowOpacity = 0.35
        shade.layer?.shadowRadius = 28
        shade.layer?.shadowOffset = CGSize(width: 0, height: -10)
        card.wantsLayer = true
        card.layer?.cornerRadius = Self.radius
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 0.5
        site.font = .systemFont(ofSize: 13, weight: .medium)
        site.alignment = .center
        site.lineBreakMode = .byTruncatingMiddle
        lock.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        lock.contentTintColor = .secondaryLabelColor
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        close.action = { [weak self] in self?.onClose() }
        split.action = { [weak self] in self?.onSplit() }
        open.action = { [weak self] in self?.onOpen() }
        for v in [shade, card] { addSubview(v) }
        for v in [bar, close, lock, site, spinner, split, open] as [NSView] { card.addSubview(v) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Glance")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Its window closed with it still up: the watch for Esc goes too.
    deinit { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }

    override func updateLayer() {}
    /// Esc is watched for while it's up: the page has the keyboard, and kept it to itself.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        paint()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard window != nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let isEsc = event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            let window = event.window
            let used = MainActor.assumeIsolated { () -> Bool in
                // Not while hidden (its tab out of sight): Esc was taken from every other tab's page, and closed the Glance.
                guard let self, isEsc, let window, window === self.window, !self.isHiddenOrHasHiddenAncestor,
                      window.attachedSheet == nil, self.takesEsc() else { return false }
                // Typing in the address field: Esc is the field's. Mid-way through a Japanese word, say: the page's.
                if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor { return false }
                if (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
                self.onClose()
                return true
            }
            return used ? nil : event
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint() }
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            shade.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            card.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    func show(_ page: WKWebView) {
        guard self.page !== page || page.superview !== card else { return }
        // Showing a video full screen, WebKit has it in a window of its own: taken back, the video dropped out.
        if self.page === page, page.fullscreenState != .notInFullscreen { return }
        self.page = page
        card.addSubview(page)
        page.isHidden = false
        page.autoresizingMask = []
        loading = page.observe(\.isLoading, options: .initial) { [weak self] page, _ in
            MainActor.assumeIsolated { if page.isLoading { self?.spinner.startAnimation(nil) } else { self?.spinner.stopAnimation(nil) } }
        }
        needsLayout = true
    }

    func setSite(_ name: String, security: (symbol: String, help: String?)) {
        site.stringValue = name
        lock.image = NSImage(systemSymbolName: security.symbol, accessibilityDescription: security.help)
        lock.toolTip = security.help
        lock.isHidden = name.isEmpty
        setAccessibilityLabel(name.isEmpty ? "Glance" : "Glance, \(name)")
        needsLayout = true
    }

    /// The card's place: most of the page area, so the page under it still shows all round.
    private var cardFrame: NSRect {
        let width = min(bounds.width * 0.86, 1280), top = max(16, min(28, bounds.height * 0.04))
        return backingAlignedRect(NSRect(x: (bounds.width - width) / 2, y: top, width: width, height: max(0, bounds.height - top * 2)),
                                  options: .alignAllEdgesNearest)
    }

    override func layout() {
        super.layout()
        let frame = cardFrame
        card.frame = frame
        shade.frame = frame
        // A corner no bigger than half the card: CoreGraphics stops on one that is (a card laid out at no size yet).
        let corner = max(0, min(Self.radius, shade.bounds.width / 2, shade.bounds.height / 2))
        shade.layer?.shadowPath = CGPath(roundedRect: shade.bounds, cornerWidth: corner, cornerHeight: corner, transform: nil)
        let w = frame.width, y = frame.height - Self.barHeight, button = Design.Size.pointerTarget
        let buttonY = y + (Self.barHeight - button) / 2
        bar.frame = NSRect(x: 0, y: y, width: w, height: Self.barHeight)
        close.frame = NSRect(x: 8, y: buttonY, width: button, height: button)
        spinner.frame = NSRect(x: 8 + button + 8, y: y + (Self.barHeight - 16) / 2, width: 16, height: 16)
        open.frame = NSRect(x: w - 8 - button, y: buttonY, width: button, height: button)
        split.frame = open.frame.offsetBy(dx: -(button + 4), dy: 0)
        let text = site.cell?.cellSize ?? .zero, lockWidth: CGFloat = lock.isHidden ? 0 : 18
        let room = max(0, w - 2 * (button * 2 + 28) - lockWidth), width = min(ceil(text.width), room)
        let x = ((w - width - lockWidth) / 2).rounded()
        lock.frame = NSRect(x: x, y: y + (Self.barHeight - 14) / 2, width: 14, height: 14)
        site.frame = NSRect(x: x + lockWidth, y: y + ((Self.barHeight - text.height) / 2).rounded(), width: width, height: text.height)
        if page?.superview === card { page?.frame = NSRect(x: 0, y: 0, width: w, height: max(0, y)) }   // not while it's full screen
    }

    // A click outside the card puts it away; nothing reaches the page under it.
    override func mouseDown(with event: NSEvent) {
        if !card.frame.contains(convert(event.locationInWindow, from: nil)) { onClose() }
    }
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override var mouseDownCanMoveWindow: Bool { false }
}
