import AppKit
import SwiftUI

/// Ufolio's one button (the owner's call, 19 December 2026): the same shape, heights, type and colours everywhere outside
/// the toolbar, with gently rounded corners rather than round ends. Here for SwiftUI (`UfolioButtonStyle`, every window's
/// default through `brandTint()`) and for AppKit (`UfolioButton`); Ufolio's own web pages match it in their CSS.
@MainActor
enum ButtonLook {
    static let small: CGFloat = 24, regular: CGFloat = 28, large: CGFloat = 34

    nonisolated static func radius(_ height: CGFloat) -> CGFloat { min(10, (height * 0.32).rounded()) }   // Design.Radius.control: Core is built without Window
    static func padding(_ height: CGFloat) -> CGFloat { height >= large ? 16 : height >= regular ? 12 : 9 }
    static func fontSize(_ height: CGFloat) -> CGFloat { height >= regular ? 13 : 12 }
    /// How strong the text colour's wash is behind a plain button.
    static func wash(pressed: Bool, hovering: Bool) -> CGFloat { pressed ? 0.19 : hovering ? 0.14 : 0.09 }
}

/// `prominent`: the one to go ahead, filled in the accent. `destructive` (or the button's own role): red words, or a red
/// fill when it's the one to go ahead. `fills`: as wide as it's given. `icon`: a symbol alone, square. `dark`: on a dark
/// ground whatever the Mac's look (The Vault, the setup guide). The height follows `.controlSize` unless `size` says.
struct UfolioButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false
    var fills = false
    var icon = false
    var size: ControlSize?
    var dark = false

    // The hover is kept in a view of its own: a button style's own @State is never set up.
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration, style: self) }

    private struct Look: View {
        let configuration: Configuration
        let style: UfolioButtonStyle
        @State private var hovering = false
        @AppStorage(Prefs.useMacAccent) private var useMac = false   // redrawn the moment it's switched
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var controlSize
        @Environment(\.colorScheme) private var scheme

        private var height: CGFloat {
            switch style.size ?? controlSize {
            case .mini, .small: ButtonLook.small
            case .large, .extraLarge: ButtonLook.large
            default: ButtonLook.regular
            }
        }
        private var red: Bool { style.destructive || configuration.role == .destructive }
        private var words: Color {
            if style.prominent { return red ? .white : Color(nsColor: Brand.onAccent) }
            return red ? .red : .primary
        }
        private var fill: Color {
            if style.prominent { return red ? .red : Color(nsColor: Brand.accent) }
            return .primary.opacity(ButtonLook.wash(pressed: configuration.isPressed, hovering: hovering && enabled))
        }

        var body: some View {
            let _ = useMac   // read here, or SwiftUI has no reason to redraw the button when it's switched
            let shape = RoundedRectangle(cornerRadius: ButtonLook.radius(height), style: .continuous)
            configuration.label
                .font(.system(size: ButtonLook.fontSize(height), weight: style.prominent ? .semibold : .medium))
                .foregroundStyle(words)
                .lineLimit(1)
                .padding(.horizontal, style.icon ? 0 : ButtonLook.padding(height))
                .frame(width: style.icon ? height : nil, height: height)
                .frame(maxWidth: style.fills ? .infinity : nil)
                .background(shape.fill(fill))
                // A filled button has no wash to deepen: it lightens under the pointer and darkens under the press.
                .brightness(!style.prominent || !enabled ? 0 : configuration.isPressed ? -0.06 : hovering ? 0.05 : 0)
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed && !Motion.contentStill ? 0.97 : 1)
                .animation(Motion.contentHover, value: hovering)
                .animation(Motion.contentSpring, value: configuration.isPressed)
                .onHover { hovering = $0 }
                .environment(\.colorScheme, style.dark ? .dark : scheme)
        }
    }
}

/// The same button in AppKit (Ufolio's boxes, the find bar).
final class UfolioButton: NSButton {
    var prominent = false { didSet { needsDisplay = true } }
    var height = ButtonLook.regular { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    fileprivate var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    override class var cellClass: AnyClass? { get { UfolioButtonCell.self } set {} }

    init(title: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryPushIn)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    fileprivate var words: NSAttributedString {
        let colour: NSColor = prominent ? (hasDestructiveAction ? .white : Brand.onAccent) : hasDestructiveAction ? .systemRed : .labelColor
        let line = NSMutableParagraphStyle()
        line.alignment = .center
        line.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: ButtonLook.fontSize(height), weight: prominent ? .semibold : .medium),
            .foregroundColor: colour, .paragraphStyle: line])
    }
    fileprivate var shape: NSBezierPath {
        let radius = ButtonLook.radius(height)
        return NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
    }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(words.size().width) + 2 * ButtonLook.padding(height), height: height) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    // Gone from under the pointer, it never hears the pointer leave: the find bar's Done came back still lit.
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); hovering = false }
    override func viewDidHide() { super.viewDidHide(); hovering = false }
}

private final class UfolioButtonCell: NSButtonCell {
    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
        isHighlighted = flag
        controlView.needsDisplay = true   // drawn whole, below, never the Mac's own press over it
    }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let button = controlView as? UfolioButton else { return }
        let faded: CGFloat = isEnabled ? 1 : 0.45
        var fill = NSColor.labelColor.withAlphaComponent(ButtonLook.wash(pressed: isHighlighted, hovering: button.hovering && isEnabled) * faded)
        if button.prominent {
            fill = button.hasDestructiveAction ? .systemRed : Brand.accent
            if isHighlighted { fill = fill.blended(withFraction: 0.12, of: .black) ?? fill }
            else if button.hovering, isEnabled { fill = fill.blended(withFraction: 0.08, of: .white) ?? fill }
            fill = fill.withAlphaComponent(faded)
        }
        fill.setFill()
        button.shape.fill()
        let words = button.words, size = words.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setAlpha(faded)
        words.draw(with: NSRect(x: 4, y: ((cellFrame.height - size.height) / 2).rounded(), width: cellFrame.width - 8, height: size.height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.restoreGraphicsState()
    }
}
