import AppKit

/// Remembers where a window was, as `setFrameAutosaveName` does, but once a move or resize has finished rather than at
/// every step of it: each save is a write to Ufolio's settings, and every write had each browser window and Settings
/// (which reads about 130 settings) catch up, during the drag (Project Butter; the browser window saves its own the
/// same way, BrowserWindowController.rememberSize).
@MainActor
enum FrameSaver {
    /// The windows remembered, by name: the window held weakly, so one let go (a closed Library window) is forgotten
    /// and the next made under that name is remembered afresh.
    private final class Watch {
        weak var window: NSWindow?
        var tokens: [NSObjectProtocol] = []
        var pending: DispatchWorkItem?
        init(_ window: NSWindow) { self.window = window }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
    private static var watching: [String: Watch] = [:]
    /// Quitting closes no windows: a move in its last half second was lost. Saved as Ufolio quits.
    private static let atQuit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { for (name, watch) in watching where watch.pending != nil { saveNow(watch, name) } }
    }

    /// From now on `window`'s place is saved under `name` when it's moved or resized, and as it closes.
    static func remember(_ window: NSWindow, as name: String) {
        _ = atQuit
        if let old = watching[name], old.window === window { return }
        watching = watching.filter { $0.value.window != nil }   // windows since let go
        let watch = Watch(window)
        let centre = NotificationCenter.default
        let soon: @Sendable (Notification) -> Void = { [weak watch] _ in
            MainActor.assumeIsolated { if let watch { saveSoon(watch, name) } }
        }
        let now: @Sendable (Notification) -> Void = { [weak watch] _ in
            MainActor.assumeIsolated { if let watch { saveNow(watch, name) } }
        }
        watch.tokens = [
            centre.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main, using: soon),
            centre.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main, using: soon),
            centre.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main, using: soon),
            centre.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main, using: now),
            centre.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main, using: now),
        ]
        watching[name] = watch
    }

    /// A move: saved once it has stopped for half a second (a window dragged by its title bar says it moved at each step).
    private static func saveSoon(_ watch: Watch, _ name: String) {
        watch.pending?.cancel()
        let work = DispatchWorkItem { [weak watch] in MainActor.assumeIsolated { if let watch { saveNow(watch, name) } } }
        watch.pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private static func saveNow(_ watch: Watch, _ name: String) {
        watch.pending?.cancel()
        watch.pending = nil
        guard let window = watch.window, !window.inLiveResize else { return }   // a resize's end saves it
        // Not full screen's frame: the next open was an ordinary window filling the screen.
        guard !window.styleMask.contains(.fullScreen) else { return }
        window.saveFrame(usingName: name)
    }
}
