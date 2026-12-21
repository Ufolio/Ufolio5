import AppKit

/// Remembers where a window was, as `setFrameAutosaveName` does, but once a move or resize has finished rather than at
/// every step of it: each save is a write to Ufolio's settings, and every write had each browser window and Settings
/// (which reads about 130 settings) catch up, during the drag (Project Butter; the browser window saves its own the
/// same way, BrowserWindowController.rememberSize).
@MainActor
enum FrameSaver {
    private static var watching: [ObjectIdentifier: [NSObjectProtocol]] = [:]
    private static var pending: [ObjectIdentifier: DispatchWorkItem] = [:]

    /// From now on `window`'s place is saved under `name` when it's moved or resized, and as it closes.
    static func remember(_ window: NSWindow, as name: String) {
        let key = ObjectIdentifier(window)
        guard watching[key] == nil else { return }
        let centre = NotificationCenter.default
        let save: @Sendable (Notification) -> Void = { [weak window] _ in
            MainActor.assumeIsolated { if let window { soon(window, name) } }
        }
        let now: @Sendable (Notification) -> Void = { [weak window] _ in
            MainActor.assumeIsolated { if let window { saveNow(window, name) } }
        }
        watching[key] = [
            centre.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main, using: save),
            centre.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main, using: now),
            centre.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main, using: now),
        ]
    }

    /// A move: saved once it has stopped for half a second (a window dragged by its title bar says it moved at each step).
    private static func soon(_ window: NSWindow, _ name: String) {
        let key = ObjectIdentifier(window)
        pending[key]?.cancel()
        let work = DispatchWorkItem { [weak window] in MainActor.assumeIsolated { if let window { saveNow(window, name) } } }
        pending[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private static func saveNow(_ window: NSWindow, _ name: String) {
        let key = ObjectIdentifier(window)
        pending.removeValue(forKey: key)?.cancel()
        guard !window.inLiveResize else { return }   // its end saves it
        window.saveFrame(usingName: name)
    }
}
