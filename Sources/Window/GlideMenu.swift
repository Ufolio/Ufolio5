import AppKit

/// Ufolio's gliding menu for toolbar buttons (⋯, and others that want it): any NSMenu, shown as a
/// frosted panel that glides out of its button and draws back into it when done (Motion.glideIn, glideOut).
/// It reads the menu as built (titles, symbols, shortcuts, checkmarks, badges, submenus, rows
/// with their own view) and runs items as a menu would. Arrow keys, Return, Esc and typing a
/// name work; VoiceOver hears a menu. Simply there, and gone, with Reduce Motion. Right-click menus stay
/// the system's.
@MainActor
final class GlideMenu: NSObject {
    /// Opens `menu` under `anchor` (a toolbar button). Clicking the same button while it's open
    /// closes it, as a menu button does.
    static func show(_ menu: NSMenu, from anchor: NSView) {
        if let open = root, open.anchor === anchor { open.closeAll(); return }
        if let closed = lastClosed, closed.anchor.view === anchor, ProcessInfo.processInfo.systemUptime - closed.at < 0.3 { return }   // the click that closed it
        root?.closeAll()
        guard let window = anchor.window else { return }
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let glide = GlideMenu(menu: menu, parent: nil)
        glide.anchor = anchor
        root = glide
        glide.open(below: rect, in: window)
    }

    /// The one open now (a menu at a time, as the system's).
    private static var root: GlideMenu?
    /// When: the Mac's running time, not the clock (set back, the button wouldn't open its menu again until it caught up).
    private static var lastClosed: (anchor: WeakView, at: TimeInterval)?
    struct WeakView { weak var view: NSView? }

    private let menu: NSMenu
    private weak var parent: GlideMenu?
    private var child: GlideMenu?
    private weak var anchor: NSView?
    private weak var owner: NSWindow?
    private let panel: GlidePanel
    /// Where it grows from and draws back to: the button, or the row a submenu comes from (in the panel's content).
    private var source: NSPoint?
    private var rows: [GlideRow] = []
    private var highlighted: GlideRow? { didSet { oldValue?.highlighted = false; highlighted?.highlighted = true } }
    private var monitor: Any?
    private var resign: NSObjectProtocol?
    private var ownerClosing: NSObjectProtocol?
    private var submenuTimer: Timer?
    private var typed = ""
    private var typedAt = Date.distantPast

    private init(menu: NSMenu, parent: GlideMenu?) {
        self.menu = menu
        self.parent = parent
        panel = GlidePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.glide = self
    }

    // MARK: Opening and closing

    private static let inset: CGFloat = 5
    private static let radius = Design.Radius.card
    /// The highlight's corners: the one corner at its height, as a button's.
    static let rowRadius = Design.Radius.control(GlideRow.height)

    private func open(below anchorRect: NSRect, in window: NSWindow) {
        owner = window
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.delegate?.menuWillOpen?(menu)
        menu.update()   // enables items as the menu would (validateMenuItem)
        let content = build()
        let size = content.frame.size
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        // Hangs from the button: its right edge lined up with the button's in the right half of
        // the window, its left edge otherwise.
        let rightSide = anchorRect.midX > window.frame.midX
        var origin = NSPoint(x: rightSide ? anchorRect.maxX - size.width : anchorRect.minX, y: anchorRect.minY - 6 - size.height)
        origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)
        origin.y = max(origin.y, screen.minY + 4)
        present(content, at: origin, growingFrom: NSPoint(x: rightSide ? size.width - anchorRect.width / 2 : anchorRect.width / 2, y: size.height),
                 in: window)
    }

    private func openChild(of row: GlideRow) {
        guard let submenu = row.item.submenu, child?.menu !== submenu, let window = owner else { return }
        child?.close()
        let glide = GlideMenu(menu: submenu, parent: self)
        child = glide
        glide.owner = window
        submenu.delegate?.menuNeedsUpdate?(submenu)
        submenu.delegate?.menuWillOpen?(submenu)
        submenu.update()
        let content = glide.build()
        let size = content.frame.size
        let rowRect = panel.convertToScreen(row.convert(row.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        let body = panel.body
        let fitsRight = body.maxX + size.width - Self.inset < screen.maxX
        var origin = NSPoint(x: fitsRight ? body.maxX - Self.inset : body.minX - size.width + Self.inset,
                             y: rowRect.maxY + Self.inset - size.height)
        origin.y = max(origin.y, screen.minY + 4)
        glide.present(content, at: origin, growingFrom: NSPoint(x: fitsRight ? 0 : size.width, y: size.height), in: window)
    }

    private func present(_ content: NSView, at origin: NSPoint, growingFrom point: NSPoint, in window: NSWindow) {
        panel.appearance = window.effectiveAppearance   // Light or Dark as its window, not the Mac's
        // The menu, with room round it for its own shadow (the panel's is off: see GlidePanel).
        let room = GlideSurface.shadowRoom
        panel.setFrame(NSRect(origin: origin, size: content.frame.size).insetBy(dx: -room, dy: -room), display: false)
        panel.contentView = GlideSurface.shadowed(content, radius: Self.radius)
        // Every row laid out and drawn before it moves: their icons were made in the glide's first frames.
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        source = NSPoint(x: point.x + room, y: point.y + room)
        Motion.glideIn(panel, from: source)
        if parent == nil { watch() }
    }

    /// Closes this menu and its submenu (not the menu it came from).
    private func close() {
        child?.close()
        child = nil
        submenuTimer?.invalidate()
        menu.delegate?.menuDidClose?(menu)
        let panel = self.panel
        panel.parent?.removeChildWindow(panel)
        Motion.glideOut(panel, to: source) { panel.orderOut(nil) }
    }

    /// Closes the whole menu, back to the window.
    /// `outside`: closed by a click elsewhere, which may be on its own button (that click mustn't open it again). Any
    /// other close (Esc, an item chosen) leaves the button free: clicked straight after, it did nothing.
    func closeAll(outside: Bool = false) {
        guard let root = Self.root else { return }
        if let monitor = root.monitor { NSEvent.removeMonitor(monitor) }
        if let resign = root.resign { NotificationCenter.default.removeObserver(resign) }
        if let closing = root.ownerClosing { NotificationCenter.default.removeObserver(closing) }
        root.monitor = nil; root.resign = nil; root.ownerClosing = nil
        Self.root = nil
        Self.lastClosed = outside ? (WeakView(view: root.anchor), ProcessInfo.processInfo.systemUptime) : nil
        root.close()
        root.owner?.makeKey()
    }

    /// A click anywhere else, or leaving Ufolio, closes it, as a menu does.
    private func watch() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            // A click on a menu, not the clear room round it for its shadow, leaves it open.
            // A submenu's room lies over its parent's edge: a click there goes to the parent.
            let inWindow = event.locationInWindow, number = event.windowNumber
            let retarget = MainActor.assumeIsolated { () -> (window: Int, at: NSPoint)? in
                let clicked = NSApp.window(withWindowNumber: number)
                let point = clicked.map { $0.convertPoint(toScreen: inWindow) } ?? NSEvent.mouseLocation
                let menus = NSApp.windows.compactMap { $0 as? GlidePanel }.filter { $0.isVisible && !$0.ignoresMouseEvents && $0.body.contains(point) }   // not one on its way out
                guard let hit = menus.first(where: { $0 === clicked }) ?? menus.first else { self?.closeAll(outside: true); return nil }
                return hit === clicked ? nil : (hit.windowNumber, hit.convertPoint(fromScreen: point))
            }
            guard let retarget else { return event }
            return NSEvent.mouseEvent(with: event.type, location: retarget.at, modifierFlags: event.modifierFlags,
                                      timestamp: event.timestamp, windowNumber: retarget.window, context: nil,
                                      eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure) ?? event
        }
        resign = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeAll() }
        }
        // Its window closing (⌘W from the keyboard, say) closes it too: it stayed open, and kept
        // the menu, the window's items and the click watcher alive, with nothing left to close it.
        if let owner {
            ownerClosing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: owner, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeAll() }
            }
        }
    }

    // MARK: Building

    private func build() -> NSView {
        let items = menu.items.filter { !$0.isHidden }
        let metrics = GlideRow.Metrics(checks: items.contains { $0.state != .off },
                                       icons: items.contains { $0.image != nil })
        let width = max(220, items.map { $0.view?.frame.width ?? GlideRow.width(of: $0, metrics) }.max() ?? 220)
        let content = GlideContent()
        content.setAccessibilityRole(.menu)
        content.setAccessibilityLabel(menu.title)
        var y = Self.inset
        rows = []
        for item in items {
            let view: NSView
            if item.isSeparatorItem {
                view = GlideSeparator(frame: NSRect(x: Self.inset, y: y, width: width, height: 11))
            } else if let custom = item.view {
                let frame = NSRect(x: Self.inset, y: y, width: width, height: custom.frame.height)
                let holder: NSView
                if custom is GlideAdjustable {   // one the keyboard can use is a row like the others
                    let row = GlideRow(item: item, metrics: metrics, frame: frame)
                    row.glide = self
                    rows.append(row)
                    holder = row
                } else { holder = NSView(frame: frame) }
                custom.removeFromSuperview()
                custom.frame = holder.bounds
                custom.autoresizingMask = [.width]
                holder.addSubview(custom)
                view = holder
            } else {
                let row = GlideRow(item: item, metrics: metrics, frame: NSRect(x: Self.inset, y: y, width: width, height: GlideRow.height))
                row.glide = self
                rows.append(row)
                view = row
            }
            content.addSubview(view)
            y += view.frame.height
        }
        content.frame = NSRect(x: 0, y: 0, width: width + Self.inset * 2, height: y + Self.inset)
        return GlideSurface.wrap(content, radius: Self.radius)
    }

    // MARK: Using it

    func hover(_ row: GlideRow) {
        guard row.isUsable else { highlighted = nil; return }
        highlighted = row
        submenuTimer?.invalidate()
        if row.item.submenu != nil {
            submenuTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self, weak row] _ in
                MainActor.assumeIsolated { if let self, let row, self.highlighted === row { self.openChild(of: row) } }
            }
        } else if child != nil {
            submenuTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    // The pointer only crossed this row on its way into the submenu: it stays open (it shut under the
                    // pointer as you reached it, going there on a slant).
                    guard let self, let child = self.child, !child.panel.body.contains(NSEvent.mouseLocation) else { return }
                    child.close(); self.child = nil; self.panel.makeKey()
                }
            }
        }
    }

    func activate(_ row: GlideRow) {
        guard row.isUsable else { return }
        if let own = row.adjustable { own.glidePress(); say(row); return }   // the menu stays open, as when it's clicked
        if row.item.submenu != nil { openChild(of: row); child?.moveHighlight(1); return }
        let item = row.item
        closeAll()
        guard let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    private func moveHighlight(_ step: Int) {
        let usable = rows.filter(\.isUsable)
        guard !usable.isEmpty else { return }
        let now = highlighted.flatMap { usable.firstIndex(of: $0) }
        let next = now.map { ($0 + step + usable.count) % usable.count } ?? (step > 0 ? 0 : usable.count - 1)
        highlighted = usable[next]
        say(usable[next])
    }

    /// VoiceOver hears the row the keyboard is on.
    private func say(_ row: GlideRow) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let ticked = row.item.state == .on ? ", ticked" : "", opens = row.item.submenu != nil ? ", submenu" : ""
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: row.adjustable?.glideSpoken ?? row.item.title + ticked + opens,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Arrow keys, Return, Esc, and typing the start of a name. Shortcuts with ⌘ close the menu
    /// and go to the menu bar, as in a real menu.
    func handleKey(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            closeAll()
            return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
        }
        switch event.keyCode {
        case 125: moveHighlight(1)                     // ↓
        case 126: moveHighlight(-1)                    // ↑
        case 49 where !typed.isEmpty && Date().timeIntervalSince(typedAt) < 1:   // Space mid-name: part of it
            return handleTyping(" ")
        case 36, 76, 49: if let row = highlighted { activate(row) }   // Return, Enter, Space
        case 123, 124:                                 // ← and →: a row's own steps, else out of or into a submenu
            if let row = highlighted, let own = row.adjustable { own.glideStep(event.keyCode == 124 ? 1 : -1); say(row); break }
            if event.keyCode == 123 { if let parent { parent.child = nil; close(); parent.panel.makeKey() }; break }
            if let row = highlighted, row.item.submenu != nil { openChild(of: row); child?.moveHighlight(1) }
        case 53: closeAll()                            // Esc
        default:
            guard let text = event.charactersIgnoringModifiers?.lowercased(), !text.isEmpty,
                  text.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(.whitespaces).contains($0) }) else { return false }
            return handleTyping(text)
        }
        return true
    }

    /// Typing a name picks the first row that starts with it (letters a second apart start again).
    private func handleTyping(_ text: String) -> Bool {
        typed = Date().timeIntervalSince(typedAt) < 1 ? typed + text : text
        typedAt = Date()
        if let match = rows.first(where: { $0.isUsable && $0.item.title.lowercased().hasPrefix(typed) }) { highlighted = match; say(match) }
        return true
    }
}

/// A row with its own view that the keyboard can use too: ← and → step it, Return presses it. (The arrows passed over
/// the ⋯ menu's Zoom.)
@MainActor
protocol GlideAdjustable: NSView {
    func glideStep(_ by: Int)
    func glidePress()
    /// What VoiceOver says when the keyboard comes to it, or has changed it.
    var glideSpoken: String { get }
}

/// The panel a gliding menu sits in: takes the keyboard without making Ufolio's window look
/// inactive behind it.
final class GlidePanel: NSPanel {
    weak var glide: GlideMenu?
    override var canBecomeKey: Bool { true }
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        isOpaque = false
        backgroundColor = .clear
        // No window shadow: macOS works one out for the panel's square frame (and on 26 edges it
        // with a line), which showed at the rounded corners. The menu draws its own instead.
        hasShadow = false
        level = .popUpMenu
        becomesKeyOnlyIfNeeded = false
        worksWhenModal = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }
    /// The menu itself, inside the clear room for its shadow (in screen points).
    var body: NSRect { frame.insetBy(dx: GlideSurface.shadowRoom, dy: GlideSurface.shadowRoom) }
    /// ⌘ shortcuts come here first, before any keyDown: the menu stayed up over what the shortcut did.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        return MainActor.assumeIsolated { glide?.handleKey(event) } ?? false
    }
    override func keyDown(with event: NSEvent) {
        if MainActor.assumeIsolated({ glide?.handleKey(event) }) != true { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { MainActor.assumeIsolated { glide?.closeAll() } }
}

/// Rows are laid out from the top.
private final class GlideContent: NSView {
    override var isFlipped: Bool { true }
}

/// Liquid Glass on macOS 26, the menu material on 15, round-cornered.
private enum GlideSurface {
    /// Clear space round a menu for its shadow to fall in.
    static let shadowRoom: CGFloat = 24

    /// The menu with a soft shadow under it, shaped exactly to its rounded corners.
    @MainActor static func shadowed(_ menu: NSView, radius: CGFloat) -> NSView {
        let body = NSRect(origin: NSPoint(x: shadowRoom, y: shadowRoom), size: menu.frame.size)
        let whole = NSView(frame: NSRect(origin: .zero, size: body.insetBy(dx: -shadowRoom, dy: -shadowRoom).size))
        whole.wantsLayer = true
        let shadow = NSView(frame: body)
        shadow.wantsLayer = true
        if let layer = shadow.layer {
            // No more than half its size: CoreGraphics stops on a bigger corner (a menu with next to nothing in it).
            let corner = max(0, min(radius, shadow.bounds.width / 2, shadow.bounds.height / 2))
            layer.shadowPath = CGPath(roundedRect: shadow.bounds, cornerWidth: corner, cornerHeight: corner, transform: nil)
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.25
            layer.shadowRadius = 14
            layer.shadowOffset = CGSize(width: 0, height: -5)
        }
        menu.frame = body
        whole.addSubview(shadow)
        whole.addSubview(menu)
        return whole
    }

    @MainActor static func wrap(_ content: NSView, radius: CGFloat) -> NSView {
        let frame = NSRect(origin: .zero, size: content.frame.size)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = radius
            glass.contentView = content
            glass.wantsLayer = true
            return glass
        }
        let effect = NSVisualEffectView(frame: frame)
        effect.material = .menu
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = radius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        content.frame = frame
        effect.addSubview(content)
        return effect
    }
}

private final class GlideSeparator: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Design.divider.setFill()
        NSRect(x: 10, y: bounds.midY - 0.25, width: bounds.width - 20, height: 0.5).fill()
    }
}

/// One item: highlighted in the accent colour under the pointer or keyboard, as a menu's.
final class GlideRow: NSView {
    struct Metrics { var checks: Bool; var icons: Bool }
    static let height: CGFloat = 24
    private static let font = NSFont.menuFont(ofSize: 0)
    private static let shortcutFont = NSFont.menuFont(ofSize: 0)

    let item: NSMenuItem
    private let metrics: Metrics
    weak var glide: GlideMenu?
    var highlighted = false { didSet { if highlighted != oldValue { needsDisplay = true } } }
    /// The row's own view, where the keyboard can use it. (Its item has no action, so the menu has it disabled.)
    var adjustable: GlideAdjustable? { item.view as? GlideAdjustable }
    var isUsable: Bool { item.isEnabled || adjustable != nil }

    init(item: NSMenuItem, metrics: Metrics, frame: NSRect) {
        self.item = item
        self.metrics = metrics
        super.init(frame: frame)
        // The Zoom row too: without it the row you came from stayed lit, its submenu open.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        guard item.view == nil else { setAccessibilityElement(false); return }   // its controls speak, and take the pointer, for themselves
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(item.title)
        setAccessibilityEnabled(item.isEnabled)
        if item.state == .on { setAccessibilityValue(true) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { glide?.hover(self) }
    override func mouseMoved(with event: NSEvent) { if !highlighted { glide?.hover(self) } }
    override func mouseUp(with event: NSEvent) {
        // As NSMenu: let go somewhere else and nothing is chosen.
        guard item.view == nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        glide?.activate(self)
    }
    override func accessibilityPerformPress() -> Bool { glide?.activate(self); return true }

    // MARK: Layout

    private static func leading(_ metrics: Metrics) -> CGFloat { 10 + (metrics.checks ? 18 : 0) + (metrics.icons ? 24 : 0) }

    /// What a row needs across: its columns, title, badge and shortcut.
    static func width(of item: NSMenuItem, _ metrics: Metrics) -> CGFloat {
        var width = leading(metrics) + (item.title as NSString).size(withAttributes: [.font: font]).width + 24
        if let badge = item.badge?.stringValue { width += (badge as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold)]).width + 18 }
        if !shortcut(item).isEmpty { width += (shortcut(item) as NSString).size(withAttributes: [.font: shortcutFont]).width + 20 }
        if item.submenu != nil { width += 16 }
        return ceil(width)
    }

    /// "⇧⌘N", as a menu writes it.
    static func shortcut(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mods = item.keyEquivalentModifierMask
        var text = ""
        if mods.contains(.control) { text += "⌃" }
        if mods.contains(.option) { text += "⌥" }
        if mods.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased() { text += "⇧" }
        if mods.contains(.command) { text += "⌘" }
        // The arrow keys are kept as characters no font can draw (Next and Previous Orbit).
        let arrows = ["\u{F700}": "↑", "\u{F701}": "↓", "\u{F702}": "←", "\u{F703}": "→"]
        return text + (arrows[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        if item.view != nil {   // a soft fill: its controls keep their own colours
            guard highlighted else { return }
            Design.fill(.selected).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: GlideMenu.rowRadius, yRadius: GlideMenu.rowRadius).fill()
            return
        }
        let lit = highlighted && isUsable
        if lit {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: GlideMenu.rowRadius, yRadius: GlideMenu.rowRadius).fill()
        }
        let ink: NSColor = !isUsable ? .tertiaryLabelColor : lit ? .alternateSelectedControlTextColor : .labelColor
        let quiet: NSColor = lit ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : .secondaryLabelColor
        var x: CGFloat = 10
        if metrics.checks {
            if item.state != .off, let check = item.state == .on ? Self.checkmark : Self.minus {
                draw(check, tinted: ink, centredIn: NSRect(x: x, y: 0, width: 14, height: bounds.height), pointSize: 11)
            }
            x += 18
        }
        if metrics.icons {
            if let image = item.image {
                draw(image, tinted: image.isTemplate ? ink : nil, centredIn: NSRect(x: x, y: 0, width: 16, height: bounds.height), pointSize: 13)
            }
            x += 24
        }
        var right = bounds.width - 10
        if item.submenu != nil, let chevron = Self.chevron {
            draw(chevron, tinted: quiet, centredIn: NSRect(x: right - 10, y: 0, width: 10, height: bounds.height), pointSize: 10)
            right -= 16
        }
        let keys = Self.shortcut(item)
        if !keys.isEmpty {
            let text = NSAttributedString(string: keys, attributes: [.font: Self.shortcutFont, .foregroundColor: isUsable ? quiet : NSColor.tertiaryLabelColor])
            right -= text.size().width
            text.draw(at: NSPoint(x: right, y: (bounds.height - text.size().height) / 2))
            right -= 12
        }
        if let badge = item.badge?.stringValue {
            let text = NSAttributedString(string: badge, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                                                                      .foregroundColor: lit ? NSColor.controlAccentColor : NSColor.white])
            let size = text.size()
            let pill = NSRect(x: right - size.width - 12, y: (bounds.height - 16) / 2, width: size.width + 12, height: 16)
            (lit ? NSColor.white : NSColor.controlAccentColor).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill()
            text.draw(at: NSPoint(x: pill.minX + 6, y: pill.midY - size.height / 2))
        }
        let title = NSAttributedString(string: item.title, attributes: [.font: Self.font, .foregroundColor: ink])
        title.draw(at: NSPoint(x: x, y: (bounds.height - title.size().height) / 2))
    }

    /// Each icon sized and tinted once for this row, by image, colour and size: every redraw (the highlight moving
    /// down the menu) made a new sized and tinted image for every row's icon, check and chevron.
    private var ready: [String: NSImage] = [:]
    private static let checkmark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
    private static let minus = NSImage(systemSymbolName: "minus", accessibilityDescription: nil)
    private static let chevron = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)

    private func draw(_ image: NSImage, tinted colour: NSColor?, centredIn box: NSRect, pointSize: CGFloat) {
        let key = "\(ObjectIdentifier(image).hashValue)|\(pointSize)|\(colour.map { "\($0)" } ?? "-")"
        let drawn = ready[key] ?? {
            let sized = image.withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular)) ?? image
            guard let colour else { return sized }
            return NSImage(size: sized.size, flipped: false) { bounds in
                sized.draw(in: bounds)
                colour.set()
                bounds.fill(using: .sourceAtop)
                return true
            }
        }()
        ready[key] = drawn
        let size = drawn.size
        drawn.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height))
    }
}
