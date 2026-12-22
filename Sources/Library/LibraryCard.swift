import AppKit
import SwiftUI

/// History and Bookmarks as a card that slides out over the left edge of the page (as Ufolio2's
/// did), in either layout, from the book button. A click on the page, Esc or the book button puts it away.
///
/// Where there's room, the page moves aside instead and the card sits beneath it, as Force Field's does on the right
/// (SlideCard): the page can be used beside it, so only Esc and the book button put it away.
@MainActor
final class LibraryCard: NSView, AsideCard {
    static var width: CGFloat { SlideCard.width }   // all slide-outs alike
    /// The gap between the card and the page's edges.
    private static let inset: CGFloat = 8

    private let card = CardBody()
    private let model: LibraryModel
    private(set) var isOpen = false
    /// The card went away by itself (a click on the page, Esc, a page opened): for the book button.
    var onClose: () -> Void = {}
    let prefersAside = true
    private(set) var isAside = false
    var onAsideMove: () -> Void = {}

    func setAside(_ aside: Bool) {
        guard aside != isAside else { return }
        isAside = aside
        card.plain = aside
        matchWindow()
        needsLayout = true
    }
    func matchWindow() { card.appearance = isAside ? window?.appearance : nil }
    nonisolated(unsafe) private var clickMonitor: Any?
    nonisolated(unsafe) private var keyMonitor: Any?
    /// A window closed with the card out never takes it out of the window first (as SlideCard's): its two watchers
    /// stayed, run on every click and key for the rest of the session.
    deinit {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    init(model: LibraryModel, canSave: Bool = true, open: @escaping (URL, _ newTab: Bool) -> Void, openAll: @escaping ([URL]) -> Void) {
        self.model = model
        super.init(frame: .zero)
        // This view covers the page exactly (WebContainer keeps it there): it clips the card as it
        // slides in from the page's edge (never over the sidebar), and lets every click outside the
        // card through to the page.
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        isHidden = true
        setAccessibilityHidden(true)
        addSubview(card)
        // Put away, it stops re-sorting History as you browse (it's sorted afresh as it opens).
        model.isShowing = { [weak self] in self?.isOpen ?? false }
        model.groupsTrips = true
        card.setContent(SidebarLibraryView(model: model, open: { [weak self] url, newTab in
            open(url, newTab)
            // A page opened here: put the card away to show it. One opened behind (⌘) keeps it out, as does a page in
            // full view beside it.
            if !newTab, self?.isAside != true { self?.close() }
        }, openAll: openAll, close: { [weak self] in self?.close() }, canSave: canSave).brandTint())
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isOpen else { return nil }
        // `point` is in the container's coordinates; the card's frame is in this view's.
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
            layer?.cornerRadius = pageRadius   // the card's shadow stays inside the page's own corners
            card.radius = max(pageRadius - Self.inset, 10)
            card.plainRadius = pageRadius   // as the page beside it
        }
    }
    private var sliding = false
    /// Counts each slide out or back, as SlideCard's: only the latest one's end counts.
    private var slides = 0

    /// Where the card sits while it's out: down the page's left edge, the page's height.
    private var shownFrame: NSRect {
        if isAside { return backingAlignedRect(NSRect(x: 0, y: 0, width: Self.width - Self.inset, height: bounds.height), options: .alignAllEdgesNearest) }
        return backingAlignedRect(NSRect(x: Self.inset, y: Self.inset, width: min(Self.width, bounds.width - Self.inset * 2),
                                  height: max(0, bounds.height - Self.inset * 2)), options: .alignAllEdgesNearest)
    }
    /// Just past the page's left edge, shadow and all.
    private var hiddenFrame: NSRect { shownFrame.offsetBy(dx: -(shownFrame.maxX + 32), dy: 0) }

    /// The window was resized, or the page moved (the sidebar shown or hidden): the card follows.
    override func layout() {
        super.layout()
        if isOpen || isAside, !sliding { card.frame = shownFrame }
    }

    /// Slides out over the page's left edge: quick off the mark, gliding gently into place.
    func open() {
        guard !isOpen else { return }
        isOpen = true
        model.refresh()
        isHidden = false
        setAccessibilityHidden(false)
        watchClicksAndKeys()
        slides += 1
        let slide = slides
        if isAside {   // it's already there; the page uncovers it
            sliding = false
            card.frame = shownFrame
            card.alphaValue = 0
            Motion.animate(0.24) { [card] in card.animator().alphaValue = 1 }
            onAsideMove()
            return
        }
        if Motion.guideStill {   // slides, like the setup guide (the owner's call), unless Reduce Motion is on
            // Brought back mid-slide away (Reduce Motion switched on meanwhile): that slide's end no longer counts, so
            // `sliding` stayed set and the card stopped following the window as it was resized.
            sliding = false
            card.frame = shownFrame
            card.alphaValue = 0
            Motion.animate(Motion.quick) { [card] in card.animator().alphaValue = 1 }
            return
        }
        card.alphaValue = 1
        // Brought back while still going: it turns round where it is, as Force Field's does.
        var start = hiddenFrame
        if sliding, let layer = card.layer, let now = layer.presentation() { start.origin.x = card.frame.minX + (now.frame.minX - layer.frame.minX) }
        card.frame = start
        sliding = true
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
        if card.hasFocus { window?.makeFirstResponder(nil) }   // the search field lets go; the page keeps its own focus
        setAccessibilityHidden(true)
        let done = { [weak self] in
            guard let self, !self.isOpen else { return }
            self.isHidden = true
            self.card.alphaValue = 1
            self.model.search = ""
        }
        slides += 1
        let slide = slides
        if isAside { onAsideMove() }
        if Motion.guideStill {
            done()
        } else if isAside {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.2
                card.animator().alphaValue = 0
            }, completionHandler: { MainActor.assumeIsolated { [weak self] in
                if self?.slides == slide { done() }
            } })
        } else {
            sliding = true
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

    /// While it's out: a click on the page puts it away (the click still reaches the page), as
    /// does Esc. Clicks in the toolbar are left alone, so the book button can do it itself.
    private func watchClicksAndKeys() {
        // A left click puts it away as the button comes up, not down: pressing on a link to drag it into Save4Later
        // keeps the card out (a drag never sends this window the button coming up). Right and middle clicks, at once.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let window = event.window, point = event.locationInWindow, type = event.type
            MainActor.assumeIsolated {
                guard let self, self.isOpen, !self.isAside, let window, window === self.window else { return }
                // The toolbar too: a click there puts it away at once (it was left out). Its own button then sees
                // `justClosedFromToolbar`, so the same click doesn't bring it straight back.
                let inToolbar = point.y > window.contentLayoutRect.maxY
                let outside = !inToolbar && !self.card.frame.contains(self.convert(point, from: nil))
                // A press there, not a release, as SlideCard's: a drag begun on the card (selecting in its search field) let
                // go over the toolbar put the card away under it.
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
                // Composing (Japanese, Chinese) in the search field: Esc cancels that, not the card.
                if (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
                // Typing in the address field (or any field outside the card): Esc is the field's, to put its text back.
                if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor, !editor.isDescendant(of: self) { return false }
                // Beside the page, the page can be used as it is: Esc there is the page's (a photo's lightbox, a site's
                // own box), not the card's.
                if self.isAside, let focus = window?.firstResponder as? NSView, !focus.isDescendant(of: self) { return false }
                // Esc in the search field clears what's typed first (the field's own job).
                if !self.model.search.isEmpty, self.card.hasFocus { return false }
                self.close()
                return true
            }
            return used ? nil : event
        }
    }

    /// Where a left click outside the card began (it closes the card if it's let go there).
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

    /// Back in a window while still out (its page moved to another window): it watches again, or neither a click on
    /// the page nor Esc put it away.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, isOpen, clickMonitor == nil { watchClicksAndKeys() }
    }
}

/// The card itself: Liquid Glass on macOS 26 (as the toolbar and tabs are), so it floats over the page as the
/// system's own panels do; before that, flat frosted glass with a pale wash, a fine edge and a soft shadow. Force
/// Field's slide-out (SlideCard) is the same card.
@MainActor
final class CardBody: NSView {
    private let clip = NSView()
    private let frost = NSVisualEffectView()
    /// The glass (macOS 26): it holds the card's contents, and draws its own edge and depth.
    private var glass: NSView?
    private var host: NSView?
    var radius: CGFloat = 12 { didSet { needsLayout = true } }
    /// No surface of its own: its contents straight on the window's frosting (Force Field, with the page moved aside).
    var plain = false {
        didSet {
            guard plain != oldValue else { return }
            placeHost()
            glass?.isHidden = plain
            clip.isHidden = plain
            styleForAppearance()
            needsLayout = true
        }
    }
    /// Its corners while plain.
    var plainRadius: CGFloat = 0 { didSet { if plainRadius != oldValue { needsLayout = true } } }
    /// Which corners are round while plain: the window's side only. The side against the page stays square, as Force
    /// Field's does (rounded there, Bookmarks' glow curved away beside the page, the other way from Force Field's).
    var plainCorners: CACornerMask = [.layerMinXMinYCorner, .layerMinXMaxYCorner] { didSet { needsLayout = true } }
    private func placeHost() {
        guard let host else { return }
        if #available(macOS 26.0, *), let glass = glass as? NSGlassEffectView {
            if plain { glass.contentView = nil; host.translatesAutoresizingMaskIntoConstraints = true; addSubview(host) } else { host.removeFromSuperview(); glass.contentView = host }
        } else {
            (plain ? self : clip).addSubview(host)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOffset = CGSize(width: 0, height: -6)
        layer?.shadowRadius = 18
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerCurve = .continuous
        clip.layer?.borderWidth = 0.5
        frost.material = .popover
        frost.blendingMode = .withinWindow
        // Frosted even while another app is in front (following the window turned it flat grey).
        frost.state = .active
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            addSubview(glass)
            self.glass = glass
        } else {
            addSubview(clip)
            clip.addSubview(frost)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Library")   // it shows Save4Later too
        styleForAppearance()
    }
    required init?(coder: NSCoder) { fatalError() }

    @discardableResult
    func setContent<V: View>(_ view: V) -> NSHostingView<V> {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        self.host?.removeFromSuperview()
        self.host = host
        placeHost()
        needsLayout = true
        return host
    }

    /// Whether something in the card (its search field) has the keyboard.
    var hasFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    override func layout() {
        super.layout()
        // Plain, it still has corners: the glow behind its picture runs to its edge, and stopped there square.
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = plain ? plainRadius : 0
        layer?.maskedCorners = plain ? plainCorners : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        layer?.masksToBounds = plain && plainRadius > 0
        if plain { host?.frame = bounds; layer?.shadowPath = nil; styleForAppearance(); return }
        if #available(macOS 26.0, *), let glass = glass as? NSGlassEffectView {
            glass.frame = bounds
            glass.cornerRadius = radius
            return
        }
        clip.frame = bounds
        frost.frame = clip.bounds
        host?.frame = clip.bounds
        clip.layer?.cornerRadius = radius
        styleForAppearance()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        styleForAppearance()
    }

    private func styleForAppearance() {
        guard glass == nil else { return }   // the glass has its own edge and depth
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Plain, it lies flat under the page (with no edge of its own, its words cast the shadow instead).
        layer?.shadowOpacity = plain ? 0 : dark ? 0.45 : 0.18
        clip.layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)).cgColor
        clip.layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.03) : NSColor.white.withAlphaComponent(0.35)).cgColor
    }
}
