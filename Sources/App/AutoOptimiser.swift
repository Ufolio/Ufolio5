import AppKit
import WebKit

/// Keeps Ufolio in good condition while you browse, by itself (Settings › Performance › Auto Optimiser). Every minute,
/// and whenever something changes (the Mac warming up, Ufolio going into the background), it looks at what slows a
/// browser down and puts it right:
///
/// - **Busy background pages.** A tab you're not looking at that keeps a processor core busy (a runaway script, an
///   endless animation) for two checks running is put to sleep. It wakes as you left it.
/// - **Heat.** When the Mac gets hot, pages loaded ahead are let go and tabs left alone a few minutes sleep, so the
///   Mac cools down and the fans quieten.
/// - **The page cache.** Over 1 GB, it's cleared while Ufolio is in the background (it was only cleared on quitting),
///   never while you're using it. Sign-ins, cookies, passwords, AutoFill and web apps' offline copies are never touched.
/// - **Memory in the background.** After 10 minutes in the background, WebKit's in-memory copies of pictures and files
///   are let go (pages reload them from disk).
/// - **Memory.** Memory Saver keeps Ufolio under its limit (every 30 seconds, in AppDelegate); the optimiser shows how
///   close it is.
///
/// Tabs playing sound, in a call, floating a video or holding unsent typing are never put to sleep (as everywhere).
@MainActor
final class AutoOptimiser: ObservableObject {
    static let shared = AutoOptimiser()

    /// How Ufolio is doing, for Settings.
    struct Health: Equatable {
        var memory: Int64 = 0
        var memoryLimit: UInt64 = 0
        var cache: Int64?
        var liveTabs = 0
        var busyTabs = 0
        var thermal: ProcessInfo.ThermalState = .nominal
    }
    /// Something the optimiser did, for Settings' list.
    struct Action: Identifiable, Equatable {
        let id = UUID()
        let date: Date
        let text: String
        let symbol: String
    }

    @Published private(set) var health = Health()
    @Published private(set) var actions: [Action] = []
    @Published private(set) var lastCheck: Date?
    @Published private(set) var checking = false
    /// Since Ufolio opened.
    @Published private(set) var tabsRested = 0
    @Published private(set) var bytesFreed: Int64 = 0

    static var isOn: Bool { Prefs.bool(Prefs.autoOptimiser) }

    private var timer: Timer?
    private var watches: [NSObjectProtocol] = []
    /// When Ufolio last went into the background (nil while it's in front).
    private var backgroundSince: Date?
    private var purgedThisBackground = false
    /// Each page process's processor time at the last check, and how many checks running it's been busy.
    private var cpuSeen: [pid_t: (time: UInt64, at: UInt64)] = [:]
    private var busyRuns: [pid_t: Int] = [:]
    private var ticks = 0
    private var lastThermalAction: Date = .distantPast

    func start() {
        guard timer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { AutoOptimiser.shared.tick() } }
        t.tolerance = 15
        timer = t
        let centre = NotificationCenter.default
        watches.append(centre.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AutoOptimiser.shared.thermalChanged() }
        })
        watches.append(centre.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AutoOptimiser.shared.backgroundSince = Date()
                AutoOptimiser.shared.purgedThisBackground = false
            }
        })
        watches.append(centre.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AutoOptimiser.shared.backgroundSince = nil }
        })
        // A first look once launch has settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { AutoOptimiser.shared.tick() }
    }

    /// Settings › Performance › Optimise Now: every check at once.
    func optimiseNow() {
        run(full: true, byHand: true)
    }

    // MARK: Checks

    private func tick() {
        ticks += 1
        // The disk's sizes every 10 minutes (walking the cache folder is the costly part), the rest every minute.
        run(full: ticks % 10 == 1, byHand: false)
    }

    private func run(full: Bool, byHand: Bool) {
        guard Self.isOn || byHand, !checking else { return }
        let windows = AppDelegate.shared?.allWindows ?? []
        restBusyPages(in: windows)
        if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { coolDown(windows) }
        purgeMemoryInBackground(windows)
        var health = self.health
        let usage = MemoryUsage.now()
        health.memory = usage.bytes
        health.liveTabs = usage.liveTabs
        health.memoryLimit = MemoryLimit.bytes(chosenGB: Prefs.double(Prefs.memoryLimitGB), installed: ProcessInfo.processInfo.physicalMemory,
                                               share: PerformanceMode.current.memoryShare)
        health.thermal = ProcessInfo.processInfo.thermalState
        health.busyTabs = busyRuns.values.filter { $0 > 0 }.count
        self.health = health
        lastCheck = Date()
        guard full else { return }
        checking = true
        DispatchQueue.global(qos: .utility).async {
            let bytes = PageCache.size(of: PageCache.folders)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let optimiser = AutoOptimiser.shared
                    optimiser.checking = false
                    optimiser.health.cache = bytes
                    optimiser.trimCache(bytes: bytes, byHand: byHand)
                    if byHand && optimiser.actions.first.map({ Date().timeIntervalSince($0.date) > 2 }) ?? true {
                        optimiser.note("Checked everything: all in good shape", symbol: "checkmark.seal.fill")
                    }
                }
            }
        }
    }

    /// Background pages keeping a core busy for two checks running go to sleep.
    private func restBusyPages(in windows: [BrowserWindowController]) {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let now = mach_absolute_time()
        var stillSeen: [pid_t: (time: UInt64, at: UInt64)] = [:]
        var busyNow: Set<pid_t> = []
        // A process shared with a tab on screen (or the one you're using) is never judged: it's busy for you.
        var shownPids: Set<pid_t> = []
        for window in windows {
            for (id, webView) in window.container.webViews where window.tabs.isOnScreen(id) || window.tabs.selectedID == id {
                shownPids.insert(WebKitExtras.processID(webView))
            }
        }
        var candidates: [(window: BrowserWindowController, id: TabID, pid: pid_t)] = []
        for window in windows {
            for entry in window.memorySaverCandidates() where entry.pid > 0 && !shownPids.contains(entry.pid) {
                candidates.append((window, entry.id, entry.pid))
            }
        }
        for pid in Set(candidates.map(\.pid)) {
            guard let time = Self.processorTime(pid) else { continue }
            stillSeen[pid] = (time, now)
            if let before = cpuSeen[pid], now > before.at, time >= before.time {
                let used = Double(time - before.time) * Double(info.numer) / Double(info.denom)   // nanoseconds
                let elapsed = Double(now - before.at) * Double(info.numer) / Double(info.denom)
                if used / elapsed > 0.6 { busyNow.insert(pid) }   // more than 60% of a core, all minute long
            }
        }
        cpuSeen = stillSeen
        var runs: [pid_t: Int] = [:]
        for pid in busyNow { runs[pid] = (busyRuns[pid] ?? 0) + 1 }
        busyRuns = runs
        guard Self.isOn else { return }
        for pid in busyNow where (runs[pid] ?? 0) >= 2 {
            for candidate in candidates where candidate.pid == pid {
                let host = candidate.window.tabs.tabs.first { $0.id == candidate.id }?.url?.host.map(Domains.site) ?? "A page"
                candidate.window.sleepNow([candidate.id])
                tabsRested += 1
                note("Rested \(host), which was keeping your Mac busy in the background", symbol: "moon.zzz.fill")
            }
            busyRuns[pid] = nil
            cpuSeen[pid] = nil
        }
    }

    /// The Mac is hot: pages loaded ahead go, and tabs left alone a few minutes sleep.
    private func coolDown(_ windows: [BrowserWindowController]) {
        guard Self.isOn, Date().timeIntervalSince(lastThermalAction) > 300 else { return }
        lastThermalAction = Date()
        let before = windows.reduce(0) { $0 + $1.container.webViews.count }
        for window in windows {
            window.headStart.discard()
            window.sleepTabs(keepRecent: max(2, PerformanceMode.current.keepAwake / 2), idleAfter: 180)
        }
        // Sleep checks for unsent typing first, so the count settles a moment later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let after = windows.reduce(0) { $0 + $1.container.webViews.count }
            let rested = max(0, before - after)
            AutoOptimiser.shared.tabsRested += rested
            AutoOptimiser.shared.note(rested > 0 ? "Your Mac was running hot: \(rested) tab\(rested == 1 ? "" : "s") rested to cool it down"
                                             : "Your Mac was running hot: pages loaded ahead were let go", symbol: "thermometer.medium")
        }
    }

    private func thermalChanged() {
        health.thermal = ProcessInfo.processInfo.thermalState
        if health.thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue { coolDown(AppDelegate.shared?.allWindows ?? []) }
    }

    /// Ten minutes in the background: WebKit's in-memory copies of pictures and files go, once each time.
    private func purgeMemoryInBackground(_ windows: [BrowserWindowController]) {
        guard Self.isOn, !purgedThisBackground, let since = backgroundSince, Date().timeIntervalSince(since) > 600 else { return }
        purgedThisBackground = true
        let before = MemoryUsage.now().bytes
        var stores: [WKWebsiteDataStore] = [.default()]
        for window in windows where !stores.contains(where: { $0 === window.websiteData }) { stores.append(window.websiteData) }
        for store in stores { store.removeData(ofTypes: [WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast) {} }
        // WebKit gives the memory back over the next few seconds.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            let freed = max(0, before - MemoryUsage.now().bytes)
            guard freed > 20_000_000 else { return }
            AutoOptimiser.shared.bytesFreed += freed
            AutoOptimiser.shared.note("Gave back \(freed.formatted(.byteCount(style: .memory))) of memory while Ufolio was in the background",
                                      symbol: "memorychip.fill")
        }
    }

    /// The page cache over 1 GB: cleared while Ufolio is in the background (or when you ask), never mid-browse.
    private func trimCache(bytes: Int64, byHand: Bool) {
        guard PageCache.needsClearing(bytes: bytes), byHand || (Self.isOn && backgroundSince != nil) else { return }
        let stores = ProfileSpace.allDataStores()
        var left = stores.count
        for store in stores {
            store.removeData(ofTypes: PageCache.types, modifiedSince: .distantPast) {
                MainActor.assumeIsolated {
                    left -= 1
                    guard left == 0 else { return }
                    let optimiser = AutoOptimiser.shared
                    optimiser.bytesFreed += bytes
                    optimiser.health.cache = 0
                    optimiser.note("Cleared \(bytes.formatted(.byteCount(style: .file))) of saved page copies (over 1 GB)", symbol: "internaldrive.fill")
                }
            }
        }
    }

    private func note(_ text: String, symbol: String) {
        actions.insert(Action(date: Date(), text: text, symbol: symbol), at: 0)
        if actions.count > 6 { actions.removeLast(actions.count - 6) }
    }

    /// A process's processor time so far (user and system), in mach time units; nil if it's gone.
    private static func processorTime(_ pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? info.ri_user_time + info.ri_system_time : nil
    }
}
