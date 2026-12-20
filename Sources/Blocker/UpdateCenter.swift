import AppKit

/// The Update Center: everything Force Field downloads to keep up, on one schedule, in the background. Each source is
/// checked as often as it changes (uBlock Origin's scriptlets and Quick fixes several times a day, the filter lists
/// daily), a failed check is tried again within half an hour, and a Mac that slept catches up a minute after it wakes.
/// Settings › Force Field › Updates shows each one's last check, and Check Now. (Each part kept a 4-hourly or weekly
/// timer of its own before, and nothing showed whether any of them worked.)
@MainActor
final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()

    /// `skipped`: switched off, so nothing was checked (and no check is recorded: Settings said "Checked" for lists
    /// that were never looked at).
    enum Outcome { case changed, same, failed(String), skipped }

    struct Source: Identifiable {
        let id: String
        let name: String
        let detail: String
        let symbol: String
        /// How often it's checked.
        let every: TimeInterval
        let run: @MainActor () async -> Outcome
    }

    struct Record: Codable, Equatable {
        var checked: Date?
        var changed: Date?
        var problem: String?
    }

    @Published private(set) var records: [String: Record] = [:]
    @Published private(set) var running: Set<String> = []

    private static let recordsKey = "updateCenter.records"
    private var timer: Timer?
    private var wakeWatch: NSObjectProtocol?

    let sources: [Source] = [
        Source(id: "ublock-scriptlets", name: "uBlock Origin scriptlets",
               detail: "The code that defuses YouTube’s and other sites’ newest ad tricks from inside the page",
               symbol: "curlybraces", every: 4 * 3_600) {
            guard UBlockOrigin.isOn else { return .skipped }
            // Each on its own: a scriptlet download that failed left Unbreak's exceptions unchecked too.
            var changed = false, problem: String?
            do { changed = try await UBlockOrigin.shared.updateScriptlets() } catch { problem = error.localizedDescription }
            do { if try await UBlockOrigin.shared.updateUnbreak() { changed = true } } catch { problem = problem ?? error.localizedDescription }
            if let problem { return .failed(problem) }
            return changed ? .changed : .same
        },
        Source(id: "filter-lists", name: "Filter lists",
               detail: "uBlock Origin’s, HaGeZi’s and yours: daily, and uBlock’s Quick fixes every 3 hours",
               symbol: "list.bullet.rectangle", every: 3_600) {
            guard Prefs.bool(Prefs.autoUpdateLists) else { return .skipped }
            UBlockOrigin.shared.keepListsInPlace(reconfiguring: false)
            ContentBlocker.shared.updateStaleLists()
            return .same
        },
        Source(id: "forcefield-pack", name: "Force Field rules pack",
               detail: "Ufolio’s own extra rules and remote switches, signed by Ufolio",
               symbol: "shield.lefthalf.filled", every: 2 * 3_600) {
            // A check that didn't get through says so (it said "Checked" with the Mac offline).
            await withCheckedContinuation { done in
                RemoteRules.shared.checkForUpdate { done.resume(returning: $0 ? .changed : RemoteRules.shared.lastProblem.map(Outcome.failed) ?? .same) }
            }
        },
        Source(id: "youtube", name: "YouTube scripts",
               detail: "Ufolio’s own YouTube shield and ad skipper, signed by Ufolio",
               symbol: "play.rectangle", every: 2 * 3_600) {
            guard Prefs.bool(Prefs.adBlockEnabled) else { return .skipped }   // the scripts don't check then
            let shield = await withCheckedContinuation { done in YouTubeAds.shield.checkForUpdate { done.resume(returning: $0) } }
            let skipper = await withCheckedContinuation { done in YouTubeAds.shared.checkForUpdate { done.resume(returning: $0) } }
            if shield || skipper { return .changed }
            if let problem = YouTubeAds.shield.lastProblem ?? YouTubeAds.shared.lastProblem { return .failed(problem) }
            return .same
        },
        Source(id: "pushquick", name: "PushQuick",
               detail: "Wording and switches for Ufolio’s notices, signed by Ufolio",
               symbol: "bolt.horizontal", every: 4 * 3_600) {
            // Like the rules pack: a check that didn't get through says so rather than "Checked".
            await withCheckedContinuation { done in
                LivePack.shared.checkForUpdate { done.resume(returning: $0 ? .changed : LivePack.shared.lastProblem.map(Outcome.failed) ?? .same) }
            }
        },
    ]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.recordsKey),
           let saved = try? JSONDecoder().decode([String: Record].self, from: data) { records = saved }
    }

    /// From launch: a first round 90 seconds in (once the windows are up), then a look every 10 minutes for what's due.
    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in MainActor.assumeIsolated { self?.checkDue() } }
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkDue() } }
        timer?.tolerance = 120
        wakeWatch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // A minute for the network to come back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { MainActor.assumeIsolated { self?.checkDue() } }
        }
    }

    /// Settings' Check Now: every source, whatever its schedule.
    func checkNow() {
        // The lists too, however lately they were fetched (it said "Checked", and none had been).
        if Prefs.bool(Prefs.autoUpdateLists) { BlockListSummary.refreshable(ContentBlocker.shared.lists).forEach(ContentBlocker.shared.update) }
        for source in sources { run(source) }
    }

    func checkDue() {
        for source in sources where isDue(source) { run(source) }
    }

    private func isDue(_ source: Source) -> Bool {
        guard !running.contains(source.id) else { return false }
        guard let record = records[source.id], let checked = record.checked else { return true }
        // A check that failed (no network, GitHub busy) is tried again within half an hour, not at its next turn.
        let wait = record.problem == nil ? source.every : min(source.every, 1_800)
        // A check dated ahead of now (the Mac's clock put back) is due at once: it waited until the clock caught up.
        let since = Date().timeIntervalSince(checked)
        return since >= wait || since < 0
    }

    private func run(_ source: Source) {
        guard !running.contains(source.id) else { return }
        running.insert(source.id)
        Task { @MainActor in
            let outcome = await source.run()
            if case .skipped = outcome { running.remove(source.id); return }
            var record = records[source.id] ?? Record()
            record.checked = Date()
            switch outcome {
            case .changed: record.changed = Date(); record.problem = nil
            case .same: record.problem = nil
            case .failed(let problem): record.problem = problem
            case .skipped: break
            }
            records[source.id] = record
            running.remove(source.id)
            if let data = try? JSONEncoder().encode(records) { UserDefaults.standard.set(data, forKey: Self.recordsKey) }
        }
    }
}
