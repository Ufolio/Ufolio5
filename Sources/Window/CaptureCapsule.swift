import AppKit

/// The red capsule at the end of the address field while the page in front is using your camera
/// or microphone, as the system's own recording light: always there while it's on, and a click
/// away from stopping it.
@MainActor
final class CaptureCapsule: NSView {
    /// Clicked: the window opens the Stop menu under it.
    var onClick: (CaptureCapsule) -> Void = { _ in }

    static let height: CGFloat = 20
    private let camera = NSImageView()
    private let microphone = NSImageView()
    private var hovering = false { didSet { updateFill() } }
    private var tracking: NSTrackingArea?
    /// Its width when shown (0 hides it, so the field takes the room back).
    private(set) lazy var width = widthAnchor.constraint(equalToConstant: 0)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Self.height / 2
        layer?.cornerCurve = .continuous
        alphaValue = 0
        for symbol in [camera, microphone] {
            symbol.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
            symbol.contentTintColor = .systemRed
            symbol.setAccessibilityElement(false)
            addSubview(symbol)
        }
        camera.image = NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil)
        microphone.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)
        setAccessibilityElement(false)   // only while it's showing something
        setAccessibilityRole(.menuButton)
        updateFill()
    }
    required init?(coder: NSCoder) { fatalError() }

    private(set) var shown = TabCapture.none

    /// Shows what the page in front is using, gliding open or shut; nothing for a request still waiting.
    func show(_ capture: TabCapture) {
        let live = capture.isLive ? capture : .none
        guard live != shown else { return }
        let opening = shown == .none
        shown = live
        setAccessibilityElement(live != .none)
        guard live != .none else {
            hovering = false   // shut under the pointer, it never heard it leave: the next time it showed lit
            Motion.animate(Motion.quick, timing: Motion.glide) { [self] in
                animator().alphaValue = 0
                width.animator().constant = 0
            }
            return
        }
        let cameraOn = live != .microphone, microphoneOn = live != .camera
        camera.isHidden = !cameraOn
        microphone.isHidden = !microphoneOn
        let label = live.label ?? ""
        setAccessibilityLabel(label)
        toolTip = "\(label). Click to stop."
        needsLayout = true
        let finalWidth: CGFloat = cameraOn && microphoneOn ? 44 : 28
        Motion.animate(Motion.standard, timing: Motion.glide) { [self] in
            animator().alphaValue = 1
            width.animator().constant = finalWidth
        }
        if opening { pop(width: finalWidth) }
    }

    /// The slight pop every control opens with: in from just under full size.
    /// `width`: the size it's growing to (its layer is still 0 wide as it opens, and it popped from its left edge).
    private func pop(width: CGFloat) {
        guard !Motion.reduced, let layer else { return }
        let b = NSRect(x: 0, y: 0, width: width, height: layer.bounds.height)
        let shrunk = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-b.midX, -b.midY, 0),
                                                             CATransform3DMakeScale(0.8, 0.8, 1)),
                                         CATransform3DMakeTranslation(b.midX, b.midY, 0))
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: shrunk)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.stiffness = 520
        spring.damping = 30
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "pop")
    }

    override func layout() {
        super.layout()
        let visible = [camera, microphone].filter { !$0.isHidden }
        let size: CGFloat = 14, gap: CGFloat = 2
        var x = (bounds.width - CGFloat(visible.count) * size - CGFloat(visible.count - 1) * gap) / 2
        for symbol in visible {
            symbol.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
            x += size + gap
        }
    }

    private func updateFill() {
        // In the view's own Light or Dark: read outside it, the red was the app's, not the window's (a dark window in
        // a light app kept the light red).
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(hovering ? 0.22 : 0.15).cgColor
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateFill() }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { if shown != .none { onClick(self) } }
    override func accessibilityPerformPress() -> Bool { guard shown != .none else { return false }; onClick(self); return true }
    override func accessibilityPerformShowMenu() -> Bool { accessibilityPerformPress() }
}
