import AppKit
import Combine

/// When a downloaded update installs (UpdatePolicy decides): an important one at once, any other
/// 7 days after the first was ready (or when you choose, with automatic installs off). Installing
/// by itself, it says so in every window and restarts Ufolio 10 seconds later, your tabs coming
/// back as they were. Quitting installs a ready update too, as before.
@MainActor
final class AutoInstall {
    static let shared = AutoInstall()
    private static let firstReadyKey = "updates.firstReadyAt"
    /// The version that was running when the clock started: a different one now means it updated.
    private static let firstReadyFromKey = "updates.firstReadyFrom"

    private var watch: AnyCancellable?
    private var deadline: Timer?
    private var installing = false
    /// The restart at the end of the 10-second countdown, until it happens.
    private var countdown: DispatchWorkItem?

    /// The countdown is called off: "Install updates automatically" was switched off during it (Ufolio
    /// still restarted 10 seconds later), or the update it was for went away.
    private func stopCountdown() {
        guard let countdown else { return }
        countdown.cancel()
        self.countdown = nil
        installing = false
        NoticeBoard.shared.installingIn = nil
    }

    /// Before the notice board is first read: a clock (or a mute) left from the version before
    /// is let go.
    func start() {
        let defaults = UserDefaults.standard
        if let from = defaults.string(forKey: Self.firstReadyFromKey), from != Updater.shared.currentVersion {
            for key in [Self.firstReadyKey, Self.firstReadyFromKey, NoticeBoard.mutedKey] { defaults.removeObject(forKey: key) }
        }
        watch = Updater.shared.$state.combineLatest(UpdateGate.shared.$state)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.review() }
    }

    /// Looks again (the update's state, the minimum version, or the setting changed, or a deadline came).
    func review() {
        deadline?.invalidate()
        deadline = nil
        let board = NoticeBoard.shared
        let defaults = UserDefaults.standard
        guard case .ready(let version) = Updater.shared.state else {
            // Looked at for every step of a download (each percent): only what's changed is written, as each settings
            // write wakes every window, Force Field and Sync, a hundred times a download.
            if board.installsOn != nil { board.installsOn = nil }
            stopCountdown()
            // Nothing waiting any more (let go, or cleared from the temporary folder): the 7-day clock
            // stops too. It kept running, and the next update installed 10 seconds after it downloaded.
            if !Updater.shared.hasPendingUpdate, defaults.object(forKey: Self.firstReadyKey) != nil || defaults.object(forKey: Self.firstReadyFromKey) != nil {
                defaults.removeObject(forKey: Self.firstReadyKey)
                defaults.removeObject(forKey: Self.firstReadyFromKey)
            }
            return
        }
        // A start still to come (the Mac's clock was ahead then, and has been put right) starts again from now: the
        // update waited until that day and seven more.
        let stored = (defaults.object(forKey: Self.firstReadyKey) as? Date).flatMap { $0 <= Date() ? $0 : nil }
        let first = UpdatePolicy.firstReady(stored: stored, now: Date())
        if stored == nil {
            defaults.set(first, forKey: Self.firstReadyKey)
            defaults.set(Updater.shared.currentVersion, forKey: Self.firstReadyFromKey)
        }
        var decision = UpdatePolicy.decide(now: Date(), firstReady: first, installsByItself: Prefs.bool(Prefs.autoInstallUpdates),
                                           mandatory: UpdateGate.shared.state != .ok)
        // With Shred on Quit, restarting by itself shredded every tab and sign-in mid-work, without your having quit:
        // it installs when you quit instead (unless it must, to keep Ufolio usable).
        if Prefs.bool(Prefs.autoShredOnQuit), UpdateGate.shared.state == .ok { decision = .whenYouChoose }
        // It couldn't be put in place last time: restarting by itself would go round and round. Yours to try again.
        if version == Updater.shared.installFailed { decision = .whenYouChoose }
        switch decision {
        case .installNow:
            // Not in the middle of a download: restarting by itself stopped it with no question (it's asked when
            // you quit). Looked at again in a minute.
            if DownloadCenter.shared.items.contains(where: { $0.state == .running }) {
                let timer = Timer(fire: Date().addingTimeInterval(60), interval: 0, repeats: false) { _ in MainActor.assumeIsolated { AutoInstall.shared.review() } }
                timer.tolerance = 10   // the Mac can fold it into another wake-up, as the deadline's
                RunLoop.main.add(timer, forMode: .common)
                deadline = timer
                return
            }
            installSoon()
        case .wait(let until):
            stopCountdown()
            if board.installsOn != until { board.installsOn = until }   // a write redraws every window's notice
            let timer = Timer(fire: until, interval: 0, repeats: false) { _ in MainActor.assumeIsolated { AutoInstall.shared.review() } }
            timer.tolerance = 60
            RunLoop.main.add(timer, forMode: .common)
            deadline = timer
        case .whenYouChoose:
            stopCountdown()
            if board.installsOn != nil { board.installsOn = nil }
        }
    }

    /// Says so in every window, then restarts into it.
    private func installSoon() {
        guard !installing else { return }
        installing = true
        NoticeBoard.shared.installingIn = 10
        let restart = DispatchWorkItem { [weak self] in
            self?.countdown = nil
            // A download started during the countdown: restarting stopped it. Put off, looked at again in a minute.
            if DownloadCenter.shared.items.contains(where: { $0.state == .running }) {
                self?.installing = false
                NoticeBoard.shared.installingIn = nil
                self?.review()
                return
            }
            Updater.shared.restartToUpdate()
            // Not restarting after all (the update had gone and is fetched again): let go, or the notice stayed at
            // "Restarting in 1…" and the fresh download was refused for being mid-install.
            if !Updater.shared.hasPendingUpdate {
                self?.installing = false
                NoticeBoard.shared.installingIn = nil
            }
        }
        countdown = restart
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: restart)
        // The notice counts down (it said "Restarting in 10 seconds" until it restarted).
        for left in 1...9 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(10 - left)) { [weak self] in
                guard let self, self.countdown === restart, NoticeBoard.shared.installingIn != nil else { return }
                NoticeBoard.shared.installingIn = left
            }
        }
        // Still open well after that: the quit was cancelled, or the update had gone from the
        // temporary folder and is being fetched again. Let go, so it can install once it's ready
        // again (the state changing looks again; looking now would restart again and again).
        // Only this countdown's: one called off and started again within 25 seconds had its notice cleared
        // part-way through by the first one's, and a second countdown could start beside it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, self.countdown == nil || self.countdown === restart else { return }
            self.installing = false
            NoticeBoard.shared.installingIn = nil
        }
    }
}
