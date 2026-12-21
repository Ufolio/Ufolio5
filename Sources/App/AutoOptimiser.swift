import AppKit
import WebKit

/// Keeps Ufolio in good condition while you browse, by itself (Settings › Performance › Auto Optimiser). It looks at
/// what slows a browser down and puts it right: every minute as a rule, every 30 seconds while a page looks suspect or
/// the Mac is warm, every 2 minutes once Ufolio has been in the background a while with nothing amiss (it checked every
/// minute whatever happened), and whenever something changes (the Mac warming up, Low Power Mode, the background):
///
/// - **Busy background pages.** A tab you're not looking at that keeps a processor core busy (a runaway script, an
///   endless animation) for two checks running is put to sleep. It wakes as you left it. With checks closer together
///   once a page is suspect, that's about a minute and a half (it was over two). In Low Power Mode, a page using two
///   thirds of the usual share counts as busy.
/// - **Heat.** As the Mac starts to warm, pages loaded ahead are let go. When it gets hot, tabs left alone a few
///   minutes sleep too, so the Mac cools down and the fans quieten.
/// - **The page cache.** Over 1 GB, it's cleared while Ufolio is in the background (it was only cleared on quitting),
///   never while you're using it. Sign-ins, cookies, passwords, AutoFill and web apps' offline copies are never touched.
/// - **Memory in the background.** After 10 minutes in the background, WebKit's in-memory copies of pictures and files
///   are let go (pages reload them from disk), with the window and pages made ready ahead.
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

    /// Your switch, unless PushQuick has switched the optimiser off everywhere (`autoOptimiser`).
    static var isOn: Bool { Prefs.bool(Prefs.autoOptimiser) && Live.isOn("autoOptimiser") }

    private var timer: Timer?
    private var watches: [NSObjectProtocol] = []
    /// When Ufolio last went into the background (nil while it's in front).
    private var backgroundSince: Date?
    private var purgedThisBackground = false
    /// Each page process's processor time at the last check, and how many checks running it's been busy.
    private var cpuSeen: [pid_t: (time: UInt64, at: UInt64)] = [:]
    private var busyRuns: [pid_t: Int] = [:]
    private var lastFullCheck: Date = .distantPast
    private var lastThermalAction: Date = .distantPast
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        let centre = NotificationCenter.default
        watches.append(centre.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AutoOptimiser.shared.thermalChanged() }
        })
        watches.append(centre.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AutoOptimiser.shared.scheduleNext() }   // Low Power Mode: judged by its share from the next check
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
        // Opened in the background (a link from another app): it's been in the background from the start.
        if !NSApp.isActive { backgroundSince = Date() }
        // A first look once launch has settled.
        schedule(after: 45)
    }

    /// The next check, sooner while something looks amiss and later while all is quiet in the background.
    private func scheduleNext() {
        // Switched off: nothing is checked, so it only looks every 5 minutes whether it's been switched back on. It woke
        // the Mac every minute to do nothing.
        guard Self.isOn else { schedule(after: 300); return }
        let suspect = busyRuns.values.contains { $0 > 0 }
        let warm = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.fair.rawValue
        let quietAway = backgroundSince.map { Date().timeIntervalSince($0) > 600 } ?? false
        schedule(after: suspect || warm ? 32 : quietAway ? 120 : 60)   // 32: a reading under 30 s apart is set aside
    }

    private func schedule(after seconds: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { AutoOptimiser.shared.tick() } }
        t.tolerance = seconds / 4   // lets macOS run it with other work: the Mac wakes less
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Switched back on in Settings: checks start again at the usual pace (while off it only looks every 5 minutes).
    func switchedOn() {
        guard started else { return }
        scheduleNext()
    }

    /// Settings › Performance › Optimise Now: every check at once.
    func optimiseNow() {
        run(full: true, byHand: true)
    }

    // MARK: Checks

    private func tick() {
        // The disk's sizes every 10 minutes (walking the cache folder is the costly part), the rest at each check.
        run(full: Date().timeIntervalSince(lastFullCheck) >= 590, byHand: false)
        scheduleNext()
    }

    private func run(full: Bool, byHand: Bool) {
        guard Self.isOn || byHand, !checking else { return }
        let windows = AppDelegate.shared?.allWindows ?? []
        // Optimise Now acts even with the optimiser off (it only measured, so the button did nothing but say all was well).
        let rested = restBusyPages(in: windows, acting: Self.isOn || byHand)
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let cooled = hot && coolDown(windows, acting: Self.isOn || byHand)
        let acted = rested || cooled
        purgeMemoryInBackground(windows)
        var health = self.health
        let usage = MemoryUsage.now()
        health.memory = usage.bytes
        health.memoryLimit = MemoryLimit.bytes(chosenGB: Prefs.double(Prefs.memoryLimitGB), installed: ProcessInfo.processInfo.physicalMemory,
                                               share: PerformanceMode.current.memoryShare)
        health.thermal = ProcessInfo.processInfo.thermalState
        health.busyTabs = busyRuns.values.filter { $0 > 0 }.count
        self.health = health
        lastCheck = Date()
        guard full else { return }
        lastFullCheck = Date()
        checking = true
        DispatchQueue.global(qos: .utility).async {
            let bytes = PageCache.size(of: PageCache.folders)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let optimiser = AutoOptimiser.shared
                    optimiser.checking = false
                    optimiser.health.cache = bytes
                    let clearing = optimiser.trimCache(bytes: bytes, byHand: byHand)
                    // Not when something was just done: those are told a moment later (tabs once they've gone to sleep, the
                    // cache once it's cleared), so "all in good shape" came first, followed by what it had done.
                    if byHand, !acted, !clearing, optimiser.actions.first.map({ Date().timeIntervalSince($0.date) > 2 }) ?? true {
                        optimiser.note("Checked everything: all in good shape", symbol: "checkmark.seal.fill")
                    }
                }
            }
        }
    }

    /// Background pages keeping a core busy for two checks running go to sleep.
    /// True if any were sent to sleep.
    @discardableResult
    private func restBusyPages(in windows: [BrowserWindowController], acting: Bool) -> Bool {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let now = mach_absolute_time()
        var stillSeen: [pid_t: (time: UInt64, at: UInt64)] = [:]
        var busyNow: Set<pid_t> = []
        var carried: Set<pid_t> = []
        // A process shared with a tab on screen (or the one you're using) is never judged: it's busy for you. Nor one
        // still loading a page (links opened in the background, a heavy web app starting): loading is busy by nature,
        // and such tabs were put to sleep before they'd finished, as Busy tab notices never are.
        var shownPids: Set<pid_t> = []
        for window in windows {
            for (id, webView) in window.container.webViews where window.tabs.isOnScreen(id) || window.tabs.selectedID == id || webView.isLoading {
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
                // Under half a minute since the last look (launch's first check, Optimise Now pressed twice) says
                // nothing about "all minute long": a page loading for a few seconds counted as a busy check, and two
                // quick presses rested it. The earlier reading and its count stand until a full interval has passed.
                if elapsed < 30_000_000_000 {
                    stillSeen[pid] = before
                    if busyRuns[pid] != nil { carried.insert(pid) }
                    continue
                }
                // More than 60% of a core, all minute long (PushQuick can move it: optimiser.busyPercent); two thirds of
                // that in Low Power Mode, when you've asked the Mac to save its battery.
                let share = Live.number("optimiser.busyPercent", 60, 30...100) / 100
                if used / elapsed > (ProcessInfo.processInfo.isLowPowerModeEnabled ? share * 2 / 3 : share) { busyNow.insert(pid) }
            }
        }
        cpuSeen = stillSeen
        var runs: [pid_t: Int] = [:]
        for pid in busyNow { runs[pid] = (busyRuns[pid] ?? 0) + 1 }
        for pid in carried { runs[pid] = busyRuns[pid] }
        busyRuns = runs
        guard acting else { return false }
        var acted = false
        for pid in busyNow where (runs[pid] ?? 0) >= 2 {
            acted = true
            let tabs = candidates.filter { $0.pid == pid }
            for candidate in tabs { candidate.window.sleepNow([candidate.id]) }
            busyRuns[pid] = nil
            cpuSeen[pid] = nil
            // Sleep checks each tab for unsent typing first (and leaves it awake if there is), so only the tabs
            // that did go to sleep are counted and told, a moment later: every one was counted and named, asleep or not.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                // Still open: a tab closed in that second has no page either, and was counted as rested.
                let rested = tabs.filter { $0.window.tabs.index(of: $0.id) != nil && $0.window.webView(for: $0.id) == nil }
                guard let first = rested.first else { return }
                // Never a private window's site: Settings' list (kept until Ufolio quits) named where you'd been in one.
                let host = first.window.isPrivate ? "A private page"
                    : first.window.tabs.tabs.first { $0.id == first.id }?.url?.host.map(Domains.site) ?? "A page"
                let optimiser = AutoOptimiser.shared
                optimiser.tabsRested += rested.count
                optimiser.note(rested.count == 1 ? "Rested \(host), which was keeping your Mac busy in the background"
                                                 : "Rested \(host) and \(rested.count - 1) more tab\(rested.count == 2 ? "" : "s") sharing its process, which kept your Mac busy in the background",
                               symbol: "moon.zzz.fill")
            }
        }
        return acted
    }

    /// The Mac is hot: pages loaded ahead go, and tabs left alone a few minutes sleep.
    /// True if it acted (not within 5 minutes of the last time).
    @discardableResult
    private func coolDown(_ windows: [BrowserWindowController], acting: Bool) -> Bool {
        // No windows: nothing to cool down (it said pages loaded ahead were let go, every 5 minutes, with none open).
        guard acting, !windows.isEmpty, Date().timeIntervalSince(lastThermalAction) > 300 else { return false }
        lastThermalAction = Date()
        // The tabs awake now, each by its window: counted afterwards as rested only if still open and asleep. (The
        // number of pages before and after counted tabs closed meanwhile as rested, and tabs opened as none.)
        let awake = windows.map { (window: $0, ids: Array($0.container.webViews.keys)) }
        for window in windows {
            window.headStart.discard()
            window.sleepTabs(keepRecent: max(2, PerformanceMode.current.keepAwake / 2), idleAfter: 180)
        }
        // Sleep checks for unsent typing first, so the count settles a moment later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let rested = awake.reduce(0) { sum, entry in
                sum + entry.ids.filter { entry.window.tabs.index(of: $0) != nil && entry.window.webView(for: $0) == nil }.count
            }
            AutoOptimiser.shared.tabsRested += rested
            AutoOptimiser.shared.note(rested > 0 ? "Your Mac was running hot: \(rested) tab\(rested == 1 ? "" : "s") rested to cool it down"
                                             : "Your Mac was running hot: pages loaded ahead were let go", symbol: "thermometer.medium")
        }
        return true
    }

    private func thermalChanged() {
        health.thermal = ProcessInfo.processInfo.thermalState
        let windows = AppDelegate.shared?.allWindows ?? []
        if health.thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            coolDown(windows, acting: Self.isOn)
        } else if health.thermal == .fair, Self.isOn {
            // Warming: pages loaded ahead (the costliest thing nobody is looking at) go first, quietly. Tabs only sleep
            // once it's hot.
            for window in windows { window.headStart.discard() }
        }
        scheduleNext()
    }

    /// Ten minutes in the background: WebKit's in-memory copies of pictures and files go, once each time.
    private func purgeMemoryInBackground(_ windows: [BrowserWindowController]) {
        guard Self.isOn, !purgedThisBackground, let since = backgroundSince,
              Date().timeIntervalSince(since) > Live.number("optimiser.backgroundMinutes", 10, 2...120) * 60 else { return }
        purgedThisBackground = true
        let before = MemoryUsage.now().bytes
        var stores: [WKWebsiteDataStore] = [.default()]
        for window in windows where !stores.contains(where: { $0 === window.websiteData }) { stores.append(window.websiteData) }
        for store in stores { store.removeData(ofTypes: [WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast) {} }
        // What was made ready for your next move goes too: the next window, pages loaded ahead, processes kept for sites
        // you've left. Made again once you're back.
        SpareWindow.letGo(untilBack: true)
        PagePool.letGo()
        LibraryWindow.letGoClosed()
        for window in windows { window.headStart.discard() }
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
    /// True if it's clearing.
    @discardableResult
    private func trimCache(bytes: Int64, byHand: Bool) -> Bool {
        // By itself only while Performance › Disk's "Clear page cache when it's over 1 GB" is on: switched off, the
        // cache was still cleared whenever Ufolio sat in the background.
        guard PageCache.needsClearing(bytes: bytes),
              byHand || (Self.isOn && backgroundSince != nil && Prefs.bool(Prefs.clearCacheOnQuit)) else { return false }
        let stores = ProfileSpace.allDataStores()
        guard !stores.isEmpty else { return false }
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
        return true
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
