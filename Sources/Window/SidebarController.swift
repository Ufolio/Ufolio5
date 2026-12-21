import AppKit
import SwiftUI

/// The Vertical layout's tab column: a standard source-list sidebar (Liquid Glass on macOS 26).
@MainActor
final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: (TabID) -> Void = { _ in }
    /// Chosen with the arrow keys: may be passed over at speed.
    var onKeySelect: (TabID) -> Void = { _ in }
    /// The pointer has rested on a tab's row for a moment (see TabBar.onRest).
    var onRest: (TabID) -> Void = { _ in }
    var menuFor: (TabID) -> NSMenu? = { _ in nil }
    var onMute: (TabID) -> Void = { _ in }
    var onClose: (TabID) -> Void = { _ in }
    /// A tab let go of somewhere else in the sidebar: among the tabs, in a folder, or among the pinned tiles. The
    /// index is its place there without it.
    enum DropTarget: Equatable { case loose(Int), folder(UUID, Int), tiles }
    var onDropTab: (TabID, DropTarget) -> Void = { _, _ in }
    /// Not in a private window, where nothing is pinned: "Drop here to pin" did nothing there.
    var canPin = true
    /// A pinned tile dragged down here, by its id (nil: not one of this window's).
    var tileNamed: (String) -> TabID? = { _ in nil }
    var onToggleFolder: (UUID) -> Void = { _ in }
    var onMoveFolder: (UUID, Int) -> Void = { _, _ in }
    var folderMenu: (UUID) -> NSMenu? = { _ in nil }
    var onNewTab: () -> Void = {}
    /// A two-finger swipe across the tabs: +1 for the next Orbit (fingers to the left), -1 for the one before.
    var onSwipeOrbit: (Int) -> Void = { _ in }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeView(withIdentifier: .init("TabRowView"), owner: nil) as? TabRowView ?? TabRowView()
    }

    private let table = TabTable()
    /// The list: each folder and (while it's open) its tabs, a line, then the other tabs.
    private enum Row {
        case folder(TabFolder, count: Int)
        case tab(TabState, folder: UUID?)
        case line

        var tab: TabState? { if case .tab(let tab, _) = self { tab } else { nil } }
        /// Nothing about the row looks different (a tab's page scrolling, or when it was last seen, doesn't).
        /// Which row it is, whatever it shows.
        var key: String {
            switch self {
            case .folder(let folder, _): "folder " + folder.id.uuidString
            case .line: "line"
            case .tab(let tab, _): "tab " + tab.id.raw.uuidString
            }
        }
        func looksLike(_ other: Row) -> Bool {
            switch (self, other) {
            case (.line, .line): true
            case let (.folder(a, n), .folder(b, m)): a == b && n == m
            case let (.tab(a, f), .tab(b, g)):
                f == g && a.id == b.id && a.title == b.title && a.url == b.url && a.isSuspended == b.isSuspended
                    && a.audio == b.audio && a.capture == b.capture   // a speaker or camera mark that came or went
            default: false
            }
        }
    }
    private var rows: [Row] = []
    private func row(of id: TabID) -> Int? { rows.firstIndex { $0.tab?.id == id } }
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
        table.registerForDraggedTypes([Self.dragType, .string])   // a tab, a folder; a pinned tile (its id, as text)
        table.target = self
        table.action = #selector(rowClicked)
        pinnedSlot.registerForDraggedTypes([Self.dragType])
        pinnedSlot.onDrop = { [weak self] raw in
            guard let self, let id = self.rows.lazy.compactMap({ $0.tab?.id }).first(where: { $0.raw.uuidString == raw }) else { return false }
            self.onDropTab(id, .tiles)
            return true
        }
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
    /// Which way this gesture goes, settled once its first few points say: one sideways event in a scroll stopped the
    /// tabs scrolling until you lifted your fingers.
    private var swipeSideways: Bool?
    private var swipeStart = CGSize.zero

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
        if event.phase == .began { swipeDistance = 0; swipeDone = false; swipeSideways = nil; swipeStart = .zero }
        // The glide after a swipe is used up too; scrolling with no gesture phases (some mice)
        // never is, or after one swipe the tabs wouldn't scroll with it.
        guard event.momentumPhase.isEmpty, !event.phase.isEmpty else { return swipeDone && !event.momentumPhase.isEmpty }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if swipeSideways == nil {
            swipeStart.width += dx; swipeStart.height += dy
            guard max(abs(swipeStart.width), abs(swipeStart.height)) >= 4 else { return false }
            swipeSideways = abs(swipeStart.width) > abs(swipeStart.height) * 1.5
        }
        // Up and down scroll the tabs. The gesture's end always reaches them: they've seen it begin.
        guard swipeSideways == true, event.phase != .ended, event.phase != .cancelled else { return false }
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
    private let pinnedSlot = PinDropView()
    private let orbitSlot = NSView()

    private weak var orbitModel: OrbitSidebarModel?

    /// The window's Orbits: its pinned tabs as tiles above the tabs, and the Orbits along the bottom.
    func setOrbits(_ model: OrbitSidebarModel) {
        guard orbitModel !== model else { return }   // made once, the first time tabs go down the side
        orbitModel = model
        _ = view
        for (slot, root) in [(pinnedSlot as NSView, AnyView(PinnedTilesView(model: model))), (orbitSlot, AnyView(OrbitBarView(model: model)))] {
            let host = NSHostingView(rootView: root.brandTint())
            host.sizingOptions = [.intrinsicContentSize]
            if let slot = slot as? PinDropView { slot.setContent(host); continue }
            slot.subviews.forEach { $0.removeFromSuperview() }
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
        guard let row = row(of: tab.id), case .tab(_, let folder) = rows[row] else { return }
        rows[row] = .tab(tab, folder: folder)
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TabRow { configure(cell, tab, folder: folder) }
    }

    private func configure(_ cell: TabRow, _ tab: TabState, folder: UUID?) {
        // A folder's tab asleep since launch has no page icon yet: the site's own, as the pinned tiles have.
        // The site's from disk off the main thread (read on it as rows scrolled in), then the row again.
        let icon = Favicons.shared.icon(for: tab.url) ?? (folder == nil ? nil : tab.url.flatMap { url in
            TileIcons.shared.icon(for: url) { [weak self] in
                guard let self, TileIcons.shared.icon(for: url, then: {}) != nil, let row = self.row(of: tab.id),
                      case .tab(let now, let folder) = self.rows[row], now.url == url,
                      let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TabRow else { return }
                self.configure(cell, now, folder: folder)
            }
        })
        cell.configure(id: tab.id, title: Self.rowTitle(tab), icon: icon, audio: tab.audio, capture: tab.capture,
                       asleep: tab.isSuspended, inSplit: split.contains(tab.id), inFolder: folder != nil)
    }

    /// A folder and the tabs of it to show: all of them, or with it closed only one in front.
    typealias Folder = (folder: TabFolder, tabs: [TabState], count: Int)

    /// `split`: Split View's two tabs, marked so the pair can be found.
    func reload(_ tabs: [TabState], folders: [Folder] = [], selected: TabID?, split: Set<TabID>) {
        var rows: [Row] = []
        for (folder, inside, count) in folders {
            rows.append(.folder(folder, count: count))
            rows += inside.map { .tab($0, folder: folder.id) }
        }
        if !rows.isEmpty, !tabs.isEmpty { rows.append(.line) }
        rows += tabs.map { .tab($0, folder: nil) }
        // Switching tabs changes nothing but the selection: rebuilding every row for it cost a
        // frame with a long list, and reset the row under the pointer mid-click.
        let same = split == self.split && rows.count == self.rows.count && zip(rows, self.rows).allSatisfy { $0.looksLike($1) }
        let old = self.rows
        self.rows = rows
        self.split = split
        reloading = true
        if !same, !glideFolders(from: old) { table.reloadData() }
        if let selected, let row = row(of: selected) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            if selected != lastSelected { table.scrollRowToVisible(row) }   // not when another tab's title changes
        } else {
            table.deselectAll(nil)   // a pinned tile is the tab in front
        }
        lastSelected = selected
        reloading = false
    }

    /// A folder opened or closed: its tabs slide out from under it, or back in, and the rows below make room. False: nothing
    /// was done, as it's another change (or Reduce Motion is on), and the list is to be drawn afresh.
    private func glideFolders(from old: [Row]) -> Bool {
        guard !Motion.contentStill, table.window != nil, table.numberOfRows == old.count, !old.isEmpty else { return false }
        func open(_ rows: [Row]) -> [UUID: Bool] {
            rows.reduce(into: [:]) { if case .folder(let folder, _) = $1 { $0[folder.id] = folder.isOpen } }
        }
        let before = open(old), after = open(rows)
        var gone = IndexSet(), come = IndexSet()
        for change in rows.map(\.key).difference(from: old.map(\.key)) {
            switch change {
            case .remove(let i, _, _): gone.insert(i)
            case .insert(let i, _, _): come.insert(i)
            }
        }
        // A folder opened or closed; or, as the top bar's do, a few tabs opened (⌘T) or closed (⌘W), the rest making
        // room (rows appeared and vanished at once, everything below jumping). Not a move, nor a bigger change.
        let folding = before != after && Set(before.keys) == Set(after.keys)
        let fewTabs = before == after && (gone.isEmpty != come.isEmpty) && gone.count + come.count <= 4
        guard folding || fewTabs else { return false }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.standard
            context.timingFunction = Motion.glide
            table.beginUpdates()
            table.removeRows(at: gone, withAnimation: [.effectFade, .slideUp])
            table.insertRows(at: come, withAnimation: [.effectFade, .slideDown])
            table.endUpdates()
        }
        // The rows that stayed: the folder's own chevron and count, and anything else that changed with it.
        for (i, row) in rows.enumerated() where !come.contains(i) {
            switch (row, table.view(atColumn: 0, row: i, makeIfNecessary: false)) {
            case (.folder(let folder, let count), let cell as FolderRow): cell.configure(folder, count: count)
            case (.tab(let tab, let folder), let cell as TabRow): configure(cell, tab, folder: folder)
            default: break
            }
        }
        return true
    }

    /// A row's name: the page's title without the marks that turn text round (a page titled with them read as another
    /// site's name, backwards from where it began) or control characters, else its site. A title of only spaces showed
    /// a blank row.
    private static func rowTitle(_ tab: TabState) -> String {
        let turning: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: tab.title.unicodeScalars.filter { !turning.contains($0.value) && $0.properties.generalCategory != .control })
        let title = String(scalars)
        // A file from this Mac (a text file, a picture) has no title and no site: its name, not "New Tab".
        let place = tab.url.flatMap { url -> String? in url.isFileURL ? url.lastPathComponent : url.host }.flatMap { $0.isEmpty ? nil : $0 }
        return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (place ?? "New Tab") : title
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if rows.indices.contains(row), case .line = rows[row] { 9 } else { tableView.rowHeight }
    }

    /// Only a tab is ever the one in front; a folder opens and closes instead.
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows.indices.contains(row) && rows[row].tab != nil }

    @objc private func rowClicked() {
        guard rows.indices.contains(table.clickedRow) else { return }
        switch rows[table.clickedRow] {
        case .folder(let folder, _): onToggleFolder(folder.id)
        // The tab you're on: the page takes the keyboard (the list kept it, and Space did nothing).
        case .tab(let tab, _) where tab.id == lastSelected: onSelect(tab.id)
        default: break
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .line:
            return tableView.makeView(withIdentifier: .init("LineRow"), owner: nil) as? LineRow ?? LineRow()
        case .folder(let folder, let count):
            let cell = tableView.makeView(withIdentifier: .init("FolderRow"), owner: nil) as? FolderRow ?? FolderRow()
            cell.configure(folder, count: count)
            cell.onToggle = { [weak self] in self?.onToggleFolder($0) }
            cell.menuFor = { [weak self] in self?.folderMenu($0) }
            return cell
        case .tab(let tab, let folder):
            return tabRow(tab, folder: folder)
        }
    }

    private func tabRow(_ tab: TabState, folder: UUID?) -> TabRow {
        let cell = table.makeView(withIdentifier: .init("TabRow"), owner: nil) as? TabRow ?? TabRow()
        configure(cell, tab, folder: folder)
        cell.onClose = { [weak self] in self?.onClose($0) }
        cell.onMute = { [weak self] in self?.onMute($0) }
        cell.onSelect = { [weak self] in self?.onSelect($0) }
        cell.onRest = { [weak self] in self?.onRest($0) }
        cell.menuFor = { [weak self] in self?.menuFor($0) }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !reloading else { return }
        guard rows.indices.contains(table.selectedRow), let picked = rows[table.selectedRow].tab else {
            // A click below the rows (or ⌘-click on the selected one) took the highlight off the tab still in front.
            if let row = lastSelected.flatMap(row(of:)) {
                reloading = true
                table.selectRowIndexes([row], byExtendingSelection: false)
                reloading = false
            }
            return
        }
        // Moved with the arrow keys: the keyboard stays in the list for the next tab (it went to the page, and the
        // next arrow scrolled the page instead).
        let byKeys = NSApp.currentEvent?.type == .keyDown && view.window?.firstResponder === table
        if byKeys { onKeySelect(picked.id) } else { onSelect(picked.id) }
        if byKeys { view.window?.makeFirstResponder(table) }
    }

    // MARK: Dragging: tabs to another place or folder, folders among themselves

    private static let folderMark = "folder:"

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        // The tab (or folder) itself, not its row: a tab above it closing mid-drag moved a different tab.
        guard rows.indices.contains(row) else { return nil }
        let name: String
        switch rows[row] {
        case .line: return nil
        case .folder(let folder, _): name = Self.folderMark + folder.id.uuidString
        case .tab(let tab, _): name = tab.id.raw.uuidString
        }
        let item = NSPasteboardItem()
        item.setString(name, forType: Self.dragType)
        return item
    }

    /// While a tab is dragged with nothing pinned yet, a place to pin it opens above the tabs.
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        guard let row = rowIndexes.first, rows.indices.contains(row), rows[row].tab != nil else { return }
        pinnedSlot.offersPin = canPin && orbitModel?.tiles.isEmpty ?? false
    }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        pinnedSlot.offersPin = false
    }

    private enum Dragged { case tab(TabID), folder(UUID) }
    /// Only this window's own: a drag names a tab, which means nothing in another window's list.
    private func dragged(_ info: NSDraggingInfo) -> Dragged? {
        guard let item = info.draggingPasteboard.pasteboardItems?.first else { return nil }
        if info.draggingSource as? NSTableView === table, let name = item.string(forType: Self.dragType) {
            if name.hasPrefix(Self.folderMark) { return UUID(uuidString: String(name.dropFirst(Self.folderMark.count))).map { .folder($0) } }
            return rows.lazy.compactMap { $0.tab?.id }.first { $0.raw.uuidString == name }.map { .tab($0) }
        }
        return item.string(forType: .string).flatMap(tileNamed).map { .tab($0) }
    }

    /// Where a tab let go of above `row` (or on it) goes; nil: nowhere.
    private func target(for id: TabID, row: Int, on: Bool) -> DropTarget? {
        let row = min(row, rows.count)   // a tab closed itself mid-drag
        func tabs(of folder: UUID?, before end: Int) -> Int {
            rows[..<end].reduce(0) { n, row in
                if case .tab(let tab, let inside) = row, inside == folder, tab.id != id { n + 1 } else { n }
            }
        }
        if on {
            guard rows.indices.contains(row), case .folder(let folder, _) = rows[row] else { return nil }
            return .folder(folder.id, Int.max)
        }
        guard row > 0 else {
            if case .folder = rows.first { return nil }   // above the first folder: no tabs go there
            return .loose(0)
        }
        switch rows[row - 1] {
        case .line, .tab(_, folder: nil): return .loose(tabs(of: nil, before: row))
        // A closed folder shows only the tab in front, so its place among the others isn't known: last.
        case .folder(let folder, _): return .folder(folder.id, folder.isOpen ? 0 : Int.max)
        case .tab(_, let folder?):
            let isOpen = rows.contains { if case .folder(let f, _) = $0 { f.id == folder && f.isOpen } else { false } }
            return .folder(folder, isOpen ? tabs(of: folder, before: row) : Int.max)
        }
    }

    /// The rows a folder can be let go of above: another folder, or the line under the last.
    /// (Over the other tabs, the line: it was shown going in between two of them, and went above them all.)
    private func folderSlot(near row: Int) -> Int {
        let end = rows.firstIndex { if case .line = $0 { true } else { false } } ?? rows.count
        return rows.indices.dropFirst(max(0, min(row, rows.count))).first {
            switch rows[$0] { case .folder, .line: true; case .tab: false }
        } ?? end
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        switch dragged(info) {
        case nil: return []
        case .folder:
            tableView.setDropRow(folderSlot(near: row), dropOperation: .above)
            return .move
        case .tab(let id):
            if op == .on, target(for: id, row: row, on: true) == nil { tableView.setDropRow(row, dropOperation: .above) }   // between tabs
            else if op == .on { return .move }
            return target(for: id, row: row, on: false) == nil ? [] : .move
        }
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        switch dragged(info) {
        case nil: return false
        case .folder(let id):
            let index = rows.prefix(max(0, row)).reduce(0) { n, row in
                if case .folder(let folder, _) = row, folder.id != id { n + 1 } else { n }
            }
            onMoveFolder(id, index)
            return true
        case .tab(let id):
            guard let target = target(for: id, row: row, on: dropOperation == .on) else { return false }
            onDropTab(id, target)
            return true
        }
    }
}

/// Where the pinned tiles sit, which a tab can be dropped on to pin it. With nothing pinned it has no height, until a
/// tab is dragged.
@MainActor
final class PinDropView: NSView {
    /// (The dragged tab's id; whether it was taken.)
    var onDrop: (String) -> Bool = { _ in false }
    var offersPin = false {
        didSet {
            guard offersPin != oldValue else { return }
            label.isHidden = !offersPin
            room.isActive = offersPin
            needsDisplay = true
        }
    }
    private var isOver = false { didSet { if isOver != oldValue { needsDisplay = true } } }
    private let label = NSTextField(labelWithString: "Drop here to pin")
    private lazy var room = heightAnchor.constraint(greaterThanOrEqualToConstant: 48)

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2)])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The tiles, filling it (the label stays).
    func setContent(_ view: NSView) {
        for old in subviews where old !== label { old.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        let bottom = view.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottom.priority = .defaultHigh   // gives way to the place to pin
        NSLayoutConstraint.activate([view.topAnchor.constraint(equalTo: topAnchor), bottom,
                                     view.leadingAnchor.constraint(equalTo: leadingAnchor),
                                     view.trailingAnchor.constraint(equalTo: trailingAnchor)])
    }

    override func draw(_ dirtyRect: NSRect) {
        guard offersPin || isOver else { return }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: TabRowView.inset + 1, dy: 3), xRadius: Design.Radius.item, yRadius: Design.Radius.item)
        Design.fill(isOver ? .selected : .hover).setFill()
        shape.fill()
        guard offersPin else { return }
        shape.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.tertiaryLabelColor.setStroke()
        shape.stroke()
    }

    private func name(_ info: NSDraggingInfo) -> String? {
        let type = NSPasteboard.PasteboardType("com.danxharvard.hushbrowser.tab")
        guard (info.draggingSource as? NSView)?.window === window, let name = info.draggingPasteboard.string(forType: type),
              UUID(uuidString: name) != nil else { return nil }   // a tab, not a folder
        return name
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { isOver = name(sender) != nil; return isOver ? .move : [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { isOver ? .move : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { isOver = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isOver = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { name(sender).map(onDrop) ?? false }
}

/// The line between the folders and the other tabs.
private final class LineRow: NSView {
    init() { super.init(frame: .zero); identifier = .init("LineRow") }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.13).setFill()   // the separator colour, meant for blending, came out black on the frost
        NSRect(x: TabRowView.inset + Design.Space.m, y: bounds.midY.rounded(), width: bounds.width - 2 * (TabRowView.inset + Design.Space.m), height: 1).fill()
    }
}

/// The list of tabs. A right-click on a row comes to the list, not the row, so it's the list that asks the row for its menu
/// (nothing came up before).
private final class TabTable: NSTableView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return row < 0 ? nil : view(atColumn: 0, row: row, makeIfNecessary: false)?.menu(for: event)
    }
}

/// A folder in the sidebar: click to open or close it, drop a tab on it to put it in.
@MainActor
private final class FolderRow: NSTableCellView {
    var onToggle: (UUID) -> Void = { _ in }
    var menuFor: (UUID) -> NSMenu? = { _ in nil }
    private var id: UUID?
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        identifier = .init("FolderRow")
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        count.textColor = .tertiaryLabelColor
        chevron.symbolConfiguration = .init(pointSize: 9, weight: .bold)
        chevron.contentTintColor = .tertiaryLabelColor
        textField = name
        for v in [icon, name, count, chevron] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: TabRowView.inset + Design.Space.m + Design.Size.favicon / 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TabRowView.inset + Design.Space.m + Design.Size.favicon + Design.Space.s),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            count.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 6),
            count.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -6),
            count.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -(TabRowView.inset + 18)),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.disclosureTriangle)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var wasOpen = false

    func configure(_ folder: TabFolder, count n: Int) {
        // Opened or closed as you look at it: the symbols change over rather than jump.
        let turning = id == folder.id && wasOpen != folder.isOpen && window != nil && !Motion.contentStill
        id = folder.id
        wasOpen = folder.isOpen
        name.stringValue = folder.name
        toolTip = folder.name
        count.stringValue = folder.isOpen ? "" : "\(n)"
        for (view, symbol) in [(icon, folder.isOpen ? "folder" : "folder.fill"), (chevron, folder.isOpen ? "chevron.down" : "chevron.right")] {
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { continue }
            if turning { view.setSymbolImage(image, contentTransition: .replace, options: .speed(2)) } else { view.image = image }
        }
        setAccessibilityLabel("\(folder.name), folder, \(n) \(n == 1 ? "tab" : "tabs")")
        setAccessibilityValue(folder.isOpen ? 1 : 0)
    }
    override func accessibilityPerformPress() -> Bool { if let id { onToggle(id) }; return id != nil }
    override func menu(for event: NSEvent) -> NSMenu? { id.flatMap(menuFor) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { (superview as? TabRowView)?.hovering = true }
    override func mouseExited(with event: NSEvent) { (superview as? TabRowView)?.hovering = false }
}

@MainActor
final class TabRow: NSTableCellView {
    var onClose: (TabID) -> Void = { _ in }
    var menuFor: (TabID) -> NSMenu? = { _ in nil }
    var onMute: (TabID) -> Void = { _ in }
    var onSelect: (TabID) -> Void = { _ in }
    var onRest: (TabID) -> Void = { _ in }
    private var resting: Timer?
    /// Shown while the tab plays sound (crossed out when muted): click to mute.
    /// Made the first time it's needed, as the close button is: most rows never show either, and making both for every
    /// row held up the start of a folder's slide.
    private var speaker: NSButton?
    private let speakerSlot = NSLayoutGuide()
    private var id: TabID?
    private var capture = TabCapture.none
    private let title = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var close: NSButton?
    private let closeSlot = NSLayoutGuide()
    /// One of Split View's two tabs: a small split mark before its name.
    private let splitMark = NSImageView(image: NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "In Split View") ?? NSImage())
    private var splitMarkWidth: NSLayoutConstraint?
    /// The room between the mark and the name.
    private var splitGap: NSLayoutConstraint?
    /// The symbol's own width (a point size is its height).
    private static let splitWidth: CGFloat = 15
    /// Further in for a folder's tab.
    private var iconLeading: NSLayoutConstraint?
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        identifier = .init("TabRow")
        title.lineBreakMode = .byTruncatingTail
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = .secondaryLabelColor
        splitMark.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        splitMark.contentTintColor = Brand.mark
        splitMark.isHidden = true
        for v in [icon, title, splitMark] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        addLayoutGuide(speakerSlot)
        addLayoutGuide(closeSlot)
        let markWidth = splitMark.widthAnchor.constraint(equalToConstant: 0)
        splitMarkWidth = markWidth
        textField = title
        imageView = icon
        title.font = Design.Font.row(selected: false)
        title.textColor = .labelColor
        let titleLeading = title.leadingAnchor.constraint(equalTo: splitMark.trailingAnchor)
        splitGap = titleLeading
        let leading = icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TabRowView.inset + Design.Space.m)
        iconLeading = leading
        // A 16-point icon, 8 points before the name, inside the row's rounded highlight.
        NSLayoutConstraint.activate([
            leading,
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Design.Size.favicon),
            icon.heightAnchor.constraint(equalToConstant: Design.Size.favicon),
            splitMark.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Design.Space.s),
            splitMark.centerYAnchor.constraint(equalTo: centerYAnchor),
            markWidth,
            titleLeading,
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            speakerSlot.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 4),
            speakerSlot.trailingAnchor.constraint(equalTo: closeSlot.leadingAnchor, constant: -4),
            speakerSlot.widthAnchor.constraint(equalToConstant: 16),
            closeSlot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(TabRowView.inset + 10)),
            closeSlot.widthAnchor.constraint(equalToConstant: 16),
        ])
    }

    /// A small button in its place at the row's end.
    private func makeButton(_ symbol: String, label: String, size: CGFloat, weight: NSFont.Weight, action: Selector, in slot: NSLayoutGuide) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: self, action: action)
        button.isBordered = false
        button.symbolConfiguration = .init(pointSize: size, weight: weight)
        button.toolTip = label
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        return button
    }
    private func showClose(_ shown: Bool) {
        if shown, close == nil {
            close = makeButton("xmark", label: "Close Tab", size: 9, weight: .semibold, action: #selector(closeTab), in: closeSlot)
        }
        if let close, close.isHidden == shown { close.isHidden = !shown }
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(id: TabID, title: String, icon image: NSImage?, audio: TabAudio, capture: TabCapture, asleep: Bool, inSplit: Bool, inFolder: Bool) {
        let sameTab = self.id == id   // a row is used again for another tab
        self.id = id
        let indent = TabRowView.inset + Design.Space.m + (inFolder ? Design.Space.l : 0)
        if iconLeading?.constant != indent { iconLeading?.constant = indent }
        if splitMark.isHidden == inSplit {
            splitMark.isHidden = !inSplit
            splitMark.contentTintColor = Brand.mark
            splitMarkWidth?.constant = inSplit ? Self.splitWidth : 0
            splitGap?.constant = inSplit ? Design.Space.xs : 0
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
                        tint: .secondaryLabelColor, hidden: audio == .silent, changesOver: sameTab)
        }
        let shown = image ?? Favicons.placeholder
        if icon.image !== shown { icon.image = shown }
        guard self.title.stringValue != title else { return }
        self.title.stringValue = title
        toolTip = title
    }
    /// The symbol the speaker shows now, and what it's called.
    private var speakerSymbol = "", speakerLabel = ""
    private func showSpeaker(symbol: String, label: String, tint: NSColor, hidden: Bool, changesOver: Bool = false) {
        if hidden, self.speaker == nil { return }
        let wasShown = self.speaker?.isHidden == false
        let speaker = self.speaker ?? makeButton(symbol, label: label, size: 10, weight: .medium, action: #selector(muteTab), in: speakerSlot)
        self.speaker = speaker
        if speaker.isHidden != hidden { speaker.isHidden = hidden }
        // The name too: a camera that had the microphone join it kept its symbol, and went on saying only "Using your camera".
        if speakerSymbol != symbol || speakerLabel != label {
            // Muted or unmuted as you look at it: one speaker fades into the other.
            if changesOver, wasShown, !hidden, speakerSymbol.hasPrefix("speaker."), !Motion.contentStill, let layer = speaker.layer {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.2
                layer.add(fade, forKey: "changeOver")
            }
            speakerSymbol = symbol
            speakerLabel = label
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
        showClose(hovering || isSelectedTab)
        setAccessibilityHelp(isAsleep ? "Asleep to save memory" : nil)
        title.font = Design.Font.row(selected: isSelectedTab)
        // A sleeping tab's name fades back, as it does in the tab bar (here it looked awake).
        title.textColor = isAsleep && !isSelectedTab ? .secondaryLabelColor : .labelColor
    }
    override func mouseEntered(with event: NSEvent) {
        hovering = true; update()
        (superview as? TabRowView)?.hovering = true
        resting?.invalidate()
        if let id, !isSelectedTab, TabRest.pointerIsResting {
            resting = Timer.scheduledTimer(withTimeInterval: TabRest.delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { if let self, self.hovering, self.id == id, !self.isSelectedTab { self.onRest(id) } }
            }
        }
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false; update()
        (superview as? TabRowView)?.hovering = false
        resting?.invalidate()
        resting = nil
    }
    /// Used again for another tab: a row taken away under the pointer (its tab closed) never heard
    /// the pointer leave, and the next tab drawn in it showed a hover and a close button.
    override func prepareForReuse() {
        super.prepareForReuse()
        hovering = false; update()
        resting?.invalidate(); resting = nil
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
