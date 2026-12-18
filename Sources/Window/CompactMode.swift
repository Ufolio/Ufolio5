import AppKit

/// Compact Mode (tabs along the top; the ⋯ menu): the toolbar, tabs and Favourites bar step
/// aside so the page has the whole window. Push the pointer to the window's top edge and they
/// come back; they go again once the pointer has left them, unless you're typing in the address
/// field or one of their pop-ups or menus is open. ⌘L brings them back too. Not in full screen,
/// where macOS already hides the toolbar its own way.
extension BrowserWindowController {
    var isCompact: Bool {
        Prefs.bool(Prefs.compactMode) && TabLayout.current() == .top && window?.styleMask.contains(.fullScreen) != true
    }
    /// The chrome is tucked away right now.
    var chromeHidden: Bool { isCompact && !compactRevealed }

    @objc func toggleCompactMode(_ sender: Any?) {
        UserDefaults.standard.set(!Prefs.bool(Prefs.compactMode), forKey: Prefs.compactMode)
    }

    /// Brings the window in line with the setting (cheap when nothing changed: settings are written often).
    func applyCompactMode() {
        guard let window else { return }
        // In the content view, which runs to the window's top edge and resizes its subviews
        // (the window's frame view doesn't always, which left the strip a couple of points thin).
        if isCompact, compactEdge == nil, let content = window.contentView {
            CompactMenus.start()
            let edge = CompactEdge(frame: NSRect(x: 0, y: content.bounds.height - 6, width: content.bounds.width, height: 6))
            edge.autoresizingMask = [.width, .minYMargin]
            edge.onEnter = { [weak self] in self?.revealChrome() }
            content.addSubview(edge, positioned: .above, relativeTo: nil)
            compactEdge = edge
        } else if !isCompact, let edge = compactEdge {
            edge.removeFromSuperview()
            compactEdge = nil
            compactRevealed = false
            compactWatch?.invalidate()
            compactWatch = nil
        }
        container.pageUnderToolbar = isCompact
        showChrome(!chromeHidden)
    }

    /// The pointer reached the top edge (or you pressed ⌘L): the chrome comes back until it's done with.
    func revealChrome() {
        guard isCompact, !compactRevealed else { return }
        compactRevealed = true
        showChrome(true)
        // A light check, a few times a second, only while the chrome is out.
        var away = 0
        compactWatch?.invalidate()
        compactWatch = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }   // its window's gone: it stops with it
                away = self.chromeInUse ? 0 : away + 1
                if away >= 3 { self.tuckChromeAway() }   // gone about three quarters of a second
            }
        }
        compactWatch?.tolerance = 0.05
    }

    private func tuckChromeAway() {
        compactWatch?.invalidate()
        compactWatch = nil
        guard compactRevealed else { return }
        compactRevealed = false
        showChrome(!chromeHidden)
    }

    /// The pointer is over the chrome, you're typing an address, or a pop-up or menu from it is open.
    private var chromeInUse: Bool {
        guard let window else { return false }
        if CompactMenus.open || addressField.currentEditor() != nil { return true }
        if window.childWindows?.contains(where: { $0.isVisible }) == true { return true }
        let chromeHeight = window.frame.height - window.contentLayoutRect.height + 8
        let pointer = NSEvent.mouseLocation
        return window.frame.contains(pointer) && pointer.y >= window.frame.maxY - chromeHeight
    }

    private func showChrome(_ shown: Bool) {
        guard let window, let toolbar = window.toolbar else { return }
        if toolbar.isVisible != shown {
            toolbar.isVisible = shown
            for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(type)?.isHidden = !shown
            }
            updateTabBarVisibility()
            placeFavourites()
        }
        // Also when Compact Mode is turned off with the chrome out: the backing goes.
        if (compactBackdrop != nil) != (shown && isCompact) { frostChrome(shown && isCompact) }
    }

    /// The tab bar or Favourites bar came or went while the chrome is out: its backing grows or shrinks with it
    /// (it stayed the toolbar's height, the tabs drawn straight over the page).
    func refreshCompactBackdrop() {
        guard compactBackdrop != nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { if let self, self.compactBackdrop != nil { self.frostChrome(true) } }
        }
    }

    /// The page doesn't move as the chrome comes back over it, so the chrome brings its own
    /// frosted backing and hairline, like Safari's toolbar sliding down in full screen.
    private func frostChrome(_ on: Bool) {
        guard on, let window, let content = window.contentView else {
            compactBackdrop?.removeFromSuperview()
            compactBackdrop = nil
            return
        }
        let height = window.frame.height - window.contentLayoutRect.height
        let backdrop = compactBackdrop ?? {
            let view = NSVisualEffectView()
            view.material = .titlebar
            view.blendingMode = .withinWindow
            view.state = .followsWindowActiveState
            view.autoresizingMask = [.width, .minYMargin]
            let line = NSBox()
            line.boxType = .separator
            line.autoresizingMask = [.width, .maxYMargin]
            view.addSubview(line)
            content.addSubview(view, positioned: .above, relativeTo: nil)
            compactBackdrop = view
            return view
        }()
        backdrop.frame = NSRect(x: 0, y: content.bounds.height - height, width: content.bounds.width, height: height)
        backdrop.subviews.first?.frame = NSRect(x: 0, y: 0, width: backdrop.bounds.width, height: 1)
    }
}

/// Whether any menu is open (one from the chrome keeps it showing while you choose).
@MainActor
enum CompactMenus {
    private(set) static var open = false
    private static let watch: [NSObjectProtocol] = {
        let center = NotificationCenter.default
        return [center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { open = true } },
                center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { open = false } }]
    }()
    static func start() { _ = watch }
}

/// The strip along the window's top edge that brings the chrome back. Clicks go through it, so
/// the window can still be dragged by its top.
private final class CompactEdge: NSView {
    var onEnter: () -> Void = {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onEnter() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
