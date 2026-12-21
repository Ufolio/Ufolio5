#if UFOLIO_TESTS
import AppKit
import QuartzCore

/// For scripts/stress-app.sh: Ufolio pushed far past normal use, part by part. 100 tabs opened, switched through and
/// closed; 10 windows opened and closed; the sidebar with 100 tabs. For each: how long the main thread was held per
/// step (the worst is what you feel), frames missed meanwhile, and Ufolio's own memory after. Then quits.
@MainActor
final class StressMeter: NSObject {
    private let urls: [URL]
    private let outPath: String?
    private var controller: BrowserWindowController?
    private var link: CADisplayLink?
    private var ticks: [CFTimeInterval] = []
    private var frameDuration: CFTimeInterval = 1.0 / 60
    private var onTick: ((Int) -> Void)?
    private var steps: [Double] = []
    private var results: [String] = []
    private var closedWindows: [Weak] = []
    private final class Weak { weak var value: BrowserWindowController?; init(_ v: BrowserWindowController) { value = v } }

    init(urls: [URL], outPath: String?) { self.urls = urls; self.outPath = outPath }

    func start() {
        // An empty list (or one with no addresses in it): said so and quit. It crashed on the first address.
        guard !urls.isEmpty else { results.append("no addresses to open"); return finish() }
        AutoOptimiser.shared.start()   // as when you browse
        UserDefaults.standard.set(TabLayout.top.rawValue, forKey: Prefs.tabLayout)
        let controller = BrowserWindowController(open: [urls[0]])
        self.controller = controller
        controller.showWindow(nil)
        controller.window?.setFrame(NSRect(x: 80, y: 80, width: 1280, height: 820), display: true)
        NSApp.activate()
        results.append(String(format: "memory at start: %.0f MB", Self.footprintMB()))
        after(4) { self.openPhase() }
    }

    /// 99 more tabs, one every 3 frames (20 a second), as when a folder of bookmarks opens.
    private func openPhase() {
        guard let controller else { return finish() }
        measure("open 99 tabs", frames: 300, each: { i in
            guard i % 3 == 0, i / 3 < 99 else { return }
            let url = self.urls[(i / 3 + 1) % self.urls.count]
            self.timed { _ = controller.openTab(url, select: false) }
        }) {
            self.after(15) {   // pages loaded
                self.results.append(String(format: "memory with 100 tabs: %.0f MB", Self.footprintMB()))
                self.switchPhase()
            }
        }
    }

    /// Next Tab every 3 frames, all the way round.
    private func switchPhase() {
        guard let controller else { return finish() }
        measure("switch through 100 tabs", frames: 300, each: { i in
            if i % 3 == 0 { self.timed { controller.nextTab(nil) } }
        }) {
            self.after(3) {
                self.results.append(String(format: "memory after switching: %.0f MB", Self.footprintMB()))
                self.sidebarPhase()
            }
        }
    }

    /// Tabs down the side: the sidebar slides shut and open with 100 tabs in it, then the window resizes.
    private func sidebarPhase() {
        guard let controller, let window = controller.window else { return finish() }
        UserDefaults.standard.set(TabLayout.side.rawValue, forKey: Prefs.tabLayout)
        after(1.5) {
            self.measure("sidebar with 100 tabs", frames: 240, each: { i in
                if i % 60 == 0 { self.timed { controller.toggleTabSidebar(nil) } }
            }) {
                let base = window.frame
                self.measure("resize with 100 tabs", frames: 240, each: { i in
                    let width = base.width + 300 * sin(Double(i) / 240 * 4 * .pi)
                    self.timed { window.setFrame(NSRect(x: base.minX, y: base.minY, width: width, height: base.height), display: true) }
                }) {
                    window.setFrame(base, display: true)
                    UserDefaults.standard.set(TabLayout.top.rawValue, forKey: Prefs.tabLayout)
                    self.after(1) { self.windowsPhase() }
                }
            }
        }
    }

    /// Ten windows, one every 15 frames, then each closed.
    private func windowsPhase() {
        var extra: [BrowserWindowController] = []
        measure("open + close 10 windows", frames: 330, each: { i in
            if i % 15 == 0, i < 150 {
                self.timed {
                    let made = BrowserWindowController(open: [self.urls[i / 15 % self.urls.count]])
                    made.showWindow(nil)
                    extra.append(made)
                }
            } else if i % 15 == 0, i >= 180, !extra.isEmpty {
                self.timed { let made = extra.removeFirst(); self.closedWindows.append(Weak(made)); made.window?.close() }
            }
        }) {
            self.controller?.window?.makeKeyAndOrderFront(nil)
            let gone = self.closedWindows
            extra.removeAll()
            self.after(5) {   // closed windows let go
                let alive = gone.filter { $0.value != nil }.count
                // For `leaks --traceTree=<address> <pid>`: what holds them.
                let addresses = gone.compactMap { $0.value.map { String(describing: Unmanaged.passUnretained($0).toOpaque()) } }
                if !addresses.isEmpty { self.results.append("closed windows alive at: " + addresses.prefix(3).joined(separator: " ") + " · pid \(getpid())") }
                self.results.append(String(format: "memory after the windows: %.0f MB · closed windows still in memory: %d of %d",
                                           Self.footprintMB(), alive, gone.count))
                self.closePhase()
            }
        }
    }

    /// Every tab closed, one every 3 frames.
    private func closePhase() {
        guard let controller else { return finish() }
        measure("close 99 tabs", frames: 300, each: { i in
            guard i % 3 == 0, controller.tabs.tabs.count > 1 else { return }
            self.timed { controller.closeTab(controller.tabs.tabs[controller.tabs.tabs.count - 1].id) }
        }) {
            self.after(8) {   // given time to let go
                self.results.append(String(format: "memory after closing them: %.0f MB", Self.footprintMB()))
                self.finish()
            }
        }
    }

    // MARK: Measuring

    private func timed(_ work: () -> Void) {
        let start = CACurrentMediaTime()
        work()
        steps.append((CACurrentMediaTime() - start) * 1000)
    }

    private func measure(_ name: String, frames: Int, each: @escaping (Int) -> Void, then: @escaping () -> Void) {
        guard let view = controller?.window?.contentView else { return finish() }
        ticks = []
        steps = []
        // UFOLIO_STRESS_SAMPLE=<folder>: where the time goes, a 3-second sample of Ufolio at the start of each phase.
        if let folder = ProcessInfo.processInfo.environment["UFOLIO_STRESS_SAMPLE"], !folder.isEmpty {
            let sampler = Process()
            sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            sampler.arguments = ["\(getpid())", "3", "-mayDie", "-file", "\(folder)/\(name.replacingOccurrences(of: " ", with: "-")).txt"]
            try? sampler.run()
        }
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
        let sortedSteps = steps.sorted()
        let median = sortedSteps.isEmpty ? 0 : sortedSteps[sortedSteps.count / 2]
        results.append(String(format: "%@: %d steps, median %.1f ms, worst %.1f ms · %d frames missed of %d (%.1f%%), worst frame %.0f ms",
                              name, steps.count, median, sortedSteps.last ?? 0, missed, gaps.count + missed,
                              Double(missed) / Double(gaps.count + missed) * 100, (gaps.max() ?? 0) * 1000))
    }

    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
    }

    private func finish() {
        let text = results.joined(separator: "\n")
        print(text)
        if let path = outPath { try? (text + "\n").write(toFile: path, atomically: true, encoding: .utf8) }
        // UFOLIO_STRESS_HOLD: stays open two minutes, for looking at its memory.
        if ProcessInfo.processInfo.environment["UFOLIO_STRESS_HOLD"]?.isEmpty == false {
            after(120) { NSApp.terminate(nil) }
            return
        }
        NSApp.terminate(nil)
    }
}
#endif
