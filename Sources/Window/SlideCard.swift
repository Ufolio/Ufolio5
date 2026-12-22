import AppKit
import SwiftUI

/// A slide-out the page can move aside for, with the card beneath it on the window's own frosting (WebContainer does the
/// moving): Force Field on the right, History and Bookmarks on the left.
@MainActor
protocol AsideCard: NSView {
    var isOpen: Bool { get }
    var prefersAside: Bool { get }
    var isAside: Bool { get }
    var onAsideMove: () -> Void { get set }
    func setAside(_ aside: Bool)
    func matchWindow()
    func open()
}

/// A card that slides out over the page's right edge, as History and Bookmarks' does over its left (the same frosted
/// card, the same glide): Force Field's, from the shield button. The page underneath never changes size. A click on
/// the page, Esc, or the button again puts it away.
///
/// Force Field's `prefersAside`: where there's room, the page moves aside instead and the card sits beneath it, on the
/// window's own frosting, uncovered as the page goes (WebContainer moves the page). The page can be used beside it, so
/// only Esc and the button put it away.
@MainActor
final class SlideCard: NSView, AsideCard {
    /// Every slide-out's width, so they're all alike (SlideOut.width).
    static var width: CGFloat { SlideOut.width }
    /// The gap between the card and the page's edges.
    private static let inset: CGFloat = 8

    private let card: CardBody = {
        let card = CardBody()
        card.plainCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]   // the window's side, on the right
        card.plainRadius = 12
        return card
    }()
    private let width: CGFloat
    private var host: NSHostingView<AnyView>?
    private(set) var isOpen = false
    /// The card went away (a click on the page, Esc, the button): for the toolbar button and anything waiting on it.
    var onClose: () -> Void = {}
    var prefersAside = false
    /// Beneath the page, which has moved over for it, rather than over the page. Set by WebContainer.
    private(set) var isAside = false
    /// Opened or put away while aside: the page moves (WebContainer).
    var onAsideMove: () -> Void = {}

    func setAside(_ aside: Bool) {
        guard aside != isAside else { return }
        isAside = aside
        card.plain = aside
        matchWindow()
        needsLayout = true
    }
    /// Aside, it's on the window's frosting, so it's light or dark as that is. The page area it's in keeps the app's own
    /// look when the window takes a site's colour (paintWebsiteColor), which left white words on a light window.
    func matchWindow() { card.appearance = isAside ? window?.appearance : nil }
    nonisolated(unsafe) private var clickMonitor: Any?
    nonisolated(unsafe) private var keyMonitor: Any?
    /// A window closed with the card out never takes it out of the window first: its two watchers stayed, run on every
    /// click and key for the rest of the session.
    deinit {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    init(width: CGFloat, label: String) {
        self.width = width
        super.init(frame: .zero)
        // Covers the page exactly (WebContainer keeps it there): it clips the card as it slides in from the page's
        // edge, and lets every click outside the card through to the page.
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        isHidden = true
        setAccessibilityHidden(true)
        card.setAccessibilityLabel(label)
        addSubview(card)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// What the card shows: scrolls when it's taller than the page, and sits at the top when it's shorter. `fillsHeight`:
    /// a shorter one is offered the card's whole height, so what it puts under a Spacer sits at the card's foot.
    func setContent<V: View>(_ view: V, fillsHeight: Bool = false) {
        let root = AnyView(GeometryReader { box in
            ScrollView { view.frame(maxWidth: .infinity, minHeight: fillsHeight ? box.size.height : nil, alignment: .top) }
                .scrollIndicators(.automatic)
        }.brandTint())
        if let host { host.rootView = root; return }
        host = card.setContent(root)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isOpen else { return nil }
        // Anywhere on the card is the card's: its empty spots (between rows, its margins) found nothing under them
        // and let the click through to the page behind.
        guard card.frame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point) ?? card
    }

    // MARK: Showing it

    /// The page's corner radius: the card's corners are concentric with it.
    var pageRadius: CGFloat = 12 {
        didSet {
            guard pageRadius != oldValue else { return }
            layer?.cornerRadius = pageRadius
            card.radius = max(pageRadius - Self.inset, 10)
            card.plainRadius = pageRadius   // aside: round on the window's side, as Bookmarks' is on its own
        }
    }
    private var sliding = false
    /// Counts each slide out or back: only the latest one's end stops `sliding`. Put away mid-slide (or brought back
    /// out as it went), the first slide's end said it was over while the second still ran, and the next layout snapped
    /// the card to its end.
    private var slides = 0

    /// Where the card sits while it's out: down the page's right edge, the page's height.
    private var shownFrame: NSRect {
        if isAside { return backingAlignedRect(NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height), options: .alignAllEdgesNearest) }
        let w = min(width, bounds.width - Self.inset * 2)
        return backingAlignedRect(NSRect(x: bounds.width - Self.inset - w, y: Self.inset, width: w,
                                         height: max(0, bounds.height - Self.inset * 2)), options: .alignAllEdgesNearest)
    }
    /// Just past the page's right edge, shadow and all.
    private var hiddenFrame: NSRect { shownFrame.offsetBy(dx: bounds.width - shownFrame.minX + 32, dy: 0) }

    override func layout() {
        super.layout()
        guard !sliding else { return }
        // Put away, it waits just past the right edge, so it always slides in from there (it sat at the bottom-left
        // corner until first opened, and the first slide came from the left).
        card.frame = isOpen || isAside ? shownFrame : hiddenFrame
    }

    /// Slides out over the page's right edge: quick off the mark, gliding gently into place.
    func open() {
        guard !isOpen else { return }
        isOpen = true
        isHidden = false
        setAccessibilityHidden(false)
        watchClicksAndKeys()
        if isAside {   // it's already there; the page uncovers it
            slides += 1
            sliding = false
            card.frame = shownFrame
            card.alphaValue = 0
            Motion.animate(0.24) { [card] in card.animator().alphaValue = 1 }
            onAsideMove()
            return
        }
        if Motion.guideStill {   // slides, as History and Bookmarks' does, unless Reduce Motion is on
            // Brought back mid-slide away (Reduce Motion switched on meanwhile): that slide's end no longer counts, as
            // LibraryCard's.
            slides += 1
            sliding = false
            card.frame = shownFrame
            card.alphaValue = 0
            Motion.animate(Motion.quick) { [card] in card.animator().alphaValue = 1 }
            return
        }
        card.alphaValue = 1
        // Brought back while still going: it turns round where it is (it jumped off the edge first, then slid in again).
        var start = hiddenFrame
        if sliding, let layer = card.layer, let now = layer.presentation() { start.origin.x = card.frame.minX + (now.frame.minX - layer.frame.minX) }
        card.frame = start
        CATransaction.flush()   // the slide starts from there, not from wherever the card was last drawn
        sliding = true
        slides += 1
        let slide = slides
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.34
            context.timingFunction = Motion.glide
            card.animator().frame = shownFrame
        }, completionHandler: { MainActor.assumeIsolated { [weak self] in
            guard let self, self.slides == slide else { return }
            self.sliding = false
            self.needsLayout = true
        } })
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        stopWatching()
        if card.hasFocus { window?.makeFirstResponder(nil) }
        setAccessibilityHidden(true)
        let done = { [weak self] in
            guard let self, !self.isOpen else { return }
            self.isHidden = true
            self.card.alphaValue = 1
            // Put away, it stops watching what it showed (the panel kept redrawing for every change while hidden).
            // Every way to open it sets its content first (showForceField).
            self.host?.rootView = AnyView(EmptyView())
        }
        if isAside {
            onAsideMove()
            if Motion.guideStill { done() } else {
                slides += 1
                let slide = slides
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.2
                    card.animator().alphaValue = 0
                }, completionHandler: { MainActor.assumeIsolated { [weak self] in
                    guard self?.slides == slide else { return }
                    done()
                } })
            }
        } else if Motion.guideStill {
            done()
        } else {
            sliding = true
            slides += 1
            let slide = slides
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.9, 0.6)
                card.animator().frame = hiddenFrame
            }, completionHandler: { MainActor.assumeIsolated { [weak self] in
                guard let self, self.slides == slide else { return }   // brought back out meanwhile
                self.sliding = false
                done()
            } })
        }
        onClose()
    }

    /// While it's out: a click on the page puts it away (the click still reaches the page), as does Esc. Clicks in the
    /// toolbar are left alone, so the button can do it itself.
    private func watchClicksAndKeys() {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let window = event.window, point = event.locationInWindow, type = event.type
            MainActor.assumeIsolated {
                guard let self, self.isOpen, !self.isAside, let window, window === self.window else { return }
                // The toolbar too: a click there puts it away at once (it was left out). Its own button then sees
                // `justClosedFromToolbar`, so the same click doesn't bring it straight back.
                let inToolbar = point.y > window.contentLayoutRect.maxY
                let outside = !inToolbar && !self.card.frame.contains(self.convert(point, from: nil))
                // A press there, not a release: a drag begun on the card (selecting its text, say) let go over the
                // toolbar put the card away under it.
                if inToolbar, type != .leftMouseUp {
                    self.closedFromToolbar = ProcessInfo.processInfo.systemUptime
                    self.close()
                    return
                }
                switch type {
                case .leftMouseDown: self.pressedOutside = outside ? point : nil
                case .leftMouseUp:
                    if let down = self.pressedOutside, outside, hypot(point.x - down.x, point.y - down.y) < 6 { self.close() }
                    self.pressedOutside = nil
                default: if outside { self.close() }
                }
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let isEsc = event.keyCode == 53, window = event.window
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isOpen, isEsc, window === self.window else { return false }
                // Composing (Japanese, Chinese) in one of the card's own fields: Esc cancels that, not the card.
                if (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
                // Typing in the address field (or any field outside the card): Esc is the field's, to put its text back.
                if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor, !editor.isDescendant(of: self) { return false }
                // Beside the page, the page can be used as it is: Esc there is the page's (a photo's lightbox, a site's
                // own box), not the card's.
                if self.isAside, let focus = window?.firstResponder as? NSView, !focus.isDescendant(of: self) { return false }
                self.close()
                return true
            }
            return used ? nil : event
        }
    }

    private var pressedOutside: NSPoint?
    /// When a click in the toolbar last put it away: the button under that click mustn't open it again.
    /// By the Mac's running time, not the clock (set back, the button wouldn't open it again until it caught up).
    private var closedFromToolbar: TimeInterval?
    var justClosedFromToolbar: Bool { closedFromToolbar.map { ProcessInfo.processInfo.systemUptime - $0 < 0.6 } ?? false }

    private func stopWatching() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        clickMonitor = nil
        keyMonitor = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopWatching() }
        super.viewWillMove(toWindow: newWindow)
    }

    /// Put back in a window while still out: clicks and Esc are watched again (they stopped as it left, and the card
    /// then couldn't be put away by a click on the page or Esc).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, isOpen, clickMonitor == nil { watchClicksAndKeys() }
    }
}
