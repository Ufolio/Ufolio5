import AppKit
@preconcurrency import LocalAuthentication
import Security
import SwiftUI

/// The Vault: where everything you keep safe lives (passwords, cards, bank accounts, addresses,
/// PINs, notes, anything), opened only with your 4-digit code and your password. This is its
/// state, shared by its window and AutoFill; the storage and encryption are Vault and VaultCrypto.
///
/// Unlocked, it stays open while you're using your Mac, and locks itself after 15 minutes away,
/// when the Mac sleeps or its screen locks, and when Ufolio quits (its key is only ever in memory).
/// Or, if you chose (Settings › Passwords › Keep The Vault unlocked), for a set time from unlocking: see VaultUnlockPeriod.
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
    /// A recovery key made from inside The Vault, kept until you've said you've kept it: held by the window, it went
    /// with it when The Vault locked, and the old key had already stopped working. Never stored.
    var madeRecoveryKey: String?
    /// The new recovery key shown, put in use only when you say you've kept it.
    var pendingRecovery: Vault.PendingRecovery?

    /// Done pressed twice put it in use twice: the second was refused, and said your old key still worked when it no longer did.
    private var finishingKey = false
    /// You've kept the new recovery key: it's put in use now (the old one stops working). False if it couldn't be.
    func finishRecoveryKey() async -> Bool {
        guard !finishingKey else { return true }   // the first press answers
        finishingKey = true
        defer { finishingKey = false; madeRecoveryKey = nil; pendingRecovery = nil; revision += 1 }
        guard let pending = pendingRecovery else { return true }
        guard state == .open else { return false }
        return await Task.detached { Vault.commit(pending) }.value
    }

    /// What to do once you've unlocked (AutoFill asked for it): each runs once, then is forgotten.
    /// What's waiting for The Vault to open, and what to do if it doesn't (a passkey must answer its page either way).
    private struct Waiting {
        let go: @MainActor () -> Void
        let cancel: @MainActor () -> Void
        /// It saves something: open only to fill can't, so it goes on to the codes.
        var saves = false
        /// "Unlock to Fill…" on this site: the box's suggestions come back up, and one of them may be picked.
        var offersFor: String? = nil
    }
    private var afterUnlock: [Waiting] = []
    /// A Touch ID or Mac-password prompt already up for filling: further fills wait on it rather than showing a second.
    private var quickWaiting: [Waiting]?

    /// Everything waiting is told it won't happen.
    private func cancelWaiting() {
        let waiting = afterUnlock
        afterUnlock = []
        waiting.forEach { $0.cancel() }
    }

    private init() {
        state = Vault.isSetUp ? .locked : .notSetUp
        // The larger of the two places they're kept: a setting deleted (defaults delete) no longer starts the count again.
        let kept = VaultTries.read()
        wrongGuesses = max(UserDefaults.standard.integer(forKey: Self.guessesKey), kept.guesses)
        let until = max(UserDefaults.standard.double(forKey: Self.waitKey), kept.until)
        waitUntil = until > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: until) : nil
        watchForAway()
        AutofillWork.run({ Vault.purgeErasedCopies() }) { _ in }   // erased more than a week ago: gone for good now
    }

    /// Every erased Vault still kept aside (a week), newest first, with when it was erased: all of them, as one erased
    /// after setting up a throwaway Vault hid yours.
    var erasedCopies: [(url: URL, on: Date)] {
        _ = revision
        guard state == .notSetUp else { return [] }
        return Vault.erasedCopies().map { ($0, ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? nil) ?? .distantPast) }
    }

    /// Puts an erased Vault back, as it was (its own codes open it), with the wrong tries it had.
    func restoreErased(_ copy: URL) {
        guard state == .notSetUp else { return }
        UserAuth.confirm("restore the erased Vault", for: .erase) { ok in
            MainActor.assumeIsolated {
                guard ok else { return }
                self.problem = nil
                let tries = Vault.keptTries(copy)
                // (Passwords saved since no longer stop it, so they aren't blamed: you might have deleted them to try again.)
                guard Vault.restoreErased(copy) else { self.problem = "The erased Vault couldn’t be put back."; return }
                let now = VaultTries.read()
                let guesses = max(now.guesses, tries.guesses), until = max(now.until, tries.until)
                VaultTries.write(guesses: guesses, until: until)
                UserDefaults.standard.set(guesses, forKey: Self.guessesKey)
                UserDefaults.standard.set(until, forKey: Self.waitKey)
                self.wrongGuesses = guesses
                self.waitUntil = until > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: until) : nil
                self.state = .locked
                self.revision += 1
            }
        }
    }

    var isOpen: Bool { state == .open }

    // MARK: Setting up

    /// Sets The Vault up and moves in everything saved so far. Gives back the recovery key, to
    /// show once.
    func setUp(pin: String, password: String, done: @escaping @MainActor (String?) -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        let before = locks
        Task.detached(priority: .userInitiated) {
            let result: Result<String, Error> = Result { try Vault.setUp(pin: pin, password: password) }
            await MainActor.run {
                self.busy = false
                switch result {
                case .success(let recovery):
                    self.shownRecoveryKey = recovery
                    // The Mac slept or its screen locked meanwhile: locked, as unlocking is (the key shows once you're in).
                    if self.locks != before {
                        Vault.lockNow()
                        self.state = .locked
                        self.revision += 1
                        done(recovery)
                        return
                    }
                    self.state = .open
                    self.unlockedAt = Date()
                    self.revision += 1
                    self.startAwayTimer()
                    done(recovery)
                case .failure(let error):
                    self.problem = switch error as? Vault.SetUpProblem {
                    case .unreadable?: "Your saved passwords can’t be read just now, so nothing was moved. Try again in a moment."
                    case .alreadySetUp?: "The Vault is already set up."
                    case .weakCodes?: "Your code needs 4 digits, and your password needs everything on the list."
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
        let left = ceil(waitUntil.timeIntervalSinceNow)
        // No wait is ever longer than an hour: one further off was set by a clock that has since gone back (a Mac
        // set a year ahead, then put right), and it kept The Vault shut, recovery key and all, until that day came.
        // (Made a whole number only then: a damaged setting's huge one, or none at all, crashed Ufolio at the door.)
        return left > 0 && left <= 3600 ? Int(left) : nil
    }

    /// Tries your codes. Wrong ones make the next try wait, longer each time from the fifth.
    func unlock(pin: String, password: String, done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard !busy, state == .locked else { return }
        settleWait()
        if let wait = secondsToWait {
            problem = "Too many wrong tries. Try again in \(Self.describe(wait))."
            done(false)
            return
        }
        busy = true
        problem = nil
        let before = locks
        let closes = windowClosings
        Task.detached(priority: .userInitiated) {
            let ok = Vault.unlock(pin: pin, password: password)
            let unreadable = !ok && Vault.readLock() == nil
            await MainActor.run {
                self.busy = false
                // The Mac slept or its screen locked while the codes were checked: it stays locked (it opened behind the
                // lock screen, and stayed open).
                if ok, self.locks != before { Vault.lockNow(); done(false); return }
                // Its window was closed while they were checked: that was "never mind", so it stays shut.
                if ok, self.windowClosings != closes { Vault.lockNow(); done(false); return }
                if ok { self.opened() } else if unreadable { self.problem = Self.lockUnreadable } else { self.wrong() }
                done(ok)
            }
        }
    }

    /// Opens with the recovery key, and gives The Vault new codes.
    func recover(recoveryKey: String, pin: String, password: String, done: @escaping @MainActor (Bool) -> Void) {
        guard !busy else { return }
        // As unlock: a wait set by a clock since put back becomes an hour, rather than no wait at all for recovery keys.
        settleWait()
        if let wait = secondsToWait {
            problem = "Too many wrong tries. Try again in \(Self.describe(wait))."
            done(false)
            return
        }
        busy = true
        problem = nil
        let before = locks, closes = windowClosings
        Task.detached(priority: .userInitiated) {
            let ok = Vault.recover(recoveryKey: recoveryKey, pin: pin, password: password)
            let unreadable = !ok && Vault.readLock() == nil
            let rightKey = !ok && Vault.isRecoveryKey(recoveryKey)
            await MainActor.run {
                self.busy = false
                // Asleep or the screen locked while it was worked out: it stays locked, as unlock does. (The new codes are
                // saved, so it's done.)
                if ok, self.locks != before || self.windowClosings != closes {
                    Vault.lockNow()
                    // The recovery key was right and the new codes are in use: the wrong tries before it no longer
                    // count (they made the new codes wait, as if guessed).
                    self.forgetWrongTries()
                    done(true)
                    return
                }
                if ok { self.opened() } else if unreadable { self.problem = Self.lockUnreadable } else if rightKey {
                    // The key was right and the new codes couldn't be saved: called wrong, it was made to wait, and the only
                    // way left seemed to be erasing everything.
                    self.problem = "Your recovery key is right, but the new codes couldn’t be saved, so nothing was changed. Check your Mac has free space, then try again."
                } else {
                    self.wrong()
                    if self.secondsToWait == nil { self.problem = "That recovery key isn’t right. Check it and try again." }
                }
                done(ok)
            }
        }
    }

    /// A wait set further off than any wait ever is (the clock was put back) becomes an hour from now, rather than none:
    /// putting the clock back a little skipped the wait altogether.
    private func settleWait() {
        guard let waitUntil, waitUntil.timeIntervalSinceNow > 3600 else { return }
        self.waitUntil = Date().addingTimeInterval(3600)
        UserDefaults.standard.set(self.waitUntil!.timeIntervalSince1970, forKey: Self.waitKey)
        VaultTries.write(guesses: wrongGuesses, until: self.waitUntil?.timeIntervalSince1970 ?? 0)
    }

    /// Codes checked inside The Vault (making a recovery key, changing codes) count as tries too: they were a way to
    /// guess without ever waiting. The message to show, or nil if it can be tried now.
    func codesTried(right: Bool) -> String? {
        if right { return nil }
        // As at the door: with the lock's file unreadable no code can be checked, so none is called wrong.
        if Vault.readLock() == nil { return Self.lockUnreadable }
        let shown = problem
        wrong()
        defer { problem = shown }
        return problem
    }
    /// Why codes can't be tried just now inside The Vault (nil: they can).
    var waitBeforeTrying: String? {
        settleWait()
        return secondsToWait.map { "Too many wrong tries. Try again in \(Self.describe($0))." }
    }

    /// The lock's file damaged or not readable: right codes were called wrong, and then made to wait.
    private static let lockUnreadable = "The Vault’s lock file can’t be read, so no code can be checked. Nothing has been changed. If it goes on, restore the TheVault files in Ufolio’s folder from a backup."

    private func opened() {
        fillCredit = 0
        state = .open
        unlockedAt = Date()
        startAwayTimer()
        problem = nil
        forgetWrongTries()
        AutofillWork.run({ Vault.sealContextsEverywhere() }) { _ in }   // once: older files sealed again with what they are
        revision += 1
        let waiting = afterUnlock
        afterUnlock = []
        waiting.forEach { $0.go() }
        AutofillWork.run({ Vault.tidyDocuments(); Vault.forgetHiddenInKeychain() }) { _ in }
    }

    private func forgetWrongTries() {
        wrongGuesses = 0
        waitUntil = nil
        UserDefaults.standard.removeObject(forKey: Self.guessesKey)
        UserDefaults.standard.removeObject(forKey: Self.waitKey)
        VaultTries.write(guesses: 0, until: 0)
    }

    private func wrong() {
        wrongGuesses += 1
        UserDefaults.standard.set(wrongGuesses, forKey: Self.guessesKey)
        defer { VaultTries.write(guesses: wrongGuesses, until: waitUntil?.timeIntervalSince1970 ?? 0) }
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

    /// How many times it has been told to lock (see unlock).
    private var locks = 0
    private static let guessesKey = "theVault.wrongGuesses"
    private static let waitKey = "theVault.waitUntil"

    // MARK: Locking

    /// Locks it. `keepForFilling`: only for being left alone, so AutoFill can reopen it with Touch ID
    /// or the Mac's password; everything else (Lock, sleep, the screen locking) locks it fully.
    func lock(keepForFilling: Bool = false) {
        locks += 1
        fillCredit = 0
        // A new recovery key not yet kept goes (the old one still works); its keys aren't left in memory.
        if pendingRecovery != nil { pendingRecovery = nil; madeRecoveryKey = nil }
        guard state == .open else {
            // A key kept for filling goes too, and so does anything waiting for an unlock (a fill or a password to save
            // ran on the next unlock, the next day, after sleep had locked it).
            if !keepForFilling { Vault.lockNow(); cancelWaiting() }
            return
        }
        Vault.lockNow(keepForFilling: keepForFilling)
        // Sheets AppKit put on its window (printing the recovery key, asking before a delete) stayed up over the locked
        // door, showing what was in it.
        VaultWindow.endSheets()
        VaultWindow.dropIfClosed()
        UserAuth.lock()
        VaultClipboard.clearIfOurs()
        stopAwayTimer()
        state = .locked
        revision += 1
        cancelWaiting()
    }

    /// What AutoFill was waiting to do is dropped (the window was closed without unlocking).
    func forgetWaiting() { if state != .open { cancelWaiting() } }

    /// Something inside changed: the window reads it again.
    func changed() { revision += 1 }

    /// Runs `action` now if The Vault is open, or once you've unlocked it (opening its window to
    /// ask). Used by AutoFill: picking a saved password while it's locked asks, then fills.
    /// `onCancel` runs instead if it isn't opened (the window closed, or it locked again).
    func whenOpen(reason: String? = nil, onCancel: @escaping @MainActor () -> Void = {}, _ action: @escaping @MainActor () -> Void) {
        checkAway()   // its time may be up with the 30-second check not yet come round (held back by App Nap)
        switch state {
        case .open:
            action()
        case .locked:
            afterUnlock.append(Waiting(go: action, cancel: onCancel))
            VaultWindow.show(closingWhenUnlocked: true)
        case .notSetUp:
            VaultWindow.show()
            onCancel()
        }
    }

    /// For AutoFill (and passkeys): opens The Vault the quickest way that's still safe, then runs
    /// `action`. Like Safari, never The Vault's window when the Mac can check it's you instead:
    /// - open already: straight away;
    /// - Touch ID turned on: one touch;
    /// - locked only for being left alone: Touch ID or the Mac's password;
    /// - otherwise (Ufolio just started, Touch ID off and not remembered on this Mac): your codes, once, in The Vault's window.
    /// `onCancel` runs instead when it isn't opened (a prompt cancelled, the window closed): a passkey's page was
    /// left waiting for ever, and every later passkey on that tab was refused.
    /// `host`: the site a fill is for. `saves`: it saves something (a passkey, a receipt). `offersAfter`: it's
    /// "Unlock to Fill…", whose box offers its suggestions again once open.
    func whenOpenForFill(reason: String, host: String? = nil, saves: Bool = false, offersAfter: Bool = false,
                         onCancel: @escaping @MainActor () -> Void = {}, _ action: @escaping @MainActor () -> Void) {
        checkAway()   // a time that's up locks it first, so it's reopened the quick way rather than filled from regardless
        // Just reopened by "Unlock to Fill…" on this site: the one pick from its suggestions, then it shuts. Never for
        // another site or tab's request, a passkey (it would count as checked), or anything that saves.
        if state == .locked, fillCredit > 0, Vault.canRead, !saves, !offersAfter, let host, host == creditHost {
            fillCredit = 0
            action()
            endFillSoon(after: 10)
            return
        }
        guard state == .locked else { whenOpen(reason: reason, onCancel: onCancel, action); return }
        let waiting = Waiting(go: action, cancel: onCancel, saves: saves, offersFor: offersAfter ? host : nil)
        // A prompt is already up (two boxes filled quickly): this waits on it; two prompts at once showed.
        if quickWaiting != nil { quickWaiting?.append(waiting); return }
        // Open only to fill can't save: a save goes to the codes unless Touch ID or remembering opens it fully.
        let quick = Vault.touchIDIsOn || (Vault.canReopenFromMemory && !saves) || Vault.isRememberedOnThisMac
        guard quick else {
            afterUnlock.append(Waiting(go: { [weak self] in action(); self?.offerTouchID() }, cancel: onCancel))
            VaultWindow.show(closingWhenUnlocked: true)
            return
        }
        quickWaiting = [waiting]
        let before = locks
        let fillOnly = FillOnly()
        // How the prompt ended: opened, refused (each waiting one cancels), or on to The Vault's own codes.
        let finish: @MainActor (_ opened: Bool, _ toCodes: Bool) -> Void = { [weak self] opened, toCodes in
            guard let self else { return }
            let waiters = self.quickWaiting ?? []
            self.quickWaiting = nil
            // Locked again (the Mac slept, Lock was chosen) while the prompt was up: it stays shut, as with your codes.
            if opened, self.locks != before {
                Vault.lockNow()
                waiters.forEach { $0.cancel() }
                return
            }
            if opened, fillOnly.value {
                // The key kept since it locked itself fills, and shuts again: it never opens the door (the Mac's
                // password alone opened everything in it, and restarted a set time to stay open). One more pick is
                // allowed (the box's own suggestions, when it was "Unlock to Fill…"), and nothing fills by itself.
                let offer = waiters.lazy.compactMap(\.offersFor).first
                self.fillCredit = offer == nil ? 0 : 1
                self.creditHost = offer
                for waiter in waiters {
                    if waiter.saves { self.whenOpen(reason: reason, onCancel: waiter.cancel, waiter.go) } else { waiter.go() }
                }
                // Time for a passkey box to be answered, or the pick from the suggestions.
                self.endFillSoon(after: 30)
            } else if opened {
                if self.state != .open { self.opened() }
                waiters.forEach { $0.go() }
            } else if toCodes {
                if !VaultWindow.isVisible { self.quickAskedThisShowing = true }
                waiters.forEach { self.whenOpen(reason: reason, onCancel: $0.cancel, $0.go) }
            } else {
                waiters.forEach { $0.cancel() }
            }
        }
        if Vault.touchIDIsOn {
            let context = LAContext()
            context.localizedFallbackTitle = "Use Vault Code"
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { ok, error in
                Task { @MainActor in
                    guard ok else { finish(false, (error as? LAError)?.code == .userFallback); return }
                    let result = await Task.detached { Vault.unlockWithTouchID(context: context) }.value
                    switch result {
                    case .opened: finish(true, false)
                    case .refused: finish(false, false)
                    case .noLongerValid: finish(false, true)   // fingers changed: codes once, then Touch ID can be turned on again
                    case .unavailable: finish(false, true)     // codes this time; Touch ID stays on
                    }
                }
            }
            return
        }
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            Task { @MainActor in
                guard ok else { finish(false, false); return }
                // Remembered on this Mac (your choice, with your codes): that opens it fully, so it's tried first.
                let (fromMemory, remembered) = await Task.detached { () -> (Bool, Bool) in
                    if Vault.isRememberedOnThisMac, Vault.unlockFromThisMac() { return (false, true) }
                    return (saves ? false : Vault.reopenFromMemory(), false)
                }.value
                fillOnly.value = fromMemory && !remembered
                // Saved again after an update, and macOS wouldn't keep it: offered again once you've next typed your codes,
                // rather than gone without a word (it's only ever offered once).
                if remembered, !Vault.isRememberedOnThisMac { UserDefaults.standard.removeObject(forKey: Self.touchIDAskedKey) }
                finish(fromMemory || remembered, !(fromMemory || remembered))
            }
        }
    }

    @MainActor private final class FillOnly { var value = false }

    /// Picks still allowed from a fill-only reopen (see whenOpenForFill).
    private(set) var fillCredit = 0
    /// The site that pick is for.
    private(set) var creditHost: String?
    private var fillGeneration = 0
    /// Shuts a fill-only reopen after `seconds` (time for a passkey box to be answered), unless a newer one came since.
    private func endFillSoon(after seconds: Double) {
        fillGeneration += 1
        let generation = fillGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, generation == self.fillGeneration else { return }
            self.fillCredit = 0
            guard self.state != .open else { return }
            AutofillWork.run({ Vault.endFill() }) { _ in }
        }
    }

    /// The browser window the page you're filling is in. Not the key window: that's The Vault's own just after you
    /// unlock, and a box on it kept it from closing, leaving The Vault open on screen.
    private static var pageWindow: NSWindow? {
        NSApp.orderedWindows.first { $0.isVisible && $0.windowController is BrowserWindowController && $0.attachedSheet == nil }
    }

    /// Set while The Vault's window is up for typing your codes (you chose to, or Touch ID handed over): its door
    /// asks for Touch ID only once a showing, not again straight after you said no or came back from recovery.
    var quickAskedThisShowing = false

    /// Bumped as The Vault's window closes: the door's boxes are emptied (a code or password typed and left there stayed
    /// in memory, and on the door, for as long as Ufolio ran).
    private(set) var windowClosings = 0
    func windowClosed() { windowClosings += 1 }
    /// Bumped as The Vault's window comes up again after being closed: its door stays made in the closed window, so it
    /// may never "appear" again, and the Touch ID it promised to ask for next time (windowWillClose) wasn't asked.
    private(set) var windowOpenings = 0
    func windowOpening() { windowOpenings += 1 }

    /// Offered once, after you've had to type your codes to fill something: Touch ID where the Mac
    /// has it, otherwise remembering The Vault on this Mac (your Mac's password instead of codes).
    private func offerTouchID() {
        guard !Vault.touchIDPossible else { offerTouchIDItself(); return }
        guard !Vault.isRememberedOnThisMac, !UserDefaults.standard.bool(forKey: Self.touchIDAskedKey),
              let window = Self.pageWindow else { return }
        UserDefaults.standard.set(true, forKey: Self.touchIDAskedKey)
        let alert = UfolioAlert()
        alert.symbol = "lock.open.laptopcomputer"
        alert.messageText = "Skip Your Vault Code on This Mac?"
        alert.informativeText = "AutoFill will ask for your Mac’s password instead of The Vault’s code and password, even after Ufolio restarts. The Vault’s key is kept in your login keychain."
        alert.addButton(withTitle: "Use Mac Password")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                // Answered after the codes stopped counting as just typed (two minutes), or once it locked: asked again
                // next time, rather than failing without a word and never offered again.
                if !(await TheVault.shared.setRemembered(true)) { UserDefaults.standard.removeObject(forKey: Self.touchIDAskedKey) }
            }
        }
    }

    /// Keeps The Vault's key in the login keychain (while open), or forgets it. True if it's now as asked.
    func setRemembered(_ on: Bool, pin: String = "", password: String = "") async -> Bool {
        if !on {
            let gone = await Task.detached { () -> Bool in
                Vault.forgetOnThisMac()
                return !Vault.isRememberedOnThisMac   // macOS can refuse to remove it
            }.value
            revision += 1
            return gone
        }
        guard state == .open else { return false }
        let ok = await Task.detached { Vault.rememberOnThisMac(pin: pin, password: password) }.value
        revision += 1
        return ok
    }

    private func offerTouchIDItself() {
        guard !Vault.touchIDIsOn, !UserDefaults.standard.bool(forKey: Self.touchIDAskedKey),
              let window = Self.pageWindow else { return }
        UserDefaults.standard.set(true, forKey: Self.touchIDAskedKey)
        let alert = UfolioAlert()
        alert.symbol = "touchid"
        alert.messageText = "Unlock The Vault with Touch ID?"
        alert.informativeText = "Sign in to sites with one touch instead of your code and password. Your fingerprint never leaves this Mac, and adding a new fingerprint turns this off."
        alert.addButton(withTitle: "Use Touch ID")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in   // codes just typed
                if !(await TheVault.shared.setTouchID(true, pin: "", password: "")) { UserDefaults.standard.removeObject(forKey: Self.touchIDAskedKey) }
            }
        }
    }

    /// Turns Touch ID unlock on (while open) or off. True if it's now as asked.
    func setTouchID(_ on: Bool, pin: String = "", password: String = "") async -> Bool {
        if !on { await Task.detached { Vault.turnOffTouchID() }.value; revision += 1; return true }
        guard state == .open else { return false }
        let ok = await Task.detached { Vault.turnOnTouchID(pin: pin, password: password) }.value
        revision += 1
        return ok
    }

    private static let touchIDAskedKey = "theVault.touchIDOffered"

    /// The door can open without your codes: Touch ID, a key kept since it locked itself, or remembered on this Mac.
    var quickUnlockTitle: String? {
        _ = revision
        guard state == .locked else { return nil }
        if Vault.touchIDIsOn { return "Unlock with Touch ID" }
        // Only when you chose it: the key kept aside for AutoFill fills a password; it doesn't open the door.
        if Vault.isRememberedOnThisMac { return "Unlock with Mac Password" }
        return nil
    }

    /// The door's quick way in (only offered when `quickUnlockTitle` says there is one).
    func quickUnlock() {
        guard quickUnlockTitle != nil else { return }
        // The window closed while Touch ID or the Mac's password was asked: never mind, as with the codes.
        let closes = windowClosings
        whenOpenForFill(reason: "open The Vault") { [weak self] in
            guard let self, self.windowClosings != closes else { return }
            self.lock()
        }
    }

    /// The Vault is erased for good (forgotten codes and no recovery key): it can be set up again, empty.
    func eraseEverything() {
        let tries = VaultTries.read()
        Vault.eraseEverything()
        Vault.keepTries(max(tries.guesses, wrongGuesses), until: max(tries.until, waitUntil?.timeIntervalSince1970 ?? 0))
        Reminders.shared.forgetAll()   // what was said about its trials and receipts, kept outside it
        ReminderAlerts.shared.forgetAll()
        // Erased while open (Reset Ufolio, which then leaves without quitting's clean-up): a password copied from it
        // stayed on the clipboard for good, as locking would have cleared it.
        VaultClipboard.clearIfOurs()
        UserAuth.lock()
        UserDefaults.standard.removeObject(forKey: Self.guessesKey)
        UserDefaults.standard.removeObject(forKey: Self.waitKey)
        VaultTries.write(guesses: 0, until: 0)
        wrongGuesses = 0
        waitUntil = nil
        problem = nil
        cancelWaiting()
        shownRecoveryKey = nil
        madeRecoveryKey = nil
        pendingRecovery = nil
        stopAwayTimer()
        state = .notSetUp
        revision += 1
    }


    // MARK: Away for 15 minutes, asleep, or locked

    static let awayLimit: TimeInterval = 15 * 60

    private var awayTimer: Timer?
    /// When it was last unlocked: a set time to stay open counts from here.
    private var unlockedAt = Date()

    private func watchForAway() {
        // Asleep or the screen locked: The Vault locks fully, as Settings says. (It kept its key aside, and anyone who
        // knew the Mac's password could open everything in it, days later, without your codes.) Touch ID still opens it,
        // if you turned that on. Not when you chose to keep it open for a set time: that's what it's for (Settings warns).
        let lockNow: @Sendable (Notification) -> Void = { _ in
            Task { @MainActor in if VaultUnlockPeriod.current.locksWithMac { TheVault.shared.lock() } }
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: lockNow)
        ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: lockNow)
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: lockNow)
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"),
                                                            object: nil, queue: .main, using: lockNow)
        // Back from sleep, the screen unlocked, or Ufolio brought forward: a set time that ran out meanwhile locks it now.
        // The 30-second check doesn't count time asleep, and App Nap holds it back in the background, so The Vault stayed
        // open (and AutoFill filled from it) for a while after its time was up.
        let checkNow: @Sendable (Notification) -> Void = { _ in Task { @MainActor in TheVault.shared.checkAway() } }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: checkNow)
        ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main, using: checkNow)
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: checkNow)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: checkNow)
    }

    /// Checked every 30 s, only while it's open (it ran all the time, locked or not, waking the Mac for nothing):
    /// 15 minutes with no keyboard, mouse or trackpad at all (in any app) locks it.
    private func startAwayTimer() {
        guard awayTimer == nil else { return }
        lastAwayCheck = ProcessInfo.processInfo.systemUptime
        // In every run-loop mode: in the default one alone it stopped while a menu or an Open panel was up, and The Vault
        // stayed open however long you were away.
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            Task { @MainActor in TheVault.shared.checkAway() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        awayTimer = timer
    }

    private func stopAwayTimer() {
        awayTimer?.invalidate()
        awayTimer = nil
    }

    /// When the away check last ran (time since the Mac started): a gap longer than the away limit means it was held up
    /// (App Nap, a panel), and you may have been away all that while, so it locks whatever the idle time says now.
    private var lastAwayCheck: TimeInterval = 0

    func checkAway() {
        guard state == .open else { return }
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastAwayCheck = now }
        if VaultUnlockPeriod.current.locksWithMac, lastAwayCheck > 0, now - lastAwayCheck > Self.awayLimit {
            lock(keepForFilling: true)
            return
        }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if VaultUnlockPeriod.current.shouldLock(unlockedAt: unlockedAt, now: Date(), idle: idle, awayLimit: Self.awayLimit) {
            lock(keepForFilling: true)
        }
    }
}

/// The wrong-try count and wait, kept in the login keychain as well as Ufolio's settings (which anyone at the Mac could
/// delete with one command to start the count again).
enum VaultTries {
    private static let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: service, kSecAttrAccount as String: "TheVault"]
    /// Each copy of Ufolio its own (a test copy's wrong tries never made the real one wait).
    private static let service = "Ufolio Vault Tries " + (Bundle.main.bundleIdentifier ?? "")

    static func read() -> (guesses: Int, until: Double) {
        guard Vault.usesKeychain else { return (0, 0) }
        // From its comment first, which macOS never asks about: read as the item's secret, tries from before an update had
        // macOS ask for the Mac's password as Ufolio opened (one saved by an older version still can, once).
        var query = base
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return (0, 0) }
        var text = (result as? [String: Any])?[kSecAttrComment as String] as? String ?? ""
        if text.isEmpty {
            query[kSecReturnAttributes as String] = nil
            query[kSecReturnData as String] = true
            result = nil
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return (0, 0) }
            text = String(decoding: data, as: UTF8.self)
        }
        let parts = text.split(separator: " ")
        return (Int(parts.first ?? "") ?? 0, parts.count > 1 ? Double(parts[1]) ?? 0 : 0)
    }

    static func write(guesses: Int, until: Double) {
        guard Vault.usesKeychain else { return }
        SecItemDelete(base as CFDictionary)
        guard guesses > 0 || until > 0 else { return }
        var item = base
        item[kSecAttrLabel as String] = "Ufolio – The Vault’s wrong tries"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrComment as String] = "\(guesses) \(until)"
        item[kSecValueData as String] = Data("\(guesses) \(until)".utf8)   // for an older Ufolio put back
        SecItemAdd(item as CFDictionary, nil)
    }
}
