import AppKit
import SwiftUI

/// A page loaded with ads or trackers blocked: a green tractor beam under the Force Field button
/// pulls a few little ads up into it, for under a second. Once per page, never more than every
/// few seconds, and not at all with Reduce Motion. Drawn in a view laid over the toolbar for the
/// moment it plays, then removed: nothing stays behind or keeps drawing.
@MainActor
enum ForceFieldBeam {
    private static var lastPlayed: [ObjectIdentifier: Date] = [:]
    private static let size = NSSize(width: 64, height: 78)

    static func play(in window: NSWindow, under item: NSToolbarItem) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !Prefs.bool(Prefs.reduceMotion),
              Date().timeIntervalSince(lastPlayed[ObjectIdentifier(window)] ?? .distantPast) > 4,
              let frame = window.contentView?.superview, let button = view(of: item, in: frame),
              !button.isHiddenOrHasHiddenAncestor else { return }
        lastPlayed[ObjectIdentifier(window)] = Date()
        let rect = button.convert(button.bounds, to: frame)
        let beam = ClickThroughHostingView(rootView: BeamFlash())
        beam.frame = NSRect(x: rect.midX - size.width / 2,
                            y: frame.isFlipped ? rect.midY : rect.midY - size.height,
                            width: size.width, height: size.height)
        frame.addSubview(beam)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { beam.removeFromSuperview() }
    }

    /// The view AppKit drew for the toolbar item (it has no view of its own).
    private static func view(of item: NSToolbarItem, in root: NSView) -> NSView? {
        let itemSelector = NSSelectorFromString("item")
        var stack = [root]
        while let view = stack.popLast() {
            if view.responds(to: itemSelector), (view.perform(itemSelector)?.takeUnretainedValue() as? NSToolbarItem) === item { return view }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }
}

/// Shown over the toolbar for a moment: clicks go straight through to the button underneath.
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The beam and the ads rising into the button.
private struct BeamFlash: View {
    @State private var lifted = false
    @State private var lit = false

    var body: some View {
        ZStack(alignment: .top) {
            BeamShape()
                .fill(LinearGradient(colors: [Color(nsColor: Brand.alienGreen).opacity(0.75), Color(nsColor: Brand.alienGreen).opacity(0)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 46, height: 66)
                .opacity(lit ? 1 : 0)
                .blur(radius: 0.6)
            ForEach(0..<3) { i in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.secondary.opacity(0.9))
                    .frame(width: 8, height: 6)
                    .scaleEffect(lifted ? 0.2 : 1)
                    .opacity(lifted ? 0 : 1)
                    .offset(x: lifted ? 0 : CGFloat(i - 1) * 11, y: lifted ? 4 : CGFloat(50 + (i % 2) * 10))
            }
        }
        .frame(width: 64, height: 78, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(.easeOut(duration: 0.18)) { lit = true }
            withAnimation(.easeIn(duration: 0.6).delay(0.12)) { lifted = true }
            withAnimation(.easeIn(duration: 0.3).delay(0.7)) { lit = false }
        }
    }
}
