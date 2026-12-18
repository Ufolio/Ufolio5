import AppKit
import SwiftUI

/// The Vertical layout's tab column: a standard source-list sidebar (Liquid Glass on macOS 26).
@MainActor
final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: (TabID) -> Void = { _ in }
    var menuFor: (TabID) -> NSMenu? = { _ in nil }
    var onMute: (TabID) -> Void = { _ in }
    var onClose: (TabID) -> Void = { _ in }
    var onMove: (TabID, Int) -> Void = { _, _ in }
    var onNewTab: () -> Void = {}
    /// A two-finger swipe across the tabs: +1 for the next Orbit (fingers to the left), -1 for the one before.
    var onSwipeOrbit: (Int) -> Void = { _ in }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeView(withIdentifier: .init("TabRowView"), owner: nil) as? TabRowView ?? TabRowView()
    }

    private let table = NSTableView()
    private var tabs: [TabState] = []
    private var reloading = false
    private var lastSelected: TabID?
    /// Split View's two tabs (marked on their rows).
    private var split: Set<TabID> = []
    private static let dragType = NSPasteboard.PasteboardType("com.danxharvard.hushbrowser.tab")

    override func loadView() {
        let column = NSTableColumn(identifier: .init("tab"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.rowHeight = 36
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([Self.dragType])
        table.setAccessibilityLabel("Tabs")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false   // it starts below the toolbar already
        scroll.horizontalScrollElasticity = .none   // a sideways swipe changes Orbit instead
        // The pinned tiles, "+ New Tab", the tabs, then the row of Orbits along the bottom.
        let newTab = NewTabRow { [weak self] in self?.onNewTab() }
        let tabs = NSView()
        for v in [pinnedSlot, newTab, scroll, orbitSlot] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; tabs.addSubview(v) }
        NSLayoutConstraint.activate([
            pinnedSlot.topAnchor.constraint(equalTo: tabs.topAnchor),
            pinnedSlot.leadingAnchor.constraint(equalTo: tabs.leadingAnchor),
            pinnedSlot.trailingAnchor.constraint(equalTo: tabs.trailingAnchor),
            orbitSlot.leadingAnchor.constraint(equalTo: tabs.leadingAnchor),
            orbitSlot.trailingAnchor.constraint(equalTo: tabs.trailingAnchor),
            orbitSlot.bottomAnchor.constraint(equalTo: tabs.bottomAnchor),
            newTab.topAnchor.constraint(equalTo: pinnedSlot.bottomAnchor),
            newTab.leadingAnchor.constraint(equalTo: tabs.leadingAnchor),
            newTab.trailingAnchor.constraint(equalTo: tabs.trailingAnchor),
            newTab.heightAnchor.constraint(equalToConstant: 36),
            scroll.topAnchor.constraint(equalTo: newTab.bottomAnchor, constant: 2),
            scroll.leadingAnchor.constraint(equalTo: tabs.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: tabs.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: orbitSlot.topAnchor),
        ])
        tabsView = tabs
        // The address field at the top (tabs down the side), then the tabs below it.
        let root = NSView()
        for v in [addressSlot, panels] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        addressHeight = addressSlot.heightAnchor.constraint(equalToConstant: 0)
        addressGap = panels.topAnchor.constraint(equalTo: addressSlot.bottomAnchor, constant: 6)
        NSLayoutConstraint.activate([
            // Below the toolbar: the window's content runs up under it.
            addressSlot.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 6),
            addressSlot.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: TabRowView.inset + 2),
            addressSlot.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -(TabRowView.inset + 2)),
            addressHeight, addressGap,
            panels.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            panels.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            panels.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        tabs.frame = panels.bounds
        tabs.autoresizingMask = [.width, .height]
        panels.addSubview(tabs)
        view = root
    }

    // MARK: Swiping between Orbits

    private var swipeMonitor: Any?
    private var swipeDistance: CGFloat = 0
    private var swipeDone = false

    override func viewDidAppear() {
        super.viewDidAppear()
        guard swipeMonitor == nil else { return }
        swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.swipe(event) == true ? nil : event
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if let swipeMonitor { NSEvent.removeMonitor(swipeMonitor) }
        swipeMonitor = nil
    }

    // A controller let go without disappearing first (its window torn down) took its monitor
    // with it: every scroll in the app still ran through it.
    deinit { if let swipeMonitor { NSEvent.removeMonitor(swipeMonitor) } }

    /// True when the event was a sideways trackpad swipe over the tabs (and so is used up here).
    private func swipe(_ event: NSEvent) -> Bool {
        guard event.window === view.window, event.hasPreciseScrollingDeltas, let tabsView, tabsView.superview != nil,
              tabsView.bounds.contains(tabsView.convert(event.locationInWindow, from: nil)) else { return false }
        if event.phase == .began { swipeDistance = 0; swipeDone = false }
        // The glide after a swipe is used up too; scrolling with no gesture phases (some mice)
        // never is, or after one swipe the tabs wouldn't scroll with it.
        guard event.momentumPhase.isEmpty, !event.phase.isEmpty else { return swipeDone && !event.momentumPhase.isEmpty }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        guard swipeDistance != 0 || abs(dx) > abs(dy) * 1.5 else { return false }   // up and down scroll the tabs
        swipeDistance += event.isDirectionInvertedFromDevice ? dx : -dx   // the way the fingers moved
        if !swipeDone, abs(swipeDistance) > 50 {
            swipeDone = true
            onSwipeOrbit(swipeDistance < 0 ? 1 : -1)
        }
        return true
    }

    private let addressSlot = NSView()
    private let panels = NSView()
    /// Where the pinned tiles and the row of Orbits go (empty, and no height, until there are some).
    private let pinnedSlot = NSView()
    private let orbitSlot = NSView()

    private weak var orbitModel: OrbitSidebarModel?

    /// The window's Orbits: its pinned tabs as tiles above the tabs, and the Orbits along the bottom.
    func setOrbits(_ model: OrbitSidebarModel) {
        guard orbitModel !== model else { return }   // made once, the first time tabs go down the side
        orbitModel = model
        _ = view
        for (slot, root) in [(pinnedSlot, AnyView(PinnedTilesView(model: model))), (orbitSlot, AnyView(OrbitBarView(model: model)))] {
            slot.subviews.forEach { $0.removeFromSuperview() }
            let host = NSHostingView(rootView: root.brandTint())
            host.sizingOptions = [.intrinsicContentSize]
            host.translatesAutoresizingMaskIntoConstraints = false
            slot.addSubview(host)
            NSLayoutConstraint.activate([
                host.topAnchor.constraint(equalTo: slot.topAnchor),
                host.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
                host.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            ])
        }
    }
    private var addressHeight: NSLayoutConstraint!
    private var addressGap: NSLayoutConstraint!

    /// Puts the address field at the top of the sidebar (nil: it's gone back to the toolbar).
    func setAddress(_ field: NSView?) {
        _ = view
        addressSlot.subviews.forEach { $0.removeFromSuperview() }
        if let field {
            field.translatesAutoresizingMaskIntoConstraints = false
            addressSlot.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: addressSlot.leadingAnchor),
                field.trailingAnchor.constraint(equalTo: addressSlot.trailingAnchor),
                field.topAnchor.constraint(equalTo: addressSlot.topAnchor),
                field.bottomAnchor.constraint(equalTo: addressSlot.bottomAnchor),
            ])
        }
        addressHeight.constant = field == nil ? 0 : 36
        addressGap.constant = field == nil ? 0 : 10
    }

    private var tabsView: NSView!

    /// One tab's title or address changed: only its row.
    func refresh(_ tab: TabState) {
        guard let row = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs[row] = tab
        (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TabRow)?
            .configure(id: tab.id, title: Self.rowTitle(tab), icon: Favicons.shared.icon(for: tab.url), audio: tab.audio, capture: tab.capture, asleep: tab.isSuspended, inSplit: split.contains(tab.id))
    }

    /// `split`: Split View's two tabs, marked so the pair can be found.
    func reload(_ tabs: [TabState], selected: TabID?, split: Set<TabID>) {
        // Switching tabs changes nothing but the selection: rebuilding every row for it cost a
        // frame with a long list, and reset the row under the pointer mid-click.
        let same = split == self.split && tabs.count == self.tabs.count && zip(tabs, self.tabs).allSatisfy {
            $0.id == $1.id && $0.title == $1.title && $0.url == $1.url && $0.isSuspended == $1.isSuspended
                && $0.audio == $1.audio && $0.capture == $1.capture   // a speaker or camera mark that came or went
        }
        self.tabs = tabs
        self.split = split
        reloading = true
        if !same { table.reloadData() }
        if let selected, let row = tabs.firstIndex(where: { $0.id == selected }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            if selected != lastSelected { table.scrollRowToVisible(row) }   // not when another tab's title changes
        } else {
            table.deselectAll(nil)   // a pinned tile is the tab in front
        }
        lastSelected = selected
        reloading = false
    }

    /// A row's name: the page's title without the marks that turn text round (a page titled with them read as another
    /// site's name, backwards from where it began) or control characters, else its site. A title of only spaces showed
    /// a blank row.
    private static func rowTitle(_ tab: TabState) -> String {
        let turning: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: tab.title.unicodeScalars.filter { !turning.contains($0.value) && $0.properties.generalCategory != .control })
        let title = String(scalars)
        return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (tab.url?.host ?? "New Tab") : title
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tabs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: .init("TabRow"), owner: nil) as? TabRow ?? TabRow()
        let tab = tabs[row]
        cell.configure(id: tab.id, title: Self.rowTitle(tab), icon: Favicons.shared.icon(for: tab.url), audio: tab.audio, capture: tab.capture, asleep: tab.isSuspended, inSplit: split.contains(tab.id))
        cell.onClose = { [weak self] in self?.onClose($0) }
        cell.onMute = { [weak self] in self?.onMute($0) }
        cell.onSelect = { [weak self] in self?.onSelect($0) }
        cell.menuFor = { [weak self] in self?.menuFor($0) }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !reloading else { return }
        guard tabs.indices.contains(table.selectedRow) else {
            // A click below the rows (or ⌘-click on the selected one) took the highlight off the tab still in front.
            if let row = lastSelected.flatMap({ id in tabs.firstIndex { $0.id == id } }) {
                reloading = true
                table.selectRowIndexes([row], byExtendingSelection: false)
                reloading = false
            }
            return
        }
        // Moved with the arrow keys: the keyboard stays in the list for the next tab (it went to the page, and the
        // next arrow scrolled the page instead).
        let byKeys = NSApp.currentEvent?.type == .keyDown && view.window?.firstResponder === table
        onSelect(tabs[table.selectedRow].id)
        if byKeys { view.window?.makeFirstResponder(table) }
    }

    // Drag to reorder.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        // The tab itself, not its row: a tab above it closing mid-drag moved a different tab.
        guard tabs.indices.contains(row) else { return nil }
        item.setString(tabs[row].id.raw.uuidString, forType: Self.dragType)
        return item
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        // Only its own rows: the drag names a row, which means another tab in another window's list.
        op == .above && info.draggingSource as? NSTableView === tableView ? .move : []
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let s = info.draggingPasteboard.pasteboardItems?.first?.string(forType: Self.dragType),
              info.draggingSource as? NSTableView === tableView,
              let from = tabs.firstIndex(where: { $0.id.raw.uuidString == s }) else { return false }
        onMove(tabs[from].id, from < row ? row - 1 : row)
        return true
    }
}

@MainActor
final class TabRow: NSTableCellView {
    var onClose: (TabID) -> Void = { _ in }
    var menuFor: (TabID) -> NSMenu? = { _ in nil }
    var onMute: (TabID) -> Void = { _ in }
    var onSelect: (TabID) -> Void = { _ in }
    /// Shown while the tab plays sound (crossed out when muted): click to mute.
    private let speaker = NSButton(image: NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Mute Tab")!, target: nil, action: nil)
    private var id: TabID?
    private var capture = TabCapture.none
    private let title = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")!, target: nil, action: nil)
    /// One of Split View's two tabs: a small split mark before its name.
    private let splitMark = NSImageView(image: NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "In Split View") ?? NSImage())
    private var splitMarkWidth: NSLayoutConstraint?
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        identifier = .init("TabRow")
        title.lineBreakMode = .byTruncatingTail
        close.isBordered = false
        close.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        close.target = self; close.action = #selector(closeTab)
        close.toolTip = "Close Tab"   // it said nothing under the pointer
        close.isHidden = true
        speaker.isBordered = false
        speaker.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        speaker.contentTintColor = .secondaryLabelColor
        speaker.target = self; speaker.action = #selector(muteTab)
        speaker.isHidden = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = .secondaryLabelColor
        splitMark.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        splitMark.contentTintColor = .controlAccentColor
        splitMark.isHidden = true
        for v in [icon, title, speaker, close, splitMark] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        let markWidth = splitMark.widthAnchor.constraint(equalToConstant: 0)
        splitMarkWidth = markWidth
        textField = title
        imageView = icon
        title.font = Design.Font.row(selected: false)
        title.textColor = .labelColor
        // A 16-point icon, 8 points before the name, inside the row's rounded highlight.
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TabRowView.inset + Design.Space.m),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Design.Size.favicon),
            icon.heightAnchor.constraint(equalToConstant: Design.Size.favicon),
            splitMark.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Design.Space.s),
            splitMark.centerYAnchor.constraint(equalTo: centerYAnchor),
            markWidth,
            title.leadingAnchor.constraint(equalTo: splitMark.trailingAnchor),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            speaker.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 4),
            speaker.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -4),
            speaker.centerYAnchor.constraint(equalTo: centerYAnchor),
            speaker.widthAnchor.constraint(equalToConstant: 16),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(TabRowView.inset + 10)),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 16),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(id: TabID, title: String, icon image: NSImage?, audio: TabAudio, capture: TabCapture, asleep: Bool, inSplit: Bool) {
        self.id = id
        if splitMark.isHidden == inSplit {
            splitMark.isHidden = !inSplit
            splitMarkWidth?.constant = inSplit ? 12 + Design.Space.xxs : 0
        }
        self.capture = capture
        if isAsleep != asleep { isAsleep = asleep; update() }
        // The camera or microphone mark takes the speaker's place (red while in use). Set only when it changes: each
        // title change (a chat site's, every few seconds) made a new symbol image and redrew the button for nothing.
        if let symbol = capture.symbol, let label = capture.label {
            showSpeaker(symbol: symbol, label: label, tint: capture.isLive ? .systemRed : .secondaryLabelColor, hidden: false)
        } else {
            let muted = audio == .muted
            showSpeaker(symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill", label: muted ? "Unmute Tab" : "Mute Tab",
                        tint: .secondaryLabelColor, hidden: audio == .silent)
        }
        let shown = image ?? Favicons.placeholder
        if icon.image !== shown { icon.image = shown }
        guard self.title.stringValue != title else { return }
        self.title.stringValue = title
        toolTip = title
    }
    /// The symbol the speaker shows now.
    private var speakerSymbol = ""
    private func showSpeaker(symbol: String, label: String, tint: NSColor, hidden: Bool) {
        if speaker.isHidden != hidden { speaker.isHidden = hidden }
        if speakerSymbol != symbol {
            speakerSymbol = symbol
            speaker.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            speaker.toolTip = label
        }
        if speaker.contentTintColor != tint { speaker.contentTintColor = tint }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()   // tooltips and cursor rects are kept by the superclass
        // `.inVisibleRect` follows the view by itself: made once, not again on every scroll.
        guard tracking == nil else { return }
        tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    private var hovering = false
    private var isAsleep = false
    var isSelectedTab = false { didSet { if isSelectedTab != oldValue { update() } } }
    private func update() {
        close.isHidden = !(hovering || isSelectedTab)
        setAccessibilityHelp(isAsleep ? "Asleep to save memory" : nil)
        title.font = Design.Font.row(selected: isSelectedTab)
        // A sleeping tab's name fades back, as it does in the tab bar (here it looked awake).
        title.textColor = isAsleep && !isSelectedTab ? .secondaryLabelColor : .labelColor
    }
    override func mouseEntered(with event: NSEvent) {
        hovering = true; update()
        (superview as? TabRowView)?.hovering = true
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false; update()
        (superview as? TabRowView)?.hovering = false
    }
    /// Used again for another tab: a row taken away under the pointer (its tab closed) never heard
    /// the pointer leave, and the next tab drawn in it showed a hover and a close button.
    override func prepareForReuse() {
        super.prepareForReuse()
        hovering = false; update()
    }
    @objc private func closeTab() { if let id { onClose(id) } }
    /// The speaker mutes; a camera or microphone mark brings its tab forward, where it can be stopped.
    @objc private func muteTab() {
        guard let id else { return }
        if capture == .none { onMute(id) } else { onSelect(id) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { id.flatMap(menuFor) }

    /// The middle button closes the tab, as it does in the tab bar (here it did nothing). Only when pressed and let
    /// go on this row.
    private var middlePressed = false
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { middlePressed = true } else { super.otherMouseDown(with: event) }
    }
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        let pressed = middlePressed
        middlePressed = false
        if pressed, let id, bounds.contains(convert(event.locationInWindow, from: nil)) { onClose(id) }
    }
}

/// A tab's row: a soft rounded highlight when selected (a fainter one under the pointer), never
/// the accent colour, as Safari's tabs in its sidebar.
final class TabRowView: NSTableRowView {
    static let inset = Design.Space.s
    var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    override func prepareForReuse() { super.prepareForReuse(); hovering = false }   // as TabRow's

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("TabRowView")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isEmphasized: Bool { get { false } set {} }
    override var isSelected: Bool {
        // Not view(atColumn:): it asserts while the table is still building the row.
        didSet { subviews.lazy.compactMap { $0 as? TabRow }.first?.isSelectedTab = isSelected }
    }
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? TabRow)?.isSelectedTab = isSelected
    }

    private var shape: NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: Self.inset, dy: 0), xRadius: Design.Radius.item, yRadius: Design.Radius.item)
    }
    override func drawSelection(in dirtyRect: NSRect) {
        Design.fill(.selected).setFill()
        shape.fill()
    }
    override func drawBackground(in dirtyRect: NSRect) {
        guard hovering, !isSelected else { return }
        Design.fill(.hover).setFill()
        shape.fill()
    }
}

/// "+ New Tab" at the top of the tabs.
final class NewTabRow: NSView {
    private let action: () -> Void
    private var hovering = false { didSet { needsDisplay = true } }

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        let plus = NSImageView(image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil)!)
        plus.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        plus.contentTintColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: "New Tab")
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        for v in [plus, label] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            plus.centerXAnchor.constraint(equalTo: leadingAnchor, constant: TabRowView.inset + 20),
            plus.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TabRowView.inset + 36),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("New Tab")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        Design.fill(.hover).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: TabRowView.inset, dy: 0), xRadius: Design.Radius.item, yRadius: Design.Radius.item).fill()
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }
}
