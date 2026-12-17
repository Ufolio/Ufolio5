import AppKit
import SwiftUI

/// Ufolio's own box for a question or a message, in place of the Mac's alert: who's asking (the
/// site's icon, or a symbol) beside a short heading, one plain line, and capsule buttons, the one
/// to go ahead on the right in Ufolio's violet (red when it deletes or can't be undone). Liquid
/// Glass on macOS 26 (the owner's choice for these boxes, as for notices); flat frosted glass
/// before it. Over a window it pops in above a soft dim, and the window waits for the answer, as
/// a sheet's does; with no window it's a box of its own in the middle of the screen.
///
/// It reads as NSAlert does (messageText, informativeText, addButton, accessoryView,
/// beginSheetModal, runModal), so each box only changed its type. Answers are NSAlert's: the first
/// button added is `.alertFirstButtonReturn`, and the next ones count on from there.
@MainActor
final class UfolioAlert {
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
    /// The buttons, in the order they were added (the first is the one to go ahead). Only their
    /// title, key and `hasDestructiveAction` are read: the box draws its own.
    private(set) var buttons: [NSButton] = []
    /// The box's window: its `initialFirstResponder` takes the typing when it opens.
    let window: NSPanel = AlertPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)

    private var parent: NSWindow?
    private var dim: NSView?
    private var answer: ((NSApplication.ModalResponse) -> Void)?
    private var isModal = false
    private var keyMonitor: Any?
    private var closeWatch: NSObjectProtocol?
    private var resizeWatch: NSObjectProtocol?
    private var finished = false
    /// Keeps each box alive until it's answered (a sheet's caller often lets go of it).
    private static var showing: [UfolioAlert] = []

    init() {}

    /// A failure to report (a file that couldn't be saved): its description and what to do.
    convenience init(error: Error) {
        self.init()
        let error = error as NSError
        messageText = error.localizedDescription
        informativeText = error.localizedRecoverySuggestion ?? error.localizedFailureReason ?? ""
        alertStyle = .warning
    }

    /// The first button is the safe way out as well as the one Return presses (a warning's Go Back): Esc presses it
    /// too, never the last button (on a look-alike site's warning, Esc went on to the site).
    var escapeGoesAhead = false

    @discardableResult
    func addButton(withTitle title: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        // As NSAlert: Return goes ahead; Esc is Cancel (or Don't…, the way out).
        if buttons.isEmpty { button.keyEquivalent = "\r" }
        else if title == "Cancel" { button.keyEquivalent = "\u{1b}" }
        buttons.append(button)
        return button
    }

    // MARK: Showing it

    /// Whether a box is up over `window` (or waiting its turn there).
    static func isShowing(over window: NSWindow) -> Bool {
        showing.contains { $0.parent === window } || waiting.contains { $0.parent === window }
    }
    /// Boxes for a window that already has one: each comes up as the one before is answered, as
    /// sheets queue.
    private static var waiting: [UfolioAlert] = []

    /// Over `window`, which waits for the answer (its menus and clicks), as a sheet's would.
    func beginSheetModal(for window: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        answer = completionHandler
        parent = window
        // Answered once, even if the window goes first (a page waits for its answer).
        closeWatch = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(.abort) }
        }
        resizeWatch = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.centre() }
        }
        if Self.showing.contains(where: { $0.parent === window }) {
            Self.waiting.append(self)
            return
        }
        present(over: window)
    }

    /// A box of its own (over the window in front, if there is one), waiting here for the answer.
    func runModal() -> NSApplication.ModalResponse {
        isModal = true
        let over = NSApp.keyWindow?.sheetParent ?? NSApp.mainWindow ?? NSApp.keyWindow
        present(over: over?.isVisible == true && !(over is AlertPanel) ? over : nil)
        var response = NSApplication.ModalResponse.abort
        answer = { response = $0 }
        _ = NSApp.runModal(for: window)
        return response
    }

    private func present(over parent: NSWindow?) {
        Self.showing.append(self)
        if buttons.isEmpty { addButton(withTitle: "OK") }
        if !escapeGoesAhead, !buttons.contains(where: { $0.keyEquivalent == "\u{1b}" }), buttons.count > 1 {
            buttons.last?.keyEquivalent = "\u{1b}"   // two or more: the last is the way out
        } else if buttons.count == 1 {
            buttons[0].keyEquivalent = "\r"
        }
        self.parent = parent
        let host = NSHostingView(rootView: AlertBox(alert: self) { [weak self] index in
            self?.finish(NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index))
        }.brandTint())
        // Measured at its own size (with no sizing options a hosting view measures 0 × 0, and the
        // box was invisible over its dim), then fixed there.
        let size = host.fittingSize
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.setContentSize(size)
        window.appearance = parent?.effectiveAppearance
        window.setAccessibilityLabel(messageText)
        if let parent {
            coverParent(parent)
            centre()
            parent.addChildWindow(window, ordered: .above)
        } else {
            window.center()
        }
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        if let first = window.initialFirstResponder { window.makeFirstResponder(first) }
        watchKeys()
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
        dim.alphaValue = 0
        frame.addSubview(dim, positioned: .above, relativeTo: nil)
        self.dim = dim
        Motion.animate(Motion.standard) { dim.animator().alphaValue = 1 }
    }

    /// Return goes ahead (Enter too); Esc takes the way out. Only while this box has the keyboard.
    private func watchKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode, window = event.window
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let self, window === self.window else { return false }
                // Mid-word in an input method (Japanese, Chinese…), Return confirms the word and Esc drops it: theirs.
                if let editor = self.window.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
                let key: String
                switch code {
                case 36, 76: key = "\r"
                case 53: key = self.escapeGoesAhead ? "\r" : "\u{1b}"
                default: return false
                }
                guard let index = self.buttons.firstIndex(where: { $0.keyEquivalent == key }) else { return false }
                self.finish(NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index))
                return true
            }
            return used ? nil : event
        }
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        guard !finished else { return }
        finished = true
        Self.waiting.removeAll { $0 === self }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        for watch in [closeWatch, resizeWatch].compactMap({ $0 }) { NotificationCenter.default.removeObserver(watch) }
        keyMonitor = nil
        let window = window, dim = dim, parent = parent
        if isModal { NSApp.stopModal() }
        answer?(response)
        answer = nil
        Motion.animate(Motion.quick) { dim?.animator().alphaValue = 0 }
        Motion.fadeOut(window) {
            parent?.removeChildWindow(window)
            window.orderOut(nil)
            // Its view holds the box, and the box holds this alert: let go, or every box stayed in memory.
            window.contentView = nil
            dim?.removeFromSuperview()
            Self.showing.removeAll { $0 === self }
            // The next box waiting for this window, if any; otherwise the window has the keyboard
            // again (unless it closed under the box: brought back, it was a dead window).
            if let parent, parent.isVisible, let next = Self.waiting.firstIndex(where: { $0.parent === parent }) {
                Self.waiting.remove(at: next).present(over: parent)
            } else if let parent, parent.isVisible {
                parent.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// The picture beside the heading when the box has none of its own.
    fileprivate var fallbackSymbol: String? {
        if icon == nil, symbol == nil, alertStyle != .informational { return "exclamationmark.triangle.fill" }
        return nil
    }
}

/// The box's window: borderless and clear (the box draws its own glass and shadow), takes the
/// keyboard, and never becomes the main window, so the browser behind keeps its colour.
private final class AlertPanel: NSPanel {
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        isMovable = false
        level = .modalPanel
        setAccessibilitySubrole(.dialog)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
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

private struct AlertBox: View {
    let alert: UfolioAlert
    let answer: (Int) -> Void
    @State private var shown = false
    private static let width: CGFloat = 340
    /// Room round the box for its shadow (the window is clear there).
    private static let margin: CGFloat = 36

    private var stacked: Bool {
        alert.buttons.count > 2 || alert.buttons.contains { $0.title.count > 16 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
            if !alert.informativeText.isEmpty { message.padding(.top, 10) }
            if let accessory = alert.accessoryView {
                let size = accessory.frame.size == .zero ? accessory.fittingSize : accessory.frame.size
                Accessory(view: accessory)
                    .frame(width: size.width, height: size.height)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
            }
            if alert.showsSuppressionButton, let check = alert.suppressionButton {
                Accessory(view: check)
                    .fixedSize()
                    .padding(.top, 12)
            }
            buttonRow.padding(.top, 18)
        }
        .padding(20)
        .frame(width: max(Self.width, (alert.accessoryView?.frame.width ?? 0) + 40))
        .modifier(AlertGlass())
        .shadow(color: .black.opacity(0.28), radius: 24, y: 10)
        .scaleEffect(shown || Motion.reduced ? 1 : 0.94)
        .padding(Self.margin)
        .onAppear { withAnimation(Motion.spring) { shown = true } }
        .accessibilityElement(children: .contain)
    }

    private var heading: some View {
        HStack(alignment: .center, spacing: 12) {
            AlertTile(icon: alert.icon, symbol: alert.symbol ?? alert.fallbackSymbol,
                      tint: alert.buttons.first?.hasDestructiveAction == true ? Color(nsColor: .systemRed)
                          : alert.alertStyle != .informational ? Color(nsColor: .systemOrange) : GuardPalette.violet)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.messageText)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = alert.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// The line under the heading. A page's long message scrolls rather than filling the screen.
    @ViewBuilder private var message: some View {
        let text = Text(alert.informativeText)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .lineSpacing(2)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        if alert.informativeText.count > 420 {
            ScrollView { text }.frame(height: 200)
        } else {
            text
        }
    }

    @ViewBuilder private var buttonRow: some View {
        let indices = Array(alert.buttons.indices)
        if stacked {
            VStack(spacing: 8) {
                ForEach(indices, id: \.self) { button($0) }
            }
        } else {
            // Side by side, the one to go ahead on the right (as the Mac's own).
            HStack(spacing: 8) {
                ForEach(indices.reversed(), id: \.self) { button($0) }
            }
        }
    }

    private func button(_ index: Int) -> some View {
        let model = alert.buttons[index]
        let role: AlertButtonStyle.Role = index == 0 ? (model.hasDestructiveAction ? .destructive : .primary)
                                                     : (model.hasDestructiveAction ? .destructive : .secondary)
        return Button(model.title) { answer(index) }
            .buttonStyle(AlertButtonStyle(role: role))
            .accessibilityHint(model.keyEquivalent == "\r" ? "Return" : model.keyEquivalent == "\u{1b}" ? "Escape" : "")
    }
}

/// Who's asking: the site's icon in a rounded tile, with a small violet badge saying what for;
/// or a symbol of its own; or Ufolio's icon.
private struct AlertTile: View {
    let icon: NSImage?
    let symbol: String?
    /// The symbol's colour: violet, orange for a warning, red when the box deletes something.
    let tint: Color

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.08))
                .frame(width: 38, height: 38)
                .overlay {
                    if let icon {
                        Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                            .frame(width: 24, height: 24)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    } else if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(tint)
                    } else {
                        Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit().frame(width: 30, height: 30)
                    }
                }
            if icon != nil, let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(tint))
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5))
                    .offset(x: 5, y: 5)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Capsule buttons: the one to go ahead in violet (red when it deletes), the others soft glass.
private struct AlertButtonStyle: ButtonStyle {
    enum Role { case primary, secondary, destructive }
    let role: Role
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: role == .secondary ? .regular : .semibold))
            .foregroundStyle(role == .secondary ? Color.primary : Color.white)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(Capsule().fill(fill))
            .brightness(role != .secondary && hovering ? 0.05 : 0)
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.96 : 1)
            .opacity(configuration.isPressed && Motion.reduced ? 0.8 : 1)
            .animation(Motion.hover, value: configuration.isPressed)
            .animation(Motion.hover, value: hovering)
            .onHover { hovering = $0 }
    }

    private var fill: Color {
        switch role {
        case .primary: GuardPalette.violet
        case .destructive: Color(nsColor: .systemRed)
        case .secondary: Color.primary.opacity(hovering ? 0.13 : 0.08)
        }
    }
}

/// Liquid Glass on macOS 26; before it, the Mac's frosted glass of what's behind the window.
private struct AlertGlass: ViewModifier {
    private let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(FrostBehind().clipShape(shape))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
    }
}

private struct FrostBehind: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// A box's own AppKit fields (a name, a password, a tick box), as they are.
private struct Accessory: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}
