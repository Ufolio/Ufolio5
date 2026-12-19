#if UFOLIO_TESTS
import AppKit
import QuartzCore

/// For scripts/measure-glide.sh: how smoothly the window moves. It drives the window the way
/// you would (resizing it, sliding the sidebar, switching tabs, opening windows) while a display
/// link on the window counts every frame, and prints the frames that came late (a hitch: a
/// frame shown more than half a frame after it was due). Then quits.
@MainActor
final class GlideMeter: NSObject {
    private let url: URL
    private var controller: BrowserWindowController?
    private var extra: [BrowserWindowController] = []
    private var link: CADisplayLink?
    private var ticks: [CFTimeInterval] = []
    private var frameDuration: CFTimeInterval = 1.0 / 60
    private var onTick: ((Int) -> Void)?
    private var results: [String] = []

    private let outPath: String?

    init(url: URL, outPath: String?) { self.url = url; self.outPath = outPath }

    func start() {
        // Tabs along the top first; the sidebar phase switches to Vertical itself.
        UserDefaults.standard.set(TabLayout.top.rawValue, forKey: Prefs.tabLayout)
        let controller = BrowserWindowController(open: [url, url, url, url])
        self.controller = controller
        controller.showWindow(nil)
        controller.window?.setFrame(NSRect(x: 80, y: 80, width: 1200, height: 800), display: true)
        NSApp.activate()
        after(5) { self.resizePhase() }   // pages loaded
    }

    // MARK: Phases

    /// The window's width swings 300 points each way, a step every frame, as a resize drag does.
    private func resizePhase() {
        guard let window = controller?.window else { return finish() }
        let base = window.frame
        measure("resize (top tabs)", frames: 240, each: { i in
            let width = base.width + 300 * sin(Double(i) / 240 * 4 * .pi)
            window.setFrame(NSRect(x: base.minX, y: base.minY, width: width, height: base.height), display: true)
        }) {
            window.setFrame(base, display: true)
            self.tabsPhase()
        }
    }

    /// Next Tab every 9 frames (about 6 a second).
    private func tabsPhase() {
        guard let controller else { return finish() }
        measure("switch tabs", frames: 216, each: { i in if i % 9 == 0 { controller.nextTab(nil) } }) { self.sidebarPhase() }
    }

    /// Vertical tabs: the sidebar slides shut and open again, six times, then a resize with it out.
    private func sidebarPhase() {
        guard let controller, let window = controller.window else { return finish() }
        UserDefaults.standard.set(TabLayout.side.rawValue, forKey: Prefs.tabLayout)
        after(1.5) {
            self.measure("sidebar slide", frames: 360, each: { i in if i % 60 == 0 { controller.toggleTabSidebar(nil) } }) {
                let base = window.frame
                self.measure("resize (sidebar)", frames: 240, each: { i in
                    let width = base.width + 300 * sin(Double(i) / 240 * 4 * .pi)
                    window.setFrame(NSRect(x: base.minX, y: base.minY, width: width, height: base.height), display: true)
                }) {
                    window.setFrame(base, display: true)
                    self.foldersPhase()
                }
            }
        }
    }

    /// A folder of twelve tabs in the sidebar, opened and closed six times, then the menu phase.
    private func foldersPhase() {
        guard let controller else { return finish() }
        let store = controller.orbitStore, orbit = controller.shownOrbit.id
        guard let folder = store.addFolder(name: "Measure", to: orbit) else { return menusPhase() }
        for i in 1...12 { _ = store.pin(URL(string: "https://example.com/\(i)")!, title: "Tab \(i)", to: orbit, folder: folder.id) }
        after(1.5) {
            self.measure("folder open + close", frames: 360, each: { i in if i % 30 == 0 { controller.sidebar.onToggleFolder(folder.id) } }) {
                store.removeFolder(folder.id)
                self.after(1) { self.menusPhase() }
            }
        }
    }

    /// A menu of twenty items opened and closed five times, from the window's top right.
    private func menusPhase() {
        guard let controller, let view = controller.window?.contentView else { return finish() }
        let anchor = NSView(frame: NSRect(x: view.bounds.maxX - 60, y: view.bounds.maxY - 40, width: 30, height: 30))
        view.addSubview(anchor)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for i in 1...20 { menu.addItem(NSMenuItem(title: "Item \(i)", action: nil, keyEquivalent: "")) }
        measure("menu open + close", frames: 300, each: { i in
            if i % 30 == 0 { GlideMenu.show(menu, from: anchor) }   // shown again from its own button, it closes
        }) {
            anchor.removeFromSuperview()
            UserDefaults.standard.set(TabLayout.top.rawValue, forKey: Prefs.tabLayout)
            self.after(1) { self.windowsPhase() }
        }
    }

    /// Four new windows, one every half second, then each closed: how long each takes to open,
    /// and the frames the window in front loses meanwhile.
    private func windowsPhase() {
        var opening: [Double] = []
        measure("open + close windows", frames: 300, each: { i in
            if i % 30 == 0, i < 120 {
                let start = CACurrentMediaTime()
                let made = BrowserWindowController(open: [self.url])
                made.showWindow(nil)
                opening.append((CACurrentMediaTime() - start) * 1000)
                self.extra.append(made)
            } else if i % 30 == 0, i >= 150, !self.extra.isEmpty {
                self.extra.removeFirst().window?.close()
            }
        }) {
            self.results.append(String(format: "  window opens: %@ ms", opening.map { String(format: "%.0f", $0) }.joined(separator: ", ")))
            self.newWindowPhase()
        }
    }

    /// A new window as ⌘N opens it, every four seconds (leave the pointer alone: the next is built while you pause), each
    /// closed two seconds later. The frames missed count the building too.
    private func newWindowPhase() {
        guard let app = AppDelegate.shared else { return finish() }
        var opening: [String] = [], made: BrowserWindowController?
        SpareWindow.prepareWhenIdle()
        measure("new windows, as ⌘N", frames: 960, each: { i in
            if i % 240 == 200 {
                let ready = SpareWindow.isReady, start = CACurrentMediaTime()
                made = app.openWindow([self.url])
                opening.append(String(format: "%.0f%@", (CACurrentMediaTime() - start) * 1000, ready ? "" : " (not ready)"))
            } else if i % 240 == 80 { made?.window?.close(); made = nil }
        }) {
            made?.window?.close()
            self.results.append("  window opens: \(opening.joined(separator: ", ")) ms")
            self.finish()
        }
    }

    // MARK: Counting frames

    /// Runs `each` on every frame for `frames` frames, then reports the frames that came late.
    private func measure(_ name: String, frames: Int, each: @escaping (Int) -> Void, then: @escaping () -> Void) {
        guard let view = controller?.window?.contentView else { return finish() }
        ticks = []
        onTick = { [weak self] i in
            guard let self else { return }
            each(i)
            if i + 1 >= frames {
                self.link?.invalidate()
                self.link = nil
                self.report(name)
                then()
            }
        }
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        frameDuration = max(link.targetTimestamp - link.timestamp, 1.0 / 240)
        ticks.append(CACurrentMediaTime())
        onTick?(ticks.count - 1)
    }

    private func report(_ name: String) {
        let gaps = zip(ticks.dropFirst(), ticks).map { $0 - $1 }
        guard !gaps.isEmpty else { results.append("\(name): no frames"); return }
        let late = gaps.filter { $0 > frameDuration * 1.5 }
        let missed = late.reduce(0) { $0 + Int(($1 / frameDuration).rounded()) - 1 }
        let worst = (gaps.max() ?? 0) * 1000
        let sorted = gaps.sorted()
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))] * 1000
        let hz = Int((1 / frameDuration).rounded())
        results.append(String(format: "%@: %d frames at %dHz, %d hitches, %d frames missed (%.1f%%), p95 %.1f ms, worst %.1f ms",
                              name, gaps.count, hz, late.count, missed, Double(missed) / Double(gaps.count + missed) * 100, p95, worst))
    }

    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
    }

    private func finish() {
        let text = results.joined(separator: "\n")
        print(text)
        if let path = outPath {
            try? (text + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        NSApp.terminate(nil)
    }
}
#endif
