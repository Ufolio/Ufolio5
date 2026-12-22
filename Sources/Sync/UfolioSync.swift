import AppKit
import Combine
import CryptoKit
import IOKit.ps
import SystemConfiguration

/// Ufolio Sync: bookmarks, history, open tabs and settings, the same on every Mac you use,
/// through your own iCloud Drive, sealed with a pairing code. No account and no Ufolio servers.
///
/// Each Mac writes one file of its own (iCloud Drive › Ufolio › Macs › <id>.json) and reads the
/// others', so iCloud never has two Macs writing the same file. Same files and rules as Ufolio2
/// (see SyncEngine), so Macs on either version sync while they update.
@MainActor
final class UfolioSync: ObservableObject {
    static let shared = UfolioSync()

    enum Status: Equatable { case off, needsICloud, needsCode, syncing, upToDate, paused, failed(String) }

    struct Device: Identifiable, Equatable {
        var id: String
        var name: String
        var laptop: Bool
        var seen: Date
        var tabs: [SyncFile.Tab]
        var isThisMac: Bool
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var devices: [Device] = []
    /// While this Mac needs the code: when each Mac already syncing last did (newest first).
    @Published private(set) var macsInCloud: [Date] = []
    @Published private(set) var lastSynced: Date?
    /// Rounds in a row that found iCloud still bringing the pairing down.
    private var waits = 0
    /// Other Macs' files are in iCloud Drive without their pairing: Settings › Sync says so, and offers to start afresh.
    @Published private(set) var waitingForMacs = false

    private enum Key {
        static let on = "sync.on", device = "sync.device", name = "sync.name", last = "sync.last"
        static func kind(_ k: SyncKind) -> String { "sync.kind." + k.rawValue }
    }

    var isOn: Bool { UserDefaults.standard.bool(forKey: Key.on) }
    func syncs(_ kind: SyncKind) -> Bool { UserDefaults.standard.object(forKey: Key.kind(kind)) as? Bool ?? true }
    func setSyncs(_ kind: SyncKind, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: Key.kind(kind))
        objectWillChange.send()
        localChanged = true
        syncSoon(after: 0.5)
    }
    private var kinds: Set<SyncKind> { Set(SyncKind.allCases.filter(syncs)) }

    /// This Mac's name on your other Macs: one saved under "sync.name", else the Mac's own.
    var deviceName: String { UserDefaults.standard.string(forKey: Key.name) ?? Self.computerName }
    private var deviceID: String {
        // Tied to this Mac's hardware: copied to a new Mac by Migration Assistant, the ID came too, and the
        // two Macs wrote the same file over each other. A copy gets an ID of its own; the pairing stays.
        let hardware = Self.hardwareID
        let macKey = Key.device + ".mac", seen = UserDefaults.standard.string(forKey: macKey)
        if let id = UserDefaults.standard.string(forKey: Key.device), hardware == nil || seen == nil || seen == hardware {
            if seen == nil, let hardware { UserDefaults.standard.set(hardware, forKey: macKey) }   // set before this check came
            return id
        }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: Key.device)
        UserDefaults.standard.set(hardware, forKey: macKey)
        return id
    }
    /// This Mac's hardware ID, asked for once: it can't change while Ufolio runs, and asking
    /// (a call that can wait up to a second) happened several times every round, on the main thread.
    private static let hardwareID: String? = {
        var bytes = [UInt8](repeating: 0, count: 16), wait = timespec(tv_sec: 1, tv_nsec: 0)
        return gethostuuid(&bytes, &wait) == 0 ? bytes.map { String(format: "%02x", $0) }.joined() : nil
    }()
    private static let computerName: String = {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
    }()
    /// A Mac with a battery of its own. (Its model name used to be looked at for "Book", but Apple silicon MacBooks are
    /// named like any other Mac, "Mac14,2", so every one of them showed on your other Macs as a desktop.)
    private static let isLaptop: Bool = {
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                if let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                   d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType { return true }
            }
        }
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model).contains("Book")
    }()

    private var mine = SyncFile()
    /// sync-state.json is read off the main thread, the first time a round needs it (it used to be
    /// decoded at launch, before the first window). No round touches `mine` before then.
    private var mineLoaded = false
    private var mineLoad: Task<Void, Never>?
    /// bookmarks.json was damaged when Sync started, so the list here began empty (see `restoreLostBookmarks`).
    private var bookmarksLost = false
    /// When history first changed here since the last merge: history alone waits 5 minutes.
    private var historyChangedAt: Date?
    private var mineFile: URL { AppPaths.support.appendingPathComponent("sync-state.json") }
    private var others: [String: (date: Date, file: SyncFile)] = [:]
    /// Other Macs' files that couldn't be opened, by their date: not read and unsealed again every
    /// 45 seconds (one can be 60 MB) until they change.
    private var unreadable: [String: Date] = [:]
    private var lastWritten: Data?
    private var running = false
    private var again = false
    private var timer: Timer?
    private var soon: DispatchWorkItem?
    private var soonAt: Date = .distantFuture
    private var generation = 0
    private var observers: Set<AnyCancellable> = []
    private var applying = false
    private var localChanged = true
    private var settingsSeen: [String] = []

    /// iCloud Drive › Ufolio › Macs (a test copy keeps to a folder of its own).
    static var folder: URL? {
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: drive.path, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        let name = Bundle.main.bundleIdentifier == "com.danxharvard.hushbrowser" ? "Ufolio" : "Ufolio Test"
        return drive.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Macs", isDirectory: true)
    }

    private init() {
        lastSynced = UserDefaults.standard.object(forKey: Key.last) as? Date
        clearing = NotificationCenter.default.publisher(for: HistoryStore.clearedAll).sink { [weak self] note in
            guard note.object as? HistoryStore === HistoryStore.shared else { return }
            Task { @MainActor in await self?.dropClearedHistory() }
        }
        // Sync on or off: a Clear History dated ahead of the clock is put right as the clock is (see `clearedAt`).
        _ = HistoryStore.shared.clearedAt
        clockWatch = NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: RunLoop.main)
            .sink { _ in _ = HistoryStore.shared.clearedAt }
    }
    private var clearing: AnyCancellable?
    private var clockWatch: AnyCancellable?

    /// Clear History with Sync, or its history, switched off: no round comes to take the pages out of this Mac's own
    /// records, and every one of them stayed in sync-state.json. (Switched on, the next round does it.)
    private func dropClearedHistory() async {
        guard !(isOn && syncs(.history)) else { return }
        await loadMine()
        // A round under way (or just stopped) puts its own copy back as it ends.
        await settled()
        guard mineLoaded, !running, !(isOn && syncs(.history)), mine.history != nil else { return }
        mine.history = nil
        do { try SyncEngine.encoder.encode(mine).write(to: mineFile, options: .atomic) } catch {
            NSLog("Ufolio: cleared history couldn't be taken out of Sync's records (\(error.localizedDescription))")
        }
    }

    /// Waits for a round under way to end, ten seconds at most.
    func settled() async {
        for _ in 0..<100 where running { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    // MARK: On and off

    /// At launch: carries on if sync is on.
    func start() {
        // Noted with Sync off too: turned on later, one bookmark added since made the rest count as deleted.
        bookmarksLost = !BookmarkStore.shared.isUsable && BookmarkStore.shared.canTakeFromSync
        guard isOn else { status = .off; return }
        watch()
        Task { await loadMine() }   // read ahead of the first round, away from the main thread
        syncSoon(after: 2)
    }

    /// Reads this Mac's own records once, off the main thread. Rounds wait for it.
    private func loadMine() async {
        if mineLoaded || HistoryStore.clockIsLost { return }   // (reading them puts their dates right by the clock)
        let task: Task<Void, Never>
        if let mineLoad { task = mineLoad } else {
            let url = mineFile
            task = Task { @MainActor in
                let saved = await Task.detached(priority: .utility) {
                    AppPaths.read(SyncFile.self, from: url, decoder: SyncEngine.decoder)
                }.value
                // turnOff(removeThisMac:) may have started afresh meanwhile: that wins.
                if !self.mineLoaded {
                    switch saved {
                    case .found(let file):
                        self.mine = file.repairingDates(own: true)
                        self.mineLoaded = true
                        self.restoreLostBookmarks()
                    case .none, .damaged: self.mine = SyncFile(); self.mineLoaded = true   // a damaged file is kept aside
                    // There but couldn't be opened: never started afresh over it (every change this Mac hadn't sent
                    // yet would lose to the other Macs' older copies). Tried again next round.
                    case .unreadable: break
                    }
                }
                self.mineLoad = nil
            }
            mineLoad = task
        }
        await task.value
    }

    /// The bookmarks file was damaged: what this Mac last synced goes back in, with any added since. Adding one before
    /// the first round made the list count as yours again, with every bookmark but that one taken as deleted, and Sync
    /// deleted them from all your Macs.
    private func restoreLostBookmarks() {
        guard bookmarksLost, isOn else { return }
        bookmarksLost = false
        let store = BookmarkStore.shared
        guard syncs(.bookmarks), store.canTakeFromSync, let records = mine.bookmarks else { return }
        let added = store.items.filter { mark in records[BookmarkStore.key(mark.url)].map { $0.deleted == true } ?? true }
        store.replaceFromSync(SyncEngine.bookmarks(from: mine, current: store.items) + added)
    }

    func turnOn() async {
        // Already on: Settings › Sync's Turn On clicked twice set up its watchers again and queued a
        // second round straight after the first.
        guard !isOn else { return }
        UserDefaults.standard.set(true, forKey: Key.on)
        objectWillChange.send()
        localChanged = true
        watch()
        await sync()
    }

    /// Everything stays on this Mac; its file stays in iCloud Drive unless removed.
    func turnOff(removeThisMac: Bool) {
        UserDefaults.standard.set(false, forKey: Key.on)
        generation += 1
        soonAt = .distantFuture
        timer?.invalidate(); timer = nil
        observers.removeAll()
        soon?.cancel()
        if removeThisMac {
            mine = SyncFile()
            mineLoaded = true   // a read still under way mustn't bring the old records back
            lastWritten = nil
            removeThisMacsFiles()
            // A round already writing (off the main thread) would put both files back as it finishes: they go
            // again once it has.
            if running { removeAfterRound = true }
        }
        status = .off
        devices = []
        waits = 0
        waitingForMacs = false
        unreadable = [:]
    }

    private var removeAfterRound = false

    /// This Mac's file in iCloud Drive and its own records here.
    private func removeThisMacsFiles() {
        // iCloud Drive away from the main thread: it can take a while to answer.
        if let folder = Self.folder {
            let file = folder.appendingPathComponent(deviceID + ".json")
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: file) }
        }
        try? FileManager.default.removeItem(at: mineFile)
    }

    /// The pairing code from one of your Macs that already syncs. False if it's not right.
    func pair(with typed: String) async -> Bool {
        // iCloud Drive turned off meanwhile: said so, rather than "That code doesn't match".
        guard let folder = Self.folder else { status = .needsICloud; return false }
        // Off the main thread: the pairing file is in iCloud Drive, which can take a while to open.
        guard await Task.detached(operation: { SyncLock.pair(with: typed, in: folder) }).value else { return false }
        unreadable = [:]   // a new key may open them
        // This Mac's file is written again under the new key: unchanged, it stayed sealed with the old one, and your other
        // Macs couldn't open it.
        lastWritten = nil
        localChanged = true
        // A round already under way found no key yet: it stops, rather than saying "needs code" again as it finished
        // (the pairing field came back just after Pair had worked).
        generation += 1
        await sync()
        return true
    }

    /// Set Up New Sync, instead of pairing: starts afresh with a new code; your other Macs
    /// then need the new one.
    func startOver() async {
        // iCloud Drive turned off meanwhile: said so (Set Up New Sync did nothing at all).
        guard let folder = Self.folder else { status = .needsICloud; return }
        await Task.detached { SyncLock.startOver(in: folder) }.value
        // A round already under way holds the old key: it stops, and this Mac's file is written
        // again under the new one (unchanged, it was left sealed with the old key your Macs no longer had).
        generation += 1
        lastWritten = nil
        others = [:]
        unreadable = [:]
        macsInCloud = []
        waits = 0
        localChanged = true
        await sync()
    }

    /// What removing a Mac asks, in Settings and the Sync panel alike.
    static func removeTitle(_ device: Device) -> String { "Remove “\(device.name)” from Sync?" }
    static let removeMessage = "Its open tabs will no longer appear on your other Macs. Bookmarks and history it shared stay. If Ufolio syncs on that Mac again, it comes back."

    func forget(_ device: Device) {
        guard !device.isThisMac, let folder = Self.folder else { return }
        let file = folder.appendingPathComponent(device.id + ".json")
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: file) }
        others[device.id] = nil
        unreadable[device.id] = nil
        devices.removeAll { $0.id == device.id }
    }

    /// Syncs soon after changes here, every 45 seconds while you use Ufolio (5 minutes otherwise),
    /// and when you come back to it.
    private func watch() {
        observers.removeAll()
        BookmarkStore.shared.itemsChanged.sink { [weak self] _ in self?.changedHere(after: 3) }.store(in: &observers)
        // History alone is sent every 5 minutes at most: each send rewrites this Mac's whole file
        // in iCloud Drive (it used to be about every 45 seconds while browsing).
        HistoryStore.shared.entriesChanged.sink { [weak self] _ in self?.historyChangedHere() }.store(in: &observers)
        settingsSeen = settingsNow()
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .seconds(4), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let now = self.settingsNow()
                if now != self.settingsSeen { self.settingsSeen = now; self.changedHere(after: 0.5) }
            }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.syncSoon(after: 1) }.store(in: &observers)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // (abs, here and for history below: with the clock put back, nothing was due until it caught up.)
                if NSApp.isActive || abs(Date().timeIntervalSince(self.lastSynced ?? .distantPast)) > 300 { self.syncSoon(after: 0) }
            }
        }
        timer?.tolerance = 10
    }

    private func settingsNow() -> [String] {
        SyncEngine.settings.map { SyncFile.Setting.encode(UserDefaults.standard.object(forKey: $0))?.text ?? "" }
    }

    private func changedHere(after seconds: Double) {
        guard isOn, !applying else { return }
        localChanged = true
        syncSoon(after: seconds)
    }

    private func historyChangedHere() {
        guard isOn, !applying else { return }
        if historyChangedAt == nil { historyChangedAt = Date() }
        syncSoon(after: Self.historyWait)
    }
    private static let historyWait: TimeInterval = 300

    /// A sooner sync replaces a later one; a later one never delays a sooner one.
    func syncSoon(after seconds: Double) {
        guard isOn else { return }
        let when = Date().addingTimeInterval(seconds)
        if soon != nil, soonAt <= when { return }
        soon?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.soon = nil
                self?.soonAt = .distantFuture
            }
            Task { @MainActor in await self?.sync() }
        }
        soon = work
        soonAt = when
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Sync Now: waits for a round already under way, then runs one of its own.
    func syncNow() async {
        let start = Date()
        while running, Date().timeIntervalSince(start) < 30 { try? await Task.sleep(nanoseconds: 100_000_000) }
        await sync()
    }

    // MARK: A round

    func sync() async {
        guard isOn else { return }
        guard Live.isOn("sync") else { status = .paused; return }   // PushQuick can pause Sync if it misbehaves
        guard let folder = Self.folder else { status = .needsICloud; return }
        // Every date in the records would look to be in the future and be thrown out, and all of history went with them.
        guard !HistoryStore.clockIsLost else {
            status = .failed("This Mac’s date is wrong, so Sync is waiting. Set it in System Settings › General › Date & Time.")
            return
        }
        if running { again = true; return }
        running = true
        let round = generation
        if status != .upToDate && status != .needsCode { status = .syncing }
        defer {
            running = false
            if removeAfterRound { removeAfterRound = false; removeThisMacsFiles() }
            if again { again = false; syncSoon(after: 1) }
        }
        await loadMine()
        guard round == generation, isOn else { return }   // turned off meanwhile
        guard mineLoaded else {
            status = .failed("This Mac’s Sync records couldn’t be opened. Ufolio will try again in a minute.")
            syncSoon(after: 60)
            return
        }
        restoreLostBookmarks()   // records read while Sync was off
        // History removals and restorations read from this Mac: they stay saved here until this
        // round has written them, so a round that stops part-way (or a quit) never loses them.
        var taken: (removals: [String: Date], restorations: [String: Date]) = ([:], [:])
        func take() -> Here {
            let here = takeHere()
            if let history = here.history {
                taken.removals.merge(history.removals) { max($0, $1) }
                taken.restorations.merge(history.restorations) { max($0, $1) }
            }
            return here
        }
        do {
            let me = deviceID
            // One read before and unreadable since is known by its newer date, or it was read and unsealed every round.
            let known = others.mapValues(\.date).merging(unreadable) { _, failed in failed }
            // iCloud Drive is only touched off the main thread: the folder, the pairing file, then
            // the other Macs' files. (SyncLock's wait before a first pairing is only kept here, and
            // rounds never overlap, so it's never read and written at once.)
            typealias Found = (lock: SyncLock.State, macs: [Date], read: (changed: [String: (date: Date, file: SyncFile)], present: Set<String>, failed: [String: Date])?)
            let found = try await Task.detached(priority: .utility) { () throws -> Found in
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let lock = SyncLock.state(in: folder)
                switch lock {
                case .ready(let key): return (lock, [], try Self.readOthers(in: folder, except: me, known: known, key: key))
                case .needsCode: return (lock, SyncLock.macs(in: folder, except: me), nil)
                case .waiting, .waitingForMacs: return (lock, [], nil)
                }
            }.value
            guard round == generation, isOn else { return }   // turned off or started over meanwhile
            var forMacs = false
            if case .waitingForMacs = found.lock { forMacs = true }
            if waitingForMacs != forMacs { waitingForMacs = forMacs }
            switch found.lock {
            case .ready: break
            case .needsCode:
                waits = 0
                // Written only when changed: a round runs every 45 seconds while Ufolio waits for the code, and each
                // write redrew Settings › Sync, pairing field and all.
                if macsInCloud != found.macs { macsInCloud = found.macs }
                if status != .needsCode { status = .needsCode }
                return
            case .waiting, .waitingForMacs:
                // iCloud hasn't brought the pairing down yet: tried again, less and less often, and said so after
                // a minute or so, rather than every 5 seconds forever while the panel still said "Up to date".
                waits += 1
                if waits >= 5 {
                    status = .failed(forMacs ? "Waiting for your other Macs. Open Ufolio on one that already syncs."
                                             : "Waiting for iCloud Drive to bring Sync’s files to this Mac.")
                } else if status == .needsCode {
                    status = .syncing   // the pairing it asked a code for has gone: no code typed now could match
                }
                syncSoon(after: min(5 * pow(2, Double(waits - 1)), 300))
                return
            }
            waits = 0
            guard case .ready(let key) = found.lock, let read = found.read else { return }
            for (id, entry) in read.changed { others[id] = entry; unreadable[id] = nil }
            unreadable = unreadable.filter { read.present.contains($0.key) }.merging(read.failed) { _, new in new }
            for id in others.keys where !read.present.contains(id) { others[id] = nil }
            let tabsNow = syncs(.tabs) ? openTabs() : nil
            let fresh = Date().timeIntervalSince(mine.updated ?? .distantPast) < 86_400
            // Nothing changed anywhere: no merging (going through all of history every 45 seconds stutters).
            let historyDue = historyChangedAt.map { abs(Date().timeIntervalSince($0)) >= Self.historyWait - 1 } ?? false   // a second early: timers drift
            if !localChanged, !historyDue, read.changed.isEmpty, lastWritten != nil, tabsNow == mine.tabs, fresh {
                finishRound()
                return
            }
            localChanged = false
            historyChangedAt = nil   // this round merges history as it is now
            // Going through bookmarks and all of history happens off the main thread, so
            // browsing never stutters while Sync works.
            let others = others.values.map(\.file), kinds = kinds
            // Joining if any other Mac is there, read yet or not (iCloud may still be bringing its file down):
            // otherwise a Mac that just paired sends its starter bookmarks to every Mac.
            let joining = !others.isEmpty || !read.present.isEmpty
            let settingsBefore = syncs(.settings) ? settingsNow() : nil
            var here = take()
            let merged = await Task.detached(priority: .utility) { [mine] in
                // Changes made here while the clock ran ahead, once it's put right: left ahead, your other Macs took none of them.
                var file = mine.repairingDates(own: true)
                Self.collect(here, into: &file, joining: joining)
                let ownMarks = file   // this Mac's bookmarks before the other Macs' join them
                SyncEngine.merge(others, into: &file, kinds: kinds)
                var wanted = here.history != nil && file.history != nil ? SyncEngine.history(from: file, now: Date()) : nil
                // Compared here, off the main thread: already what's here means nothing to put in place.
                if let current = here.history?.entries, wanted == current { wanted = nil }
                // Bookmarks too: thousands of them worked out on the main thread held the window up at every round.
                let marks = here.bookmarks.map { SyncEngine.bookmarks(from: file, current: $0) }
                return (file: file, history: wanted, marks: marks, ownMarks: ownMarks)
            }.value
            guard round == generation, isOn else { return }
            mine = merged.file
            let put = applyHere(history: merged.history, ifStill: here.history?.version, bookmarks: merged.marks, bookmarksStill: here.bookmarks, settingsStill: settingsBefore)
            // Settings not put in place (switched off as this round ran): the other Macs' values aren't here, so
            // this Mac's old ones would count as changes to them once settings sync again.
            if !put.settings { mine.settings = merged.ownMarks.settings }
            let sent = here.history?.removals ?? [:]
            here = take()   // what was just put in place counts as this Mac's own now
            // Removals the merge has seen aren't taken again: a page another Mac visited since came back in it, and
            // was removed a second time, there too, if history couldn't be put in place this round.
            if let removals = here.history?.removals { here.history?.removals = removals.filter { sent[$0.key] != $0.value } }
            // Bookmarks not put in place (you changed them meanwhile, their file can't be opened, or they were switched
            // off): the other Macs' new ones aren't here, so keeping them in this Mac's records would mark them
            // deleted. The next round merges and puts them in place again.
            if !put.bookmarks {
                mine.bookmarks = merged.ownMarks.bookmarks
                mine.bookmarkOrder = merged.ownMarks.bookmarkOrder
                mine.bookmarkOrderModified = merged.ownMarks.bookmarkOrderModified
                here.bookmarks = nil
            }
            // Kept only if this round still counts: set before the check, a round in flight put back the
            // records "Turn Off and Remove This Mac" had just cleared.
            let collected = await Task.detached(priority: .utility) { [mine] in
                var file = mine
                Self.collect(here, into: &file, joining: false)
                return file
            }.value
            guard round == generation, isOn else { return }
            mine = collected
            try await writeMine(to: folder, key: key, round: round)
            HistoryStore.shared.forgetSent(removals: taken.removals, restorations: taken.restorations)
            guard round == generation, isOn else { return }
            finishRound()
        } catch {
            guard round == generation else { return }
            // Looked at again next round, written in full: the changes taken this round may not
            // have reached iCloud, and with nothing marked changed the next round read "Up to
            // date" and sent them nowhere.
            localChanged = true
            lastWritten = nil
            status = .failed(Live.text("sync.failed", "Ufolio couldn’t reach iCloud Drive. It’ll try again shortly."))
        }
    }

    private func finishRound() {
        let now = Date()
        lastSynced = now
        // Written down every 10 minutes at most: each settings write wakes every window, the
        // blocker and Sync itself, and a round runs every 45 seconds while you browse.
        let saved = UserDefaults.standard.object(forKey: Key.last) as? Date ?? .distantPast
        if now.timeIntervalSince(saved) > 600 || now < saved { UserDefaults.standard.set(now, forKey: Key.last) }
        refreshDevices()
        status = .upToDate
    }

    var statusText: String {
        switch status {
        case .off: "Off"
        case .needsICloud: Live.text("sync.needsICloud", "Turn on iCloud Drive in System Settings to sync.")
        case .needsCode: "Enter the pairing code from one of your other Macs."
        case .syncing: "Syncing…"
        case .upToDate: lastSynced.map { "Up to date · \($0.formatted(.relative(presentation: .named)))" } ?? "Up to date"
        case .paused: "Sync is paused for a moment while Ufolio fixes a problem."
        case .failed(let message): message
        }
    }

    /// The other Macs' files (only those changed since last read), away from the main thread. Throws if the folder can't
    /// be listed: taken for "no other Macs", they all dropped off the list, and a Mac just paired sent them its
    /// starter bookmarks.
    nonisolated private static func readOthers(in folder: URL, except me: String, known: [String: Date], key: SymmetricKey) throws
        -> (changed: [String: (date: Date, file: SyncFile)], present: Set<String>, failed: [String: Date]) {
        let manager = FileManager.default
        let names = try manager.contentsOfDirectory(atPath: folder.path)
        var changed: [String: (date: Date, file: SyncFile)] = [:]
        var present: Set<String> = []
        var failed: [String: Date] = [:]
        for name in names {
            // Not downloaded yet (".<name>.icloud"): ask for it; still one of your Macs meanwhile.
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                let realName = String(name.dropFirst().dropLast(".icloud".count))
                try? manager.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(realName))
                let id = String(realName.dropLast(5))
                if id != me, UUID(uuidString: id) != nil { present.insert(id) }
                continue
            }
            guard name.hasSuffix(".json"), !name.contains(" ") else { continue }   // "x 2.json": a conflict copy
            let id = String(name.dropLast(5))
            guard id != me, UUID(uuidString: id) != nil else { continue }
            present.insert(id)
            let url = folder.appendingPathComponent(name)
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if known[id] == date { continue }
            // Too big to be a Mac's file: never read in (the size was only looked at once all of it was in memory).
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size >= 60_000_000 { failed[id] = date; continue }
            guard let raw = try? Data(contentsOf: url) else { continue }   // not readable yet: tried again next round
            guard raw.count < 60_000_000, let data = SyncLock.open(raw, with: key),
                  let file = try? SyncEngine.decoder.decode(SyncFile.self, from: data) else { failed[id] = date; continue }
            var trusted = file.repairingDates()
            // Opened from the start page. Only as many, and titles only as long, as a Mac sends (see openTabs): another's
            // list was drawn in full, however long.
            trusted.tabs = trusted.tabs.map { tabs -> [SyncFile.Tab] in
                tabs.filter { SyncEngine.isWeb($0.url) }.prefix(80).map { tab -> SyncFile.Tab in
                    var tab = tab
                    tab.title = String(tab.title.prefix(200))
                    tab.orbit = tab.orbit.map { String($0.prefix(100)) }   // drawn beside it, as long as it came
                    return tab
                }
            }
            trusted.name = String(trusted.name.prefix(100))
            changed[id] = (date, trusted)
        }
        return (changed, present, failed)
    }

    private func writeMine(to folder: URL, key: SymmetricKey, round: Int) async throws {
        mine.device = deviceID
        mine.name = deviceName
        mine.laptop = Self.isLaptop
        mine.app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        mine.tabs = syncs(.tabs) ? openTabs() : nil
        let target = folder.appendingPathComponent(deviceID + ".json"), state = mineFile
        let unchanged = lastWritten
        let fresh = Date().timeIntervalSince(mine.updated ?? .distantPast) < 86_400
        // What you've switched off leaves iCloud Drive; this Mac keeps its own records.
        var shared = mine
        if !syncs(.bookmarks) { shared.bookmarks = nil; shared.bookmarkOrder = nil; shared.bookmarkOrderModified = nil }
        if !syncs(.history) { shared.history = nil; shared.historyCleared = nil }
        if !syncs(.settings) { shared.settings = nil }
        let file = shared, full = mine, now = Date()
        let result: (comparable: Data, wrote: Bool) = try await Task.detached(priority: .utility) {
            var check = file
            check.updated = nil
            let comparable = try SyncEngine.encoder.encode(check)
            var before = unchanged
            // Read whole only when there's nothing to compare with; otherwise just its first bytes, to see it's sealed
            // (the whole file, megabytes with history, was read back before every write).
            let existing: Data?
            if before == nil { existing = try? Data(contentsOf: target) } else {
                existing = (try? FileHandle(forReadingFrom: target)).flatMap { (handle: FileHandle) -> Data? in
                    defer { try? handle.close() }
                    return try? handle.read(upToCount: SyncLock.magic.count)
                }
            }
            if before == nil, let existing, let data = SyncLock.open(existing, with: key),
               var there = try? SyncEngine.decoder.decode(SyncFile.self, from: data) {
                there.updated = nil
                before = try? SyncEngine.encoder.encode(there)
            }
            let sealedThere = existing.map(SyncLock.isSealed) ?? false
            if fresh, comparable == before, sealedThere { return (comparable, false) }   // iCloud uploads every write
            var stamped = file
            stamped.updated = now
            // This Mac's own records first, and the round fails if they can't be written (a full disk): the removals in
            // them were then forgotten as sent, and after a restart pages you'd deleted came back into History.
            var kept = full
            kept.updated = now
            try SyncEngine.encoder.encode(kept).write(to: state, options: .atomic)
            try SyncLock.seal(try SyncEngine.encoder.encode(stamped), with: key).write(to: target, options: .atomic)
            return (comparable, true)
        }.value
        // Started over, paired or turned off meanwhile: what was written is sealed with the old key, and noted as
        // written, it was never replaced under the new one.
        guard round == generation else { return }
        lastWritten = result.comparable
        if result.wrote { mine.updated = now }
    }

    // MARK: Here ↔ records

    /// This Mac's bookmarks and history as they are now (to collect away from the main thread).
    private struct Here: Sendable {
        struct History: Sendable {
            var entries: [String: HistoryEntry]
            var removals: [String: Date]
            var restorations: [String: Date]
            var clearedAt: Date?
            /// HistoryStore's change count when taken, to tell cheaply whether it changed since.
            var version: Int
        }
        var bookmarks: [Bookmark]?
        var history: History?
    }

    /// Takes what's here to collect. Settings are few, so they're collected at once, on the main thread.
    private func takeHere() -> Here {
        if syncs(.settings) {
            // Copied out only when a setting has never been sent (the first round, or one new in this version).
            let unsent = SyncEngine.settings.contains { mine.settings?[$0] == nil && UserDefaults.standard.object(forKey: $0) != nil }
            let chosen = unsent
                ? Set(UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?.keys.map { $0 } ?? []) : []
            SyncEngine.collectSettings(.standard, chosen: chosen, into: &mine, now: Date())
        }
        let store = HistoryStore.shared
        // Bookmarks that couldn't be read are left out, as history not yet loaded is: their empty
        // list would delete every bookmark on your other Macs.
        let marks = BookmarkStore.shared
        return Here(bookmarks: syncs(.bookmarks) && marks.isUsable ? marks.items : nil,
                    history: syncs(.history) && store.isLoaded
                        ? .init(entries: store.entries, removals: store.removals, restorations: store.restorations, clearedAt: store.clearedAt,
                              version: store.changeCount)
                        : nil)
    }

    nonisolated private static func collect(_ here: Here, into file: inout SyncFile, joining: Bool) {
        let now = Date()
        if let bookmarks = here.bookmarks { SyncEngine.collectBookmarks(bookmarks, into: &file, now: now, joining: joining) }
        if let history = here.history {
            SyncEngine.collectHistory(history.entries, removals: history.removals, restorations: history.restorations,
                                      clearedAt: history.clearedAt, into: &file, now: now)
        }
    }

    /// Puts what Sync worked out in place. History and bookmarks are replaced only if they haven't
    /// changed while Sync was working (a page you visited or a bookmark you added meanwhile is
    /// never lost: the next round has it). Says whether bookmarks and settings were put in place.
    private func applyHere(history wanted: [String: HistoryEntry]?, ifStill before: Int?,
                           bookmarks wantedMarks: [Bookmark]?, bookmarksStill marksBefore: [Bookmark]?, settingsStill settingsBefore: [String]?) -> (bookmarks: Bool, settings: Bool) {
        applying = true
        defer { DispatchQueue.main.async { self.applying = false } }
        var marksPut = false, settingsPut = false
        if syncs(.bookmarks), mine.bookmarks != nil, BookmarkStore.shared.canTakeFromSync {
            let store = BookmarkStore.shared
            // None taken though they're usable: bookmarks were switched on as this round ran, and the records, from when
            // they were last synced, would replace every bookmark made since.
            if marksBefore.map({ store.items != $0 }) ?? store.isUsable {
                localChanged = true   // changed meanwhile: next round
            } else {
                let wanted = wantedMarks ?? SyncEngine.bookmarks(from: mine, current: store.items)   // (none taken: a damaged file)
                if wanted != store.items { store.replaceFromSync(wanted) }
                marksPut = true
            }
        }
        if syncs(.history), let wanted, HistoryStore.shared.isLoaded {
            let store = HistoryStore.shared
            // A change count, not all of history compared on the main thread. `wanted` is already
            // nil when it matched what was taken (worked out with the merge).
            if let before, store.changeCount != before { localChanged = true }   // changed meanwhile: next round
            else { store.replaceFromSync(wanted) }
        }
        // Not when they were switched on as this round ran (none taken): the records are from when they last synced.
        if syncs(.settings), let settingsBefore {
            settingsPut = true
            var changes = SyncEngine.settingsToApply(from: mine, defaults: .standard)
            // One you changed while Sync was working stays as you set it (it flipped back): the next round sends it.
            for (key, (before, now)) in zip(SyncEngine.settings, zip(settingsBefore, settingsNow())) where before != now {
                changes[key] = nil
                localChanged = true
            }
            for (key, value) in changes { UserDefaults.standard.set(value, forKey: key) }
            if changes[Prefs.historyRetention] != nil { ProfileSpace.pruneHistories() }
            settingsSeen = settingsNow()   // put in place by Sync: not a change to send back
        }
        return (marksPut, settingsPut)
    }

    /// What's open in this Mac's windows, for your other Macs to show.
    private func openTabs() -> [SyncFile.Tab] {
        var seen = Set<String>()
        var tabs: [SyncFile.Tab] = []
        for window in AppDelegate.shared?.allWindows ?? [] where window.isPersonalWindow {   // Sync is Personal's
            for tab in window.tabs.tabs {
                // Never a name and password from the address (https://user:secret@host/) on your other Macs.
                guard let address = tab.url, let url = HistoryStore.key(address).map({ _ in Self.withoutCredentials(address) }),
                      seen.insert(url.absoluteString).inserted else { continue }
                let orbit = window.orbitStore.inUse ? window.orbitStore.orbit(tab.orbit)?.name : nil
                tabs.append(.init(title: String((tab.title.isEmpty ? url.host ?? "" : tab.title).prefix(200)), url: url, orbit: orbit))
                if tabs.count == 80 { return tabs }
            }
        }
        return tabs
    }

    private static func withoutCredentials(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.user != nil || c.password != nil else { return url }
        c.user = nil; c.password = nil
        return c.url ?? url
    }

    private func refreshDevices() {
        var list = others.map { id, entry in
            Device(id: id, name: entry.file.name.isEmpty ? "Mac" : entry.file.name, laptop: entry.file.laptop,
                   seen: entry.file.updated ?? entry.date, tabs: entry.file.tabs ?? [], isThisMac: false)
        }
        .sorted { $0.seen > $1.seen }
        list.insert(Device(id: deviceID, name: deviceName, laptop: Self.isLaptop, seen: lastSynced ?? Date(), tabs: [], isThisMac: true), at: 0)
        if list != devices { devices = list }
    }
}
