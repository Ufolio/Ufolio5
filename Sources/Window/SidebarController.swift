import AppKit
import SwiftUI

/// The Vertical layout's tab column: a standard source-list sidebar (Liquid Glass on macOS 26).
@MainActor
final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: (TabID) -> Void = { _ in }
    var onClose: (TabID) -> Void = { _ in }
    var onMove: (TabID, Int) -> Void = { _, _ in }

    private let table = NSTableView()
    private var tabs: [TabState] = []
    private var reloading = false
    private var lastSelected: TabID?
    private static let dragType = NSPasteboard.PasteboardType("com.danxharvard.hushbrowser.tab")

    override func loadView() {
        let column = NSTableColumn(identifier: .init("tab"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 30
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([Self.dragType])
        table.setAccessibilityLabel("Tabs")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        tabsView = scroll
        let holder = NSView()
        holder.wantsLayer = true
        holder.layer?.masksToBounds = true   // the panels slide in from the edge
        scroll.frame = holder.bounds
        scroll.autoresizingMask = [.width, .height]
        holder.addSubview(scroll)
        view = holder
    }

    // MARK: History and Bookmarks panel

    private var tabsView: NSView!
    private var libraryView: NSView?
    private let libraryModel = LibraryModel()
    var onOpenPage: (URL, Bool) -> Void = { _, _ in }
    private(set) var showsLibrary = false

    /// Slides History and Bookmarks in over the tabs (or back out).
    func showLibrary(_ show: Bool) {
        guard show != showsLibrary else { return }
        showsLibrary = show
        if libraryView == nil {
            let host = NSHostingView(rootView: SidebarLibraryView(model: libraryModel) { [weak self] url, newTab in
                self?.onOpenPage(url, newTab)
            })
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            libraryView = host
        }
        guard let library = libraryView else { return }
        let width = view.bounds.width
        let shown = view.bounds, offLeft = shown.offsetBy(dx: -width, dy: 0), offRight = shown.offsetBy(dx: width, dy: 0)
        if show {
            libraryModel.refresh()
            library.frame = offLeft
            view.addSubview(library)
            library.isHidden = false
        } else {
            tabsView.isHidden = false
        }
        let finish = { [weak self] in
            guard let self, self.showsLibrary == show else { return }
            if show { self.tabsView.isHidden = true } else { library.removeFromSuperview() }
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) {
            library.frame = shown
            tabsView.frame = shown
            finish()
            return
        }
        if !show { tabsView.frame = offRight }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            library.animator().frame = show ? shown : offLeft
            tabsView.animator().frame = show ? offRight : shown
        }, completionHandler: { MainActor.assumeIsolated { finish() } })
    }

    /// One tab's title or address changed: only its row.
    func refresh(_ tab: TabState) {
        guard let row = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs[row] = tab
        (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TabRow)?
            .configure(id: tab.id, title: tab.title.isEmpty ? (tab.url?.host ?? "New Tab") : tab.title, icon: Favicons.shared.icon(for: tab.url))
    }

    func reload(_ tabs: [TabState], selected: TabID?) {
        self.tabs = tabs
        reloading = true
        table.reloadData()
        if let selected, let row = tabs.firstIndex(where: { $0.id == selected }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            if selected != lastSelected { table.scrollRowToVisible(row) }   // not when another tab's title changes
        }
        lastSelected = selected
        reloading = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tabs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: .init("TabRow"), owner: nil) as? TabRow ?? TabRow()
        let tab = tabs[row]
        cell.configure(id: tab.id, title: tab.title.isEmpty ? (tab.url?.host ?? "New Tab") : tab.title, icon: Favicons.shared.icon(for: tab.url))
        cell.onClose = { [weak self] in self?.onClose($0) }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !reloading, tabs.indices.contains(table.selectedRow) else { return }
        onSelect(tabs[table.selectedRow].id)
    }

    // Drag to reorder.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.dragType)
        return item
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        op == .above ? .move : []
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let s = info.draggingPasteboard.pasteboardItems?.first?.string(forType: Self.dragType),
              let from = Int(s), tabs.indices.contains(from) else { return false }
        onMove(tabs[from].id, from < row ? row - 1 : row)
        return true
    }
}

@MainActor
final class TabRow: NSTableCellView {
    var onClose: (TabID) -> Void = { _ in }
    private var id: TabID?
    private let title = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")!, target: nil, action: nil)
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        identifier = .init("TabRow")
        title.lineBreakMode = .byTruncatingTail
        close.isBordered = false
        close.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        close.target = self; close.action = #selector(closeTab)
        close.isHidden = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = .secondaryLabelColor
        for v in [icon, title, close] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        textField = title
        imageView = icon
        // As Finder's sidebar: a 16-point icon, 6 points before the name.
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 4),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 16),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(id: TabID, title: String, icon image: NSImage?) {
        self.id = id
        let shown = image ?? Favicons.placeholder
        if icon.image !== shown { icon.image = shown }
        guard self.title.stringValue != title else { return }
        self.title.stringValue = title
        toolTip = title
    }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { close.isHidden = false }
    override func mouseExited(with event: NSEvent) { close.isHidden = true }
    @objc private func closeTab() { if let id { onClose(id) } }
}
