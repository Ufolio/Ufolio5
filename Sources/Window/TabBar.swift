import AppKit

/// Safari-style tabs along the top, under the toolbar, in the window's own titlebar.
/// Plain AppKit buttons; the selected tab uses the system's glass bezel on macOS 26.
@MainActor
final class TabBar: NSView {
    var onSelect: (TabID) -> Void = { _ in }
    var onClose: (TabID) -> Void = { _ in }
    var onNewTab: () -> Void = {}

    private let scroll = NSScrollView()
    private let strip = FlippedView()
    private var buttons: [TabID: TabButton] = [:]
    private var order: [TabID] = []
    private var lastSelected: TabID?
    private let minWidth: CGFloat = 120, maxWidth: CGFloat = 260, height: CGFloat = 30

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = strip
        scroll.autoresizingMask = [.width, .height]
        scroll.frame = bounds
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height + 6) }

    /// One tab's title or address changed: only its button.
    func refresh(_ tab: TabState, selected: Bool) {
        buttons[tab.id]?.update(title: tab.title.isEmpty ? (tab.url?.host ?? "New Tab") : tab.title, selected: selected,
                                icon: Favicons.shared.icon(for: tab.url))
    }

    func reload(_ tabs: [TabState], selected: TabID?) {
        let ids = tabs.map(\.id), idSet = Set(ids)
        for (id, button) in buttons where !idSet.contains(id) { button.removeFromSuperview(); buttons[id] = nil }
        for tab in tabs {
            let button = buttons[tab.id] ?? {
                let b = TabButton(id: tab.id)
                b.onSelect = { [weak self] in self?.onSelect($0) }
                b.onClose = { [weak self] in self?.onClose($0) }
                strip.addSubview(b)
                buttons[tab.id] = b
                return b
            }()
            button.update(title: tab.title.isEmpty ? (tab.url?.host ?? "New Tab") : tab.title,
                          selected: tab.id == selected, icon: Favicons.shared.icon(for: tab.url))
        }
        let orderChanged = order != ids
        order = ids
        if orderChanged { needsLayout = true }
        // Only when the selection moves: a title changing in another tab mustn't pull the strip back.
        if selected != lastSelected, let selected, let b = buttons[selected] {
            if orderChanged { layoutSubtreeIfNeeded() }
            strip.scrollToVisible(b.frame)
        }
        lastSelected = selected
    }

    override func layout() {
        super.layout()
        guard !order.isEmpty else { return }
        let available = bounds.width - 12
        let width = max(minWidth, min(maxWidth, available / CGFloat(order.count)))
        strip.frame = NSRect(x: 0, y: 0, width: max(bounds.width, width * CGFloat(order.count) + 12), height: bounds.height)
        for (i, id) in order.enumerated() {
            buttons[id]?.frame = NSRect(x: 6 + CGFloat(i) * width, y: 3, width: width - 4, height: height)
        }
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

@MainActor
final class TabButton: NSView {
    let id: TabID
    var onSelect: (TabID) -> Void = { _ in }
    var onClose: (TabID) -> Void = { _ in }
    private let button = NSButton(title: "", target: nil, action: nil)
    private let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")!, target: nil, action: nil)
    private var tracking: NSTrackingArea?
    private var selected = false

    init(id: TabID) {
        self.id = id
        super.init(frame: .zero)
        button.target = self; button.action = #selector(select)
        button.lineBreakMode = .byTruncatingTail
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1)
        button.setButtonType(.momentaryChange)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        close.target = self; close.action = #selector(closeTab)
        close.isBordered = false
        close.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        close.isHidden = true
        close.setAccessibilityLabel("Close Tab")
        addSubview(button); addSubview(close)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(title: String, selected: Bool, icon: NSImage?) {
        let shown = icon ?? Favicons.placeholder
        if button.image !== shown { button.image = shown }
        if button.title != title {   // setting the same title still redrew the button
            button.title = title
            button.toolTip = title
        }
        guard selected != self.selected || button.bezelStyle == .rounded else { return }
        self.selected = selected
        if selected {
            if #available(macOS 26.0, *) { button.bezelStyle = .glass } else { button.bezelStyle = .recessed }
            button.isBordered = true
        } else {
            button.isBordered = false
        }
        close.isHidden = !selected
        button.setAccessibilityValue(selected ? "Selected" : nil)
    }

    override func layout() {
        super.layout()
        button.frame = bounds
        close.frame = NSRect(x: 6, y: (bounds.height - 16) / 2, width: 16, height: 16)
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { close.isHidden = false }
    override func mouseExited(with event: NSEvent) { close.isHidden = !selected }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onClose(id) } }

    @objc private func select() { onSelect(id) }
    @objc private func closeTab() { onClose(id) }
}
