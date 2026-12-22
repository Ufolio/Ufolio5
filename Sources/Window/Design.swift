import AppKit
import SwiftUI

/// Ufolio's shared measurements, fills and motion: one value for each role, so a tab, a sidebar
/// row and a toolbar button look like parts of one Mac app rather than three.
///
/// Fills are the system's own where macOS has one (they follow Light, Dark and the window's
/// material); the few Ufolio needs beyond those grow stronger with Increase Contrast.
@MainActor
enum Design {
    enum Radius {
        /// Ufolio's one corner (the owner's call, 22 December 2026): the address field and the sheet under it, tabs, rows,
        /// cards, menus, notices and boxes alike. Buttons and other short things
        /// take what suits their height (`control`): 8 at 24 points, 9 at 28. Only these differ: site icons are
        /// artwork, the page and its slide-outs follow the window's own curve, and Settings has its own.
        static let standard: CGFloat = 10
        /// A control this tall: the one corner, or less when it's too short to carry it.
        static func control(_ height: CGFloat) -> CGFloat { min(standard, (height * 0.32).rounded()) }
        /// A tab, a sidebar row, a list row's highlight.
        static let item = standard
        /// A small card or pop-up list.
        static let card = standard
        /// A card in a grid: a suggestion, a bookmark.
        static let tile = standard
        /// Settings' cards, search box and pictures (the owner's call the same day: "too curved").
        static let settings: CGFloat = 10
        /// A wide pane of glass, or one floating over the page: the sheet under the address field, notices, boxes.
        static let panel = standard
        /// A site's icon, clipped so square icons sit softly beside text.
        static let favicon: CGFloat = 3
    }

    enum Size {
        /// The address field's capsule in the toolbar.
        static let addressHeight: CGFloat = 38
        /// The address field's words: larger than the toolbar's other text, as befits where you type.
        static let addressFont: CGFloat = 15
        /// The smallest a button is clickable (Apple's pointer target).
        static let pointerTarget: CGFloat = 28
        static let favicon: CGFloat = 16
    }

    /// The spacing steps (4-point grid).
    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 6
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
    }

    enum Fill {
        /// Under the pointer: a row, a tab.
        case hover
        /// Under the pointer: a small round icon button (it needs more to show on a small shape).
        case iconHover
        /// While the mouse is down.
        case pressed
        /// The selected row or tab in a list that isn't using the accent colour.
        case selected
    }

    static func fill(_ fill: Fill) -> NSColor {
        switch fill {
        // The label colour thinned, as the others: the system's own fills and separator, meant for blending, came out
        // solid black where the sidebar draws them on the frost.
        case .hover: return NSColor.labelColor.withAlphaComponent(contrast(0.06))
        case .iconHover: return NSColor.labelColor.withAlphaComponent(contrast(0.1))
        case .pressed: return NSColor.labelColor.withAlphaComponent(contrast(0.16))
        case .selected: return NSColor.labelColor.withAlphaComponent(contrast(0.11))
        }
    }

    /// The hairline between tabs and under bars.
    static var divider: NSColor { .separatorColor }

    /// Stronger with Settings › Accessibility › Display › Increase contrast.
    private static func contrast(_ alpha: CGFloat) -> CGFloat {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? min(1, alpha * 1.6) : alpha
    }

    enum Font {
        /// A tab's title along the top.
        static func tab(selected: Bool) -> NSFont { .systemFont(ofSize: 12.5, weight: selected ? .medium : .regular) }
        /// A row in the sidebar (13 points: the Mac's body size).
        static func row(selected: Bool) -> NSFont { .systemFont(ofSize: NSFont.systemFontSize, weight: selected ? .medium : .regular) }
    }
}

/// Motion that every part of the window shares: short, on Apple's curves, and still when
/// Reduce Motion is on (the Mac's or Ufolio's own).
extension Motion {
    /// Hover, focus and press feedback.
    static let quick: TimeInterval = 0.15
    /// Something moving into place: tabs gliding, the sidebar opening.
    static let standard: TimeInterval = 0.25
    /// Ufolio's glide: a quick start that settles gently, like the system's own sidebar.
    @MainActor static let glide = CAMediaTimingFunction(controlPoints: 0.25, 0.9, 0.3, 1)

    /// Runs AppKit changes animated, or straight away when motion is reduced.
    @MainActor
    static func animate(_ duration: TimeInterval = standard, timing: CAMediaTimingFunction? = nil,
                        _ changes: @escaping () -> Void) {
        let still = reduced   // an animator() outside a group still eases, so "still" is a group of no length
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = still ? 0 : duration
            context.timingFunction = timing ?? CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = !still
            changes()
        })
    }

    /// A menu or drop-down list opening: it fades in while gliding out of the point it hangs from (`point`, in its content;
    /// nil: the middle of its top edge), settling without a bounce. Simply there with Reduce Motion.
    @MainActor
    static func glideIn(_ panel: NSWindow, from point: NSPoint? = nil) {
        panel.ignoresMouseEvents = false
        let layer = panel.contentView?.layer
        layer?.removeAnimation(forKey: "glideOut")
        guard !contentStill else { panel.alphaValue = 1; return }
        panel.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        guard let layer else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: shrunk(layer, to: 0.95, about: point))
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.stiffness = 380
        spring.damping = 39   // critical: it glides to a stop, with no pop past its size
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "glideIn")
    }

    /// The same on the way out, quicker: it fades while drawing back towards where it came from, then `done` puts it away.
    /// It takes no clicks meanwhile. `guide`: the setup guide's window, which only fades. At once with Reduce Motion.
    @MainActor
    static func glideOut(_ panel: NSWindow, to point: NSPoint? = nil, guide: Bool = false, then done: @escaping @MainActor @Sendable () -> Void) {
        if contentStill { panel.alphaValue = 0; done(); return }
        let easeIn = CAMediaTimingFunction(name: .easeIn)
        if !guide {
            panel.ignoresMouseEvents = true
            if let layer = panel.contentView?.layer {
                let back = CABasicAnimation(keyPath: "transform")
                back.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? CATransform3DIdentity)
                back.toValue = NSValue(caTransform3D: shrunk(layer, to: 0.97, about: point))
                back.duration = 0.14
                back.timingFunction = easeIn
                back.fillMode = .forwards
                back.isRemovedOnCompletion = false   // held until it's put away, or opened again
                layer.removeAnimation(forKey: "glideIn")
                layer.add(back, forKey: "glideOut")
            }
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            context.timingFunction = easeIn
            panel.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { done() } })
    }

    /// `layer` at `scale`, held at `point` (its origin is its bottom-left corner).
    @MainActor
    private static func shrunk(_ layer: CALayer, to scale: CGFloat, about point: NSPoint?) -> CATransform3D {
        let p = point ?? NSPoint(x: layer.bounds.midX, y: layer.bounds.maxY)
        return CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-p.x, -p.y, 0), CATransform3DMakeScale(scale, scale, 1)),
                                   CATransform3DMakeTranslation(p.x, p.y, 0))
    }

    /// A small button pressed: its symbol dips to 88% while the mouse is down and springs back on
    /// release. Nothing moves with Reduce Motion (the pressed fill still shows).
    @MainActor
    static func press(_ view: NSView, down: Bool) {
        guard !reduced, let layer = view.layer else { return }
        let b = layer.bounds
        let dipped = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-b.midX, -b.midY, 0),
                                                             CATransform3DMakeScale(0.88, 0.88, 1)),
                                         CATransform3DMakeTranslation(b.midX, b.midY, 0))
        let now = layer.presentation()?.transform ?? CATransform3DIdentity
        let animation: CABasicAnimation
        if down {
            animation = CABasicAnimation(keyPath: "transform")
            animation.duration = 0.08
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        } else {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.stiffness = 600
            spring.damping = 26   // springs back with a little bounce
            spring.duration = spring.settlingDuration
            animation = spring
        }
        animation.fromValue = NSValue(caTransform3D: now)
        animation.toValue = NSValue(caTransform3D: down ? dipped : CATransform3DIdentity)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = !down   // held dipped until the mouse comes up
        layer.add(animation, forKey: "press")
    }
}

/// A control's shape in SwiftUI: a continuous rounded rectangle at Design.Radius.control.
struct ControlShape: InsettableShape {
    let height: CGFloat
    var inset: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: max(0, Design.Radius.control(height) - inset), style: .continuous)
            .path(in: rect.insetBy(dx: inset, dy: inset))
    }
    func inset(by amount: CGFloat) -> ControlShape { ControlShape(height: height, inset: inset + amount) }
}

/// A dark card's edge, lit from above as the system's glass is: a hairline, brighter along the top, so cards stand off
/// a black background. Stronger with Increase Contrast.
struct LitEdge: ViewModifier {
    let shape: RoundedRectangle
    var lit = false
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let k = contrast == .increased ? 2.5 : 1
        content.overlay {
            shape.strokeBorder(LinearGradient(colors: [.white.opacity((lit ? 0.30 : 0.17) * k), .white.opacity((lit ? 0.12 : 0.06) * k)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: contrast == .increased ? 1 : 0.5)
                .allowsHitTesting(false)
        }
    }
}

/// Ufolio's flat card, for dark ground: a wash a little brighter at the top, under a lit edge. The look of glass with
/// nothing to work out: Liquid Glass samples and bends what's behind it afresh as either moves, for every card by itself.
/// For whatever is on screen while you browse, scrolls, or comes in numbers; glass is kept for what floats for a moment
/// (docs/beautify.md, "Where glass goes").
struct FlatCard: ViewModifier {
    var radius: CGFloat = Design.Radius.tile
    var lit = false
    /// A colour washed over it (Settings' readings).
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(LinearGradient(colors: [.white.opacity(lit ? 0.16 : 0.10), .white.opacity(lit ? 0.09 : 0.045)],
                                          startPoint: .top, endPoint: .bottom))
                    .overlay(shape.fill((tint ?? .clear).opacity(lit ? 0.14 : 0.08)))
            }
            .modifier(LitEdge(shape: shape, lit: lit))
    }
}

/// A shadow under a floating card on macOS 15. Liquid Glass brings its own: a second one under it muddied the edge.
extension View {
    @ViewBuilder func frostShadow(_ opacity: Double, radius: CGFloat, y: CGFloat) -> some View {
        if #available(macOS 26.0, *) { self } else { shadow(color: .black.opacity(opacity), radius: radius, y: y) }
    }
}

/// What floats over the page (notices, the permission bar): Liquid Glass on macOS 26, the layer
/// glass is meant for; the frosted material with a hairline edge on 15.
struct GlassSurface: ViewModifier {
    let shape: RoundedRectangle
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(.regularMaterial))
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
    }
}
