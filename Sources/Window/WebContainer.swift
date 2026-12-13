import AppKit
import WebKit

/// Holds the web views of tabs that aren't suspended and shows the selected one, or Split View's
/// two side by side with a divider between them. In Vertical layout the page sits in a rounded
/// card inset from the window, beside the sidebar (in Split View each side is a card of its own).
@MainActor
final class WebContainer: NSView {
    private(set) var webViews: [TabID: WKWebView] = [:]
    /// Clips the page to the card's rounded corners.
    private let frameView = NSView()
    /// The left side (the only one without Split View) and the right side.
    private let sides = [SplitSide(), SplitSide()]
    private let divider = SplitDivider()
    /// The pair showing, if any; the selected tab is the active side.
    private(set) var split: SplitPair?
    private var activeID: TabID?
    /// Vertical layout with the tabs showing: the sidebar's own inset is the gap on the card's left.
    var sidebarShown = false { didSet { if sidebarShown != oldValue { needsLayout = true } } }

    var isCard = false { didSet { if isCard != oldValue { needsLayout = true; styleFrame() } } }
    /// The window's content area (below the toolbar, tab bar and Favourites bar): the card's top
    /// follows it. Showing or hiding a bar changes it without changing this view's size, which
    /// left the card a bar's height too high (over the Favourites bar) or too low.
    private var contentAreaWatch: NSKeyValueObservation?

    // MARK: Split View's controls

    /// The left side's share of the width (see SplitLayout).
    var splitRatio = SplitLayout.even { didSet { if splitRatio != oldValue { needsLayout = true } } }
    /// A side was clicked into: its tab becomes the selected one.
    var onFocusSide: (TabID) -> Void = { _ in }
    /// A side's close button: that side goes, its tab stays open.
    var onCloseSide: (TabID) -> Void = { _ in }
    var onSwapSides: () -> Void = {}
    /// You let go of the divider (or reset it): the ratio to keep.
    var onRatioChanged: (Double) -> Void = { _ in }
    /// A link dragged from one side was dropped on the other: (address, the side's tab, in a new tab).
    var onDropLink: (URL, TabID, Bool) -> Void = { _, _, _ in }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        frameView.wantsLayer = true
        frameView.layer?.masksToBounds = true
        frameView.layer?.cornerCurve = .continuous
        addSubview(frameView)
        for side in sides {
            frameView.addSubview(side)
            side.controls.onClose = { [weak self, weak side] in if let id = side?.tabID { self?.onCloseSide(id) } }
            side.controls.onSwap = { [weak self] in self?.onSwapSides() }
        }
        sides[1].isHidden = true
        divider.isHidden = true
        divider.onDrag = { [weak self] x, done in self?.dragDivider(to: x, done: done) }
        divider.onReset = { [weak self] in self?.resetDivider() }
        divider.onStep = { [weak self] step in
            guard let self else { return }
            self.splitRatio = SplitLayout.clamped(self.splitRatio + step)
            self.onRatioChanged(self.splitRatio)
        }
        frameView.addSubview(divider)
        styleFrame()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The card's corners follow the window's (concentric, as Apple's own inset content does):
    /// the window's radius less the margin between them.
    static let margin: CGFloat = 8
    /// The gap between Split View's sides, where the divider is dragged.
    static let dividerWidth: CGFloat = 8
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

    /// One card round the page; in Split View each side is its own card instead.
    private func styleFrame() {
        let whole = isCard && split == nil
        frameView.layer?.cornerRadius = whole ? cardRadius : 0
        frameView.layer?.borderWidth = whole ? 1 : 0
        frameView.layer?.borderColor = Design.divider.cgColor
        // In Split View each side is its own rounded card, whatever the layout: two pages side by
        // side, a gap between, the one you're in edged with the accent. Nothing else.
        for side in sides { side.setCard(split != nil, radius: cardRadius) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { styleFrame() }
    }

    override func layout() {
        super.layout()
        // Card: below the toolbar, a small margin on the other sides (the window shows round it).
        // Split View: the same margins, so its two cards float in the window like the one card.
        // On whole pixels, wherever the sidebar's edge falls: a page half a pixel off draws every
        // word soft (on a standard-resolution display).
        let leftMargin = isCard && sidebarShown ? 0 : Self.margin
        frameView.frame = backingAlignedRect(isCard || split != nil
            ? NSRect(x: leftMargin, y: Self.margin,
                     width: bounds.width - Self.margin - leftMargin,
                     height: bounds.height - safeAreaInsets.top - Self.margin)
            : bounds, options: .alignAllEdgesNearest)
        let area = frameView.bounds
        guard split != nil else {
            sides[0].frame = area
            return
        }
        let room = max(0, area.width - Self.dividerWidth)
        let leftWidth = CGFloat(SplitLayout.leftWidth(room: Double(room), ratio: splitRatio))
        let left = frameView.backingAlignedRect(NSRect(x: 0, y: 0, width: leftWidth, height: area.height), options: .alignAllEdgesNearest)
        let rightX = left.maxX + Self.dividerWidth
        sides[0].frame = left
        divider.frame = NSRect(x: left.maxX, y: 0, width: Self.dividerWidth, height: area.height)
        sides[1].frame = frameView.backingAlignedRect(NSRect(x: rightX, y: 0, width: max(0, area.width - rightX), height: area.height),
                                                      options: .alignAllEdgesNearest)
        divider.ratio = splitRatio
    }

    /// The divider dragged to `x` (in this view): the sides follow live; the ratio is kept on letting go.
    private func dragDivider(to x: CGFloat, done: Bool) {
        let room = frameView.bounds.width - Self.dividerWidth
        guard room > 0 else { return }
        let left = frameView.convert(NSPoint(x: x, y: 0), from: self).x - Self.dividerWidth / 2
        splitRatio = SplitLayout.clamped(Double(left / room))
        layoutSubtreeIfNeeded()
        if done { onRatioChanged(splitRatio) }
    }

    /// A double-click on the divider: both sides the same width again, easing there.
    private func resetDivider() {
        splitRatio = SplitLayout.even
        Motion.animate(Motion.quick) { [self] in layoutSubtreeIfNeeded() }
        onRatioChanged(splitRatio)
    }

    /// The start page, over the page area (the active side's, in Split View) while an empty tab is selected.
    private weak var overlay: NSView?
    var overlayShown: Bool { overlay != nil }

    func setOverlay(_ view: NSView?) {
        if view !== overlay { overlay?.removeFromSuperview() }
        overlay = view
        placeOverlay()
    }

    /// Puts the start page over the active side (it moves with the selection between sides).
    private func placeOverlay() {
        guard let overlay else { return }
        let host = activeSide.content
        guard overlay.superview !== host else { return }
        overlay.removeFromSuperview()
        overlay.frame = host.bounds
        overlay.autoresizingMask = [.width, .height]
        host.addSubview(overlay, positioned: .below, relativeTo: activeSide.dropHighlight)
    }

    private var activeSide: SplitSide { split.map { $0.right == activeID } == true ? sides[1] : sides[0] }

    func webView(for id: TabID) -> WKWebView? { webViews[id] }

    func add(_ webView: WKWebView, for id: TabID) { webViews[id] = webView }

    /// Puts a different web view in a tab's place (a page loaded ahead by Head Start).
    func replace(_ id: TabID, with webView: WKWebView) {
        let wasShown = sides.contains { $0.tabID == id && $0.webView != nil }
        remove(id)
        webViews[id] = webView
        if wasShown { show(activeID, split: split) }
    }

    /// Compact Mode: the page on screen keeps its place as the toolbar comes and goes.
    var pageUnderToolbar = false {
        didSet {
            guard pageUnderToolbar != oldValue else { return }
            for side in sides { if let page = side.webView { WebKitExtras.keepPageUnderToolbar(page, pageUnderToolbar) } }
        }
    }

    /// Shows a tab's page, or with `split` (holding `id`) the pair side by side.
    func show(_ id: TabID?, split: SplitPair? = nil) {
        let split = split.flatMap { $0.contains(id) ? $0 : nil }
        let changed = (split == nil) != (self.split == nil)
        self.split = split
        activeID = id
        let ids: [TabID?] = split.map { [$0.left, $0.right] } ?? [id, nil]
        // Pages leave first, so one swapping sides is never in two places.
        for (side, tab) in zip(sides, ids) where side.webView !== tab.flatMap({ webViews[$0] }) { leave(side) }
        for (side, tab) in zip(sides, ids) {
            let page = tab.flatMap { webViews[$0] }
            side.tabID = tab
            if let page, side.webView !== page {
                if pageUnderToolbar { WebKitExtras.keepPageUnderToolbar(page, true) }
                side.setPage(page)
            }
            if let page = page as? BrowserWebView { hookUp(page, side: side) }
        }
        sides[1].isHidden = split == nil
        divider.isHidden = split == nil
        for side in sides {
            side.inSplit = split != nil
            side.isActive = split != nil && side.tabID == id
            side.needsLayout = true
        }
        placeOverlay()
        if changed { styleFrame() }
        needsLayout = true
    }

    /// Takes a side's page out (it stays alive in `webViews`), with Split View's hooks.
    private func leave(_ side: SplitSide) {
        guard let page = side.webView else { return }
        if pageUnderToolbar { WebKitExtras.keepPageUnderToolbar(page, false) }
        if let page = page as? BrowserWebView { page.onSplitDrag = nil; page.onFocus = nil }
        side.setPage(nil)
    }

    /// In Split View a click into a side makes it the active one, and a link dragged from the other
    /// side opens there; on its own a page has neither.
    private func hookUp(_ page: BrowserWebView, side: SplitSide) {
        guard split != nil, let id = side.tabID else { page.onSplitDrag = nil; page.onFocus = nil; return }
        // Just after: selecting the tab moves the keyboard focus again, which mustn't happen while
        // AppKit is still in the middle of giving it to this page.
        page.onFocus = { [weak self] in
            DispatchQueue.main.async { [weak self] in if let self, self.activeID != id { self.onFocusSide(id) } }
        }
        page.onSplitDrag = { [weak self, weak side] phase, info in
            guard let self, let side else { return false }
            return self.splitDrag(phase, info, onto: side)
        }
    }

    /// A drag over a side: taken only when it began in the other side's page and carries a web
    /// address (never javascript:, file: or data:). ⌥ opens it in a new tab instead.
    private func splitDrag(_ phase: BrowserWebView.SplitDrag, _ info: NSDraggingInfo, onto side: SplitSide) -> Bool {
        let other = side === sides[0] ? sides[1] : sides[0]
        guard let id = side.tabID, let source = info.draggingSource as? NSView, let otherPage = other.webView,
              source === otherPage || source.isDescendant(of: otherPage),
              let url = Self.webAddress(in: info.draggingPasteboard) else {
            side.showDropHighlight(false)
            return false
        }
        switch phase {
        case .entered, .updated: side.showDropHighlight(true)
        case .exited: side.showDropHighlight(false)
        case .drop:
            side.showDropHighlight(false)
            onDropLink(url, id, NSEvent.modifierFlags.contains(.option))
        }
        return true
    }

    /// The first http(s) address on a drag: a link, a picture's address or dragged text.
    private static func webAddress(in pasteboard: NSPasteboard) -> URL? {
        var candidates = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.contains(" "), let url = URL(string: text) { candidates.append(url) }
        return candidates.first { url in
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
            return url.host?.isEmpty == false
        }
    }

    /// Lets go of a tab's web view (closing or suspending the tab).
    func remove(_ id: TabID) {
        guard let webView = webViews.removeValue(forKey: id) else { return }
        for side in sides where side.webView === webView { leave(side) }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
        // End the page now, as Safari does when a tab closes, so WebKit never keeps a page whose
        // view has gone (with 250 tabs, a GPU restart then crashed resetting such a page).
        WebKitExtras.close(webView)
    }
}

/// One side of the page area: its page, and in Split View a small floating control (Swap Sides,
/// Close This Side) that appears when the pointer comes near the side's top edge.
@MainActor
private final class SplitSide: NSView {
    let controls = SplitSideControls()
    /// The page and anything over it (the start page, the drop highlight).
    let content = NSView()
    /// Shown while a link from the other side is dragged over this one.
    let dropHighlight = NSView()
    private(set) weak var webView: WKWebView?
    var tabID: TabID?
    var isActive = false { didSet { if isActive != oldValue { updateBorder() } } }
    var inSplit = false {
        didSet {
            guard inSplit != oldValue else { return }
            controls.isHidden = !inSplit
            if !inSplit { showControls(false) }
            updateTrackingAreas()
        }
    }
    private var isCard = false
    private var band: NSTrackingArea?
    /// How close to the top the pointer comes before the control shows.
    private static let reach: CGFloat = 64

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        dropHighlight.wantsLayer = true
        dropHighlight.layer?.cornerRadius = 6
        dropHighlight.layer?.cornerCurve = .continuous
        dropHighlight.layer?.borderWidth = 2.5
        dropHighlight.alphaValue = 0
        dropHighlight.isHidden = true
        dropHighlight.setAccessibilityElement(false)
        content.addSubview(dropHighlight)
        controls.isHidden = true
        controls.alphaValue = 0   // still there for VoiceOver and the keyboard
        addSubview(content)
        addSubview(controls)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setPage(_ page: WKWebView?) {
        webView?.removeFromSuperview()
        webView = page
        guard let page else { return }
        page.frame = content.bounds
        page.autoresizingMask = [.width, .height]
        content.addSubview(page, positioned: .below, relativeTo: nil)
    }

    /// Each side its own rounded card in Split View.
    func setCard(_ card: Bool, radius: CGFloat) {
        isCard = card
        layer?.cornerRadius = card ? radius : 0
        updateBorder()
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderWidth = isCard ? (isActive ? 1.5 : 1) : 0
            layer?.borderColor = (isActive ? NSColor.controlAccentColor.withAlphaComponent(0.7) : Design.divider).cgColor
            dropHighlight.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
            dropHighlight.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    func showDropHighlight(_ on: Bool) {
        guard on == dropHighlight.isHidden else { return }
        if on { dropHighlight.isHidden = false }
        Motion.animate(Motion.quick) { [dropHighlight] in dropHighlight.animator().alphaValue = on ? 1 : 0 }
        if !on { dropHighlight.isHidden = true }
    }

    // MARK: The control, near the top edge

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let band { removeTrackingArea(band) }
        band = nil
        guard inSplit else { return }
        let area = NSTrackingArea(rect: NSRect(x: 0, y: max(0, bounds.height - Self.reach), width: bounds.width, height: min(Self.reach, bounds.height)),
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        band = area
    }

    override func mouseEntered(with event: NSEvent) { showControls(true) }
    override func mouseExited(with event: NSEvent) { showControls(false) }

    private func showControls(_ shown: Bool) {
        Motion.animate(Motion.quick) { [controls] in controls.animator().alphaValue = shown ? 1 : 0 }
    }

    override func layout() {
        super.layout()
        content.frame = bounds
        let size = controls.fittingSize
        controls.frame = backingAlignedRect(NSRect(x: (bounds.width - size.width) / 2, y: bounds.height - size.height - Design.Space.s,
                                                   width: size.width, height: size.height), options: .alignAllEdgesNearest)
        // Inset an empty side (before its first layout) and the result is a null rectangle, out at
        // infinity, which Auto Layout complains about: an empty side has an empty highlight.
        let inset = content.bounds.insetBy(dx: 3, dy: 3)
        dropHighlight.frame = inset.isNull ? .zero : inset
        updateTrackingAreas()
    }
}

/// A Split View side's floating control: Swap Sides and Close This Side on a small frosted
/// capsule, like the controls over a video in QuickTime.
@MainActor
private final class SplitSideControls: NSVisualEffectView {
    var onClose: () -> Void = {}
    var onSwap: () -> Void = {}
    private let swap = HoverIconButton(symbol: "arrow.left.arrow.right", label: "Swap Sides", pointSize: 11)
    private let close = HoverIconButton(symbol: "xmark", label: "Close This Side", pointSize: 10, weight: .semibold)
    private static let button = Design.Size.pointerTarget

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        swap.toolTip = "Swap Sides"
        swap.action = { [weak self] in self?.onSwap() }
        close.toolTip = "Close This Side (the tab stays open)"
        close.setAccessibilityHelp("The tab stays open")
        close.action = { [weak self] in self?.onClose() }
        addSubview(swap)
        addSubview(close)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var fittingSize: NSSize { NSSize(width: Self.button * 2 + 6, height: Self.button + 6) }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        swap.frame = NSRect(x: 3, y: 3, width: Self.button, height: Self.button)
        close.frame = swap.frame.offsetBy(dx: Self.button, dy: 0)
    }
}

/// The bar between Split View's sides: drag it to share the width differently, double-click it
/// for two equal halves. VoiceOver can move it in steps.
@MainActor
private final class SplitDivider: NSView {
    /// (Where the pointer is, in the page area's coordinates; whether you've let go.)
    var onDrag: (CGFloat, Bool) -> Void = { _, _ in }
    var onReset: () -> Void = {}
    /// VoiceOver's increment and decrement: the left side's share changes by this much.
    var onStep: (Double) -> Void = { _ in }
    var ratio = SplitLayout.even { didSet { if ratio != oldValue { setAccessibilityValue("\(Int((ratio * 100).rounded()))% left") } } }
    private let grip = NSView()
    private var dragging = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        grip.wantsLayer = true
        grip.layer?.cornerRadius = 1.5
        addSubview(grip)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Split View divider")
        setAccessibilityHelp("Drag to resize the two sides. Double-click to make them equal.")
        setAccessibilityValue("50% left")
        toolTip = "Drag to resize. Double-click to make both sides equal."
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        grip.frame = NSRect(x: (bounds.width - 3) / 2, y: (bounds.height - 34) / 2, width: 3, height: 34)
        effectiveAppearance.performAsCurrentDrawingAppearance { grip.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    private func location(_ event: NSEvent) -> CGFloat { superview?.superview?.convert(event.locationInWindow, from: nil).x ?? 0 }

    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onReset() } }
    override func mouseDragged(with event: NSEvent) { dragging = true; onDrag(location(event), false) }
    override func mouseUp(with event: NSEvent) {
        if dragging { onDrag(location(event), true) }
        dragging = false
    }

    override func accessibilityPerformIncrement() -> Bool { onStep(0.05); return true }
    override func accessibilityPerformDecrement() -> Bool { onStep(-0.05); return true }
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
