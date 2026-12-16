import AppKit
import QuartzCore
import CoreImage

/// A page loaded with ads or trackers blocked: a green tractor beam under the Force Field button
/// pulls a few little ads up into it, for under a second. Once per page, never more than every
/// few seconds, and not at all with Reduce Motion. Drawn in a view laid over the toolbar for the
/// moment it plays, then taken off: nothing keeps drawing.
@MainActor
enum ForceFieldBeam {
    private static var lastPlayed: [ObjectIdentifier: Date] = [:]
    private static let size = NSSize(width: 64, height: 78)

    /// Retired: nothing plays on the toolbar any more. Kept only so callers still build until the
    /// call in BrowserWindowController goes too (then this file can be deleted).
    static var enabled = false

    static func play(in window: NSWindow, under item: NSToolbarItem) {
        guard enabled, !Motion.reduced,
              Date().timeIntervalSince(lastPlayed[ObjectIdentifier(window)] ?? .distantPast) > 4,
              let frame = window.contentView?.superview, let button = window.drawnView(of: item),
              !button.isHiddenOrHasHiddenAncestor else { return }
        let now = Date()
        lastPlayed = lastPlayed.filter { now.timeIntervalSince($0.value) <= 4 }   // closed windows aren't remembered for ever
        lastPlayed[ObjectIdentifier(window)] = now
        let rect = button.convert(button.bounds, to: frame)
        // One beam per window, made once and played again: building a SwiftUI view (with a blur)
        // on the main thread for most page loads with something blocked was needless work.
        let beam = beams.object(forKey: window) ?? BeamView(frame: NSRect(origin: .zero, size: size))
        beams.setObject(beam, forKey: window)
        beam.frame = NSRect(x: rect.midX - size.width / 2,
                            y: frame.isFlipped ? rect.midY : rect.midY - size.height,
                            width: size.width, height: size.height)
        if beam.superview !== frame { frame.addSubview(beam) }
        beam.play()
        let this = beam.plays
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            guard beam.plays == this else { return }   // a later play still needs it
            beam.removeFromSuperview()
        }
    }

    /// Each window's beam, let go with the window.
    private static let beams = NSMapTable<NSWindow, BeamView>.weakToStrongObjects()
}

/// The beam and the ads rising into the button, as Core Animation layers built once. Shown over
/// the toolbar for a moment: clicks go straight through to the button underneath.
private final class BeamView: NSView {
    private let glow = CALayer()            // holds the beam, softened by a slight blur
    private let beam = CAGradientLayer()
    private let ads = (0..<3).map { _ in CALayer() }
    /// Counts plays, so taking it off after one doesn't cut short the next.
    private(set) var plays = 0

    // Top-down, like the SwiftUI layout it reproduces.
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerUsesCoreImageFilters = true   // for the beam's blur
        // The beam: 46 × 66 at the top, a trapezoid (30% in at the top) fading from green to clear.
        let green = Brand.alienGreen
        beam.frame = CGRect(x: 9, y: 0, width: 46, height: 66)
        beam.colors = [green.withAlphaComponent(0.75).cgColor, green.withAlphaComponent(0).cgColor]
        beam.startPoint = CGPoint(x: 0.5, y: 0)
        beam.endPoint = CGPoint(x: 0.5, y: 1)
        let shape = CAShapeLayer()
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 46 * 0.3, y: 0))
        path.addLine(to: CGPoint(x: 46 - 46 * 0.3, y: 0))
        path.addLine(to: CGPoint(x: 46, y: 66))
        path.addLine(to: CGPoint(x: 0, y: 66))
        path.closeSubpath()
        shape.path = path
        beam.mask = shape
        glow.frame = CGRect(origin: .zero, size: frame.size)
        glow.addSublayer(beam)
        // Blurred as a whole, so the trapezoid's edges soften too (not only what's inside them).
        glow.filters = [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.6])].compactMap { $0 }
        glow.opacity = 0
        layer?.addSublayer(glow)
        // The ads: 8 × 6, gently rounded.
        for ad in ads {
            ad.bounds = CGRect(x: 0, y: 0, width: 8, height: 6)
            ad.cornerRadius = 1.5
            ad.cornerCurve = .continuous
            ad.opacity = 0
            layer?.addSublayer(ad)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The beam lights (0.18 s), the ads rise into it, shrinking and fading (0.6 s from 0.12 s),
    /// and it goes out (0.3 s from 0.7 s): the same timing and easing as the SwiftUI version.
    func play() {
        plays += 1
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for part in [beam, beam.mask].compactMap({ $0 }) { part.contentsScale = scale }
        // SwiftUI's secondary colour at 90%, for this window's light or dark look.
        var adColor = NSColor.secondaryLabelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = NSColor.secondaryLabelColor.cgColor
            adColor = base.copy(alpha: base.alpha * 0.9) ?? base
        }
        let now = CACurrentMediaTime()

        // Ends unlit: the animation supplies the rest.
        glow.removeAllAnimations()
        glow.opacity = 0
        let light = CAKeyframeAnimation(keyPath: "opacity")
        light.values = [0, 1, 1, 0]
        light.keyTimes = [0, 0.18, 0.7, 1.0]
        light.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear),
                                 CAMediaTimingFunction(name: .easeIn)]
        light.duration = 1.0
        light.beginTime = now
        light.fillMode = .both
        glow.add(light, forKey: "light")

        for (i, ad) in ads.enumerated() {
            ad.removeAllAnimations()
            ad.backgroundColor = adColor
            // Laid out from the top centre (32, 3), set apart side to side and staggered in
            // height, then lifted to 4 pt below the top.
            let from = CGPoint(x: 32 + CGFloat(i - 1) * 11, y: 3 + CGFloat(50 + (i % 2) * 10))
            let to = CGPoint(x: 32, y: 3 + 4)
            ad.position = to
            ad.transform = CATransform3DMakeScale(0.2, 0.2, 1)
            ad.opacity = 0
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = NSValue(point: from)
            move.toValue = NSValue(point: to)
            let shrink = CABasicAnimation(keyPath: "transform.scale")
            shrink.fromValue = 1
            shrink.toValue = 0.2
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let rise = CAAnimationGroup()
            rise.animations = [move, shrink, fade]
            rise.duration = 0.6
            rise.beginTime = now + 0.12
            rise.timingFunction = CAMediaTimingFunction(name: .easeIn)
            rise.fillMode = .backwards   // waiting where they start, as SwiftUI shows them
            ad.add(rise, forKey: "rise")
        }
        CATransaction.commit()
    }
}
