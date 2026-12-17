import AppKit
@preconcurrency import LocalAuthentication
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

    /// Locks it. `keepForFilling`: only for being left alone, so AutoFill can reopen it with Touch ID
    /// or the Mac's password; everything else (Lock, sleep, the screen locking) locks it fully.
    func lock(keepForFilling: Bool = false) {
        guard state == .open else {
            if !keepForFilling { Vault.lockNow() }   // a key kept for filling goes too
            return
        }
        Vault.lockNow(keepForFilling: keepForFilling)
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

    /// For AutoFill (and passkeys): opens The Vault the quickest way that's still safe, then runs
    /// `action`. Like Safari, never The Vault's window when the Mac can check it's you instead:
    /// - open already: straight away;
    /// - Touch ID turned on: one touch;
    /// - locked only for being left alone: Touch ID or the Mac's password;
    /// - otherwise (just started, or after sleep): your codes, once, in The Vault's window.
    func whenOpenForFill(reason: String, _ action: @escaping @MainActor () -> Void) {
        guard state == .locked else { whenOpen(reason: reason, action); return }
        if Vault.touchIDIsOn {
            let context = LAContext()
            context.localizedFallbackTitle = "Use Vault Code"
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { ok, error in
                Task { @MainActor in
                    let fallBack = (error as? LAError)?.code == .userFallback
                    guard ok else {
                        if fallBack { self.whenOpen(reason: reason, action) }
                        return
                    }
                    let result = await Task.detached { Vault.unlockWithTouchID(context: context) }.value
                    switch result {
                    case .opened: self.opened(); action()
                    case .refused: break
                    case .noLongerValid: self.whenOpen(reason: reason, action)   // fingers changed: codes once, then Touch ID can be turned on again
                    }
                }
            }
            return
        }
        if Vault.canReopenFromMemory || Vault.isRememberedOnThisMac {
            let context = LAContext()
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
                Task { @MainActor in
                    guard ok else { return }
                    let reopened = await Task.detached { Vault.reopenFromMemory() || Vault.unlockFromThisMac() }.value
                    if reopened { self.opened(); action() } else { self.whenOpen(reason: reason, action) }
                }
            }
            return
        }
        afterUnlock.append { [weak self] in
            action()
            self?.offerTouchID()
        }
        VaultWindow.show(closingWhenUnlocked: true)
    }

    /// Offered once, after you've had to type your codes to fill something: Touch ID where the Mac
    /// has it, otherwise remembering The Vault on this Mac (your Mac's password instead of codes).
    private func offerTouchID() {
        guard !Vault.touchIDPossible else { offerTouchIDItself(); return }
        guard !Vault.isRememberedOnThisMac, !UserDefaults.standard.bool(forKey: Self.touchIDAskedKey),
              let window = NSApp.keyWindow else { return }
        UserDefaults.standard.set(true, forKey: Self.touchIDAskedKey)
        let alert = UfolioAlert()
        alert.symbol = "lock.open.laptopcomputer"
        alert.messageText = "Skip Your Vault Code on This Mac?"
        alert.informativeText = "AutoFill will ask for your Mac's password instead of The Vault's code and password, even after Ufolio restarts. The Vault's key is kept in your login keychain."
        alert.addButton(withTitle: "Use Mac Password")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in _ = await TheVault.shared.setRemembered(true) }
        }
    }

    /// Keeps The Vault's key in the login keychain (while open), or forgets it.
    func setRemembered(_ on: Bool) async -> Bool {
        let ok = on ? (state == .open ? await Task.detached { Vault.rememberOnThisMac() }.value : false)
                    : { Vault.forgetOnThisMac(); return true }()
        revision += 1
        return ok
    }

    private func offerTouchIDItself() {
        guard !Vault.touchIDIsOn, !UserDefaults.standard.bool(forKey: Self.touchIDAskedKey),
              let window = NSApp.keyWindow else { return }
        UserDefaults.standard.set(true, forKey: Self.touchIDAskedKey)
        let alert = UfolioAlert()
        alert.symbol = "touchid"
        alert.messageText = "Unlock The Vault with Touch ID?"
        alert.informativeText = "Sign in to sites with one touch instead of your code and password. Your fingerprint never leaves this Mac, and adding a new fingerprint turns this off."
        alert.addButton(withTitle: "Use Touch ID")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in _ = await TheVault.shared.setTouchID(true) }
        }
    }

    /// Turns Touch ID unlock on (while open) or off. True if it's now as asked.
    func setTouchID(_ on: Bool) async -> Bool {
        if !on { await Task.detached { Vault.turnOffTouchID() }.value; revision += 1; return true }
        guard state == .open else { return false }
        let ok = await Task.detached { Vault.turnOnTouchID() }.value
        revision += 1
        return ok
    }

    private static let touchIDAskedKey = "theVault.touchIDOffered"

    /// The door can open without your codes: Touch ID, a key kept since it locked itself, or remembered on this Mac.
    var quickUnlockTitle: String? {
        _ = revision
        guard state == .locked else { return nil }
        if Vault.touchIDIsOn { return "Unlock with Touch ID" }
        if Vault.canReopenFromMemory || Vault.isRememberedOnThisMac { return "Unlock with Mac Password" }
        return nil
    }

    /// The door's quick way in (only offered when `quickUnlockTitle` says there is one).
    func quickUnlock() {
        guard quickUnlockTitle != nil else { return }
        whenOpenForFill(reason: "open The Vault") {}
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
        // Asleep or the screen locked: The Vault locks, but AutoFill may reopen it after the Mac
        // checks it's you (Touch ID or its password), rather than asking for your codes again.
        let lockNow: @Sendable (Notification) -> Void = { _ in Task { @MainActor in TheVault.shared.lock(keepForFilling: true) } }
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
        if idle >= Self.awayLimit { lock(keepForFilling: true) }
    }
}
