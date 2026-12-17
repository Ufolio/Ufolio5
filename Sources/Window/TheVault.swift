import AppKit
import SwiftUI

/// The Vault: where everything you keep safe lives (passwords, cards, bank accounts, addresses,
/// PINs, notes, anything), opened only with your 4-digit code and your password. This is its
/// state, shared by its window and AutoFill; the storage and encryption are Vault and VaultCrypto.
///
/// Unlocked, it stays open while you're using your Mac, and locks itself after 15 minutes away,
/// when the Mac sleeps or its screen locks, and when Ufolio quits (its key is only ever in memory).
@MainActor @Observable
final class TheVault {
    static let shared = TheVault()

    enum State: Equatable { case notSetUp, locked, open }

    private(set) var state: State
    /// Working out the key from your codes (a second or so): the door turns its wheel meanwhile.
    private(set) var busy = false
    /// What went wrong with the last try, in words for the door.
    var problem: String?
    /// Bumped whenever what's inside changes, so the window reads it again.
    private(set) var revision = 0
    /// Wrong guesses since the last right one, and when the next try is allowed.
    private(set) var wrongGuesses: Int
    private(set) var waitUntil: Date?

    /// A recovery key just made, shown on the door until you say you've kept it (the door stays
    /// shut till then). Never stored.
    var shownRecoveryKey: String?

    /// What to do once you've unlocked (AutoFill asked for it): each runs once, then is forgotten.
    private var afterUnlock: [@MainActor () -> Void] = []

    private init() {
        state = Vault.isSetUp ? .locked : .notSetUp
        wrongGuesses = UserDefaults.standard.integer(forKey: Self.guessesKey)
        let until = UserDefaults.standard.double(forKey: Self.waitKey)
        waitUntil = until > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: until) : nil
        watchForAway()
    }

    var isOpen: Bool { state == .open }

    // MARK: Setting up

    /// Sets The Vault up and moves in everything saved so far. Gives back the recovery key, to
    /// show once.
    func setUp(pin: String, password: String, done: @escaping @MainActor (String?) -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task.detached(priority: .userInitiated) {
            let result: Result<String, Error> = Result { try Vault.setUp(pin: pin, password: password) }
            await MainActor.run {
                self.busy = false
                switch result {
                case .success(let recovery):
                    self.shownRecoveryKey = recovery
                    self.state = .open
                    self.revision += 1
                    self.startAwayTimer()
                    done(recovery)
                case .failure(let error):
                    self.problem = switch error as? Vault.SetUpProblem {
                    case .unreadable?: "Your saved passwords can’t be read just now, so nothing was moved. Try again in a moment."
                    case .alreadySetUp?: "The Vault is already set up."
                    case .weakCodes?: "Your code needs 4 digits, and your password everything on the list."
                    default: "The Vault couldn’t be set up. Nothing was changed."
                    }
                    self.state = Vault.isSetUp ? .locked : .notSetUp
                    done(nil)
                }
            }
        }
    }

    // MARK: Unlocking

    /// How long until another try is allowed (nil: now).
    var secondsToWait: Int? {
        guard let waitUntil else { return nil }
        let left = Int(ceil(waitUntil.timeIntervalSinceNow))
        return left > 0 ? left : nil
    }

    /// Tries your codes. Wrong ones make the next try wait, longer each time from the fifth.
    func unlock(pin: String, password: String, done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard !busy, state == .locked else { return }
        if let wait = secondsToWait {
            problem = "Too many wrong tries. Try again in \(Self.describe(wait))."
            done(false)
            return
        }
        busy = true
        problem = nil
        Task.detached(priority: .userInitiated) {
            let ok = Vault.unlock(pin: pin, password: password)
            await MainActor.run {
                self.busy = false
                if ok { self.opened() } else { self.wrong() }
                done(ok)
            }
        }
    }

    /// Opens with the recovery key, and gives The Vault new codes.
    func recover(recoveryKey: String, pin: String, password: String, done: @escaping @MainActor (Bool) -> Void) {
        guard !busy else { return }
        if let wait = secondsToWait {
            problem = "Too many wrong tries. Try again in \(Self.describe(wait))."
            done(false)
            return
        }
        busy = true
        problem = nil
        Task.detached(priority: .userInitiated) {
            let ok = Vault.recover(recoveryKey: recoveryKey, pin: pin, password: password)
            await MainActor.run {
                self.busy = false
                if ok { self.opened() } else {
                    self.wrong()
                    if self.secondsToWait == nil { self.problem = "That recovery key isn’t right. Check it and try again." }
                }
                done(ok)
            }
        }
    }

    private func opened() {
        state = .open
        startAwayTimer()
        problem = nil
        wrongGuesses = 0
        waitUntil = nil
        UserDefaults.standard.removeObject(forKey: Self.guessesKey)
        UserDefaults.standard.removeObject(forKey: Self.waitKey)
        revision += 1
        let waiting = afterUnlock
        afterUnlock = []
        waiting.forEach { $0() }
    }

    private func wrong() {
        wrongGuesses += 1
        UserDefaults.standard.set(wrongGuesses, forKey: Self.guessesKey)
        // Five tries straight away; then a minute, five, fifteen, and an hour for each after that.
        let waits: [Int: TimeInterval] = [5: 60, 6: 300, 7: 900]
        let wait = wrongGuesses < 5 ? 0 : (waits[wrongGuesses] ?? 3600)
        if wait > 0 {
            waitUntil = Date().addingTimeInterval(wait)
            UserDefaults.standard.set(waitUntil!.timeIntervalSince1970, forKey: Self.waitKey)
            problem = "That’s not right. Try again in \(Self.describe(Int(wait)))."
        } else {
            problem = wrongGuesses == 4 ? "That’s not right. One more try before you’ll have to wait." : "That code or password isn’t right."
        }
    }

    static func describe(_ seconds: Int) -> String {
        if seconds < 60 { return seconds == 1 ? "1 second" : "\(seconds) seconds" }
        let minutes = (seconds + 59) / 60
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    private static let guessesKey = "theVault.wrongGuesses"
    private static let waitKey = "theVault.waitUntil"

    // MARK: Locking

    func lock() {
        guard state == .open else { return }
        Vault.lockNow()
        UserAuth.lock()
        VaultClipboard.clearIfOurs()
        stopAwayTimer()
        state = .locked
        revision += 1
        afterUnlock = []
    }

    /// What AutoFill was waiting to do is dropped (the window was closed without unlocking).
    func forgetWaiting() { if state != .open { afterUnlock = [] } }

    /// Something inside changed: the window reads it again.
    func changed() { revision += 1 }

    /// Runs `action` now if The Vault is open, or once you've unlocked it (opening its window to
    /// ask). Used by AutoFill: picking a saved password while it's locked asks, then fills.
    func whenOpen(reason: String? = nil, _ action: @escaping @MainActor () -> Void) {
        switch state {
        case .open:
            action()
        case .locked:
            afterUnlock.append(action)
            VaultWindow.show(closingWhenUnlocked: true)
        case .notSetUp:
            VaultWindow.show()
        }
    }

    /// The Vault is erased for good (forgotten codes and no recovery key): it can be set up again, empty.
    func eraseEverything() {
        Vault.eraseEverything()
        UserDefaults.standard.removeObject(forKey: Self.guessesKey)
        UserDefaults.standard.removeObject(forKey: Self.waitKey)
        wrongGuesses = 0
        waitUntil = nil
        problem = nil
        afterUnlock = []
        shownRecoveryKey = nil
        stopAwayTimer()
        state = .notSetUp
        revision += 1
    }

    /// Reset Ufolio or tests may change the files underneath: the state follows them.
    func refreshState() {
        if !Vault.isSetUp { state = .notSetUp } else if Vault.isLocked { state = .locked }
        if state != .open { stopAwayTimer() }
        revision += 1
    }

    // MARK: Away for 15 minutes, asleep, or locked

    static let awayLimit: TimeInterval = 15 * 60

    private var awayTimer: Timer?

    private func watchForAway() {
        let lockNow: @Sendable (Notification) -> Void = { _ in Task { @MainActor in TheVault.shared.lock() } }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: lockNow)
        ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: lockNow)
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: lockNow)
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"),
                                                            object: nil, queue: .main, using: lockNow)
    }

    /// Checked every 30 s, only while it's open (it ran all the time, locked or not, waking the Mac for nothing):
    /// 15 minutes with no keyboard, mouse or trackpad at all (in any app) locks it.
    private func startAwayTimer() {
        guard awayTimer == nil else { return }
        awayTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in TheVault.shared.checkAway() }
        }
        awayTimer?.tolerance = 10
    }

    private func stopAwayTimer() {
        awayTimer?.invalidate()
        awayTimer = nil
    }

    private func checkAway() {
        guard state == .open else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if idle >= Self.awayLimit { lock() }
    }
}
