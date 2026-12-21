import AppKit
import SwiftUI

/// Site data shredded: the saucer drops in at the top of the window, zaps the page with one bright
/// beam, and flies off, in about a second and a half. A view over the window for that moment
/// only; with Reduce Motion there's just the sound.
@MainActor
enum ShredZap {
    static func play(in window: NSWindow?) {
        NSSound(named: "Purr")?.play()
        guard let content = window?.contentView, !Motion.reduced else { return }
        let zap = ClickThroughView(rootView: ZapScene())
        zap.frame = content.bounds
        zap.autoresizingMask = [.width, .height]
        content.addSubview(zap)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { zap.removeFromSuperview() }
    }
}

private final class ClickThroughView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct ZapScene: View {
    @State private var arrived = false
    @State private var firing = false
    @State private var gone = false

    var body: some View {
        GeometryReader { geo in
            let top: CGFloat = 70
            ZStack(alignment: .top) {
                // The beam: a bright cone from the saucer to the bottom of the page.
                BeamShape()
                    .fill(LinearGradient(colors: [.white.opacity(0.9), Color(nsColor: Brand.alienGreen).opacity(0.55), Color(nsColor: Brand.alienGreen).opacity(0)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: min(geo.size.width * 0.5, 420), height: max(geo.size.height - top - 20, 0))
                    .offset(y: top + 20)
                    .opacity(firing ? 1 : 0)
                    .blur(radius: 2)
                // The page lights up for a blink as it's zapped.
                Rectangle()
                    .fill(Color(nsColor: Brand.alienGreen).opacity(firing ? 0.12 : 0))
                    .frame(width: geo.size.width, height: geo.size.height)
                SaucerArt(beam: 0)
                    .frame(width: 72, height: 72)
                    .shadow(color: Color(nsColor: Brand.alienGreen).opacity(firing ? 0.8 : 0), radius: 14)
                    .offset(y: gone ? -140 : arrived ? top - 26 : -110)
                    .scaleEffect(gone ? 0.6 : 1)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            // One step at a time: set together, SwiftUI only saw the last of each (firing went false to false), so the
            // saucer never showed.
            withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) { arrived = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { withAnimation(.easeOut(duration: 0.12)) { firing = true } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { withAnimation(.easeIn(duration: 0.35)) { firing = false } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { withAnimation(.easeIn(duration: 0.4)) { gone = true } }
        }
    }
}
