import AppKit

/// The tabs along the top, under the toolbar: a row of pills centred under the address field.
/// The selected tab is a pill of glass (Liquid Glass on macOS 26, frosted before); the others are
/// quiet titles, with a soft pill under the pointer. How they share the row is `TabWidths`'s, with
/// "+N" for those that don't fit. Closing tabs one after another keeps the widths while the
/// pointer stays in the row, so the next close button is right under it. Drag a tab to reorder,
/// middle-click to close it; the empty row moves the window, and a double-click does what a
/// title bar's does.
@MainActor
final class TabBar: NSView {
    var onSelect: (TabID) -> Void = { _ in }
    /// The pointer has rested on a tab for a moment: its page can be got ready, so choosing it shows it at once.
    var onRest: (TabID) -> Void = { _ in }
    var onClose: (TabID) -> Void = { _ in }
    var onMove: (TabID, Int) -> Void = { _, _ in }
    var onMute: (TabID) -> Void = { _ in }
    var menuFor: (TabID) -> NSMenu? = { _ in nil }
    /// The middle of the address field, in window coordinates: the tabs centre under it.
    var centreX: () -> CGFloat? = { nil }

    /// Buttons only for the tabs on show: with hundreds open, those in the "+N" menu have none
    /// (each button is a dozen views), and get one when they come into the row.
    private var buttons: [TabID: TabButton] = [:]
    /// Every tab's last known state, to make its button from when it comes into the row.
    private var states: [TabID: TabState] = [:]
    private var split: Set<TabID> = []
    private var order: [TabID] = []
    /// Pinned tabs: icon-only, at the start of the row, and they keep their place.
    private var pinned: Set<TabID> = []
    private var selectedID: TabID?
    /// The Orbit's folders, after the pinned tabs: a button each, whose menu lists its tabs. Its tab in front sits beside it.
    private var chips: [(folder: TabFolder, button: TabFolderChip)] = []
    /// Which folder a tab shown here is in.
    private var folderOf: [TabID: UUID] = [:]
    var folderMenu: (UUID) -> NSMenu? = { _ in nil }
    /// The tabs in the "+N" menu.
    private var overflowing: [TabID] = []
    private let glass = TabGlass()
    private let overflow = OverflowButton()
    /// The tab being dragged, and where the pointer took hold of it.
    private var dragging: (id: TabID, grab: CGFloat)?
    /// Where the ordinary tabs on show begin and end (a dragged tab stays between).
    private var dragSpan: ClosedRange<CGFloat> = 0...0
    private var pointerInRow = false
    private var pointerArea: NSTrackingArea?
    /// The widths kept while tabs close under the pointer.
    private var held: TabWidths.Sizes?
    private var relayoutQueued = false
    /// The width and centre the row was last placed for: the second pass after a resize is skipped
    /// when the address field didn't move (it was a second redraw of every tab, every frame).
    private var placedFor: (width: CGFloat, centre: CGFloat?) = (0, nil)
    /// The size last laid out at: the row is arranged again only when it changes, so a layout
    /// pass for something else doesn't cut short tabs gliding to their places.
    private var laidOutSize: NSSize = .zero

    static let height: CGFloat = 38
    static let tabHeight: CGFloat = 28
    /// The selected tab's corners (and the hover wash's): a button's, not a pill's.
    static let tabCorner: CGFloat = 8
    private static let pinnedWidth: CGFloat = 46, spacing: CGFloat = 2, leadingInset: CGFloat = 10

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(glass)
        overflow.onClick = { [weak self] in self?.showOverflow() }
        overflow.isHidden = true
        addSubview(overflow)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    /// One observer for the whole row: every tab follows the window becoming or leaving main,
    /// and the row follows the address field as the window resizes.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowStateChanged), name: name, object: window)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(queueRelayout), name: NSWindow.didResizeNotification, object: window)
    }
    @objc private func windowStateChanged() { for button in buttons.values { button.windowStateChanged() } }

    /// The toolbar places the address field after this row is laid out: once more on the next turn.
    @objc private func queueRelayout() {
        guard !relayoutQueued else { return }
        relayoutQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.relayoutQueued = false
            guard self.placedFor.width != self.bounds.width || self.placedFor.centre != self.centreX() else { return }
            self.arrange(animated: false)
        }
    }

    /// One tab's title or address changed: only its button.
    func refresh(_ tab: TabState, selected: Bool) {
        if states[tab.id] != nil { states[tab.id] = tab }
        buttons[tab.id]?.update(title: Self.title(tab), icon: icon(tab), audio: tab.audio, capture: tab.capture)
        buttons[tab.id]?.isAsleep = tab.isSuspended
    }

    /// The page's title without the marks that turn text round or control characters, as the sidebar's rows have it (a
    /// page titled with them read as another site's name here, in the tab and the "+N" menu), else its site. A title of
    /// only spaces showed a blank tab.
    private static func title(_ tab: TabState) -> String {
        let turning: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: tab.title.unicodeScalars.filter { !turning.contains($0.value) && $0.properties.generalCategory != .control })
        let title = String(scalars)
        // A file from this Mac (a text file, a picture) has no title and no site: its name, not "New Tab".
        let place = tab.url.flatMap { url -> String? in url.isFileURL ? url.lastPathComponent : url.host }.flatMap { $0.isEmpty ? nil : $0 }
        return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (place ?? "New Tab") : title
    }

    /// The page's icon; a pinned tab asleep since launch has none yet, so the site's own (as on the start page).
    private func icon(_ tab: TabState) -> NSImage? {
        // The site's from disk off the main thread (read on it, at every tab switch), then this tab's button again.
        Favicons.shared.icon(for: tab.url) ?? (pinned.contains(tab.id) ? tab.url.flatMap { url in
            TileIcons.shared.icon(for: url) { [weak self] in
                guard let self, let now = self.states[tab.id], now.url == url, TileIcons.shared.icon(for: url, then: {}) != nil else { return }
                self.buttons[tab.id]?.update(title: Self.title(now), icon: self.icon(now), audio: now.audio, capture: now.capture)
            }
        } : nil)
    }

    /// `split`: Split View's two tabs, marked so the pair can be found.
    func reload(_ tabs: [TabState], selected: TabID?, pinned: Set<TabID> = [], folders: [TabFolder] = [], folderOf: [TabID: UUID] = [:], split: Set<TabID>) {
        let foldersChanged = chips.map(\.folder) != folders || self.folderOf != folderOf
        if foldersChanged { setFolders(folders, folderOf) }
        var ids = tabs.map(\.id)
        let idSet = Set(ids)
        // Pinned while it's dragged (⌃⌘P): pinned tabs keep their place, so the drag's over. Its end was then ignored,
        // and the tab stayed stuck where it was let go.
        if let dragged = dragging?.id, pinned.contains(dragged) { dragging = nil }
        // Mid-drag, the tab being dragged keeps the place you've dragged it to: anything else changing the tabs then
        // (a background tab closing itself, a page opening one) put it back, and the drop moved nothing.
        if let dragged = dragging?.id, idSet.contains(dragged), let local = order.firstIndex(of: dragged) {
            ids.removeAll { $0 == dragged }
            ids.insert(dragged, at: min(local, ids.count))
        }
        let before = order.filter { !self.pinned.contains($0) }.count
        let pinsChanged = self.pinned != pinned
        self.pinned = pinned
        if let dragged = dragging?.id, !idSet.contains(dragged) { dragging = nil }   // closed while dragged
        let added = ids.contains { states[$0] == nil }
        for (id, button) in buttons where !idSet.contains(id) {
            buttons[id] = nil
            button.fadeAway()
        }
        states = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.split = split
        for (id, button) in buttons { if let tab = states[id] { configure(button, tab, selected: selected) } }
        let after = ids.filter { !pinned.contains($0) }.count
        if added {
            held = nil
        } else if after < before, pointerInRow, held == nil, overflowing.isEmpty,
                  TabWidths.fit(count: after, selected: nil, room: room, gap: Double(Self.spacing)).shown.count == after {
            // A tab closed under the pointer: keep the sizes from before (they still fit).
            held = TabWidths.widths(room: room - Double(Self.spacing) * Double(max(before - 1, 0)), count: before)
        }
        let changed = order != ids || selectedID != selected
        selectedID = selected
        order = ids
        if changed || added || pinsChanged || foldersChanged { arrange(animated: window != nil) }
    }

    private func setFolders(_ folders: [TabFolder], _ folderOf: [TabID: UUID]) {
        self.folderOf = folderOf
        var old = Dictionary(chips.map { ($0.folder.id, $0.button) }, uniquingKeysWith: { a, _ in a })
        chips = folders.map { folder in
            let chip = old.removeValue(forKey: folder.id) ?? {
                let chip = TabFolderChip()
                chip.onClick = { [weak self, weak chip] in if let self, let chip, let menu = self.folderMenu(folder.id) { self.present(menu, from: chip) } }
                chip.menuFor = { [weak self] in self?.folderMenu(folder.id) }
                addSubview(chip, positioned: .below, relativeTo: overflow)
                return chip
            }()
            chip.name = folder.name
            return (folder, chip)
        }
        old.values.forEach { $0.removeFromSuperview() }
    }

    /// Just their icons once their names would take more than a third of the row.
    private var chipsAreCompact: Bool { chips.reduce(0) { $0 + $1.button.fullWidth + Self.spacing } > bounds.width / 3 }
    private var chipsWidth: CGFloat {
        let compact = chipsAreCompact
        return chips.reduce(0) { $0 + (compact ? TabFolderChip.compactWidth : $1.button.fullWidth) + Self.spacing }
    }

    // MARK: Layout

    private func configure(_ button: TabButton, _ tab: TabState, selected: TabID?) {
        button.update(title: Self.title(tab), icon: icon(tab), audio: tab.audio, capture: tab.capture)
        button.isAsleep = tab.isSuspended
        button.isSelected = tab.id == selected
        button.isPinned = pinned.contains(tab.id)
        button.isInSplit = split.contains(tab.id)
    }

    private func makeButton(_ tab: TabState) {
        let b = TabButton(id: tab.id)
        b.onSelect = { [weak self] in self?.onSelect($0) }
        b.onRest = { [weak self] in self?.onRest($0) }
        b.onClose = { [weak self] in self?.onClose($0) }
        b.onMute = { [weak self] in self?.onMute($0) }
        b.menuFor = { [weak self] in self?.menuFor($0) }
        b.onDrag = { [weak self] id, phase, x in self?.drag(id, phase, x) }
        addSubview(b, positioned: .below, relativeTo: overflow)
        configure(b, tab, selected: selectedID)
        buttons[tab.id] = b
    }

    /// The room the ordinary tabs share (pinned ones are a fixed width). While the window is being
    /// resized it moves in steps of 8 points, so the tabs aren't all re-drawn at a new width every
    /// frame; it's exact again once you let go.
    private var room: Double {
        // Each pinned tab takes its gap too.
        let exact = Double(bounds.width - Self.leadingInset - 24 - CGFloat(order.filter(pinned.contains).count) * (Self.pinnedWidth + Self.spacing) - chipsWidth)
        return inLiveResize ? (exact / 8).rounded(.down) * 8 : exact
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        arrange(animated: false)
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        arrange(animated: false)
        queueRelayout()
    }

    /// Puts each tab in its place, gliding there (unless it's being dragged, or motion is reduced).
    private func arrange(animated: Bool) {
        let pins = order.filter(pinned.contains)
        let others = order.filter { !pinned.contains($0) }
        let fit = TabWidths.fit(count: others.count, selected: selectedID.flatMap(others.firstIndex(of:)), room: room, gap: Double(Self.spacing))
        let showing = Array(others[fit.shown])
        overflowing = Array(others[..<fit.shown.lowerBound] + others[fit.shown.upperBound...])
        let sizes = overflowing.isEmpty ? (held ?? fit.sizes) : fit.sizes
        let row = pins + showing
        let widths = row.map { id -> CGFloat in
            pinned.contains(id) ? Self.pinnedWidth : CGFloat(id == selectedID ? sizes.selected : sizes.other)
        }
        overflow.count = overflowing.count
        let overflowRoom = overflowing.isEmpty ? 0 : 6 + overflow.width
        let gaps: CGFloat = Self.spacing * CGFloat(max(row.count - 1, 0))
        let compact = chipsAreCompact
        let rowWidth: CGFloat = widths.reduce(0, +) + gaps + overflowRoom + chipsWidth
        // Centred under the address field (or in the window), never under the window buttons
        // or past the edge: with many tabs the row fills from the left.
        let centreInWindow = centreX()
        placedFor = (bounds.width, centreInWindow)
        let centre = centreInWindow.map { convert(NSPoint(x: $0, y: 0), from: nil).x } ?? bounds.width / 2
        var x = max(Self.leadingInset + 2, min(centre - rowWidth / 2, bounds.width - rowWidth))
        let y = (bounds.height - Self.tabHeight) / 2
        var frames: [TabID: NSRect] = [:]
        func place(_ id: TabID, _ width: CGFloat) {
            frames[id] = backingAlignedRect(NSRect(x: x, y: y, width: width, height: Self.tabHeight), options: .alignAllEdgesNearest)
            x += width + Self.spacing
        }
        for id in pins where folderOf[id] == nil { place(id, Self.pinnedWidth) }
        for (folder, chip) in chips {
            let width = compact ? TabFolderChip.compactWidth : chip.fullWidth
            chip.isCompact = compact
            chip.frame = backingAlignedRect(NSRect(x: x, y: y, width: width, height: Self.tabHeight), options: .alignAllEdgesNearest)
            x += width + Self.spacing
            for id in pins where folderOf[id] == folder.id { place(id, Self.pinnedWidth) }
        }
        for (id, width) in zip(row, widths).dropFirst(pins.count) { place(id, width) }
        let firstOther = showing.first.flatMap { frames[$0] }, lastOther = showing.last.flatMap { frames[$0] }
        dragSpan = (firstOther?.minX ?? 0)...max(firstOther?.minX ?? 0, lastOther?.maxX ?? 0)

        // A tab that left the row for the "+N" menu lets go of its button; one coming in gets one.
        for (id, b) in buttons where frames[id] == nil && id != dragging?.id {
            buttons[id] = nil
            b.removeFromSuperview()
        }
        for id in row where buttons[id] == nil { if let tab = states[id] { makeButton(tab) } }

        let glide = animated && !Motion.reduced && window != nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = glide ? 0.28 : 0
            context.timingFunction = Motion.glide
            // No implicit animation: a new button's first frame was animated from the row's corner (it only grows in).
            // The moves that glide use animator() themselves.
            context.allowsImplicitAnimation = false
            for (id, b) in buttons {
                guard let frame = frames[id] else { b.isHidden = true; continue }
                b.isHidden = false
                guard id != dragging?.id else { continue }
                if b.frame.width == 0 {
                    b.frame = frame
                    if glide { b.growIn() }
                } else if glide {
                    b.animator().frame = frame
                } else {
                    b.frame = frame
                }
            }
            overflow.isHidden = overflowing.isEmpty
            let overflowFrame = backingAlignedRect(NSRect(x: x + 4, y: (bounds.height - 26) / 2, width: overflow.width, height: 26),
                                                   options: .alignAllEdgesNearest)
            if glide && overflow.frame.width > 0 { overflow.animator().frame = overflowFrame } else { overflow.frame = overflowFrame }
        }
        placeGlass(animated: glide)
    }

    /// The glass sits under the selected tab. Choosing another tab, it glides there (stretching
    /// or narrowing to fit), on the same curve as the tabs themselves; it moves with its tab as the
    /// row rearranges, rides along under a tab being dragged, and grows in the first time it
    /// shows. Never faded (faded glass loses its refraction); still with Reduce Motion.
    private func placeGlass(animated: Bool) {
        guard let id = selectedID, let b = buttons[id], !b.isHidden, b.frame.width > 0 else {
            glass.isHidden = true
            return
        }
        let appearing = glass.isHidden
        glass.isHidden = false
        // The glass glides from tab to tab (straight there with Reduce Motion, mid-drag, or as the row first appears).
        if animated && !appearing && dragging == nil && !Motion.reduced && window != nil {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.28
                context.timingFunction = Motion.glide
                glass.animator().frame = b.frame
            }
        } else {
            glass.frame = b.frame
            if appearing && animated { glass.growIn(fading: false) }
        }
    }

    // MARK: The "+N" menu

    private func showOverflow() {
        let menu = NSMenu()
        for id in overflowing {
            guard let tab = states[id] else { continue }
            // Shortened in the middle, as Safari's menus are: one long title made the menu wider than the screen.
            let item = NSMenuItem(title: MenuFiller.shortened(Self.title(tab)), action: #selector(chooseHidden(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.image = icon(tab).map { image in
                let small = image.copy() as? NSImage ?? image
                small.size = NSSize(width: 16, height: 16)
                return small
            }
            menu.addItem(item)
        }
        present(menu, from: overflow)
    }

    private func present(_ menu: NSMenu, from button: NSView) {
        // More than fit on the screen: the Mac's own menu, which scrolls (the gliding one ran off the bottom of the
        // screen, and the tabs past the edge couldn't be reached).
        let room = (window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        if CGFloat(menu.items.count) * 24 > room - 120 {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 4), in: button)
            return
        }
        GlideMenu.show(menu, from: button)
    }
    @objc private func chooseHidden(_ item: NSMenuItem) { if let id = item.representedObject as? TabID { onSelect(id) } }

    // MARK: Dragging to reorder

    private func drag(_ id: TabID, _ phase: TabButton.DragPhase, _ x: CGFloat) {
        guard let b = buttons[id], !pinned.contains(id) else { return }
        switch phase {
        case .began:
            dragging = (id, x - b.frame.minX)
            addSubview(b, positioned: .below, relativeTo: overflow)
        case .moved:
            guard let grab = dragging?.grab else { return }
            b.frame.origin.x = min(max(dragSpan.lowerBound, x - grab), dragSpan.upperBound - b.frame.width)
            placeGlass(animated: false)
            // Past halfway over a neighbour: it takes its place.
            let others = order.filter { !pinned.contains($0) }
            let hidden = Set(overflowing)
            let showing = others.filter { !hidden.contains($0) }
            guard showing.contains(id) else { return }   // gone into "+N" since: it would have been put in twice
            let rest = showing.filter { $0 != id }
            let slot = rest.filter { (buttons[$0]?.frame.midX ?? 0) < b.frame.midX }.count
            var reordered = rest
            reordered.insert(id, at: slot)
            guard reordered != showing, let start = others.firstIndex(of: showing[0]) else { return }
            var all = others
            all.replaceSubrange(start..<start + showing.count, with: reordered)
            order = order.filter(pinned.contains) + all
            arrange(animated: true)
        case .ended:
            dragging = nil
            arrange(animated: true)
            if let index = order.firstIndex(of: id) { onMove(id, index) }
        }
    }

    // MARK: The empty row

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }   // `.inVisibleRect` follows the view by itself: made once, not at every step of a resize
        pointerArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(pointerArea!)
    }
    /// The row is going away: widths held for closing under the pointer are let go.
    func letGo() {
        pointerInRow = false
        held = nil
    }

    override func mouseEntered(with event: NSEvent) { pointerInRow = true }
    override func mouseExited(with event: NSEvent) {
        pointerInRow = false
        // Closing done: the tabs settle into their new widths.
        if held != nil { held = nil; arrange(animated: true) }
    }

    /// A double-click on the empty row does what you chose in System Settings › Desktop & Dock
    /// (zoom, minimise or nothing), as a title bar does.
    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2, let window else { return super.mouseDown(with: event) }
        let defaults = UserDefaults.standard   // includes the Mac-wide settings
        switch defaults.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        case nil where defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"): window.performMiniaturize(nil)   // older setting
        default: window.performZoom(nil)
        }
    }
}

/// The selected tab's button: Liquid Glass on macOS 26; before, the frosted material with a
/// hairline edge. A soft fill lies under it, so the glass has something to bend and the selected
/// tab still stands out in a window in the background (where the Mac flattens glass and frost).
/// Only drawn: clicks go to the tab on top of it.
@MainActor
final class TabGlass: NSView {
    private let edge = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let radius = TabBar.tabCorner
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        let material: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            material = glass
        } else {
            let frost = NSVisualEffectView()
            frost.material = .popover
            frost.blendingMode = .withinWindow
            frost.state = .followsWindowActiveState
            frost.wantsLayer = true
            frost.layer?.cornerRadius = radius
            frost.layer?.cornerCurve = .continuous
            frost.layer?.masksToBounds = true
            material = frost
            edge.cornerRadius = radius
            edge.cornerCurve = .continuous
            edge.borderWidth = 1
            layer?.addSublayer(edge)
        }
        material.frame = bounds
        material.autoresizingMask = [.width, .height]
        addSubview(material, positioned: .below, relativeTo: nil)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.frame = bounds
        CATransaction.commit()
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateLook() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateLook() }
    private func updateLook() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.1 : 0.7).cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { edge.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor }
    }
}

/// A folder of pinned tabs in the row along the top: its name, and a menu of its tabs.
@MainActor
final class TabFolderChip: NSView {
    var onClick: () -> Void = {}
    var menuFor: () -> NSMenu? = { nil }
    var name = "" {
        didSet {
            guard name != oldValue else { return }
            label.stringValue = name
            toolTip = name
            setAccessibilityLabel("\(name), folder")
            fullWidth = min(160, ceil(label.cell?.cellSize.width ?? 0) + 42)   // the cell's width, its padding too: the text's alone was cut short
            needsLayout = true
        }
    }
    /// Its width with its name (at most 150 points).
    private(set) var fullWidth: CGFloat = TabFolderChip.compactWidth
    static let compactWidth: CGFloat = 34
    var isCompact = false { didSet { if isCompact != oldValue { needsLayout = true } } }
    private let icon = NSImageView(image: NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil) ?? NSImage())
    private let label = NSTextField(labelWithString: "")
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var pointerArea: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        label.font = Design.Font.tab(selected: false)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        addSubview(icon)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func layout() {
        super.layout()
        label.isHidden = isCompact
        let h = ceil(label.intrinsicContentSize.height)
        icon.frame = NSRect(x: isCompact ? ((bounds.width - 18) / 2).rounded() : 9, y: ((bounds.height - 18) / 2).rounded(), width: 18, height: 18)
        label.frame = NSRect(x: 32, y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - 40), height: h)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(hovering ? 0.10 : 0.05).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: TabBar.tabCorner, yRadius: TabBar.tabCorner).fill()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }
        pointerArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(pointerArea!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() } }
    override func menu(for event: NSEvent) -> NSMenu? { menuFor() }
    override func accessibilityPerformPress() -> Bool { onClick(); return true }
}

/// "+N": the tabs that don't fit in the row, as a menu.
@MainActor
final class OverflowButton: NSView {
    var onClick: () -> Void = {}
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            label.stringValue = "+\(count)"
            setAccessibilityLabel(count == 1 ? "1 more tab" : "\(count) more tabs")
        }
    }
    private let label = NSTextField(labelWithString: "")
    private var hovering = false { didSet { needsDisplay = true } }
    private var pointerArea: NSTrackingArea?

    /// At least 30 points, wider for a long count.
    var width: CGFloat { max(30, ceil(label.attributedStringValue.size().width) + 10) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let base = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        label.font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 11.5) } ?? base
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuButton)
        toolTip = "Show the tabs that don’t fit"   // it said nothing under the pointer
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func layout() {
        super.layout()
        let h = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(hovering ? 0.08 : 0.04).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }   // `.inVisibleRect` follows the view by itself: made once, not at every step of a resize
        pointerArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(pointerArea!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    /// Hidden under the pointer (the last hidden tab chosen from it), it heard no exit and came back lit.
    override func viewDidHide() { super.viewDidHide(); hovering = false }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func accessibilityPerformPress() -> Bool { onClick(); return true }
}

/// One tab: drawn by hand so every state is exactly right in light and dark, active and inactive.
/// Its icon and title sit at the leading edge; the close button shows on the selected tab and
/// under the pointer, once the tab is wide enough for it.
@MainActor
final class TabButton: NSView {
    enum DragPhase { case began, moved, ended }

    let id: TabID
    var onSelect: (TabID) -> Void = { _ in }
    var onRest: (TabID) -> Void = { _ in }
    var onClose: (TabID) -> Void = { _ in }
    var onMute: (TabID) -> Void = { _ in }
    var menuFor: (TabID) -> NSMenu? = { _ in nil }
    var onDrag: (TabID, DragPhase, CGFloat) -> Void = { _, _, _ in }

    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            // The title eases into its new weight and colour, with the glass gliding under it.
            if bounds.width > 0, window != nil, !Motion.reduced {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.2
                layer?.add(fade, forKey: "selection")
            }
            title.font = Design.Font.tab(selected: isSelected)
            measured = nil
            updateColours()
            updateWash()
            setAccessibilityValue(isSelected)
            needsLayout = true
        }
    }
    private var isHovered = false
    /// A pinned tab: just its icon, centred, and no close button (closing only puts it to sleep).
    var isPinned = false {
        didSet {
            guard isPinned != oldValue else { return }
            updateAsleep()   // VoiceOver's help says both, whichever changed last
            updateMark()
            needsLayout = true
        }
    }
    /// One of Split View's two tabs: a small split mark before its title.
    var isInSplit = false {
        didSet {
            guard isInSplit != oldValue else { return }
            updateLabel()
            needsLayout = true
        }
    }
    /// Asleep to save memory: its title fades back, and its tooltip and VoiceOver say so.
    var isAsleep = false { didSet { if isAsleep != oldValue { updateAsleep() } } }

    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let splitMark = NSImageView()
    private struct TitleMeasure: Equatable { let text: String; let font: NSFont? }
    private var measured: (key: TitleMeasure, size: NSSize)?
    private let close = HoverIconButton(symbol: "xmark", label: "Close Tab", pointSize: 8.5, weight: .bold, size: 16,
                                        restingFill: NSColor.labelColor.withAlphaComponent(0.08))
    /// Before the close button while the tab plays sound (crossed out when muted): click to mute.
    /// The camera or microphone mark takes its place while one is in use.
    private let speaker = HoverIconButton(symbol: "speaker.wave.2.fill", label: "Mute Tab", pointSize: 10, weight: .semibold, size: 18)
    /// Sound, or the camera or microphone, on a tab too narrow for its title: a small dot on its icon.
    private let dot = CALayer()
    /// The soft pill under the pointer.
    private let wash = CALayer()
    private var audio = TabAudio.silent
    private var capture = TabCapture.none
    private var favicon: NSImage?
    private var tracking: NSTrackingArea?
    private var pressAt: NSPoint?
    private var isDragging = false

    init(id: TabID) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        wash.opacity = 0
        wash.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(wash)
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = Design.Font.tab(selected: false)
        title.lineBreakMode = .byTruncatingTail
        title.usesSingleLineMode = true
        title.cell?.truncatesLastVisibleLine = true
        close.action = { [weak self] in guard let self else { return }; self.onClose(self.id) }
        // The speaker mutes; a camera or microphone mark brings its tab forward, where it can be stopped.
        speaker.action = { [weak self] in
            guard let self else { return }
            if self.capture == .none { self.onMute(self.id) } else { self.onSelect(self.id) }
        }
        splitMark.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
        splitMark.symbolConfiguration = .init(pointSize: 9.5, weight: .semibold)
        splitMark.contentTintColor = Brand.mark
        splitMark.setAccessibilityElement(false)   // said in the tab's label instead
        for v in [icon, splitMark, title, speaker, close] as [NSView] { addSubview(v) }
        dot.cornerRadius = 3
        dot.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(dot)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityValue(false)   // told only as it changed, a tab never yet in front had no state for VoiceOver to read
        updateColours()
        updateMark()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    func update(title text: String, icon image: NSImage?, audio: TabAudio, capture: TabCapture) {
        if audio != self.audio || capture != self.capture {
            self.audio = audio
            self.capture = capture
            updateMark()
        }
        // Only a new icon redraws it: every tab switch configures every tab, and each one re-set its image.
        if favicon !== image {
            favicon = image
            updateIcon()
        }
        guard title.stringValue != text else { return }
        title.stringValue = text
        toolTip = isAsleep ? "\(text)\nAsleep to save memory" : text
        updateLabel()
        needsLayout = true
    }

    private func updateLabel() {
        setAccessibilityLabel(isInSplit ? "\(title.stringValue), in Split View" : title.stringValue)
    }

    /// The speaker's slot: the camera or microphone mark when there is one (red while in use),
    /// otherwise the speaker while the tab makes sound (in the accent colour, grey when muted).
    private func updateMark() {
        if let symbol = capture.symbol, let label = capture.label {
            speaker.setSymbol(symbol, label: label)
            speaker.tint = capture.isLive ? .systemRed : .secondaryLabelColor
        } else {
            let wasSpeaker = speaker.symbolName.hasPrefix("speaker.")   // not from the camera's mark
            if audio == .muted { speaker.setSymbol("speaker.slash.fill", label: "Unmute Tab", changesOver: wasSpeaker) }
            if audio == .playing { speaker.setSymbol("speaker.wave.2.fill", label: "Mute Tab", changesOver: wasSpeaker) }
            speaker.tint = audio == .playing ? Brand.mark : .secondaryLabelColor
        }
        updateDotColour()
        updateIcon()
        needsLayout = true
    }

    private var hasMark: Bool { capture.symbol != nil || audio != .silent }

    private func updateDotColour() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let live = capture.isLive || (capture == .none && audio == .playing)
            dot.backgroundColor = (capture.isLive ? NSColor.systemRed : live ? Brand.mark : NSColor.secondaryLabelColor).cgColor
        }
    }

    /// The favicon; on a pinned tab (icon only) the red camera or microphone takes its place while in use.
    private func updateIcon() {
        if isPinned, capture.isLive, let symbol = capture.symbol {
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: capture.label)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            icon.contentTintColor = .systemRed
            return
        }
        let shown = favicon ?? Favicons.placeholder
        if icon.image !== shown {
            icon.image = shown
            icon.contentTintColor = favicon == nil ? .secondaryLabelColor : nil
        }
    }

    private func updateAsleep() {
        toolTip = isAsleep ? "\(title.stringValue)\nAsleep to save memory" : title.stringValue
        let help = [isPinned ? "Pinned tab" : nil, isAsleep ? "Asleep to save memory" : nil].compactMap { $0 }.joined(separator: ", ")
        setAccessibilityHelp(help.isEmpty ? nil : help)
        title.alphaValue = isAsleep ? 0.55 : 1
    }

    // MARK: Look

    private var isKeyWindow: Bool { window?.isMainWindow ?? true }

    private func updateColours() {
        title.textColor = isSelected ? (isKeyWindow ? .labelColor : .secondaryLabelColor)
                                     : (isKeyWindow ? .secondaryLabelColor : .tertiaryLabelColor)
        icon.alphaValue = isKeyWindow || isSelected ? 1 : 0.6
        effectiveAppearance.performAsCurrentDrawingAppearance {
            wash.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        }
        updateDotColour()
    }

    /// The pill under the pointer fades in and out (not on the selected tab: that's glass).
    private func updateWash() {
        let shown: Float = (isHovered || isDragging) && !isSelected ? 1 : 0
        guard wash.opacity != shown else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = wash.presentation()?.opacity ?? wash.opacity
        fade.duration = Motion.reduced ? 0 : 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        wash.opacity = shown
        wash.add(fade, forKey: "opacity")
    }

    /// The window became or stopped being the main one (the tab row tells every tab: one
    /// observer for the row, not two for each of hundreds of tabs).
    func windowStateChanged() { updateColours() }
    /// Closed and fading away: it takes no more clicks.
    private var leaving = false
    override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateColours() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColours() }

    /// A closed tab fades away (a new one grows in: `growIn`).
    func fadeAway() {
        leaving = true   // a click on a tab already closed did nothing good
        guard window != nil, !Motion.reduced else { removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in MainActor.assumeIsolated { self?.removeFromSuperview() } })
    }

    // MARK: Layout

    /// Narrow tabs show just their icon, rather than a couple of letters and "…".
    private var showsTitle: Bool { bounds.width > 84 && !isPinned }
    private var showsClose: Bool { (isSelected || isHovered) && bounds.width > 96 && !isPinned }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.frame = bounds
        wash.cornerRadius = min(TabBar.tabCorner, h / 2)
        CATransaction.commit()

        let slot: CGFloat = 16, gap: CGFloat = 7, padding: CGFloat = 12
        guard showsTitle else {
            // Just the icon, centred; sound or the camera shows as a dot on it.
            let iconFrame = NSRect(x: ((w - slot) / 2).rounded(), y: ((h - slot) / 2).rounded(), width: slot, height: slot)
            icon.frame = iconFrame.insetBy(dx: 0.5, dy: 0.5)
            title.isHidden = true
            splitMark.isHidden = true
            close.isHidden = true
            speaker.isHidden = true
            dot.isHidden = !hasMark || (isPinned && capture.isLive)   // a pinned tab's icon has become the mark
            dot.frame = NSRect(x: iconFrame.maxX - 3, y: iconFrame.minY - 3, width: 6, height: 6)
            return
        }
        dot.isHidden = true
        var x = padding
        icon.frame = NSRect(x: x, y: ((h - slot) / 2).rounded(), width: slot, height: slot).insetBy(dx: 0.5, dy: 0.5)
        x += slot + gap
        splitMark.isHidden = !isInSplit
        if isInSplit {
            splitMark.frame = NSRect(x: x, y: ((h - 12) / 2).rounded(), width: 12, height: 12)
            x += 12 + gap
        }
        var trailing = w - padding
        close.isHidden = !showsClose
        if showsClose {
            close.frame = NSRect(x: trailing - 16, y: ((h - 16) / 2).rounded(), width: 16, height: 16)
            trailing -= 16 + gap
        }
        speaker.isHidden = !hasMark
        if hasMark {
            speaker.frame = NSRect(x: trailing - 18, y: ((h - 18) / 2).rounded(), width: 18, height: 18)
            trailing -= 18 + gap
        }
        // Measured only when the text or its weight changed: every tab is laid out again as one opens or closes.
        let key = TitleMeasure(text: title.stringValue, font: title.font)
        if measured?.key != key {
            let size = title.intrinsicContentSize
            measured = (key, NSSize(width: ceil(size.width) + 1, height: ceil(size.height)))
        }
        let textHeight = measured?.size.height ?? 16
        title.isHidden = false
        // No wider than its words: a title with room to spare isn't drawn again at every step of a resize.
        title.frame = NSRect(x: x, y: ((h - textHeight) / 2).rounded(), width: max(0, min(trailing - x, measured?.size.width ?? .infinity)), height: textHeight)
    }

    // MARK: Pointer

    override func menu(for event: NSEvent) -> NSMenu? { menuFor(id) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }   // as the row's
        tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    private func setHovered(_ on: Bool) {
        guard on != isHovered else { return }
        isHovered = on
        updateWash()
        needsLayout = true
        resting?.invalidate()
        resting = nil
        // Resting a moment (not passing over on the way somewhere else): its page is got ready before the click.
        if on, !isSelected, TabRest.pointerIsResting {
            resting = Timer.scheduledTimer(withTimeInterval: TabRest.delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { if let self, self.isHovered, !self.isSelected { self.onRest(self.id) } }
            }
        }
    }
    private var resting: Timer?

    private var pressedInFront = false
    /// Selected as the button goes down, as Safari's tabs; dragging past a few points moves it.
    override func mouseDown(with event: NSEvent) {
        // Control-click is a right-click on the Mac: the tab's menu, as a right-click gives (it only selected the tab).
        if event.modifierFlags.contains(.control), let menu = menuFor(id) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        pressAt = event.locationInWindow
        pressedInFront = isSelected
        if !isSelected { onSelect(id) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = pressAt, let row = superview else { return }
        let x = row.convert(event.locationInWindow, from: nil).x
        if !isDragging {
            guard abs(event.locationInWindow.x - start.x) > 6 else { return }
            isDragging = true
            updateWash()
            onDrag(id, .began, row.convert(start, from: nil).x)
        }
        onDrag(id, .moved, x)
    }
    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            updateWash()
            onDrag(id, .ended, 0)
        } else if pressedInFront, pressAt != nil {
            onSelect(id)   // the tab you're on: the keyboard goes back to its page
        }
        pressedInFront = false
        pressAt = nil
    }
    /// The middle button closes the tab only when it was pressed and let go on it: a press that
    /// started elsewhere (on the page, another tab) and ended here closed this one.
    private var middlePressed = false
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { middlePressed = true } else { super.otherMouseDown(with: event) }
    }
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        let pressed = middlePressed
        middlePressed = false
        if pressed, !isPinned, bounds.contains(convert(event.locationInWindow, from: nil)) { onClose(id) }
    }

    override func accessibilityPerformPress() -> Bool { onSelect(id); return true }
}

/// A small borderless symbol button with a soft round highlight under the pointer (a tab's
/// close button, the address field's reload button, Split View's controls). `restingFill`: a faint
/// circle it always sits in (a tab's close button).
@MainActor
final class HoverIconButton: NSView {
    var action: () -> Void = {}
    private let image = NSImageView()
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }
    private var pointerArea: NSTrackingArea?

    private let restingFill: NSColor?

    init(symbol: String, label: String, pointSize: CGFloat = 13, weight: NSFont.Weight = .medium, size: CGFloat = Design.Size.pointerTarget,
         restingFill: NSColor? = nil) {
        self.restingFill = restingFill
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        shown = symbol + "\u{0}" + label
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        image.symbolConfiguration = .init(pointSize: pointSize, weight: weight)
        image.contentTintColor = .secondaryLabelColor
        image.wantsLayer = true   // so a press can dip the symbol
        image.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        addSubview(image)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        toolTip = label   // only a changed symbol had one: a tab's close and mute buttons said nothing under the pointer
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        image.frame = bounds
    }

    /// The symbol's colour (secondary unless a mark needs its own, as a red camera).
    /// Set under the pointer (a speaker clicked to mute becomes grey), it keeps the pointer's brighter colour: it dimmed
    /// as if the pointer had left.
    var tint: NSColor = .secondaryLabelColor { didSet { image.contentTintColor = shownTint } }
    private var shownTint: NSColor { hovering && tint == .secondaryLabelColor ? .labelColor : tint }

    /// A different symbol and name (the address field's reload button becomes Stop while loading).
    private var shown = ""

    /// Asked for on every page change: the picture is made again only when it changes. `changesOver`: you did it just now
    /// (bookmarked the page, muted the tab), so one symbol turns into the other; `bounces`: with a small hop.
    func setSymbol(_ symbol: String, label: String, changesOver: Bool = false, bounces: Bool = false) {
        if isTurning { afterTurn = (symbol, label); return }
        guard symbol + "\u{0}" + label != shown else { return }
        shown = symbol + "\u{0}" + label
        let picture = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        if changesOver, let picture, window != nil, !isHiddenOrHasHiddenAncestor, !Motion.contentStill {
            image.setSymbolImage(picture, contentTransition: .replace.magic(fallback: .replace), options: .speed(1.6))
            if bounces { image.addSymbolEffect(.bounce.up, options: .nonRepeating) }
        } else {
            image.image = picture
        }
        setAccessibilityLabel(label)
        toolTip = label
    }
    /// The symbol it shows.
    var symbolName: String { String(shown.prefix { $0 != "\u{0}" }) }

    private var isTurning = false
    /// Asked for during a turn (Reload becomes Stop at once): shown when it's done.
    private var afterTurn: (symbol: String, label: String)?

    /// Goes round once, clockwise (Reload). Not with Reduce Motion.
    func turnOnce() {
        guard !isTurning, !Motion.contentStill, window != nil, let layer = image.layer else { return }
        isTurning = true
        let b = layer.bounds, way: CGFloat = layer.contentsAreFlipped() ? 1 : -1, steps = 24
        let turn = CAKeyframeAnimation(keyPath: "transform")
        turn.values = (0...steps).map { step in
            let round = CATransform3DMakeRotation(way * 2 * .pi * CGFloat(step) / CGFloat(steps), 0, 0, 1)
            return NSValue(caTransform3D: CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-b.midX, -b.midY, 0), round),
                                                              CATransform3DMakeTranslation(b.midX, b.midY, 0)))
        }
        turn.duration = 0.5
        turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(turn, forKey: "turn")
        DispatchQueue.main.asyncAfter(deadline: .now() + turn.duration) { [weak self] in
            guard let self else { return }
            self.isTurning = false
            if let next = self.afterTurn { self.afterTurn = nil; self.setSymbol(next.symbol, label: next.label) }
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let fill = pressed ? Design.fill(.pressed) : hovering ? Design.fill(.iconHover) : restingFill else { return }
        fill.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }   // `.inVisibleRect` follows the view by itself: made once, not at every step of a resize
        pointerArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(pointerArea!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; image.contentTintColor = shownTint }
    override func mouseExited(with event: NSEvent) { hovering = false; image.contentTintColor = tint }   // its own colour back (a playing speaker's accent)
    /// Hidden under the pointer (a tab's close button as the pointer leaves the tab), it hears no exit: it came back
    /// lit, as if the pointer were on it.
    override func viewDidHide() {
        super.viewDidHide()
        if pressed { Motion.press(image, down: false) }   // nor still dipped
        if hovering || pressed { hovering = false; pressed = false; image.contentTintColor = tint }
    }
    override func mouseDown(with event: NSEvent) { pressed = true; Motion.press(image, down: true) }
    override func mouseUp(with event: NSEvent) {
        // Hidden mid-press (a tab's close button as its tab was left), it isn't pressed any more: letting go over
        // where it had been closed the tab regardless.
        let wasPressed = pressed
        if pressed { Motion.press(image, down: false) }
        pressed = false
        if wasPressed, !isHiddenOrHasHiddenAncestor, bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }
}

extension NSView {
    /// A new tab (and its glass) grows in from the row: from 85% about the middle of its bottom
    /// edge, gliding to full size. `fading`: it fades in as well (never the glass: faded glass
    /// loses its refraction).
    func growIn(fading: Bool = true) {
        guard let layer, !Motion.reduced else { return }
        let b = layer.bounds
        // The layer's origin is its bottom-left corner.
        let shrunk = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-b.midX, 0, 0),
                                                             CATransform3DMakeScale(0.85, 0.85, 1)),
                                         CATransform3DMakeTranslation(b.midX, 0, 0))
        let grow = CABasicAnimation(keyPath: "transform")
        grow.fromValue = NSValue(caTransform3D: shrunk)
        grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = fading ? [grow, fade] : [grow]
        group.duration = 0.28
        group.timingFunction = Motion.glide
        layer.add(group, forKey: "growIn")
    }
}

/// How long the pointer rests on a tab before its page is got ready: long enough that passing over the row on the
/// way somewhere else readies nothing (a page put into the window can hold the main thread up), short enough to be
/// done before most clicks land.
enum TabRest {
    static let delay: TimeInterval = 0.3

    /// The pointer resting, not the list scrolling under it (rows passing a still pointer said it entered each).
    @MainActor static var pointerIsResting: Bool {
        guard let event = NSApp.currentEvent else { return true }
        return event.type != .scrollWheel && NSEvent.pressedMouseButtons == 0
    }
}
