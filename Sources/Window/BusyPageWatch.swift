import AppKit

/// Notices a tab in the background that keeps its page process working hard (a runaway script,
/// a miner that slipped through, an animation nobody sees) and says so, with a way to put it to
/// sleep. Settings › Force Field › Busy tab notices.
///
/// Every 15 seconds, and only while there are background tabs with a page running, it reads each
/// one's processor time (one cheap system call per process, off the main thread). A page using
/// more than 60% of a core on average for 30 seconds or more gets the notice, once an hour at
/// most, and never again once you say Ignore. Tabs playing sound, in Picture in Picture, using the
/// camera or microphone, or loading are left alone, as Light Sleep leaves them.
@MainActor
enum BusyPageWatch {
    private static var timer: Timer?
    /// Each watched tab's page process and its recent samples.
    private static var watched: [TabID: (pid: pid_t, samples: [HeavyPageGuard.Sample])] = [:]
    private static var warned: [TabID: Date] = [:]
    /// Tabs you said Ignore for: no more notices about them.
    private static var ignored: Set<TabID> = []
    private static var measuring = false

    static func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 15, repeats: true) { _ in MainActor.assumeIsolated { look() } }
        timer.tolerance = 5   // lets macOS run it with other work, so it doesn't wake the Mac on its own
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private struct Page {
        let id: TabID
        let pid: pid_t
        let url: URL?
    }

    private static func look() {
        guard !measuring else { return }
        let windows = AppDelegate.shared?.allWindows ?? []
        guard Prefs.bool(Prefs.heavyPageWarning), !windows.isEmpty else { watched = [:]; return }
        // A window of one tab has nothing in the background: its tabs aren't walked, and no page asked for its
        // process, every 15 seconds for nothing.
        guard windows.contains(where: { $0.tabs.tabs.count > 1 }) else { watched = [:]; return }
        // A process that also runs a tab you're using (a pop-up and its opener) isn't watched: the
        // work may well be that tab's.
        let inUse = windows.reduce(into: Set<pid_t>()) { $0.formUnion($1.busyProcessIDs()) }
        var pages = windows.flatMap { $0.backgroundPages() }
            .filter { $0.pid > 0 && !inUse.contains($0.pid) }
            .map { Page(id: $0.id, pid: $0.pid, url: $0.url) }
        // Two background tabs sharing a process can't be told apart, so neither is blamed. Ignored tabs are left out
        // after this: left out first, a tab sharing a process with a busy ignored one was blamed for its work.
        let perProcess = Dictionary(grouping: pages, by: \.pid)
        pages.removeAll { perProcess[$0.pid]?.count ?? 0 > 1 || ignored.contains($0.id) }
        // Closed, woken, gone to sleep or now busy: their record goes.
        let ids = Set(pages.map(\.id))
        watched = watched.filter { ids.contains($0.key) }
        warned = warned.filter { id, _ in windows.contains { $0.tabs.index(of: id) != nil } }
        ignored = ignored.filter { id in windows.contains { $0.tabs.index(of: id) != nil } }   // closed tabs' went with them
        guard !pages.isEmpty else { return }

        measuring = true
        let pids = Set(pages.map(\.pid))
        DispatchQueue.global(qos: .utility).async {
            var times: [pid_t: TimeInterval] = [:]
            for pid in pids { times[pid] = HeavyPageGuard.cpuTime(pid) }
            let at = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    measuring = false
                    record(times, at: at, pages: pages)
                }
            }
        }
    }

    private static func record(_ times: [pid_t: TimeInterval], at: TimeInterval, pages: [Page]) {
        let now = Date()
        for page in pages {
            guard let cpu = times[page.pid] else { watched[page.id] = nil; continue }
            // A tab whose page moved to a new process starts again.
            let before = watched[page.id].flatMap { $0.pid == page.pid ? $0.samples : nil } ?? []
            let samples = HeavyPageGuard.adding(.init(at: at, cpu: cpu), to: before)
            watched[page.id] = (page.pid, samples)
            guard HeavyPageGuard.shouldWarn(samples, ignored: ignored.contains(page.id), lastWarned: warned[page.id], now: now) else { continue }
            // Asked again now: the tab may have come to the front, or closed, while it was measured.
            guard let window = AppDelegate.shared?.allWindows.first(where: { $0.tabs.index(of: page.id) != nil }),
                  window.backgroundPages().contains(where: { $0.id == page.id }) else { continue }
            warned[page.id] = now
            watched[page.id] = nil   // the next notice needs another 30 busy seconds after the hour
            let id = page.id
            window.warnBusyPage(id, site: name(page.url)) { ignored.insert(id) }
        }
    }

    /// How the notice names the page: its host without www., or “This tab” for a page without one.
    private static func name(_ url: URL?) -> String {
        guard let host = url?.host, !host.isEmpty else { return "This tab" }
        return ContentBlocker.normalize(host)
    }
}
