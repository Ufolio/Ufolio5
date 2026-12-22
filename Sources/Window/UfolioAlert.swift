import AppKit

/// Ufolio's own box for a question or a message, in place of the Mac's alert: who's asking (the site's icon, or a
/// symbol) beside a short heading, a plain line, and the buttons, the one to go ahead filled (red when it
/// deletes or can't be undone). Liquid Glass on macOS 26, frosted glass before it. Over a window it comes up at once
/// above a soft dim, and the window waits for the answer, as a sheet's does; with no window it's a box of its own in
/// the middle of the screen.
///
/// Plain AppKit throughout (Ufolio's own button, the Mac's text, glass and window shadow), so it's up the moment it's asked
/// for and gone the moment it's answered: what the answer does runs after the box has gone.
///
/// It reads as NSAlert does (messageText, informativeText, addButton, accessoryView, beginSheetModal, runModal), and
/// answers as it does: the first button added is `.alertFirstButtonReturn`, and the next ones count on from there.
@MainActor
final class UfolioAlert: NSObject {
    var messageText = ""
    var informativeText = ""
    /// Who's asking, under the heading (a site's name, say).
    var subtitle: String?
    /// The site's or extension's own icon, in the tile beside the heading.
    var icon: NSImage?
    /// A symbol: on a small badge on `icon` (what the box is about), or the tile's own picture.
    var symbol: String?
    /// `.warning` and `.critical` show a warning sign when the box has no icon or symbol of its own.
    var alertStyle: NSAlert.Style = .informational
    /// Fields under the text (a name, a password), at their own size.
    var accessoryView: NSView?
    var showsSuppressionButton = false
    let suppressionButton: NSButton? = NSButton(checkboxWithTitle: "Don’t ask again", target: nil, action: nil)
    /// The buttons, in the order they were added (the first is the one to go ahead), shown as they are.
    private(set) var buttons: [NSButton] = []
    /// The first button is the safe way out as well as the one Return presses (a warning's Go Back): Esc presses it
    /// too, never the last button (on a look-alike site's warning, Esc went on to the site).
    var escapeGoesAhead = false
    /// The box's window: its `initialFirstResponder` takes the typing when it opens.
    let window: NSPanel = AlertPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)

    private var parent: NSWindow?
    private var dim: NSView?
    private var answer: ((NSApplication.ModalResponse) -> Void)?
    private var isModal = false
    private var watches: [NSObjectProtocol] = []
    private var finished = false
    /// Keeps each box alive until it's answered (a sheet's caller often lets go of it).
    private static var showing: [UfolioAlert] = []
    /// On screen now (not waiting its turn).
    var isUp: Bool { Self.showing.contains { $0 === self } }
    /// Boxes for a window that already has one: each comes up as the one before is answered, as sheets queue.
    private static var waiting: [UfolioAlert] = []

    override init() { super.init() }

    /// A failure to report (a file that couldn't be saved): its description and what to do.
    convenience init(error: Error) {
        self.init()
        let error = error as NSError
        messageText = error.localizedDescription
        informativeText = error.localizedRecoverySuggestion ?? error.localizedFailureReason ?? ""
        alertStyle = .warning
    }

    @discardableResult
    func addButton(withTitle title: String) -> NSButton {
        let button = UfolioButton(title: title, target: self, action: #selector(pressed))
        button.height = ButtonLook.large
        // As NSAlert: Return goes ahead; Esc is Cancel (or the way out, below).
        if buttons.isEmpty { button.keyEquivalent = "\r" } else if title == "Cancel" { button.keyEquivalent = "\u{1b}" }
        buttons.append(button)
        return button
    }

    // MARK: Showing it

    /// Taken down as if its way out were pressed (the last button): for a box whose question no longer stands.
    func cancel() { finish(Self.response(max(0, buttons.count - 1))) }

    /// Every box up or waiting over `window` taken down, each answered as its way out (The Vault locking: a box asking
    /// to delete a document or passkey stayed up over the locked door, naming it).
    static func cancelAll(over window: NSWindow) {
        let mine = { (box: UfolioAlert) in box.parent === window }
        // Those waiting first: one taken down from the front would bring the next up, only to go again.
        (waiting.filter(mine) + showing.filter(mine)).forEach { $0.cancel() }
    }

    /// Whether a box is up over `window` (or waiting its turn there).
    static func isShowing(over window: NSWindow) -> Bool {
        showing.contains { $0.parent === window } || waiting.contains { $0.parent === window }
    }

    /// Over `window`, which waits for the answer (its menus and clicks), as a sheet's would.
    func beginSheetModal(for window: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        answer = completionHandler
        parent = window
        let center = NotificationCenter.default
        watches = [
            // Answered once, even if the window goes first (a page waits for its answer).
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(.abort) }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.centre() }
            },
            // Its window came forward (a click on the dim, a menu command): the box keeps the keyboard, as a sheet does.
            // Keys went to the window behind, where Delete could take a bookmark.
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.takeKeyboard() } }
            },
            // Its window is back from the Dock, or Ufolio from being hidden: a box that waited for that comes up.
            center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { Self.showNext(over: window) }
            },
            center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Self.showNext(over: window) }
            },
        ]
        if Self.showing.contains(where: { $0.parent === window }) || Self.isAway(window) { Self.waiting.append(self); return }
        present(over: window, takingKeyboard: Self.mayTakeKeyboard(for: window))
    }

    /// In the Dock, or hidden with Ufolio: a box shown then came up on its own over whatever you were doing, its window
    /// nowhere to be seen.
    private static func isAway(_ window: NSWindow) -> Bool { window.isMiniaturized || NSApp.isHidden }

    /// Whether you're in this window (or a panel or pop-up of it). A page in a window behind, or while you're in another
    /// app, put up a box that took your typing: the next Return said OK to a question you hadn't seen.
    private static func mayTakeKeyboard(for window: NSWindow) -> Bool {
        guard NSApp.isActive else { return false }   // it takes the keyboard as its window comes forward
        var front = NSApp.keyWindow
        while let here = front, here !== window { front = here.sheetParent ?? here.parent }
        return front === window || NSApp.mainWindow == nil || NSApp.mainWindow === window
    }

    /// The next box waiting for `window`, if none is up over it.
    private static func showNext(over window: NSWindow) {
        guard !isAway(window), !showing.contains(where: { $0.parent === window }),
              let next = waiting.firstIndex(where: { $0.parent === window }) else { return }
        waiting.remove(at: next).present(over: window, takingKeyboard: mayTakeKeyboard(for: window))
    }

    /// A box of its own (over the window in front, if there is one), waiting here for the answer.
    func runModal() -> NSApplication.ModalResponse {
        isModal = true
        var response = NSApplication.ModalResponse.abort
        answer = { response = $0 }
        let over = NSApp.keyWindow?.sheetParent ?? NSApp.mainWindow ?? NSApp.keyWindow
        present(over: over?.isVisible == true && !(over is AlertPanel) ? over : nil)
        _ = NSApp.runModal(for: window)
        return response
    }

    private func takeKeyboard() {
        guard !finished, let parent, parent.isKeyWindow, parent.attachedSheet == nil, Self.showing.contains(where: { $0 === self }) else { return }
        window.makeKey()
    }

    /// `takingKeyboard`: false for one whose turn came while you were typing in another window.
    private func present(over parent: NSWindow?, takingKeyboard: Bool = true) {
        Self.showing.append(self)
        if buttons.isEmpty { addButton(withTitle: "OK") }
        if buttons.count == 1 {
            buttons[0].keyEquivalent = "\r"
        } else if !escapeGoesAhead, !buttons.contains(where: { $0.keyEquivalent == "\u{1b}" }) {
            buttons.last?.keyEquivalent = "\u{1b}"   // two or more: the last is the way out
        }
        (window as? AlertPanel)?.onCancel = { [weak self] in
            guard let self else { return }
            if self.escapeGoesAhead { self.finish(.alertFirstButtonReturn) }
            else if let way = self.buttons.firstIndex(where: { $0.keyEquivalent == "\u{1b}" }) { self.finish(Self.response(way)) }
        }
        self.parent = parent
        window.appearance = parent?.effectiveAppearance
        let content = AlertContent.make(for: self)
        let size = content.frame.size   // taken first: a window's new content view is resized to the window
        window.contentView = content
        window.setContentSize(size)
        window.setAccessibilityLabel(messageText)
        // It fades in (a fade isn't movement, so it stays with Reduce Motion), but not as a modal alert: the modal loop
        // may not run the fade, and the alert stayed invisible.
        window.alphaValue = isModal ? 1 : 0
        if let parent {
            // At its window's own level: above it, it floated over Ufolio's other windows, and other apps'.
            window.level = parent.level
            window.sharingType = parent.sharingType   // The Vault's stays out of screenshots and screen sharing
            coverParent(parent)
            centre()
            parent.addChildWindow(window, ordered: .above)
        } else {
            window.center()
        }
        if takingKeyboard { window.makeKeyAndOrderFront(nil) }
        if let first = window.initialFirstResponder { window.makeFirstResponder(first) }
        if !isModal {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.quick
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().alphaValue = 1
            }
        }
    }

    /// In the middle of the window, a little above centre (where the eye goes), on whole points.
    private func centre() {
        guard let parent else { return }
        let size = window.frame.size, area = parent.frame
        window.setFrameOrigin(NSPoint(x: (area.midX - size.width / 2).rounded(),
                                      y: (area.midY - size.height / 2 + area.height * 0.06).rounded()))
    }

    /// A soft dim over the whole window, toolbar included; a click on it does nothing.
    private func coverParent(_ parent: NSWindow) {
        guard let frame = parent.contentView?.superview ?? parent.contentView else { return }
        let dim = AlertDim(frame: frame.bounds)
        dim.autoresizingMask = [.width, .height]
        frame.addSubview(dim, positioned: .above, relativeTo: nil)
        self.dim = dim
    }

    private static func response(_ index: Int) -> NSApplication.ModalResponse {
        NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index)
    }

    @objc private func pressed(_ sender: NSButton) {
        if let index = buttons.firstIndex(of: sender) { finish(Self.response(index)) }
    }

    /// Gone at once; then the answer, so whatever it does (unlocking The Vault, saving) never holds the box up.
    private func finish(_ response: NSApplication.ModalResponse) {
        guard !finished else { return }
        finished = true
        Self.waiting.removeAll { $0 === self }
        watches.forEach(NotificationCenter.default.removeObserver)
        watches = []
        // Only a box you were in gives the keyboard back: one taken down by itself (The Vault locking) brought its
        // window forward over the one you were typing in.
        let hadKeyboard = window.isKeyWindow
        let parent = parent
        parent?.removeChildWindow(window)
        window.orderOut(nil)
        window.contentView = nil   // the content holds this alert's buttons: let go, or every box stayed in memory
        dim?.removeFromSuperview()
        Self.showing.removeAll { $0 === self }
        // The next box waiting for this window, if any; otherwise the window has the keyboard again (unless it
        // closed under the box: brought back, it was a dead window). Not while another box is up over it: one
        // withdrawn while waiting its turn put the next on top of that one, or took the keyboard from it.
        if let parent, parent.isVisible, !Self.showing.contains(where: { $0.parent === parent }) {
            if let next = Self.waiting.firstIndex(where: { $0.parent === parent }) {
                Self.waiting.remove(at: next).present(over: parent, takingKeyboard: hadKeyboard)
            } else if hadKeyboard {
                parent.makeKeyAndOrderFront(nil)
            }
        }
        let answer = answer
        self.answer = nil
        if isModal {
            NSApp.stopModal()
            answer?(response)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { answer?(response) } }
        }
    }

    /// The picture beside the heading when the box has none of its own.
    fileprivate var fallbackSymbol: String? {
        icon == nil && symbol == nil && alertStyle != .informational ? "exclamationmark.triangle.fill" : nil
    }

    /// The symbol's colour: violet, orange for a warning, red when the box deletes something.
    fileprivate var tint: NSColor {
        if buttons.first?.hasDestructiveAction == true { return .systemRed }
        return alertStyle == .informational ? AlertContent.violet : .systemOrange
    }
}

/// The box's window: borderless and clear round the glass, with the Mac's own shadow; takes the keyboard, and never
/// becomes the main window, so the browser behind keeps its colour. Esc goes to `onCancel`.
private final class AlertPanel: NSPanel {
    var onCancel: () -> Void = {}

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        level = .modalPanel
        setAccessibilitySubrole(.dialog)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// The dim behind a box: a soft shade that takes every click and scroll, so the window waits.
private final class AlertDim: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.22).cgColor
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

// MARK: The box

@MainActor
private enum AlertContent {
    static let violet = NSColor(srgbRed: 0.55, green: 0.42, blue: 1.0, alpha: 1)
    static let radius = Design.Radius.panel
    static let inset: CGFloat = 20

    /// The glass, with the heading, text, fields and buttons on it.
    static func make(for alert: UfolioAlert) -> NSView {
        let width = max(340, (alert.accessoryView?.frame.width ?? 0) + inset * 2) - inset * 2
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: width + inset * 2).isActive = true
        stack.setHuggingPriority(.defaultHigh, for: .vertical)

        stack.addArrangedSubview(heading(alert, width: width))
        if !alert.informativeText.isEmpty { add(message(alert.informativeText, width: width), to: stack, gap: 10) }
        if let accessory = alert.accessoryView {
            if accessory.frame.size == .zero { accessory.setFrameSize(accessory.fittingSize) }
            accessory.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([accessory.widthAnchor.constraint(equalToConstant: accessory.frame.width),
                                         accessory.heightAnchor.constraint(equalToConstant: accessory.frame.height)])
            add(accessory, to: stack, gap: 14)
        }
        if alert.showsSuppressionButton, let check = alert.suppressionButton { add(check, to: stack, gap: 12) }
        let row = buttonRow(alert)
        add(row, to: stack, gap: 18)
        row.widthAnchor.constraint(equalToConstant: width).isActive = true

        // Measured from the content itself, then laid in the glass at that size.
        let size = stack.fittingSize
        stack.translatesAutoresizingMaskIntoConstraints = true
        stack.frame = NSRect(origin: .zero, size: size)
        stack.autoresizingMask = [.width, .height]
        let glass: NSView
        if #available(macOS 26.0, *) {
            let view = NSGlassEffectView(frame: stack.frame)
            view.cornerRadius = radius
            view.contentView = stack
            glass = view
        } else {
            let view = NSVisualEffectView()
            view.material = .popover
            view.blendingMode = .behindWindow
            view.state = .active
            view.wantsLayer = true
            view.layer?.cornerRadius = radius
            view.layer?.cornerCurve = .continuous
            view.layer?.masksToBounds = true
            view.layer?.borderWidth = 0.5
            view.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
            view.frame = stack.frame
            view.addSubview(stack)
            glass = view
        }
        glass.setAccessibilityElement(false)
        // Cut to the box's own shape: the glass shades a little outside it, which showed as faint square corners where
        // the window ends. The window's shadow is the Mac's, and follows the rounded shape.
        let box = NSView(frame: glass.frame)
        box.wantsLayer = true
        box.layer?.cornerRadius = radius
        box.layer?.cornerCurve = .continuous
        box.layer?.masksToBounds = true
        glass.autoresizingMask = [.width, .height]
        box.addSubview(glass)
        box.setAccessibilityElement(false)
        return box
    }

    private static func add(_ view: NSView, to stack: NSStackView, gap: CGFloat) {
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(gap, after: last) }
        stack.addArrangedSubview(view)
    }

    private static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, colour: NSColor = .labelColor,
                              width: CGFloat) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = colour
        field.isSelectable = false
        field.preferredMaxLayoutWidth = width
        return field
    }

    /// Who's asking, beside the heading and the site's name.
    private static func heading(_ alert: UfolioAlert, width: CGFloat) -> NSView {
        let title = label(alert.messageText, size: 15, weight: .semibold, width: width - 50)
        title.setAccessibilityRole(.staticText)
        let words = NSStackView(views: [title])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 2
        if let subtitle = alert.subtitle, !subtitle.isEmpty {
            let line = NSTextField(labelWithString: subtitle)
            line.font = .systemFont(ofSize: 12)
            line.textColor = .secondaryLabelColor
            line.lineBreakMode = .byTruncatingMiddle
            line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            words.addArrangedSubview(line)
        }
        let row = NSStackView(views: [AlertTile(alert), words])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    /// The line under the heading. A page's long message scrolls rather than filling the screen.
    private static func message(_ text: String, width: CGFloat) -> NSView {
        // Many lines scroll too: a page's message of a few hundred line breaks was short enough to be laid out whole,
        // and the box grew taller than the screen, its buttons out of reach below it.
        let lines = text.reduce(into: 1) { count, c in if c.isNewline { count += 1 } }
        guard text.count > 420 || lines > 14 else {
            let field = label(text, size: 13, colour: .secondaryLabelColor, width: width)
            field.isSelectable = true
            return field
        }
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        if let view = scroll.documentView as? NSTextView {
            view.string = text
            view.font = .systemFont(ofSize: 13)
            view.textColor = .secondaryLabelColor
            view.drawsBackground = false
            view.isEditable = false
            view.textContainerInset = .zero
            view.textContainer?.lineFragmentPadding = 0
        }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalToConstant: width),
                                     scroll.heightAnchor.constraint(equalToConstant: 200)])
        return scroll
    }

    /// Side by side with the one to go ahead on the right, as the Mac's own; one above another when there are three
    /// or a title is long.
    private static func buttonRow(_ alert: UfolioAlert) -> NSStackView {
        let stacked = alert.buttons.count > 2 || alert.buttons.contains { $0.title.count > 16 }
        for (index, button) in alert.buttons.enumerated() {
            (button as? UfolioButton)?.prominent = index == 0
            button.setContentHuggingPriority(.defaultLow, for: .horizontal)
            if button.keyEquivalent == "\r" { button.setAccessibilityHelp("Return") }
            else if button.keyEquivalent == "\u{1b}" { button.setAccessibilityHelp("Escape") }
        }
        let row = NSStackView(views: stacked ? alert.buttons : alert.buttons.reversed())
        row.orientation = stacked ? .vertical : .horizontal
        row.distribution = .fillEqually
        row.alignment = stacked ? .width : .centerY
        row.spacing = 8
        if stacked {
            for button in alert.buttons { button.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }
        }
        return row
    }
}

/// Who's asking: the site's icon in a rounded tile, with a small badge saying what for; or a symbol of its own; or
/// Ufolio's icon.
private final class AlertTile: NSView {
    private let tile = CALayer()

    init(_ alert: UfolioAlert) {
        super.init(frame: NSRect(x: 0, y: 0, width: 38, height: 38))
        wantsLayer = true
        tile.cornerRadius = 10
        tile.cornerCurve = .continuous
        tile.frame = bounds
        layer?.addSublayer(tile)
        layer?.masksToBounds = false
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 38), heightAnchor.constraint(equalToConstant: 38)])
        setAccessibilityElement(false)

        let symbol = alert.symbol ?? alert.fallbackSymbol
        let picture = NSImageView()
        picture.imageScaling = .scaleProportionallyUpOrDown
        if let icon = alert.icon {
            picture.image = icon
            picture.frame = NSRect(x: 7, y: 7, width: 24, height: 24)
            picture.wantsLayer = true
            picture.layer?.cornerRadius = 5
            picture.layer?.cornerCurve = .continuous
            picture.layer?.masksToBounds = true
        } else if let symbol {
            picture.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 17, weight: .semibold))
            picture.contentTintColor = alert.tint
            picture.frame = bounds.insetBy(dx: 8, dy: 8)
        } else {
            picture.image = NSApp.applicationIconImage
            picture.frame = bounds.insetBy(dx: 4, dy: 4)
        }
        addSubview(picture)

        if alert.icon != nil, let symbol {
            let badge = NSImageView(frame: NSRect(x: 25, y: -5, width: 18, height: 18))
            badge.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
            badge.contentTintColor = .white
            badge.imageScaling = .scaleNone
            badge.wantsLayer = true
            badge.layer?.backgroundColor = alert.tint.cgColor
            badge.layer?.cornerRadius = 9
            badge.layer?.borderWidth = 0.5
            badge.layer?.borderColor = NSColor.black.withAlphaComponent(0.18).cgColor
            addSubview(badge)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tile.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        }
    }
}
