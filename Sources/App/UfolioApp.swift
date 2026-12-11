import AppKit

@main
enum UfolioApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [BrowserWindowController] = []
    private var launched = false
    private var pendingURLs: [URL] = []
    private var memoryWatch: DispatchSourceMemoryPressure?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before anything opens: links that launch Ufolio arrive before didFinishLaunching.
        Prefs.register()
        ContentBlocker.shared.prepare()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        HaGeZi.retireHushlist()
        ContentBlocker.shared.startListUpdates()
        YouTubeAds.startUpdates()
        RemoteRules.shared.startUpdates()   // Force Field's rules pack from GitHub
        NSApp.mainMenu = MainMenu.make()
        #if UFOLIO_TESTS
        if let i = CommandLine.arguments.firstIndex(of: "--measure-scroll"), i + 1 < CommandLine.arguments.count,
           let url = URL(string: CommandLine.arguments[i + 1]) {
            measureScroll(url)
            return
        }
        #endif
        launched = true
        watchMemory()
        if pendingURLs.isEmpty { newWindow(nil) } else { application(NSApp, open: pendingURLs); pendingURLs = [] }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow(nil) }
        return true
    }

    /// Links opened from other apps (and `open -a Ufolio url`) open in a new tab of the front window.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard launched else { pendingURLs += urls; return }   // opened once launch has finished
        guard let front = windows.first(where: { $0.window?.isMainWindow == true }) ?? windows.last else {
            let controller = BrowserWindowController(open: urls)
            controller.onClose = { [weak self] closed in self?.windows.removeAll { $0 === closed } }
            windows.append(controller)
            controller.showWindow(nil)
            return
        }
        for url in urls { front.openTab(url, select: true) }
    }

    /// Short of memory: every window keeps only its last few tabs awake.
    private func watchMemory() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                let critical = source.data.contains(.critical)
                self?.windows.forEach { $0.memoryPressure(critical: critical) }
            }
        }
        source.resume()
        memoryWatch = source
    }

    @objc func newWindow(_ sender: Any?) {
        let controller = BrowserWindowController()
        controller.onClose = { [weak self] closed in self?.windows.removeAll { $0 === closed } }
        windows.append(controller)
        controller.showWindow(nil)
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindow.show() }

    #if UFOLIO_TESTS
    /// For scripts/measure-scroll.sh: loads the page in a visible window, scrolls it smoothly
    /// down and back for 20 seconds (as a trackpad would, one step a frame), then quits.
    private func measureScroll(_ url: URL) {
        let controller = BrowserWindowController(open: [url])
        windows.append(controller)
        controller.showWindow(nil)
        NSApp.activate()
        let scroller = """
            (() => { let dir = 1; const step = () => {
              window.scrollBy(0, 8 * dir);
              if (window.scrollY + innerHeight >= document.body.scrollHeight - 2) dir = -1;
              if (window.scrollY <= 0) dir = 1;
              requestAnimationFrame(step); }; requestAnimationFrame(step); })();
            """
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            controller.selectedWebView?.evaluateJavaScript(scroller) { _, _ in }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 26) { NSApp.terminate(nil) }
    }
    #endif
}
