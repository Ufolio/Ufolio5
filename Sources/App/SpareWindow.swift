import AppKit

/// The next browser window, built ahead while you pause, so ⌘N only has to show it. Building one holds Ufolio up for
/// about a fifth of a second, most of it macOS making the toolbar (docs/perf/glide.md), and everything on screen stopped
/// for it. Personal windows only. Never listed, saved or told to extensions until it's used.
@MainActor
enum SpareWindow {
    private static var ready: BrowserWindowController?
    private static var waiting: Timer?
    /// Let go (or not yet made) only because Ufolio was in the background: made once you're back.
    private static var whenBack = false
    /// UFOLIO_NO_SPARE (test copies only): every window built when asked for, to measure against.
    private static let isOn = TestHooks.value("UFOLIO_NO_SPARE") == nil
    static var isReady: Bool { ready != nil }

    /// The window, if one is ready: it's the caller's now.
    static func take() -> BrowserWindowController? {
        defer { ready = nil }
        return ready
    }

    /// Makes one once the keyboard, pointer and trackpad have been still for a second, with Ufolio in front.
    static func prepareWhenIdle() {
        guard isOn, ready == nil, waiting == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                // Behind another app: stopped until you're back (it looked every second for as long as you were away).
                guard NSApp.isActive else { waiting?.invalidate(); waiting = nil; whenBack = true; return }
                guard NSApp.modalWindow == nil, sinceInput > 1 else { return }
                waiting?.invalidate()
                waiting = nil
                let made = BrowserWindowController(spare: ())
                made.window?.layoutIfNeeded()   // its first layout too, while nothing is waiting on it
                ready = made
            }
        }
        timer.tolerance = 0.3
        waiting = timer
    }

    /// Ufolio is in front again. Not after the Mac ran short of memory: coming back made another straight away.
    static func appReturned() {
        guard whenBack else { return }
        whenBack = false
        prepareWhenIdle()
    }

    /// Short of memory: not kept (the next window opened makes another). `untilBack`: Ufolio left alone in the
    /// background, so one is made again when you're back.
    static func letGo(untilBack: Bool = false) {
        whenBack = untilBack && (whenBack || ready != nil || waiting != nil)
        waiting?.invalidate()
        waiting = nil
        take()?.discardSpare()
    }

    private static var sinceInput: CFTimeInterval {
        [CGEventType.keyDown, .mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }
}
