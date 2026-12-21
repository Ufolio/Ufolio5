#if UFOLIO_TESTS
import AppKit
import WebKit

/// Scrolls a page as a trackpad does, for scripts/measure-scroll.sh: a continuous scroll event every display frame,
/// in sweeps of 3 seconds (began, changed…, ended), down then back up, for 20 seconds. Meanwhile the page times its
/// own frames (requestAnimationFrame); at the end it reports how many it drew, how many it missed and its worst.
@MainActor
final class ScrollDriver: NSObject {
    private weak var controller: BrowserWindowController?
    private let outPath: String?
    private var link: CADisplayLink?
    private var frame = 0
    private static let sweep = 180, total = 1200

    init(controller: BrowserWindowController, outPath: String?) { self.controller = controller; self.outPath = outPath }

    private static let recorder = """
        (() => { const t = []; let last = 0; window.__ufolioFrames = t;
          const tick = now => { if (last) t.push(now - last); last = now; requestAnimationFrame(tick); };
          requestAnimationFrame(tick); })();
        """
    /// Frames drawn, frames missed (each gap counted as the frames it spans, past the first), the worst gap in ms.
    private static let report = """
        (() => { const t = window.__ufolioFrames || []; if (!t.length) return '0 0 0';
          const sorted = t.slice().sort((a, b) => a - b), base = sorted[Math.floor(t.length / 2)];
          let missed = 0; for (const d of t) missed += Math.max(0, Math.round(d / base) - 1);
          return t.length + ' ' + missed + ' ' + Math.round(sorted[t.length - 1]); })();
        """

    func start() {
        guard let page = controller?.selectedWebView, let window = page.window else { return finish("0 0 0") }
        page.evaluateJavaScript(Self.recorder) { _, _ in }
        let link = window.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        // The window or its page gone (closed, or its tab put away): it stops and reports nothing. It went on firing every
        // frame without ever reaching the end, and the run never quit.
        guard let page = controller?.selectedWebView else { link?.invalidate(); link = nil; return finish("0 0 0") }
        let inSweep = frame % Self.sweep
        let down = (frame / Self.sweep) % 2 == 0
        // A trackpad's phases: began, changed each frame, ended as the fingers lift.
        let phase: Int64 = inSweep == 0 ? 1 : inSweep == Self.sweep - 1 ? 4 : 2
        send(dy: phase == 4 ? 0 : (down ? -14 : 14), phase: phase, to: page)
        frame += 1
        if frame >= Self.total {
            link?.invalidate(); link = nil
            page.evaluateJavaScript(Self.report) { [weak self] answer, _ in
                MainActor.assumeIsolated { self?.finish(answer as? String ?? "0 0 0") }
            }
            // A page too busy to answer (or one that has hung) never called back, and the run waited for good.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in MainActor.assumeIsolated { self?.finish("0 0 0") } }
        }
    }

    private func send(dy: Int32, phase: Int64, to page: WKWebView) {
        guard let window = page.window, let screen = window.screen,
              let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else { return }
        // Over the middle of the page, in the screen's top-left coordinates.
        let mid = window.convertPoint(toScreen: page.convert(NSPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil))
        // Flipped against the main display (where CG's origin is), not the window's own: on a second display of
        // another height the events landed off the page.
        cg.location = CGPoint(x: mid.x, y: (NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY) - mid.y)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(dy))
        if let event = NSEvent(cgEvent: cg) { page.scrollWheel(with: event) }
    }

    private var finished = false

    private func finish(_ result: String) {
        guard !finished else { return }
        finished = true
        if let outPath { try? result.write(toFile: outPath, atomically: true, encoding: .utf8) }
        NSApp.terminate(nil)
    }
}
#endif
