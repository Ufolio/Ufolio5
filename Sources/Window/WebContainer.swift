import AppKit
import WebKit

/// Holds the web views of tabs that aren't suspended and shows the selected one, or Split View's
/// two side by side with a divider between them. In Vertical layout the page sits in a rounded
/// card inset from the window, beside the sidebar (in Split View each side is a card of its own).
@MainActor
final class WebContainer: NSView {
    /// (Kept in step with `tabIDs` one page at a time: rebuilding that map on every change was O(n) per tab woken, and
    /// O(n²) for a burst of links or Merge All Windows.)
    private(set) var webViews: [TabID: WKWebView] = [:]
    /// Which tab a page belongs to, without searching every tab (asked for each blocked request).
    private var tabIDs: [ObjectIdentifier: TabID] = [:]
    func tabID(of webView: WKWebView) -> TabID? { tabIDs[ObjectIdentifier(webView)] }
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
    /// History and Bookmarks' card: kept over the page (below the toolbar), above everything in it.
    var libraryCard: LibraryCard? {
        didSet {
            oldValue?.removeFromSuperview()
            if let libraryCard {
                addSubview(libraryCard, positioned: .above, relativeTo: nil)
                libraryCard.onAsideMove = { [weak self] in self?.movePageEdge() }
            }
            needsLayout = true
        }
    }
    /// The page floating over this one (Glance), under the cards.
    var glance: GlanceView? {
        didSet {
            guard glance !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let glance { addSubview(glance, positioned: .above, relativeTo: frameView) }
            needsLayout = true
        }
    }
    /// Force Field's card, over the page's right edge as History and Bookmarks' is over its left.
    var forceFieldCard: SlideCard? {
        didSet {
            oldValue?.removeFromSuperview()
            if let forceFieldCard {
                addSubview(forceFieldCard, positioned: .above, relativeTo: nil)
                forceFieldCard.onAsideMove = { [weak self] in self?.movePageEdge() }
            }
            needsLayout = true
        }
    }
    /// Downloads' card, down the right as Force Field's is.
    var downloadsCard: SlideCard? {
        didSet {
            oldValue?.removeFromSuperview()
            if let downloadsCard {
                addSubview(downloadsCard, positioned: .above, relativeTo: nil)
                downloadsCard.onAsideMove = { [weak self] in self?.movePageEdge() }
            }
            needsLayout = true
        }
    }
    /// Throwaway Email's card, over the page's right edge as Force Field's is.
    var emailCard: SlideCard? {
        didSet {
            oldValue?.removeFromSuperview()
            if let emailCard { addSubview(emailCard, positioned: .above, relativeTo: nil) }
            needsLayout = true
        }
    }
    /// The window's content area (below the toolbar, tab bar and Favourites bar): the card's top
    /// follows it. Showing or hiding a bar changes it without changing this view's size, which
    /// left the card a bar's height too high (over the Favourites bar) or too low.
    private var contentAreaWatch: NSKeyValueObservation?
    private var toolbarHeight: CGFloat = -1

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
        // Only when the toolbar's height changes (Compact Mode, full screen): while the window is
        // resized this changes every frame, and the page's own size change lays it out anyway.
        contentAreaWatch = window?.observe(\.contentLayoutRect, options: [.initial, .new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let top = window.frame.height - window.contentLayoutRect.maxY
                guard top != self.toolbarHeight else { return }
                self.toolbarHeight = top
                self.needsLayout = true
            }
        }
    }

    /// One card round the page; in Split View each side is its own card instead.
    private func styleFrame() {
        var whole = isCard && split == nil
        if TestHooks.value("UFOLIO_SCROLL_VARIANT") == "nocorner" { whole = false }   // scripts/measure-scroll.sh
        frameView.layer?.cornerRadius = whole ? cardRadius : 0
        frameView.layer?.borderWidth = whole ? 1 : 0
        // In the window's own Light or Dark, wherever it's called from (a split opening or closing took the app's).
        effectiveAppearance.performAsCurrentDrawingAppearance { frameView.layer?.borderColor = Design.divider.cgColor }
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
        let whole = wholeFrame
        for card in asideCards where card.isOpen { card.setAside(hasRoomAside(whole, for: card)) }
        let target = pageFrame(in: whole)
        if !pageMoving { frameView.frame = target }
        orderCards()
        tellRoomBeside(left: target.minX - whole.minX, right: whole.maxX - target.maxX)
        if let glance {
            var page = target
            if !(isCard || split != nil) { page.size.height -= safeAreaInsets.top }   // the page runs under the toolbar
            glance.frame = page
            glance.pageRadius = isCard || split != nil ? cardRadius : 0
        }
        if let libraryCard {
            var page = libraryCard.isAside ? whole : target
            if !(isCard || split != nil) { page.size.height -= safeAreaInsets.top }   // the page runs under the toolbar
            libraryCard.frame = page
            libraryCard.pageRadius = isCard || split != nil ? cardRadius : 0
        }
        for card in [forceFieldCard, downloadsCard].compactMap({ $0 }) {
            var page = whole
            if !(isCard || split != nil) { page.size.height -= safeAreaInsets.top }
            card.frame = page
            card.pageRadius = isCard || split != nil ? cardRadius : 0
        }
        if let emailCard {
            var page = target
            if !(isCard || split != nil) { page.size.height -= safeAreaInsets.top }
            emailCard.frame = page
            emailCard.pageRadius = isCard || split != nil ? cardRadius : 0
        }
        if !pageMoving { layoutSides(in: frameView.bounds) }
    }

    /// The page, or Split View's two, in the page area.
    /// `animated`: through the views' animators, inside an animation group (the divider easing back to the middle).
    private func layoutSides(in area: NSRect, animated: Bool = false) {
        guard split != nil else {
            sides[0].frame = area
            return
        }
        let place = { (view: NSView, frame: NSRect) in if animated { view.animator().frame = frame } else { view.frame = frame } }
        let room = max(0, area.width - Self.dividerWidth)
        let leftWidth = CGFloat(SplitLayout.leftWidth(room: Double(room), ratio: splitRatio))
        let left = frameView.backingAlignedRect(NSRect(x: 0, y: 0, width: leftWidth, height: area.height), options: .alignAllEdgesNearest)
        let rightX = left.maxX + Self.dividerWidth
        place(sides[0], left)
        place(divider, NSRect(x: left.maxX, y: 0, width: Self.dividerWidth, height: area.height))
        place(sides[1], frameView.backingAlignedRect(NSRect(x: rightX, y: 0, width: max(0, area.width - rightX), height: area.height),
                                                     options: .alignAllEdgesNearest))
        divider.ratio = splitRatio
    }

    // MARK: Moving aside for Force Field, and History and Bookmarks

    /// How much of each side is a panel's, when that changes: notices keep to the page. (Just after, not in the middle of
    /// this layout: it moves a constraint.)
    var onRoomBeside: (_ left: CGFloat, _ right: CGFloat) -> Void = { _, _ in }
    private(set) var roomOnLeft: CGFloat = 0
    private(set) var roomOnRight: CGFloat = 0
    private func tellRoomBeside(left: CGFloat, right: CGFloat) {
        guard left != roomOnLeft || right != roomOnRight else { return }
        roomOnLeft = left
        roomOnRight = right
        DispatchQueue.main.async { [weak self] in if let self { self.onRoomBeside(self.roomOnLeft, self.roomOnRight) } }
    }

    /// The cards the page moves aside for, where there's room (one is out at a time).
    private var asideCards: [any AsideCard] {
        var cards: [any AsideCard] = []
        if let libraryCard { cards.append(libraryCard) }
        if let forceFieldCard { cards.append(forceFieldCard) }
        if let downloadsCard { cards.append(downloadsCard) }
        return cards
    }

    /// The narrowest page worth leaving beside it; any less and the card slides over the page instead.
    private static let narrowestBeside: CGFloat = 620

    /// The page area with nothing beside it.
    private var wholeFrame: NSRect {
        let leftMargin = isCard && sidebarShown ? 0 : Self.margin
        return backingAlignedRect(isCard || split != nil
            ? NSRect(x: leftMargin, y: Self.margin,
                     width: bounds.width - Self.margin - leftMargin,
                     height: bounds.height - safeAreaInsets.top - Self.margin)
            : bounds, options: .alignAllEdgesNearest)
    }
    private func hasRoomAside(_ whole: NSRect, for card: any AsideCard) -> Bool {
        guard card.prefersAside, isCard || split != nil else { return false }
        // Split View's two pages share what's left: each needs room of its own.
        return whole.width - SlideCard.width >= Self.narrowestBeside * (split != nil ? 2 : 1)
    }
    private func pageFrame(in whole: NSRect) -> NSRect {
        guard let card = asideCards.first(where: { $0.isOpen && $0.isAside }) else { return whole }
        var page = whole
        page.size.width -= SlideCard.width
        if card === libraryCard { page.origin.x += SlideCard.width }   // it's on the left
        return page
    }

    /// The cards above anything added since (a permission bar, say), Force Field's on top, or beneath the page while
    /// the page has moved aside for it.
    private func orderCards() {
        for card in asideCards where card.isAside {
            if let at = subviews.firstIndex(of: card), let page = subviews.firstIndex(of: frameView), at > page {
                addSubview(card, positioned: .below, relativeTo: frameView)
            }
        }
        let cards: [NSView] = asideCards.filter { !$0.isAside } + [emailCard].compactMap { $0 }
        if !subviews.suffix(cards.count).elementsEqual(cards, by: ===) {
            cards.forEach { addSubview($0, positioned: .above, relativeTo: nil) }
        }
    }

    /// A card out, beside the page where there's room and over it where there isn't.
    func slideOut(_ card: any AsideCard) {
        guard !card.isOpen else { return }
        card.setAside(hasRoomAside(wholeFrame, for: card))
        needsLayout = true
        layoutSubtreeIfNeeded()   // its frame is the page's before anything moves
        card.open()
    }

    /// The page's edge is on its way: layout leaves the page alone until it arrives.
    private var pageMoving = false
    private var pageMoves = 0

    /// The page's edge glides to where it belongs. The page itself is laid out once, not for every step: at the
    /// end as it narrows, and at the start (behind the edge) as it widens.
    private func movePageEdge() {
        let target = pageFrame(in: wholeFrame)
        pageMoves += 1
        let move = pageMoves
        guard !Motion.guideStill, window != nil else {
            pageMoving = false
            needsLayout = true
            layoutSubtreeIfNeeded()
            return
        }
        if target.width > frameView.frame.width { layoutSides(in: NSRect(origin: .zero, size: target.size)) }
        pageMoving = true
        CATransaction.flush()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.34
            context.timingFunction = Motion.glide
            frameView.animator().frame = target
        }, completionHandler: { MainActor.assumeIsolated { [weak self] in
            guard let self, self.pageMoves == move else { return }   // sent back the other way meanwhile
            self.pageMoving = false
            self.needsLayout = true
        } })
    }

    /// The divider dragged to `x` (in this view): the sides follow live; the ratio is kept on letting go.
    /// While it's dragged the pages are told a live resize is under way, as when the window is resized: WebKit then
    /// keeps its heavy relayout for the end rather than doing it for every step. The sides are laid out once a frame
    /// (AppKit gathers the steps), not once per mouse event: a trackpad sends twice as many as the screen shows, and
    /// each laid both pages out again, so the drag stuttered on busy pages.
    /// The pages on screen, told a live resize is under way while `changes` animate (the sidebar sliding): each frame
    /// re-laid the whole page out, so the slide stuttered on a busy one and the page reflowed all the way.
    func resizingPages(_ duration: TimeInterval, _ changes: @escaping () -> Void) {
        guard !Motion.reduced else { changes(); return }
        let pages = sides.compactMap(\.webView).filter { !$0.inLiveResize }
        pages.forEach { $0.viewWillStartLiveResize() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            changes()
        }, completionHandler: { MainActor.assumeIsolated { pages.forEach { $0.viewDidEndLiveResize() } } })
    }

    private func dragDivider(to x: CGFloat, done: Bool) {
        let room = frameView.bounds.width - Self.dividerWidth
        if room > 0 {
            if dividerResizing.isEmpty {
                dividerResizing = sides.compactMap(\.webView)
                dividerResizing.forEach { $0.viewWillStartLiveResize() }
            }
            let left = frameView.convert(NSPoint(x: x, y: 0), from: self).x - Self.dividerWidth / 2
            splitRatio = SplitLayout.clamped(Double(left / room))
        }
        if done {
            layoutSubtreeIfNeeded()
            // The very pages told it began, whatever the sides show now: a side closed or swapped mid-drag (or no room
            // left to let go in) left a page in a live resize for good, its relayouts held back.
            let told = dividerResizing
            dividerResizing = []
            told.forEach { $0.viewDidEndLiveResize() }
            if room > 0 { onRatioChanged(splitRatio) }
        }
    }
    private var dividerResizing: [WKWebView] = []

    /// Split View opening, closing or its sides swapping: a quick cross-fade rather than a jump (still with Reduce Motion).
    private func crossFade() {
        guard !Motion.reduced, window != nil, let layer = frameView.layer else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "splitChange")
    }

    /// A double-click on the divider: both sides the same width again, easing there.
    private func resetDivider() {
        splitRatio = SplitLayout.even
        Motion.animate(Motion.quick) { [self] in layoutSides(in: frameView.bounds, animated: true) }
        onRatioChanged(splitRatio)
    }

    /// The start page over an empty tab's side. In Split View each empty side has its own (one
    /// start page moving to whichever side was active left the other side a blank panel).
    private var overlays: [TabID: NSView] = [:]
    /// The selected tab's side shows a start page.
    var overlayShown: Bool { activeID.flatMap { overlays[$0] } != nil }
    /// The tabs on screen now: the selected one, or Split View's two (left first).
    var shownTabIDs: [TabID] { sides.compactMap { $0.isHidden ? nil : $0.tabID } }

    /// The selected tab's start page (nil: none). Outside Split View it's the only one there is.
    func setOverlay(_ view: NSView?) {
        guard let id = activeID else { clearOverlays(); return }
        if split == nil {
            for (other, shown) in overlays where other != id { shown.removeFromSuperview() }
            overlays = overlays.filter { $0.key == id }
        }
        setOverlay(view, forTab: id)
    }

    /// A start page over one tab's side (nil takes it away). A view is over one side at a time.
    func setOverlay(_ view: NSView?, forTab id: TabID) {
        if let old = overlays[id], old !== view { old.removeFromSuperview() }
        if let view { for (other, shown) in overlays where shown === view && other != id { overlays[other] = nil } }
        overlays[id] = view
        placeOverlays()
    }

    func overlay(forTab id: TabID) -> NSView? { overlays[id] }

    private func clearOverlays() {
        overlays.values.forEach { $0.removeFromSuperview() }
        overlays = [:]
    }

    /// Each start page over its own tab's side, and off screen while its tab isn't showing.
    private func placeOverlays() {
        for (id, overlay) in overlays {
            guard let side = sides.first(where: { !$0.isHidden && $0.tabID == id }) else {
                overlay.removeFromSuperview()
                continue
            }
            let host = side.content
            guard overlay.superview !== host else { continue }
            overlay.removeFromSuperview()
            overlay.frame = host.bounds
            overlay.autoresizingMask = [.width, .height]
            host.addSubview(overlay, positioned: .below, relativeTo: side.dropHighlight)
        }
    }


    func webView(for id: TabID) -> WKWebView? { webViews[id] }

    /// The pointer is resting on a tab: its page is readied in the main side, so choosing it shows it at once. Not
    /// in Split View (either side could take it), and nothing for a sleeping tab (it has no page yet).
    func ready(_ id: TabID) {
        guard split == nil, id != activeID, let page = webViews[id] else { return }
        sides[0].ready(page)
    }

    /// A waking tab's picture over its page, on whichever side shows it.
    func showStandIn(_ image: NSImage, for id: TabID) {
        sides.first { !$0.isHidden && $0.tabID == id && $0.webView === webViews[id] }?.showStandIn(image)
    }

    func dropStandIn(for id: TabID) { for side in sides where side.tabID == id { side.dropStandIn() } }

    /// The Mac is short of memory: pages kept hidden in the window go, but for the last one, for the next five minutes.
    func keepFewerPages() {
        SplitSide.leanUntil = Date().addingTimeInterval(300)
        for side in sides { side.trimKept() }
    }

    func add(_ webView: WKWebView, for id: TabID) { put(webView, for: id) }

    private func put(_ webView: WKWebView, for id: TabID) {
        if let old = webViews[id] { tabIDs[ObjectIdentifier(old)] = nil }
        webViews[id] = webView
        tabIDs[ObjectIdentifier(webView)] = id
    }

    /// Puts a different web view in a tab's place (a page loaded ahead by Head Start).
    func replace(_ id: TabID, with webView: WKWebView) {
        let wasShown = sides.contains { $0.tabID == id && $0.webView != nil }
        remove(id)
        put(webView, for: id)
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
        let swapped = split != nil && self.split != nil && split?.left == self.split?.right && split?.right == self.split?.left
        if changed || swapped { crossFade() }
        self.split = split
        activeID = id
        let ids: [TabID?] = split.map { [$0.left, $0.right] } ?? [id, nil]
        // The page you were typing in, so it keeps the keyboard if it's still showing (Swap Sides
        // takes both pages out and puts them back).
        var focusedView = window?.firstResponder as? NSView
        while let view = focusedView, !(view is WKWebView) { focusedView = view.superview }
        let focused = (focusedView as? WKWebView).flatMap { tabIDs[ObjectIdentifier($0)] == nil ? nil : $0 }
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
            side.needsLayout = true
        }
        placeOverlays()
        if let focused, focused.superview != nil, !focused.isHidden, window?.firstResponder !== focused {
            window?.makeFirstResponder(focused)
        }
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
        tabIDs[ObjectIdentifier(webView)] = nil
        for side in sides where side.webView === webView { leave(side) }
        for side in sides { side.forget(webView) }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
        // End the page now, as Safari does when a tab closes, so WebKit never keeps a page whose
        // view has gone (with 250 tabs, a GPU restart then crashed resetting such a page).
        WebKitExtras.close(webView)
        PagePool.letGoSoon()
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
    var inSplit = false {
        didSet {
            guard inSplit != oldValue else { return }
            controls.isHidden = !inSplit
            if !inSplit { showControls(false) }
            needsLayout = true   // puts the controls in their place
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

    /// Pages you were just on stay in the window, hidden, rather than leaving it: putting a page
    /// back into a window makes WebKit wait for its process to draw it again (up to a quarter of a
    /// second, on the main thread), which was most of the stutter switching tabs. As many as the
    /// performance mode keeps (8 in Cruise), fewer once the Mac is short of memory: each page in the
    /// window hears about every change of the window's state.
    private var kept: [WKWebView] = []
    /// Short of memory: only the page on screen and one behind it, for five minutes after the Mac last said so.
    static var leanUntil = Date.distantPast
    private static var keptLimit: Int { Date() < leanUntil ? 1 : PerformanceMode.current.keptInWindow }

    /// A sleeping tab's picture over its page while it wakes (TabStandIns).
    private var standIn: StandInView?

    func showStandIn(_ image: NSImage) {
        standIn?.removeFromSuperview()
        standIn = nil
        // Taken at another width (Split View, a card aside, the sidebar, a resize): the page will lay out differently,
        // and a scaled picture jumped as it gave way. A blank card, as before, rather than the wrong picture.
        guard abs(image.size.width - content.bounds.width) <= 2, abs(image.size.height - content.bounds.height) <= 2 else { return }
        let view = StandInView()
        view.onTouch = { [weak self] in self?.dropStandIn(now: true) }
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignTop
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view, positioned: .below, relativeTo: dropHighlight)
        standIn = view
    }

    /// The page has drawn: its picture fades away over it (at once with Reduce Motion, or `now`).
    func dropStandIn(now: Bool = false) {
        guard let view = standIn else { return }
        standIn = nil
        view.isLeaving = true   // the page's now: clicks and scrolls go to it while the picture fades
        guard !now, !Motion.reduced, window != nil else { view.removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { view.removeFromSuperview() } })
    }

    func setPage(_ page: WKWebView?) {
        if page !== webView { dropStandIn(now: true) }   // another tab's page: its picture was never this one's
        if let old = webView, old !== page {
            // Typing must never go to a page you can't see.
            if let window, let responder = window.firstResponder as? NSView, responder === old || responder.isDescendant(of: old) {
                window.makeFirstResponder(page)
            }
            old.isHidden = true
            old.autoresizingMask = []   // not resized with the window while hidden
            kept.removeAll { $0 === old }
            kept.insert(old, at: 0)
        }
        webView = page
        if readied === page { readied = nil }   // chosen: it's the page on show now
        if let page {
            kept.removeAll { $0 === page }
            page.frame = content.bounds
            page.autoresizingMask = [.width, .height]
            if page.superview !== content { content.addSubview(page, positioned: .below, relativeTo: nil) }
            page.isHidden = false
        }
        // Beyond the last few, and any that moved to the other side meanwhile, let go as before. Not on the way to
        // another page (nil first, then the next): the page about to be shown could be the one let go, and was put
        // straight back, waiting for WebKit to draw it again.
        if page != nil { trimKept() }
    }

    /// The one page got ready for a tab the pointer is resting on: in its own place, so resting on a few tabs in turn
    /// never pushes out the pages you really visited last.
    private var readied: WKWebView?

    /// Gets a page you're about to go to ready (the pointer resting on its tab): it goes into the window now, hidden,
    /// so the wait for its process happens before the click rather than after it. One at a time.
    func ready(_ page: WKWebView) {
        guard page !== webView, page !== readied else { return }
        guard page.superview == nil else { return }   // already in the window (kept here) or on the other side
        letGoReadied()
        page.isHidden = true
        page.autoresizingMask = []
        page.frame = content.bounds
        content.addSubview(page, positioned: .below, relativeTo: nil)
        readied = page
    }

    /// The page got ready but never chosen leaves the window again.
    private func letGoReadied() {
        guard let page = readied else { return }
        readied = nil
        if page !== webView, !kept.contains(where: { $0 === page }), page.superview === content { page.removeFromSuperview() }
    }

    /// Lets go of the pages kept beyond today's limit (the Mac short of memory, or a leaner mode chosen).
    func trimKept() {
        if Date() < Self.leanUntil { letGoReadied() }
        kept.removeAll { $0.superview !== content }
        while kept.count > Self.keptLimit, let last = kept.popLast() { last.removeFromSuperview() }
    }

    /// A page closing or going to sleep: gone from this side altogether.
    func forget(_ page: WKWebView) {
        if readied === page { readied = nil }
        kept.removeAll { $0 === page }
        if webView === page { webView = nil }
    }

    /// Each side its own rounded card in Split View.
    func setCard(_ card: Bool, radius: CGFloat) {
        isCard = card
        layer?.cornerRadius = card ? radius : 0
        updateBorder()
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderWidth = isCard ? 1 : 0
            layer?.borderColor = Design.divider.cgColor
            dropHighlight.layer?.borderColor = Brand.mark.withAlphaComponent(0.75).cgColor
            dropHighlight.layer?.backgroundColor = Brand.mark.withAlphaComponent(0.10).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    func showDropHighlight(_ on: Bool) {
        guard on != highlightOn else { return }
        highlightOn = on
        if on { dropHighlight.isHidden = false }
        // Hidden only once it has faded (hiding it at once cut the fade-out short), and not if
        // the drag came back meanwhile.
        NSAnimationContext.runAnimationGroup({ [dropHighlight] context in
            context.duration = Motion.reduced ? 0 : Motion.quick
            dropHighlight.animator().alphaValue = on ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { if let self, !self.highlightOn { self.dropHighlight.isHidden = true } }
        })
    }
    private var highlightOn = false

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
        if inSplit {   // hidden otherwise, and working out their size at every step of a resize was work for nothing
            let size = controls.fittingSize
            controls.frame = backingAlignedRect(NSRect(x: (bounds.width - size.width) / 2, y: bounds.height - size.height - Design.Space.s,
                                                       width: size.width, height: size.height), options: .alignAllEdgesNearest)
        }
        // Inset an empty side (before its first layout) and the result is a null rectangle, out at
        // infinity, which Auto Layout complains about: an empty side has an empty highlight.
        let inset = content.bounds.insetBy(dx: 3, dy: 3)
        dropHighlight.frame = inset.isNull ? .zero : inset
        // The top band moves only when the side's size does: remaking it on every layout (every
        // frame of a window resize) was work for nothing, and flickered the control.
        if bounds.size != bandSize { bandSize = bounds.size; updateTrackingAreas() }
    }
    private var bandSize = NSSize.zero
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

    /// Out of sight, it takes no clicks: with the pointer already in the band when the split opened (no "entered" came),
    /// a click at the top of a side hit an invisible Swap Sides or Close This Side. (VoiceOver and the keyboard still reach it.)
    override func hitTest(_ point: NSPoint) -> NSView? { alphaValue < 0.5 ? nil : super.hitTest(point) }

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

/// The frosted sheet behind the whole browser window, blurring what's behind the window (never the page, which stays
/// solid, so scrolling costs nothing extra). 65% frost and 35% desktop, the same in light and dark (`cover`).
/// Plain when the window isn't in front and solid with Reduce Transparency, as Finder's sidebar.
final class WindowFrost: NSVisualEffectView {
    /// How much of the desktop the frost hides (the owner's figure, 19 December 2026).
    static let cover: CGFloat = 0.65

    /// The frost's own shade, and how much the full-screen material hides by itself: its blur under a wash of this shade
    /// (read from its layers on macOS 26: 50% in the dark, 48% in the light). A veil of the same shade makes up the rest.
    /// The sidebar's material was 80% and 84%, too solid to thin, so it can't be used for either.
    private static func shade(dark: Bool) -> (white: CGFloat, hides: CGFloat) { dark ? (0.157, 0.50) : (0.965, 0.48) }
    private static func veilStrength(dark: Bool) -> CGFloat { 1 - (1 - cover) / (1 - shade(dark: dark).hides) }

    private let tint: NSColor?

    /// `tint`: a colour for the veil in place of the frost's own shade (Private Browsing's purple).
    init(tint: NSColor? = nil) {
        self.tint = tint
        super.init(frame: .zero)
        material = .fullScreenUI
        blendingMode = TestHooks.value("UFOLIO_SCROLL_VARIANT") == "nofrost" ? .withinWindow : .behindWindow   // scripts/measure-scroll.sh
        state = .followsWindowActiveState
        // Made now, so it sits under everything added later (the window's split view). Added the first time a
        // site had a colour, it went on top of the whole window: a coloured film over the page that took every click.
        veil.wantsLayer = true
        addSubview(veil)
        paintVeil()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paintVeil()
    }

    /// The site in front's colour (Show website colour): the veil takes it, a little stronger, so the frost still shows.
    var siteColor: NSColor? { didSet { if siteColor != oldValue { paintVeil() } } }

    /// One layer for all three (it was one for private windows and another for a site's colour).
    private func paintVeil() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let colour = siteColor?.withAlphaComponent(WebsiteColor.strength)
            ?? (tint ?? NSColor(white: Self.shade(dark: dark).white, alpha: 1)).withAlphaComponent(Self.veilStrength(dark: dark))
        guard let layer = veil.layer else { return }
        // A cross-fade, as the tab's glass glides (it changed in one frame, the whole window's tint at once). Not while
        // it isn't on screen, nor with Reduce Motion.
        if !Motion.contentStill, window?.isVisible == true, let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor,
           !CFEqual(from, colour.cgColor) {
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = from
            fade.toValue = colour.cgColor
            fade.duration = 0.28
            fade.timingFunction = Motion.glide
            layer.add(fade, forKey: "tint")
        }
        layer.backgroundColor = colour.cgColor
    }
    private let veil = PassThroughView()

    /// A coloured layer that never takes the pointer.
    private final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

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
