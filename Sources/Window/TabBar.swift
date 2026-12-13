import AppKit
import SwiftUI

/// Safari-style tabs along the top, under the toolbar, in the window's own titlebar.
///
/// The tabs share the bar's width equally (narrowing to a minimum, then scrolling). The selected
/// tab is a soft raised pill; the others are plain, divided by short hairlines, with a faint
/// highlight under the pointer. Each shows its site icon and title centred; the close button
/// appears at the leading edge on hover. Drag a tab to reorder, double-click the empty bar or
/// press + for a new tab, middle-click a tab to close it.
@MainActor
final class TabBar: NSView {
    var onSelect: (TabID) -> Void = { _ in }
    var onClose: (TabID) -> Void = { _ in }
    var onNewTab: () -> Void = {}
    var onMove: (TabID, Int) -> Void = { _, _ in }
    var onMute: (TabID) -> Void = { _ in }
    var menuFor: (TabID) -> NSMenu? = { _ in nil }

    private let scroll = NSScrollView()
    private let strip = FlippedView()
    private let plus = HoverIconButton(symbol: "plus", label: "New Tab")
    private var buttons: [TabID: TabButton] = [:]

    private var order: [TabID] = []
    /// Pinned tabs: icon-only, at the start of the bar, and they keep their place.
    private var pinned: Set<TabID> = []
    private var pinnedCount: Int { order.prefix { pinned.contains($0) }.count }
    private var selectedID: TabID?
    private var lastSelected: TabID?
    /// The tab being dragged, and where the pointer took hold of it.
    private var dragging: (id: TabID, grab: CGFloat)?

    static let tabHeight: CGFloat = 30
    private let minWidth: CGFloat = 110, gap: CGFloat = 2, inset: CGFloat = 8, plusWidth: CGFloat = 30, pinnedWidth: CGFloat = 40

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = strip
        addSubview(scroll)
        plus.action = { [weak self] in self?.onNewTab() }
        plus.toolTip = "New Tab (⌘T)"
        addSubview(plus)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.tabHeight + 8) }

    /// One observer for the whole bar: every button follows the window becoming or leaving main.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowStateChanged), name: name, object: window)
        }
    }
    @objc private func windowStateChanged() { for button in buttons.values { button.windowStateChanged() } }

    /// One tab's title or address changed: only its button.
    func refresh(_ tab: TabState, selected: Bool) {
        buttons[tab.id]?.update(title: Self.title(tab), icon: icon(tab), audio: tab.audio, capture: tab.capture)
        buttons[tab.id]?.isAsleep = tab.isSuspended
    }

    private static func title(_ tab: TabState) -> String { tab.title.isEmpty ? (tab.url?.host ?? "New Tab") : tab.title }

    /// The page's icon; a pinned tab asleep since launch has none yet, so the site's own (as on the start page).
    private func icon(_ tab: TabState) -> NSImage? {
        Favicons.shared.icon(for: tab.url) ?? (pinned.contains(tab.id) ? tab.url.flatMap(TileIcons.shared.icon(for:)) : nil)
    }

    /// `split`: Split View's two tabs, marked so the pair can be found.
    func reload(_ tabs: [TabState], selected: TabID?, pinned: Set<TabID> = [], split: Set<TabID>) {
        let pinnedChanged = pinned != self.pinned
        self.pinned = pinned
        let ids = tabs.map(\.id), idSet = Set(ids)
        var added = false
        for (id, button) in buttons where !idSet.contains(id) { button.removeFromSuperview(); buttons[id] = nil }
        for tab in tabs {
            let button = buttons[tab.id] ?? {
                let b = TabButton(id: tab.id)
                b.onSelect = { [weak self] in self?.onSelect($0) }
                b.onClose = { [weak self] in self?.onClose($0) }
                b.onMute = { [weak self] in self?.onMute($0) }
                b.menuFor = { [weak self] in self?.menuFor($0) }
                b.onHover = { [weak self] _ in self?.updateDividers() }
                b.onDrag = { [weak self] id, phase, x in self?.drag(id, phase, x) }
                strip.addSubview(b)
                buttons[tab.id] = b
                added = true
                return b
            }()
            button.update(title: Self.title(tab), icon: icon(tab), audio: tab.audio, capture: tab.capture)
            button.isAsleep = tab.isSuspended
            button.isSelected = tab.id == selected
            button.isPinned = pinned.contains(tab.id)
            button.isInSplit = split.contains(tab.id)
        }
        selectedID = selected
        let orderChanged = order != ids
        order = ids
        if orderChanged || pinnedChanged { arrange(animated: !added || order.count > 1) }
        updateDividers()
        // Only when the selection moves: a title changing in another tab mustn't pull the strip back.
        if selected != lastSelected, let selected, let b = buttons[selected] {
            strip.scrollToVisible(b.frame.insetBy(dx: -inset, dy: 0))
        }
        lastSelected = selected
    }

    // MARK: Layout

    /// The pinned tabs' share of the bar, gaps included.
    private var pinnedSpan: CGFloat { CGFloat(pinnedCount) * (pinnedWidth + gap) }

    private var tabWidth: CGFloat {
        let others = order.count - pinnedCount
        let available = bounds.width - inset * 2 - plusWidth - 4 - pinnedSpan
        return max(minWidth, (available - gap * CGFloat(max(others - 1, 0))) / CGFloat(max(others, 1)))
    }

    private func frame(at index: Int) -> NSRect {
        let p = pinnedCount
        if index < p { return NSRect(x: inset + CGFloat(index) * (pinnedWidth + gap), y: 4, width: pinnedWidth, height: Self.tabHeight) }
        return NSRect(x: inset + pinnedSpan + CGFloat(index - p) * (tabWidth + gap), y: 4, width: tabWidth, height: Self.tabHeight)
    }

    override func layout() {
        super.layout()
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width - plusWidth - 4, height: bounds.height)
        plus.frame = NSRect(x: bounds.width - plusWidth - inset + 2, y: (bounds.height - 28) / 2, width: 28, height: 28)
        arrange(animated: false)
    }

    private var reduceMotion: Bool { Motion.reduced }

    /// Puts each tab in its place (gliding there, unless it's being dragged or motion is reduced).
    private func arrange(animated: Bool) {
        let others = CGFloat(order.count - pinnedCount)
        strip.frame = NSRect(x: 0, y: 0, width: max(scroll.bounds.width, inset * 2 + pinnedSpan + others * tabWidth + max(others - 1, 0) * gap),
                             height: bounds.height)
        let glide = animated && !reduceMotion && window != nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = glide ? Motion.standard : 0
            context.timingFunction = Motion.glide
            context.allowsImplicitAnimation = glide
            for (i, id) in order.enumerated() where id != dragging?.id {
                guard let b = buttons[id] else { continue }
                if glide, b.frame.width > 0 { b.animator().frame = frame(at: i) } else { b.frame = frame(at: i) }
            }
        }
    }

    /// A hairline between two plain tabs: none beside the selected tab, or the one under the pointer.
    private func updateDividers() {
        for (i, id) in order.enumerated() {
            guard let b = buttons[id] else { continue }
            let next = i + 1 < order.count ? buttons[order[i + 1]] : nil
            let plain: (TabButton?) -> Bool = { $0.map { !$0.isSelected && !$0.isHovered } ?? false }
            b.showsTrailingDivider = plain(b) && plain(next)
        }
    }

    // MARK: Dragging to reorder

    private func drag(_ id: TabID, _ phase: TabButton.DragPhase, _ x: CGFloat) {
        guard let b = buttons[id], let from = order.firstIndex(of: id), !pinned.contains(id) else { return }
        let p = pinnedCount
        switch phase {
        case .began:
            dragging = (id, x - b.frame.minX)
            b.layer?.zPosition = 1
            strip.addSubview(b, positioned: .above, relativeTo: nil)
        case .moved:
            guard let grab = dragging?.grab else { return }
            // Ordinary tabs move among themselves, after the pinned ones.
            let start = inset + pinnedSpan
            let left = min(max(start, x - grab), strip.bounds.width - inset - tabWidth)
            b.frame.origin.x = left
            let target = min(max(p, p + Int(((left - start) + tabWidth / 2) / (tabWidth + gap))), order.count - 1)
            if target != from {
                order.remove(at: from)
                order.insert(id, at: target)
                arrange(animated: true)
                updateDividers()
            }
        case .ended:
            let index = order.firstIndex(of: id) ?? from
            dragging = nil
            b.layer?.zPosition = 0
            arrange(animated: true)
            onMove(id, index)
        }
    }

    // MARK: The empty bar

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onNewTab() } else { super.mouseDown(with: event) }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    /// Double-clicking the empty part of the strip opens a new tab too.
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let bar = enclosingScrollView?.superview as? TabBar { bar.mouseDown(with: event) }
        else { super.mouseDown(with: event) }
    }
}

/// One tab: drawn by hand so every state is exactly right in light and dark, active and inactive.
@MainActor
final class TabButton: NSView {
    enum DragPhase { case began, moved, ended }

    let id: TabID
    var onSelect: (TabID) -> Void = { _ in }
    var onClose: (TabID) -> Void = { _ in }
    var onMute: (TabID) -> Void = { _ in }
    var menuFor: (TabID) -> NSMenu? = { _ in nil }
    var onHover: (Bool) -> Void = { _ in }
    var onDrag: (TabID, DragPhase, CGFloat) -> Void = { _, _, _ in }

    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            title.font = Self.font(selected: isSelected)
            updateColours()
            setAccessibilityValue(isSelected)
            needsDisplay = true
            needsLayout = true
        }
    }
    private(set) var isHovered = false
    /// A pinned tab: just its icon, centred, and no close button (closing only puts it to sleep).
    var isPinned = false {
        didSet {
            guard isPinned != oldValue else { return }
            title.isHidden = isPinned
            splitMark.isHidden = !isInSplit || isPinned
            setAccessibilityHelp(isPinned ? "Pinned tab" : nil)
            updateMark()
            needsLayout = true
        }
    }
    /// One of Split View's two tabs: a small split mark before its title.
    var isInSplit = false {
        didSet {
            guard isInSplit != oldValue else { return }
            splitMark.isHidden = !isInSplit || isPinned   // a pinned tab is its icon alone
            updateLabel()
            needsLayout = true
        }
    }
    private let splitMark = NSImageView()
    var showsTrailingDivider = false { didSet { divider.isHidden = !showsTrailingDivider } }
    /// The hairline in the gap after this tab: its own layer, as drawing outside a view's bounds
    /// isn't reliably shown.
    private let divider = CALayer()

    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private struct TitleMeasure: Equatable { let text: String; let font: NSFont? }
    private var measured: (key: TitleMeasure, width: CGFloat, height: CGFloat)?
    private let close = HoverIconButton(symbol: "xmark", label: "Close Tab", pointSize: 9, weight: .bold, size: Design.Size.inlineButton)
    /// At the trailing edge while the tab plays sound (crossed out when muted): click to mute.
    private let speaker = HoverIconButton(symbol: "speaker.wave.2.fill", label: "Mute Tab", pointSize: 10, weight: .medium, size: Design.Size.inlineButton)
    private var audio = TabAudio.silent
    /// The camera or microphone in use (or asked for): its mark takes the speaker's place.
    private var capture = TabCapture.none
    private var favicon: NSImage?
    /// Asleep to save memory: under the pointer its icon dims and the saucer is parked beside it.
    var isAsleep = false { didSet { if isAsleep != oldValue { updateParked() } } }
    private let parked = NSImageView()
    private var tracking: NSTrackingArea?
    private var pressAt: NSPoint?
    private var isDragging = false

    private static func font(selected: Bool) -> NSFont { Design.Font.tab(selected: selected) }

    init(id: TabID) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        divider.isHidden = true
        divider.actions = ["hidden": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(divider)
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = Self.font(selected: false)
        title.lineBreakMode = .byTruncatingTail
        title.usesSingleLineMode = true
        title.cell?.truncatesLastVisibleLine = true
        close.action = { [weak self] in guard let self else { return }; self.onClose(self.id) }
        close.isHidden = true
        // The speaker mutes; a camera or microphone mark brings its tab forward, where it can be stopped.
        speaker.action = { [weak self] in
            guard let self else { return }
            if self.capture == .none { self.onMute(self.id) } else { self.onSelect(self.id) }
        }
        speaker.isHidden = true
        parked.image = SleepingTab.parkedSaucer
        parked.isHidden = true
        parked.setAccessibilityElement(false)
        splitMark.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
        splitMark.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        splitMark.contentTintColor = .controlAccentColor
        splitMark.isHidden = true
        splitMark.setAccessibilityElement(false)   // said in the tab's label instead
        for v in [icon, title, close, speaker, parked, splitMark] as [NSView] { addSubview(v) }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        updateColours()
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(title text: String, icon image: NSImage?, audio: TabAudio, capture: TabCapture) {
        if audio != self.audio || capture != self.capture {
            self.audio = audio
            self.capture = capture
            updateMark()
        }
        favicon = image
        updateIcon()
        guard title.stringValue != text else { return }
        title.stringValue = text
        toolTip = text
        updateLabel()
        needsLayout = true
    }

    private func updateLabel() {
        setAccessibilityLabel(isInSplit ? "\(title.stringValue), in Split View" : title.stringValue)
    }

    /// The speaker's slot: the camera or microphone mark when there is one (red while in use),
    /// otherwise the speaker while the tab makes sound.
    private func updateMark() {
        if let symbol = capture.symbol, let label = capture.label {
            speaker.isHidden = isPinned && capture.isLive   // a pinned tab's icon has become the mark
            speaker.setSymbol(symbol, label: label)
            speaker.tint = capture.isLive ? .systemRed : .secondaryLabelColor
        } else {
            speaker.isHidden = audio == .silent
            speaker.tint = .secondaryLabelColor
            if audio == .muted { speaker.setSymbol("speaker.slash.fill", label: "Unmute Tab") }
            if audio == .playing { speaker.setSymbol("speaker.wave.2.fill", label: "Mute Tab") }
        }
        updateIcon()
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

    private func updateParked() {
        let show = isAsleep && isHovered
        parked.isHidden = !show
        icon.alphaValue = show ? 0.45 : (isKeyWindow || isSelected ? 1 : 0.6)
        let text = title.stringValue
        toolTip = isAsleep ? "\(text)\nAsleep to save memory" : text
        setAccessibilityHelp(isAsleep ? "Asleep to save memory" : nil)
    }

    // MARK: Drawing

    private var isKeyWindow: Bool { window?.isMainWindow ?? true }

    private func updateColours() {
        title.textColor = isSelected ? (isKeyWindow ? .labelColor : .secondaryLabelColor)
                                     : (isKeyWindow ? .secondaryLabelColor : .tertiaryLabelColor)
        icon.alphaValue = isKeyWindow || isSelected ? 1 : 0.6
    }

    /// The window became or stopped being the main one (the tab bar tells every button: one
    /// observer for the bar, not two for each of hundreds of tabs).
    func windowStateChanged() { updateColours(); needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColours(); needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Design.Radius.item, yRadius: Design.Radius.item)
        if isSelected {
            // Raised a little from the bar (quieter in a window in the background), edged with
            // the system hairline: no hand-made shadow.
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setAlpha(isKeyWindow ? 1 : 0.6)
            Design.selectedTab.setFill()
            shape.fill()
            Design.divider.setStroke()
            shape.lineWidth = 0.5
            shape.stroke()
            NSGraphicsContext.restoreGraphicsState()
        } else if isHovered || isDragging {
            Design.fill(.hover).setFill()
            shape.fill()
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            divider.backgroundColor = Design.divider.cgColor
        }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let h = bounds.height
        if isPinned {
            close.frame = .zero
            speaker.frame = NSRect(x: bounds.width - 15, y: h - 16, width: 14, height: 14)
            let size: CGFloat = 16
            icon.frame = NSRect(x: (bounds.width - size) / 2, y: (h - size) / 2, width: size, height: size)
            parked.frame = NSRect(x: icon.frame.minX + size - 6, y: icon.frame.minY - 4, width: 11, height: 11)
            return
        }
        close.frame = NSRect(x: 6, y: (h - 18) / 2, width: 18, height: 18)
        speaker.frame = NSRect(x: bounds.width - 24, y: (h - 18) / 2, width: 18, height: 18)
        let hairline = 1 / (window?.backingScaleFactor ?? 2)
        divider.frame = NSRect(x: bounds.maxX + 1 - hairline / 2, y: (h - 16) / 2, width: hairline, height: 16)
        // Icon and title centred together, clear of the close button on both sides.
        let side: CGFloat = 28
        let room = max(0, bounds.width - side * 2)
        let iconSize: CGFloat = 16, spacing: CGFloat = 6
        // Measured from the text itself (a label's own size shrinks to its last frame), and only
        // when the text or its weight changed: every tab is laid out again as one opens or closes.
        let measuring = TitleMeasure(text: title.stringValue, font: title.font)
        if measured?.key != measuring {
            measured = (measuring, ceil(title.attributedStringValue.size().width) + 4, ceil(title.intrinsicContentSize.height))
        }
        let natural = measured?.width ?? 0
        let mark: CGFloat = isInSplit ? 12 + Design.Space.xxs : 0
        let textWidth = min(natural, max(0, room - iconSize - spacing - mark))
        let group = iconSize + spacing + mark + textWidth
        let start = side + max(0, (room - group) / 2)
        icon.frame = NSRect(x: start, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
        parked.frame = NSRect(x: start + iconSize - 6, y: (h - iconSize) / 2 - 4, width: 11, height: 11)
        splitMark.frame = NSRect(x: start + iconSize + spacing, y: (h - 12) / 2, width: 12, height: 12)
        let textHeight = measured?.height ?? 0
        title.frame = NSRect(x: start + iconSize + spacing + mark, y: (h - textHeight) / 2, width: textWidth, height: textHeight)
    }

    // MARK: Pointer

    override func menu(for event: NSEvent) -> NSMenu? { menuFor(id) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    private func setHovered(_ on: Bool) {
        guard on != isHovered else { return }
        isHovered = on
        close.isHidden = !on || isPinned
        updateParked()
        needsDisplay = true
        onHover(on)
    }

    /// Selected as the button goes down, as Safari's tabs; dragging past a few points moves it.
    override func mouseDown(with event: NSEvent) {
        pressAt = event.locationInWindow
        if !isSelected { onSelect(id) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = pressAt, let strip = superview else { return }
        let x = strip.convert(event.locationInWindow, from: nil).x
        if !isDragging {
            guard abs(event.locationInWindow.x - start.x) > 4 else { return }
            isDragging = true
            onDrag(id, .began, strip.convert(start, from: nil).x)
            needsDisplay = true
        }
        onDrag(id, .moved, x)
    }
    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            onDrag(id, .ended, 0)
            needsDisplay = true
        }
        pressAt = nil
    }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2, !isPinned { onClose(id) } }

    override func accessibilityPerformPress() -> Bool { onSelect(id); return true }
}

/// A small borderless symbol button with a soft round highlight under the pointer (the tab's
/// close button, the bar's +).
@MainActor
final class HoverIconButton: NSView {
    var action: () -> Void = {}
    private let image = NSImageView()
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(symbol: String, label: String, pointSize: CGFloat = 13, weight: NSFont.Weight = .medium, size: CGFloat = Design.Size.pointerTarget) {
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
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        image.frame = bounds
    }

    /// The symbol's colour (secondary unless a mark needs its own, as a red camera).
    var tint: NSColor = .secondaryLabelColor { didSet { image.contentTintColor = tint } }

    /// A different symbol and name (the address field's reload button becomes Stop while loading).
    private var shown = ""

    /// Asked for on every page change: the picture is made again only when it changes.
    func setSymbol(_ symbol: String, label: String) {
        guard symbol + "\u{0}" + label != shown else { return }
        shown = symbol + "\u{0}" + label
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        setAccessibilityLabel(label)
        toolTip = label
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering || pressed else { return }
        Design.fill(pressed ? .pressed : .iconHover).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; image.contentTintColor = .labelColor }
    override func mouseExited(with event: NSEvent) { hovering = false; image.contentTintColor = .secondaryLabelColor }
    override func mouseDown(with event: NSEvent) { pressed = true; Motion.press(image, down: true) }
    override func mouseUp(with event: NSEvent) {
        pressed = false
        Motion.press(image, down: false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }
}

/// Tabs asleep to save memory.
@MainActor
enum SleepingTab {
    /// The little saucer parked beside a sleeping tab's icon.
    static let parkedSaucer: NSImage? = {
        let renderer = ImageRenderer(content: SaucerArt(beam: 0).frame(width: 11, height: 11))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage
    }()
}
