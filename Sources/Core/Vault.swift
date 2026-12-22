import Foundation
import os
import CryptoKit
import LocalAuthentication
import Security

/// Ufolio's own store for saved passwords and cards, instead of the macOS keychain (which asks
/// for your Mac password again after every Ufolio update, because Ufolio isn't signed with a
/// paid Apple Developer ID).
///
/// Everything is in one file, encrypted with AES-256-GCM. The key is a separate file that only
/// your Mac user account can read. Like Chrome's and Firefox's own storage, this protects your
/// passwords if someone gets hold of your disk (and FileVault protects both files while your Mac
/// is locked or off), though not from a program already running as you.
///
/// Ufolio2 0.66.1 wrote these files: the same names, in the same folder, in the same format, so
/// an update opens them exactly as before. Change nothing here that would change what's on disk.
enum Vault {
    struct Login: Codable, Hashable {
        var host: String
        var account: String
        var password: String
        var modified: Date
    }
    struct Contents: Codable {
        var logins: [Login] = []
        var cards: [SavedCard] = []
        /// Passwords still in the keychain that you deleted in Ufolio ("host\0account"): not shown again.
        var hiddenKeychain: [String]? = nil
        /// Everything else kept in The Vault: bank accounts, addresses, PINs, notes.
        var items: [VaultItem]? = nil
        /// Two-factor secrets, so The Vault can show and fill the six-digit codes sites ask for.
        var oneTimeCodes: [OneTimeCode]? = nil
        /// Passkeys made by Ufolio: the private keys that sign you in to sites without a password.
        var passkeys: [Passkey]? = nil
        /// What's known about documents kept in The Vault (their contents are sealed in files of their own).
        var documents: [VaultDocument]? = nil
        /// Throwaway email addresses from before they left The Vault; no longer read (kept so older vaults still open).
        var aliases: [EmailAlias]? = nil
        /// When each saved password was last checked against known breaches, and what was found.
        var breachChecks: [BreachCheck.Result]? = nil
        /// What keyed fingerprints ("used lately", breach checks) are made from: kept the same through new keys, which
        /// otherwise made every one of them stale.
        var fingerprintBase: Data? = nil
        /// Settings › Passwords › Keep The Vault unlocked, kept in here too: only someone who can open The Vault can
        /// lengthen it (in Ufolio's settings alone, one command made it stay open all day).
        var unlockPeriod: String? = nil
        /// Every file sealed with what it is (see sealContextsEverywhere): older ones no longer open as another.
        var contextsEverywhere: Bool? = nil
        /// Keys for fingerprints made under an older key, by purpose ("used lately", "breach fingerprints"), so a new
        /// key doesn't make them all stale. (The old key's own bytes were kept here, and whoever had it could still work
        /// them out.)
        var fingerprintKeys: [String: Data]? = nil
    }

    /// The time to stay open kept inside The Vault (nil while locked, or never chosen).
    static var sealedUnlockPeriod: String? { isOpen.withLock { $0 } ? sealedPeriod.withLock { $0 } : nil }
    private static let contentsContext = "contents"
    private static func documentContext(_ name: String) -> String { "document " + name }

    private static let lock = NSLock()
    /// When your codes last opened it (nil once it locks): for the offer just after, which needn't ask for them again.
    nonisolated(unsafe) private static var codesTypedAt: Date?
    private static var cache: Contents? { didSet { if let cache, openKey != nil, !fillOnly { sealedPeriod.withLock { $0 = cache.unlockPeriod } } } }
    /// The time to stay open kept inside The Vault, readable without waiting for `lock` (asked on the main thread as
    /// pages load; behind a save or a new key, the whole browser waited).
    private static let sealedPeriod = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// Set by tests only: the vault's files go in this folder instead, and the keychain is left alone.
    private static var testFolder: URL? { didSet { inTests.withLock { $0 = testFolder != nil } } }
    private static let inTests = OSAllocatedUnfairLock(initialState: false)
    private static var folder: URL { testFolder ?? AppPaths.support }
    private static var keyFile: URL { folder.appendingPathComponent("Vault.key") }
    private static var dataFile: URL { folder.appendingPathComponent("Passwords.vault") }

    // MARK: The Vault (once it's set up)
    //
    // Before The Vault is set up, everything is as it always was: Passwords.vault, opened with
    // Vault.key. Setting it up moves what's there into TheVault.sealed, opened only with your codes
    // (see VaultCrypto), and destroys Vault.key: from then on nothing on disk opens it without them.

    private static var lockFile: URL { folder.appendingPathComponent("TheVault.lock") }
    private static var sealedFile: URL { folder.appendingPathComponent("TheVault.sealed") }
    /// The Vault's key while it's unlocked (in memory only; gone when it locks or Ufolio quits).
    private static var openKey: SymmetricKey? {
        didSet {
            fillOnly = openingFillOnly && openKey != nil
            isOpen.withLock { $0 = openKey != nil && !fillOnly }
            if openKey == nil || fillOnly { sealedPeriod.withLock { $0 = nil } }
            readable.withLock { $0 = openKey != nil }
        }
    }
    /// Open only to read what one fill needs, from the key kept since it locked itself: to everything else (AutoFill
    /// filling by itself, Settings, saving, documents) it's locked. As open, the Mac's password alone let a page fill
    /// every site for ten seconds, and lengthened the time The Vault stays open.
    private static var fillOnly = false
    private static var openingFillOnly = false
    private static let readable = OSAllocatedUnfairLock(initialState: false)
    /// Its contents can be read now (open, or open for one fill).
    static var canRead: Bool { readable.withLock { $0 } }
    /// Whether `openKey` is there, readable without waiting for `lock`: a save holds that lock while it encrypts and
    /// writes the file, and asking "is it locked?" from the main thread (AutoFill, menus, views) stalled behind it.
    private static let isOpen = OSAllocatedUnfairLock(initialState: false)

    /// The Vault has been set up (it has codes).
    /// Looked for on disk once, then remembered until set-up, Erase Everything or a test's folder change it (only those
    /// make or remove the lock): asked by AutoFill, menus and views on every redraw, each a file check on the main thread.
    static var isSetUp: Bool {
        setUpKnown.withLock { known in
            if let known { return known }
            // The sealed contents count too: with only the lock deleted, Ufolio thought The Vault had never been set up,
            // saved new passwords the old way (opened by a key on disk, no codes needed), and setting up again wrote over
            // everything sealed.
            // And once set up, it stays so until erased: with both its files moved away, new passwords went the old way.
            let found = FileManager.default.fileExists(atPath: lockFile.path) || FileManager.default.fileExists(atPath: sealedFile.path)
                || (!inTests.withLock { $0 } && UserDefaults.standard.bool(forKey: setUpMarker))
            known = found
            return found
        }
    }
    private static let setUpKnown = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    private static let setUpMarker = "theVault.wasSetUp"

    /// Set up and not unlocked: nothing in it can be read or changed.
    static var isLocked: Bool { isSetUp && !isOpen.withLock { $0 } }

    /// The lock on disk (nil if it isn't there or can't be read).
    static func readLock() -> VaultCrypto.Lock? {
        guard let data = try? Data(contentsOf: lockFile) else { return nil }
        return try? JSONDecoder().decode(VaultCrypto.Lock.self, from: data)
    }

    enum SetUpProblem: Error { case alreadySetUp, weakCodes, unreadable, couldNotSave, failedCheck }

    /// Sets The Vault up with your codes, moving in everything saved so far, and gives back the
    /// recovery key (shown to you once, never stored). Slow (a second or two): off the main thread.
    static func setUp(pin: String, password: String) throws -> String {
        guard !isSetUp else { throw SetUpProblem.alreadySetUp }
        // The rules are checked here too, not only by the window.
        guard VaultCrypto.isValidPIN(pin), VaultCrypto.passwordNeeds(password).isEmpty else { throw SetUpProblem.weakCodes }
        // What's saved so far, read the old way. A vault that's there but can't be read just now is
        // never left behind: setting up waits until it can be.
        _ = read()
        lock.lock()
        let readable = cache != nil || !FileManager.default.fileExists(atPath: dataFile.path)
        lock.unlock()
        guard readable else { throw SetUpProblem.unreadable }

        let key = SymmetricKey(size: .bits256)
        let recovery = try VaultCrypto.makeRecoveryKey()
        let newLock = try VaultCrypto.makeLock(for: key, pin: pin, password: password, recovery: recovery.bytes)

        lock.lock(); defer { lock.unlock() }
        guard !isSetUp else { throw SetUpProblem.alreadySetUp }
        // Taken again now: a password saved in the second or two the lock took to make would have gone with the old file.
        var existing = loadLocked()
        guard cache != nil || !FileManager.default.fileExists(atPath: dataFile.path) else { throw SetUpProblem.unreadable }
        let sealed: Data, lockData: Data
        do {
            existing.fingerprintBase = try VaultCrypto.random(32)
            // A new Vault stays open only until you step away (a longer time written into the settings beforehand, by
            // anyone at the Mac, was sealed into it); a longer one is chosen once it's open.
            existing.unlockPeriod = nil
            if !inTests.withLock({ $0 }) { UserDefaults.standard.set(VaultUnlockPeriod.away.rawValue, forKey: Prefs.vaultUnlockPeriod) }
            sealed = try VaultCrypto.seal(try JSONEncoder().encode(existing), with: key, context: contentsContext)
            lockData = try JSONEncoder().encode(newLock)
        } catch { throw SetUpProblem.couldNotSave }
        // The contents first, then the lock: until the lock is there, nothing has changed.
        guard writeDurably(sealed, to: sealedFile), writeDurably(lockData, to: lockFile) else {
            try? FileManager.default.removeItem(at: sealedFile)
            try? FileManager.default.removeItem(at: lockFile)
            setUpKnown.withLock { $0 = nil }
            throw SetUpProblem.couldNotSave
        }
        // Read back and opened both ways before anything old goes.
        guard let backLock = (try? Data(contentsOf: lockFile)).flatMap({ try? JSONDecoder().decode(VaultCrypto.Lock.self, from: $0) }),
              let byRecovery = VaultCrypto.open(backLock, recovery: recovery.bytes),
              byRecovery.withUnsafeBytes({ Data($0) }) == key.withUnsafeBytes({ Data($0) }),
              let backSealed = try? Data(contentsOf: sealedFile),
              let plain = try? VaultCrypto.open(backSealed, with: key, context: contentsContext),
              (try? JSONDecoder().decode(Contents.self, from: plain)) != nil else {
            try? FileManager.default.removeItem(at: lockFile)
            try? FileManager.default.removeItem(at: sealedFile)
            setUpKnown.withLock { $0 = nil }
            throw SetUpProblem.failedCheck
        }
        setUpKnown.withLock { $0 = true }
        if !inTests.withLock({ $0 }) { UserDefaults.standard.set(true, forKey: setUpMarker) }
        openKey = key
        cache = existing
        lastHosts = existing.logins.map(\.host)
        // The old key could open the old file: both go for good (overwritten first, not just unlinked).
        destroy(keyFile)
        destroy(dataFile)
        // Passkeys are offered only once The Vault is set up, and that isn't among the settings that set open tabs up
        // again: tabs already open never got the passkey script until they were reopened. (Not in tests.)
        if usesKeychain { DispatchQueue.main.async { ContentBlocker.shared.refresh() } }
        return recovery.text
    }

    /// Opens The Vault with your codes. False: they're not right (or it isn't set up). Slow: off the main thread.
    static func unlock(pin: String, password: String) -> Bool {
        guard let saved = readLock(), let key = VaultCrypto.open(saved, pin: pin, password: password) else { return false }
        lock.lock(); defer { lock.unlock() }
        // The lock changed while the codes were worked out (new codes, a new key): the old codes don't open it now.
        guard readLock() == saved else { return false }
        // A lock from before key checks gets one (only your codes can vouch for the key).
        // And a recovery check from before the salt was in it is made again with it.
        let upgraded = VaultCrypto.withSaltInRecoveryCheck(saved, key: key)
        if VaultCrypto.isKey(key, of: saved) != true || upgraded != nil, var checked = Optional(upgraded ?? saved) {
            checked.keyCheck = VaultCrypto.keyCheck(key)
            if let data = try? JSONEncoder().encode(checked) { _ = writeDurably(data, to: lockFile) }
        }
        openKey = key
        fillKey = nil
        cache = nil
        codesTypedAt = Date()
        return true
    }

    /// Locks The Vault: its key and everything read from it leave memory. `keepForFilling` (15
    /// minutes away, nothing more) keeps the key aside so AutoFill can reopen it after Touch ID or
    /// the Mac's password, without your codes; sleep, the screen locking, quitting and Lock drop it.
    static func lockNow(keepForFilling: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        guard isSetUp else { return }
        codesTypedAt = nil
        lockGeneration += 1
        // Kept aside for an hour at most from when it was first kept (locking again doesn't stretch it): kept for ever,
        // the Mac's password alone reopened The Vault days later.
        if keepForFilling, openKey != nil, !fillOnly, fillKey == nil || !fillKeyLive { fillKeptUntil.withLock { $0 = uptime() + fillKeptFor } }
        fillKey = keepForFilling ? (openKey ?? fillKey) : nil
        // Read now if it hadn't been yet: only the cache was used, so a Vault opened but never read left AutoFill's
        // list empty while locked.
        if !keepForFilling { fillLogins = [] } else if openKey != nil {
            let logins = (cache ?? loadSealedLocked()).logins
            fillLogins = logins.map { SavedLogin(host: $0.host, account: $0.account, modified: $0.modified) }
        }
        openKey = nil
        cache = nil
        lastHosts = []
    }

    // MARK: Opening again to fill, without your codes
    //
    // Two ways, both only ever after the Mac itself has checked it's you (Touch ID, or its password):
    // - the key kept aside in memory when The Vault locked itself for being left alone, and
    // - on Macs with Touch ID, if you turn it on, the key sealed by this Mac's Secure Enclave so
    //   only your fingerprint (on this Mac, with these fingers enrolled) releases it.

    /// The key kept aside when The Vault locked for being left alone (memory only).
    private static var fillKey: SymmetricKey? { didSet { if fillKey == nil { fillKeptUntil.withLock { $0 = nil } } } }
    /// When the key kept aside goes (nil: none kept). Readable without waiting for `lock`.
    private static let fillKeptUntil = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)
    /// Time since the Mac started, asleep included: putting the clock back doesn't stretch it.
    private static func uptime() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
    /// How long the key is kept aside after The Vault locks itself.
    static let fillKeptFor: TimeInterval = 60 * 60
    private static var fillKeyLive: Bool { fillKeptUntil.withLock { ($0 ?? 0) > uptime() } }
    /// The sites and usernames saved, kept with it (never passwords), so AutoFill can list them.
    nonisolated(unsafe) private static var fillLogins: [SavedLogin] = []

    /// Whether The Vault can be reopened for filling without your codes, and how.
    static var canReopenFromMemory: Bool { fillKeyLive }

    /// Your saved sites and usernames while The Vault is locked for being left alone (empty otherwise).
    static func loginsKeptForFilling(for host: String) -> [SavedLogin] {
        lock.lock(); defer { lock.unlock() }
        guard fillKeyLive else { return [] }
        return fillLogins.filter { $0.host == host }
    }

    /// After a fill from the kept key: shut again, the key kept aside as it was (its hour not started again).
    static func endFill() {
        lock.lock(); defer { lock.unlock() }
        guard fillOnly, let open = openKey, let kept = fillKey, VaultCrypto.sameKey(open, kept) else { return }
        openKey = nil
        cache = nil
        lastHosts = []
    }

    /// Reopens with the key kept aside. Only after the Mac has checked it's you.
    static func reopenFromMemory() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let fillKey, fillKeyLive, isLockKey(fillKey) else {
            fillKey = nil
            fillLogins = []
            return false
        }
        openingFillOnly = true
        openKey = fillKey
        openingFillOnly = false
        cache = nil
        return true
    }

    // MARK: Remembered on this Mac (Macs without Touch ID)
    //
    // The Vault's key kept in your login keychain, so your codes aren't asked for every time Ufolio
    // starts; the Mac's password is asked instead (AutoFill checks that before using it). The
    // login keychain is encrypted with your Mac password, opens only while you're logged in, and
    // asks before any other app reads Ufolio's item. Off unless you turn it on.

    /// A test copy (another bundle ID) keeps its own: it shared the real one, and unlocking or setting up The Vault there
    /// replaced or deleted the key of the Ufolio you use.
    private static let rememberService: String = {
        let id = Bundle.main.bundleIdentifier ?? ""
        return id.isEmpty || id == "com.danxharvard.hushbrowser" ? "Ufolio Vault Key" : "Ufolio Vault Key (\(id))"
    }()
    private static let rememberAccount = "TheVault"

    /// Whether the key is in the keychain (asks nothing: only the item's name is looked at).
    /// Asked of the keychain once, then remembered until it's changed here: it was asked on every AutoFill list and
    /// every redraw of The Vault's door and gear menu, each a keychain call on the main thread.
    static var isRememberedOnThisMac: Bool {
        guard usesKeychain else { return false }
        if let known = rememberedKnown.withLock({ $0 }) { return known }
        let found = rememberedSaver() != nil
        rememberedKnown.withLock { $0 = found }
        return found
    }
    private static let rememberedKnown = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    /// Keeps the key in the keychain (while The Vault is open).
    /// Your codes are asked for again: anyone at a Mac left with The Vault open could make the Mac's password open it
    /// for good with one click. Slow: off the main thread.
    /// (Just after you typed them to open it, as AutoFill offers this, they aren't asked again.)
    static func rememberOnThisMac(pin: String, password: String) -> Bool {
        let justTyped = lock.withLock { codesTypedAt.map { (0.0..<120.0).contains(-$0.timeIntervalSinceNow) } ?? false } && pin.isEmpty   // a clock put back doesn't stretch it
        guard usesKeychain, isSetUp, justTyped || codesAreRight(pin: pin, password: password) else { return false }
        guard let key = lock.withLock({ openKey }) else { return false }
        return storeRemembered(key)
    }

    /// One change to the remembered key at a time: turned off, or The Vault erased, just as an unlock was saving it again,
    /// it came back. (Never held while macOS asks for a password, nor while waiting for `lock`.)
    private static let rememberLock = NSLock()
    private static var rememberedItem: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: rememberService, kSecAttrAccount as String: rememberAccount]
    }

    /// `afterUpdate`: only if one saved by another version is still there (forgotten since it was read, it stays gone).
    @discardableResult
    private static func storeRemembered(_ key: SymmetricKey, afterUpdate: Bool = false) -> Bool {
        guard usesKeychain else { return false }
        rememberLock.lock(); defer { rememberLock.unlock() }
        if afterUpdate {
            guard let saver = rememberedSaver(), saver != rememberedBy else { return false }
        }
        SecItemDelete(rememberedItem as CFDictionary)
        var item = rememberedItem
        item[kSecAttrLabel as String] = "Ufolio – The Vault"
        item[kSecAttrComment as String] = rememberedBy
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        // Tried twice: the old one has just been removed, so failing here means your codes next time.
        let added = SecItemAdd(item as CFDictionary, nil) == errSecSuccess || SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        if !added { NSLog("Ufolio: The Vault's key couldn't be kept in the login keychain") }
        // Not added: looked for again, as the one from before may still be there (macOS can refuse to remove it).
        rememberedKnown.withLock { $0 = added ? true : nil }
        return added
    }

    /// The version that saved the key, kept beside it (readable without asking). macOS lets only the very copy that saved
    /// an item read it without asking, and each update is another app to it.
    private static let rememberedBy = "Ufolio \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")"
    /// Which version saved the key that's there ("" if it doesn't say, as before this was kept); nil if there's none.
    private static func rememberedSaver() -> String? {
        var query = rememberedItem
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return (result as? [String: Any])?[kSecAttrComment as String] as? String ?? ""
    }

    static func forgetOnThisMac() {
        guard usesKeychain else { return }
        rememberLock.lock(); defer { rememberLock.unlock() }
        let status = SecItemDelete(rememberedItem as CFDictionary)
        // Refused: it's still there, so it isn't said to be gone.
        rememberedKnown.withLock { $0 = status == errSecSuccess || status == errSecItemNotFound ? false : nil }
    }

    /// Opens with the remembered key. Only after the Mac has checked it's you. Slow (the keychain
    /// may ask once after an update): off the main thread.
    static func unlockFromThisMac() -> Bool {
        guard usesKeychain else { return false }
        var query = rememberedItem
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data, data.count == 32 else { return false }
        let key = SymmetricKey(data: data)
        // Checked against the lock before it's used: a key that isn't its key now (The Vault erased and set up again, or
        // an old key left by a new key cut short) is forgotten, never opened with.
        lock.lock()
        // Forgotten only if the lock says it's another key; a lock with no check yet (from before them) leaves it
        // kept, for after the codes have added one (Beta 21's remembered Macs lost it on the first unlock).
        guard isLockKey(key) else {
            let knownWrong = readLock().flatMap { VaultCrypto.isKey(key, of: $0) } == false
            lock.unlock()
            if knownWrong { forgetOnThisMac() }
            return false
        }
        openKey = key
        cache = nil
        lock.unlock()
        // Saved by the version before an update: macOS asked for the Mac's password itself, straight after Ufolio had, and
        // did at every unlock from then on. Saved again by this version (the key just checked), it asks only the once.
        storeRemembered(key, afterUpdate: true)
        return true
    }

    private static var touchIDFile: URL { folder.appendingPathComponent("TheVault.touchid") }

    /// The key sealed for Touch ID: a Secure Enclave key (which never leaves the chip, and works
    /// only with Touch ID) and The Vault's key sealed with what it agrees with a one-off key.
    struct TouchIDSeal: Codable {
        var enclaveKey: Data
        var ephemeralPublicKey: Data
        var sealedKey: Data
    }

    /// This Mac has a Secure Enclave (Apple silicon, or a T2 chip) and a Touch ID sensor, so Touch ID unlock can be offered.
    /// The Enclave alone isn't enough: a Mac mini or Studio has one and no sensor, so it was offered Touch ID, which
    /// could never be turned on, and never its Mac password instead.
    static var touchIDPossible: Bool { SecureEnclave.isAvailable && (touchIDIsOn || hasTouchIDSensor) }
    /// Asked of the Mac once: the gear menu asks on every redraw. (The sort of sensor is known only after asking.)
    private static let hasTouchIDSensor: Bool = {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID
    }()
    /// Looked for once, then remembered until it's turned on or off here (or erased): the door, its menu and Settings
    /// asked on every redraw, each a file check on the main thread.
    static var touchIDIsOn: Bool {
        touchIDKnown.withLock { known in
            if let known { return known }
            let found = FileManager.default.fileExists(atPath: touchIDFile.path)
            known = found
            return found
        }
    }
    private static let touchIDKnown = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    /// Seals The Vault's key for Touch ID (while it's open). Nothing's asked yet: using it asks.
    /// Needs the codes (or, straight after typing them to fill something, none): Touch ID turned on at a Vault left
    /// open let anyone whose finger was on the Mac (or who added one with its password) in for good.
    static func turnOnTouchID(pin: String, password: String) -> Bool {
        let justTyped = lock.withLock { codesTypedAt.map { (0.0..<120.0).contains(-$0.timeIntervalSinceNow) } ?? false } && pin.isEmpty   // a clock put back doesn't stretch it
        guard isSetUp, justTyped || codesAreRight(pin: pin, password: password) else { return false }
        guard let key = lock.withLock({ openKey }) else { return false }
        return sealForTouchID(key)
    }

    private static func sealForTouchID(_ key: SymmetricKey) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard SecureEnclave.isAvailable else { return false }
        var error: Unmanaged<CFError>?
        // Only with a fingerprint enrolled now: adding a finger later (someone else's) turns it off.
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .biometryCurrentSet], &error),
              let enclave = try? SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access) else { return false }
        let ephemeral = P256.KeyAgreement.PrivateKey()
        guard let shared = try? ephemeral.sharedSecretFromKeyAgreement(with: enclave.publicKey) else { return false }
        let wrapping = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("Ufolio Touch ID".utf8), outputByteCount: 32)
        var raw = key.withUnsafeBytes { Data($0) }
        defer { raw.resetBytes(in: 0..<raw.count) }   // as VaultCrypto.wrap does: not left behind in freed memory
        guard let sealed = try? VaultCrypto.seal(raw, with: wrapping),
              let data = try? JSONEncoder().encode(TouchIDSeal(enclaveKey: enclave.dataRepresentation,
                                                               ephemeralPublicKey: ephemeral.publicKey.rawRepresentation, sealedKey: sealed)) else { return false }
        defer { touchIDKnown.withLock { $0 = nil } }
        return writeDurably(data, to: touchIDFile)
    }

    static func turnOffTouchID() {
        lock.lock(); defer { lock.unlock() }
        destroy(touchIDFile)
        touchIDKnown.withLock { $0 = nil }
    }

    /// `unavailable`: Touch ID can't be used just now (the lid is shut, the sensor busy): your codes this time,
    /// and Touch ID stays on.
    enum TouchIDResult { case opened, refused, noLongerValid, unavailable }

    /// Opens The Vault with Touch ID. `context` has already been through Touch ID (so the reason
    /// shown was Ufolio's); the Secure Enclave checks it again before it agrees to anything.
    static func unlockWithTouchID(context: LAContext) -> TouchIDResult {
        guard let data = try? Data(contentsOf: touchIDFile), let seal = try? JSONDecoder().decode(TouchIDSeal.self, from: data),
              let ephemeral = try? P256.KeyAgreement.PublicKey(rawRepresentation: seal.ephemeralPublicKey) else { return .noLongerValid }
        let enclave: SecureEnclave.P256.KeyAgreement.PrivateKey
        do { enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: seal.enclaveKey, authenticationContext: context) } catch {
            // Only when Touch ID itself is there and the key still won't open (fingers enrolled or removed since) is it
            // turned off: any failure did, so a shut lid or a busy sensor switched Touch ID off for good.
            var why: NSError?
            guard LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &why) else { return .unavailable }
            turnOffTouchID()
            return .noLongerValid
        }
        guard let shared = try? enclave.sharedSecretFromKeyAgreement(with: ephemeral) else { return .refused }
        let wrapping = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("Ufolio Touch ID".utf8), outputByteCount: 32)
        guard var raw = try? VaultCrypto.open(seal.sealedKey, with: wrapping), raw.count == 32 else { return .noLongerValid }
        defer { raw.resetBytes(in: 0..<raw.count) }   // the key's bytes aren't left in freed memory, as VaultCrypto's aren't
        let key = SymmetricKey(data: raw)
        // Checked against the lock before it's used, as the remembered key is: a TheVault.touchid planted beside a sealed
        // file moved away opened an empty Vault with someone else's key; an old key left by a crash opened old copies.
        lock.lock(); defer { lock.unlock() }
        // A lock with no check yet (from before them): the codes this time, which add it; Touch ID stays as it is.
        guard isLockKey(key) else {
            guard readLock().flatMap({ VaultCrypto.isKey(key, of: $0) }) == false else { return .unavailable }
            // Another key's for certain (a new key cut short before Touch ID was turned off): turned off now, as the
            // remembered key is. Left on, every unlock asked for a finger, then the codes, for good.
            destroy(touchIDFile)
            touchIDKnown.withLock { $0 = nil }
            return .noLongerValid
        }
        openKey = key
        cache = nil
        return .opened
    }

    /// Forgotten codes: opened with the recovery key, and given new codes. Slow: off the main thread.
    static func recover(recoveryKey: String, pin: String, password: String) -> Bool {
        guard VaultCrypto.isValidPIN(pin), VaultCrypto.passwordNeeds(password).isEmpty else { return false }
        let started = currentLockGeneration
        guard var bytes = VaultCrypto.parseRecoveryKey(recoveryKey), let saved = readLock(),
              let key = VaultCrypto.open(saved, recovery: bytes) else { return false }
        // A new key, the recovery key the same: whoever had your old codes (and an old copy of the lock) opens nothing.
        let fresh = SymmetricKey(size: .bits256)
        let withPublic = VaultCrypto.withRecoveryPublic(saved, recovery: bytes, key: key)
        bytes.resetBytes(in: 0..<bytes.count)
        // Opened afterwards only if nothing locked it meanwhile (the Mac slept while the work was done).
        guard let newLock = try? VaultCrypto.rekeyed(withPublic, currentKey: key, newKey: fresh, pin: pin, password: password, newRecovery: nil),
              rekey(from: key, lockedAs: saved, to: newLock, newKey: fresh, openAfter: true, unlessLockedSince: started) else { return false }
        turnOffQuickWaysIn()
        return true
    }

    /// Whether this is The Vault's recovery key now: recovery can also fail with the right one (a full disk, a document
    /// that can't be read just now).
    static func isRecoveryKey(_ text: String) -> Bool {
        guard let bytes = VaultCrypto.parseRecoveryKey(text), let saved = readLock() else { return false }
        return VaultCrypto.open(saved, recovery: bytes) != nil
    }

    /// What changing your codes gave: a recovery key to write down if the old one had to go with the old key (a Vault set
    /// up before new keys came in, or one whose lock had been tampered with).
    struct ChangedCodes { let newRecoveryKey: String? }

    /// New codes, given the current ones, and a new key for everything in The Vault: an old copy of the lock (a backup)
    /// and your old codes opened today's Vault, as the key never changed. Slow: off the main thread.
    static func changeCodes(pin: String, password: String, newPIN: String, newPassword: String) -> ChangedCodes? {
        guard VaultCrypto.isValidPIN(newPIN), VaultCrypto.passwordNeeds(newPassword).isEmpty else { return nil }
        guard let read = readLock(), let key = VaultCrypto.open(read, pin: pin, password: password) else { return nil }
        // A recovery check from before the salt was in it counts (made again now): otherwise your written recovery key
        // was replaced by a new one for no reason.
        let saved = VaultCrypto.withSaltInRecoveryCheck(read, key: key) ?? read
        let fresh = SymmetricKey(size: .bits256)
        var recoveryText: String?
        var newLock = try? VaultCrypto.rekeyed(saved, currentKey: key, newKey: fresh, pin: newPIN, password: newPassword, newRecovery: nil)
        if newLock == nil, let recovery = try? VaultCrypto.makeRecoveryKey() {
            newLock = try? VaultCrypto.rekeyed(saved, currentKey: key, newKey: fresh, pin: newPIN, password: newPassword, newRecovery: recovery.bytes)
            recoveryText = recovery.text
        }
        // The key isn't opened again by this: if it locked (the Mac slept) while the codes were worked out, opening it
        // again behind a locked door let AutoFill fill passwords without asking.
        guard let newLock, rekey(from: key, lockedAs: read, to: newLock, newKey: fresh, openAfter: false) else { return nil }   // as on disk
        turnOffQuickWaysIn()
        return ChangedCodes(newRecoveryKey: recoveryText)
    }

    /// Whether these are The Vault's codes now. Slow: off the main thread.
    static func codesAreRight(pin: String, password: String) -> Bool {
        guard let saved = readLock(), let key = VaultCrypto.open(saved, pin: pin, password: password) else { return false }
        lock.lock(); defer { lock.unlock() }
        // The codes of this Vault, open now: not an older lock's.
        guard let open = openKey else { return true }
        return VaultCrypto.sameKey(open, key)
    }

    /// A new recovery key (the old one stops working), while The Vault is unlocked, given your codes: anyone at a Mac
    /// left with it open could make a key of their own, open it with new codes whenever they liked, and yours stopped
    /// working. A new key for everything too, so the old recovery key and an old copy of the lock open nothing.
    /// Slow: off the main thread.
    static func newRecoveryKey(pin: String, password: String) -> String? {
        guard let pending = prepareNewRecoveryKey(pin: pin, password: password), commit(pending) else { return nil }
        return pending.text
    }

    /// A new recovery key worked out but not yet in use: the old one keeps working until you've seen and kept this one
    /// (made and used at once, it was lost if The Vault locked or Ufolio quit before it was shown, and the old one had
    /// already stopped working).
    struct PendingRecovery: @unchecked Sendable {
        let text: String
        fileprivate let saved: VaultCrypto.Lock
        fileprivate let newLock: VaultCrypto.Lock
        fileprivate let oldKey: SymmetricKey
        fileprivate let newKey: SymmetricKey
    }

    static func prepareNewRecoveryKey(pin: String, password: String) -> PendingRecovery? {
        guard isOpen.withLock({ $0 }), let saved = readLock(), let key = VaultCrypto.open(saved, pin: pin, password: password),
              lock.withLock({ openKey.map { VaultCrypto.sameKey($0, key) } ?? false }),
              var recovery = try? VaultCrypto.makeRecoveryKey() else { return nil }
        defer { recovery.bytes.resetBytes(in: 0..<recovery.bytes.count) }
        let fresh = SymmetricKey(size: .bits256)
        guard let newLock = try? VaultCrypto.rekeyed(saved, currentKey: key, newKey: fresh, pin: pin, password: password, newRecovery: recovery.bytes)
        else { return nil }
        return PendingRecovery(text: recovery.text, saved: saved, newLock: newLock, oldKey: key, newKey: fresh)
    }

    /// Puts a new recovery key in use (The Vault open, and its lock as it was when the key was made).
    static func commit(_ pending: PendingRecovery) -> Bool {
        guard isOpen.withLock({ $0 }),
              rekey(from: pending.oldKey, lockedAs: pending.saved, to: pending.newLock, newKey: pending.newKey, openAfter: false) else { return false }
        turnOffQuickWaysIn()
        return true
    }

    // MARK: A new key for everything

    /// Everything sealed with `oldKey` sealed again with `newKey`, and `newLock` put in place of `lockedAs` (refused if the
    /// lock changed meanwhile). In an order a crash can't spoil: the new copies are written beside the old ones
    /// ("….next"), then the lock (from then on the new key is the one), then the new copies take the old ones' places,
    /// and opening finishes that if it was cut short. `openAfter`: opened with the new key; otherwise it stays as it
    /// is (open with the new key if it was open, locked if it was locked).
    private static func rekey(from oldKey: SymmetricKey, lockedAs: VaultCrypto.Lock, to newLock: VaultCrypto.Lock,
                              newKey: SymmetricKey, openAfter: Bool, unlessLockedSince started: Int? = nil) -> Bool {
        let fm = FileManager.default
        lock.lock(); defer { lock.unlock() }
        guard readLock() == lockedAs else { return false }
        // An earlier new key cut short by a crash is finished first (oldKey is the lock's: it opened it just now).
        settleNext(with: oldKey)
        // What's sealed now, read with the old key. Never sealed again as empty: one missing, or one that won't read just
        // now, stops it (a fresh empty one under the new key lost everything when the real one came back).
        guard isRegularFile(sealedFile), let sealed = try? Data(contentsOf: sealedFile),
              var contents = openContents(sealed, with: oldKey) else { return false }
        let legacy = contents.contextsEverywhere != true
        // Fingerprints stay as they were (they were made from the old key).
        if contents.fingerprintBase == nil, contents.fingerprintKeys == nil {
            contents.fingerprintKeys = Dictionary(uniqueKeysWithValues: fingerprintPurposes.map { purpose in
                (purpose, HKDF<SHA256>.deriveKey(inputKeyMaterial: oldKey, info: Data("Ufolio \(purpose)".utf8), outputByteCount: 32).withUnsafeBytes { Data($0) })
            })
        }
        var written: [URL] = []
        func giveUp() -> Bool { written.forEach { destroy(nextFile($0)) }; return false }
        guard let plainNew = try? JSONEncoder().encode(contents),
              let sealedNew = try? VaultCrypto.seal(plainNew, with: newKey, context: contentsContext),
              writeDurably(sealedNew, to: nextFile(sealedFile)) else { return giveUp() }
        written.append(sealedFile)
        for name in (try? fm.contentsOfDirectory(atPath: documentsFolder.path)) ?? [] where UUID(uuidString: name) != nil {
            let url = documentsFolder.appendingPathComponent(name)
            // One that can't be read just now stops it all (left under the old key, it would never open again). Only one
            // that reads but doesn't open with the old key (damaged already) is left as it is.
            guard isRegularFile(url), let data = try? Data(contentsOf: url) else { return giveUp() }
            guard let open = try? VaultCrypto.open(data, with: oldKey, context: documentContext(name), legacy: legacy) else { continue }
            guard let again = try? VaultCrypto.seal(open, with: newKey, context: documentContext(name)),
                  writeDurably(again, to: nextFile(url)) else { return giveUp() }
            written.append(url)
        }
        guard let lockData = try? JSONEncoder().encode(newLock), writeDurably(lockData, to: lockFile) else { return giveUp() }
        // The new key is the one now.
        for url in written { _ = promoteNext(url) }
        keyGeneration += 1
        let wasOpen = openKey != nil && !fillOnly   // open just to fill isn't open (it was made fully open, behind a locked door)
        let stillWanted = started.map { $0 == lockGeneration } ?? true
        openKey = ((openAfter && stillWanted) || wasOpen) ? newKey : nil
        cache = openKey == nil ? nil : contents
        lastHosts = openKey == nil ? [] : contents.logins.map(\.host)
        fillKey = nil
        fillLogins = []
        return true
    }

    /// A plain file, not a link to somewhere else (planted, a link sent overwriting with noise to whatever it pointed at).
    private static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func nextFile(_ url: URL) -> URL { url.appendingPathExtension("next") }

    /// Whether `key` is the one the lock on disk is for now. With `lock` held. A lock from before key checks: whether it
    /// opens what's sealed.
    private static func isLockKey(_ key: SymmetricKey) -> Bool {
        guard let saved = readLock() else { return false }
        // A lock with no key check (taken out, or from before them) vouches for nothing: "it opens the sealed file" let
        // a Vault someone else made, with its own key in Touch ID, open in place of yours. The codes add it back.
        return VaultCrypto.isKey(key, of: saved) ?? false
    }

    /// Bumped by every new key and every lock, under `lock`: work started before one doesn't finish as if it hadn't.
    nonisolated(unsafe) private static var keyGeneration = 0
    nonisolated(unsafe) private static var lockGeneration = 0
    /// For work that takes a while outside `lock` (recovery): the lock count when it started.
    static var currentLockGeneration: Int { lock.withLock { lockGeneration } }

    /// Puts a new copy in its old one's place. With `lock` held.
    private static func promoteNext(_ url: URL) -> Bool {
        let next = nextFile(url)
        guard isRegularFile(next) else { return false }
        // A document deleted meanwhile isn't brought back by its new copy.
        guard isRegularFile(url) else { destroy(next); return false }
        return (try? FileManager.default.replaceItemAt(url, withItemAt: next)) != nil
    }

    /// After a crash part-way through a new key: copies that open with the key in use take their old ones' places; ones
    /// that don't were never used and go. With `lock` held and The Vault open.
    private static func settleNext(with key: SymmetricKey) {
        let fm = FileManager.default
        // Only with the lock's own key: an old one (left in the keychain by a crash) threw the new copies away.
        guard isLockKey(key) else { return }
        var copies = [sealedFile]
        for name in (try? fm.contentsOfDirectory(atPath: documentsFolder.path)) ?? [] where name.hasSuffix(".next") {
            copies.append(documentsFolder.appendingPathComponent(String(name.dropLast(5))))
        }
        // The contents first: whether older documents may open without their context is said in them.
        var legacy = true
        for url in copies where fm.fileExists(atPath: nextFile(url).path) {
            if url != sealedFile, legacy { legacy = !markedEverywhere(with: key) }
            // Thrown away only if it was read and isn't the lock's (one that couldn't be read just now was the only copy).
            guard isRegularFile(nextFile(url)), let data = try? Data(contentsOf: nextFile(url)) else { continue }
            let opens = url == sealedFile ? openContents(data, with: key) != nil
                : (try? VaultCrypto.open(data, with: key, context: documentContext(url.lastPathComponent), legacy: legacy)) != nil
            if opens { _ = promoteNext(url) } else { destroy(nextFile(url)) }
        }
    }

    /// Touch ID and "Mac password instead" are turned off by a new key: new codes are what you'd choose if someone else
    /// might have got in, and a fingerprint they'd added, or the Mac's password, went on opening it after the change.
    /// Turned on again (with your codes) whenever you like.
    private static func turnOffQuickWaysIn() {
        if touchIDIsOn { turnOffTouchID() }
        if isRememberedOnThisMac { forgetOnThisMac() }
    }

    /// Erases The Vault and everything in it, for good (forgotten codes and no recovery key, or
    /// Reset Ufolio). Afterwards it can be set up again, empty.
    static func eraseEverything() {
        forgetOnThisMac()
        lock.lock(); defer { lock.unlock() }
        openKey = nil
        fillKey = nil
        fillLogins = []
        cache = nil
        lastHosts = []
        // What's sealed is kept aside for a week (it's still sealed: only its codes or recovery key open it), so an erase by
        // someone else at the Mac, or a mistake, can be undone. Then it goes for good.
        keepErasedCopy()
        destroyAllDocuments()
        for file in [sealedFile, lockFile, keyFile, dataFile] { destroy(file) }
        if let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
            for name in names where name.hasPrefix("TheVault.") || name.hasPrefix("Passwords.damaged-") || name.hasPrefix("Vault.key.damaged-") {
                destroy(folder.appendingPathComponent(name))
            }
        }
        // The marker before what's remembered: asked in between (a menu, a page), The Vault was found still set up by its
        // marker, and stayed so, with nothing in it, until Ufolio reopened.
        UserDefaults.standard.removeObject(forKey: setUpMarker)
        setUpKnown.withLock { $0 = nil }   // looked for again: the lock may not have been removable
        touchIDKnown.withLock { $0 = nil }
        purgeErasedCopies()
    }

    private static let erasedPrefix = "Erased Vault "
    static let erasedKeptFor: TimeInterval = 7 * 24 * 3600

    /// Moves the lock, the sealed contents and the documents into "Erased Vault <date>". With `lock` held.
    nonisolated(unsafe) private static var lastErasedCopy: URL?
    private static func keepErasedCopy() {
        let fm = FileManager.default
        lastErasedCopy = nil
        guard isRegularFile(lockFile) || isRegularFile(sealedFile) else { return }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let aside = folder.appendingPathComponent(erasedPrefix + stamp, isDirectory: true)
        guard (try? fm.createDirectory(at: aside, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return }
        // The lock last: a crash part way leaves the lock in place, so The Vault still opens rather than looking set up
        // with no lock (and the copy holding it, never listed, destroyed a week later).
        // (And contents under a new key still waiting to take their place: left out, the copy could never be opened.)
        for url in [documentsFolder, nextFile(sealedFile), sealedFile, lockFile] where fm.fileExists(atPath: url.path) {
            try? fm.moveItem(at: url, to: aside.appendingPathComponent(url.lastPathComponent))
        }
        lastErasedCopy = aside
    }

    /// The wrong tries when it was erased, kept with the copy (erasing and putting back cleared the wait).
    static func keepTries(_ guesses: Int, until: Double) {
        guard let copy = lock.withLock({ lastErasedCopy }) else { return }   // the copy just made, never a planted newer one
        _ = writeDurably(Data("\(guesses) \(until)".utf8), to: copy.appendingPathComponent("Wrong tries"))
    }
    static func keptTries(_ copy: URL) -> (guesses: Int, until: Double) {
        let url = copy.appendingPathComponent("Wrong tries")
        guard isRegularFile(url), let text = try? String(contentsOf: url, encoding: .utf8) else { return (0, 0) }
        let parts = text.split(separator: " ")
        return (Int(parts.first ?? "") ?? 0, parts.count > 1 ? Double(parts[1]) ?? 0 : 0)
    }

    /// Erased copies kept aside, newest first.
    static func erasedCopies() -> [URL] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(erasedPrefix) && isRealFolder($0) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Puts an erased copy back (only while nothing is set up in its place). It opens with the codes it had.
    static func restoreErased(_ copy: URL) -> Bool {
        let fm = FileManager.default
        lock.lock(); defer { lock.unlock() }
        // Passwords saved the older way since erasing stay where they are and are moved in at the next unlock.
        guard !isSetUp, copy.lastPathComponent.hasPrefix(erasedPrefix), isRealFolder(copy) else { return false }
        var moved: [URL] = []
        for url in [documentsFolder, nextFile(sealedFile), sealedFile, lockFile] {   // the lock last: until it's there, nothing is set up
            let kept = copy.appendingPathComponent(url.lastPathComponent)
            guard fm.fileExists(atPath: kept.path) else { continue }
            guard (try? fm.moveItem(at: kept, to: url)) != nil else {
                // All or nothing: half put back, setting up again wrote over it.
                for done in moved { try? fm.moveItem(at: done, to: copy.appendingPathComponent(done.lastPathComponent)) }
                setUpKnown.withLock { $0 = nil }
                return false
            }
            moved.append(url)
        }
        try? fm.removeItem(at: copy)
        setUpKnown.withLock { $0 = nil }
        if !inTests.withLock({ $0 }) { UserDefaults.standard.set(true, forKey: setUpMarker) }
        // What was read the older way while it was erased isn't The Vault's: kept, it was given back as its contents.
        cache = nil
        lastHosts = []
        // As setting up does: tabs already open get the passkey script now there's a Vault again. (Not in tests.)
        if usesKeychain { DispatchQueue.main.async { ContentBlocker.shared.refresh() } }
        return isSetUp
    }

    /// A folder itself, not a link to one.
    private static func isRealFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Every file in a folder overwritten and removed, never following a link out of it.
    private static func destroyFolder(_ folder: URL) {
        let fm = FileManager.default
        guard isRealFolder(folder) else { try? fm.removeItem(at: folder); return }
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let url = folder.appendingPathComponent(name)
            if isRealFolder(url) { destroyFolder(url) } else { destroy(url) }
        }
        try? fm.removeItem(at: folder)
    }

    /// Every erased copy goes now (Reset Ufolio: "can't be undone").
    static func destroyErasedCopies() { lock.withLock { erasedCopies().forEach(destroyFolder) } }

    /// Erased copies more than a week old go for good.
    static func purgeErasedCopies() {
        // Not while The Vault is missing its lock or sealed file (an erase or restore cut short): the copy may hold them.
        if isSetUp, !isRegularFile(lockFile) || !isRegularFile(sealedFile) { return }
        for copy in erasedCopies() {
            let made = (try? copy.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            guard Date().timeIntervalSince(made) > erasedKeptFor else { continue }
            destroyFolder(copy)
        }
    }

    /// Overwrites a file with random bytes and removes it.
    private static func destroy(_ file: URL) {
        guard FileManager.default.fileExists(atPath: file.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil else { return }
        // A link is only removed, never written through (noise went to whatever file it pointed at).
        guard isRegularFile(file) else {
            if isRealFolder(file) { destroyFolder(file) } else { try? FileManager.default.removeItem(at: file) }
            return
        }
        // Opened without following a link, and only overwritten if it's a plain file with no other name (a link swapped
        // in after the check, or a hard link, had the noise written into someone else's file).
        let fd = open(file.path, O_WRONLY | O_NOFOLLOW)
        if fd >= 0 {
            var info = stat()
            if fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1, info.st_size > 0 {
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                if let noise = try? VaultCrypto.random(Int(info.st_size)) { try? handle.write(contentsOf: noise) }
                _ = fcntl(fd, F_FULLFSYNC)
            }
            close(fd)
        }
        do { try FileManager.default.removeItem(at: file) } catch {
            NSLog("Ufolio: \(file.lastPathComponent) couldn't be removed (\(error.localizedDescription))")
        }
    }

    /// Writes a file whole or not at all: beside it, flushed to the disk, then put in its place.
    private static func writeDurably(_ data: Data, to file: URL) -> Bool {
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            NSLog("Ufolio: the folder for The Vault couldn't be made (\(error.localizedDescription))")
        }
        let temp = file.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: temp)
        // F_FULLFSYNC, not a plain flush: the drive's own cache is emptied too, so after a power cut the new key's lock is
        // never on the disk without the copies it opens.
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]),
              (try? FileHandle(forWritingTo: temp)).map({ handle in defer { try? handle.close() }
                  return fcntl(handle.fileDescriptor, F_FULLFSYNC) != -1 || (try? handle.synchronize()) != nil }) == true else {
            NSLog("Ufolio: \(file.lastPathComponent) couldn't be written")
            try? FileManager.default.removeItem(at: temp)
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: file)
            }
            // The folder too, so the new name is on the disk as well: the file's own folder (a document's, or an erased
            // copy's), not always The Vault's.
            let dir = open(file.deletingLastPathComponent().path, O_RDONLY)
            if dir >= 0 { _ = fcntl(dir, F_FULLFSYNC); close(dir) }
            return true
        } catch {
            NSLog("Ufolio: \(file.lastPathComponent) couldn't be saved (\(error.localizedDescription))")
            try? FileManager.default.removeItem(at: temp)
            return false
        }
    }

    /// The contents, opened with their context; without one only while The Vault doesn't say every file has it (an
    /// older copy put back in place can't claim that, and isn't taken once it's said).
    private static func openContents(_ sealed: Data, with key: SymmetricKey) -> Contents? {
        if let plain = try? VaultCrypto.open(sealed, with: key, context: contentsContext, legacy: false) {
            return try? JSONDecoder().decode(Contents.self, from: plain)
        }
        guard let plain = try? VaultCrypto.open(sealed, with: key, context: contentsContext),
              let decoded = try? JSONDecoder().decode(Contents.self, from: plain), decoded.contextsEverywhere != true else { return nil }
        // Only before the reseal: sealed without its context, it's from before; the documents' flag comes from here.
        return markedEverywhere(with: key) ? nil : decoded
    }
    /// Whether the contents on disk (sealed with their context) say every file has its context.
    private static func markedEverywhere(with key: SymmetricKey) -> Bool {
        if let cache { return cache.contextsEverywhere == true }
        guard let data = try? Data(contentsOf: sealedFile), let plain = try? VaultCrypto.open(data, with: key, context: contentsContext, legacy: false),
              let decoded = try? JSONDecoder().decode(Contents.self, from: plain) else { return false }
        return decoded.contextsEverywhere == true
    }

    /// Writes the contents, and a new key's copy still waiting beside them ("….next", when it couldn't take their place)
    /// goes: older than what's just been written, it replaced it at the next unlock, and what was saved between was lost.
    /// With `lock` held, and the contents in memory (so that copy, if it was the one in use, has been read).
    private static func saveSealed(_ sealed: Data) -> Bool {
        guard writeDurably(sealed, to: sealedFile) else { return false }
        destroy(nextFile(sealedFile))
        return true
    }

    /// Passwords and cards saved the older way while The Vault was erased, and it was then put back: moved in (anything
    /// not already there), and the older files go. Restoring was refused while they were there, and the erased Vault was
    /// then destroyed after a week. With `lock` held, fully open.
    private static func mergingOlderStore(into contents: Contents, key: SymmetricKey) -> Contents {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dataFile.path), isRegularFile(keyFile), let keyData = try? Data(contentsOf: keyFile), keyData.count == 32,
              let sealed = try? Data(contentsOf: dataFile), let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: keyData)),
              let older = try? JSONDecoder().decode(Contents.self, from: plain) else { return contents }
        var merged = contents
        for login in older.logins where !merged.logins.contains(where: { $0.host == login.host && $0.account == login.account }) { merged.logins.append(login) }
        for card in older.cards where !merged.cards.contains(where: { $0.id == card.id }) { merged.cards.append(card) }
        if let items = older.items {
            var all = merged.items ?? []
            for item in items where !all.contains(where: { $0.id == item.id }) { all.append(item) }
            merged.items = all
        }
        guard let plainNew = try? JSONEncoder().encode(merged),
              let sealedNew = try? VaultCrypto.seal(plainNew, with: key, context: contentsContext),
              saveSealed(sealedNew) else { return contents }
        destroy(keyFile)
        destroy(dataFile)
        return merged
    }

    /// The Vault's contents, read with its key (with `lock` held). Empty and not kept while it's
    /// locked, or while the file can't be read: then nothing is saved over it.
    private static func loadSealedLocked() -> Contents {
        if let cache { return cache }
        guard let key = openKey else { return Contents() }
        settleNext(with: key)
        // Setting up always writes it, so it's gone only if something took it: shown empty, and nothing is saved (into a
        // fresh one, under whatever key opened it) until it's put back or The Vault is erased.
        guard FileManager.default.fileExists(atPath: sealedFile.path) else {
            NSLog("Ufolio: The Vault’s sealed file is missing; nothing is saved until it’s back")
            return Contents()
        }
        guard let sealed = try? Data(contentsOf: sealedFile), var decoded = openContents(sealed, with: key) else {
            NSLog("Ufolio: The Vault couldn't be read just now; it's left exactly as it is")
            return Contents()
        }
        if !fillOnly { decoded = mergingOlderStore(into: decoded, key: key) }
        cache = decoded
        lastHosts = decoded.logins.map(\.host)
        return decoded
    }
    /// Open, but its file is there and couldn't be read: what `read` gives back is empty only for that. Reads the file if
    /// it hasn't been: off the main thread.
    static func isUnreadable() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return isSetUp && openKey != nil && !loadedCleanly()
    }
    /// The keychain's older Ufolio items are only ever looked at by the real app, never by tests.
    static var usesKeychain: Bool { !inTests.withLock { $0 } }

    /// For tests: keeps the vault in `folder` (nil: back to Ufolio's own folder), forgets what was
    /// read, and leaves the keychain alone. The app never calls it.
    static func useFolder(_ folder: URL?) {
        lock.lock(); defer { lock.unlock() }
        testFolder = folder
        setUpKnown.withLock { $0 = nil }
        touchIDKnown.withLock { $0 = nil }
        cache = nil
        openKey = nil
        fillKey = nil
        fillLogins = []
    }

    /// The vault's key: made once (32 random bytes), readable only by you.
    private static func key() -> SymmetricKey? {
        if FileManager.default.fileExists(atPath: keyFile.path) {
            // A key file that's there but can't be read right now is never replaced: a new key
            // written over it would have made every saved password unreadable for good.
            let data: Data
            do { data = try Data(contentsOf: keyFile) } catch {
                NSLog("Ufolio: the password vault's key couldn't be read just now (\(error.localizedDescription)); the vault is left as it is")
                return nil
            }
            if data.count == 32 { return SymmetricKey(data: data) }
            // Damaged for good: kept aside (never deleted) and a new key made below.
            let aside = keyFile.appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))")
            do { try FileManager.default.moveItem(at: keyFile, to: aside) } catch {
                NSLog("Ufolio: the password vault's damaged key couldn't be kept aside (\(error.localizedDescription)); it's left where it is")
                return nil
            }
            NSLog("Ufolio: the password vault's key was damaged; it was kept at \(aside.path)")
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else {
            NSLog("Ufolio: no random bytes for the password vault's key")
            return nil
        }
        let data = Data(bytes)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            NSLog("Ufolio: the folder for the password vault couldn't be made (\(error.localizedDescription))")
        }
        // Written whole or not at all: to a file beside it, flushed to the disk, then renamed into
        // place. A crash partway through used to leave a short key, and everything saved with the
        // key it should have been was set aside on the next launch.
        let fresh = keyFile.appendingPathExtension("new")
        try? FileManager.default.removeItem(at: fresh)
        guard FileManager.default.createFile(atPath: fresh.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            NSLog("Ufolio: the password vault's key couldn't be written")
            return nil
        }
        do {
            let handle = try FileHandle(forWritingTo: fresh)
            defer { try? handle.close() }
            try handle.synchronize()
        } catch {
            NSLog("Ufolio: the password vault's key couldn't be flushed to the disk (\(error.localizedDescription))")
            try? FileManager.default.removeItem(at: fresh)
            return nil
        }
        guard rename(fresh.path, keyFile.path) == 0 else {
            NSLog("Ufolio: the password vault's key couldn't be put in place (\(String(cString: strerror(errno))))")
            try? FileManager.default.removeItem(at: fresh)
            return nil
        }
        return SymmetricKey(data: data)
    }

    /// What's saved (read from disk the first time, then kept in memory). The first read
    /// decrypts a file: call it off the main thread.
    static func read() -> Contents {
        lock.lock(); defer { lock.unlock() }
        return loadLocked()
    }

    /// The sites with a saved password, if the vault has been read already (never reads it):
    /// for things on the main thread that can do without until it has (look-alike warnings).
    static func loadedHosts() -> [String] {
        // Asked from the main thread as a page opens: while the vault is busy (being read from
        // disk, say) the last list answers, rather than the page waiting for it.
        guard lock.try() else { return lastHosts }
        defer { lock.unlock() }
        if let cache { lastHosts = cache.logins.map(\.host) }
        return lastHosts
    }
    /// The sites in the vault when last asked. Behind a lock of its own: `loadedHosts` reads it on the main thread while
    /// `lock` is held elsewhere, and an array read while another thread replaced it could crash.
    private static var lastHosts: [String] {
        get { hostsSnapshot.withLock { $0 } }
        set { hostsSnapshot.withLock { $0 = newValue } }
    }
    private static let hostsSnapshot = OSAllocatedUnfairLock<[String]>(initialState: [])

    private static func loadLocked() -> Contents {
        if isSetUp { return loadSealedLocked() }
        if let cache { return cache }
        var contents = Contents()
        // The key can't be read at the moment: leave the vault exactly as it is (and don't remember
        // it as empty), so it opens normally next time. Saving is refused meanwhile. It's read
        // once and kept: read again below, a second read failing just then would have had a good
        // vault put aside as damaged.
        var vaultKey: SymmetricKey?
        if FileManager.default.fileExists(atPath: dataFile.path) {
            guard let read = key() else { return contents }
            vaultKey = read
        }
        // Likewise a vault that's there but can't be read just now: only one that reads but won't
        // open is damaged.
        var sealed: Data?
        if FileManager.default.fileExists(atPath: dataFile.path) {
            do { sealed = try Data(contentsOf: dataFile) } catch {
                NSLog("Ufolio: the password vault couldn't be read just now (\(error.localizedDescription)); it's left as it is")
                return contents
            }
        }
        if let sealed, let key = vaultKey,
           let box = try? AES.GCM.SealedBox(combined: sealed),
           let plain = try? AES.GCM.open(box, using: key),
           let decoded = try? JSONDecoder().decode(Contents.self, from: plain) {
            contents = decoded
        } else if FileManager.default.fileExists(atPath: dataFile.path) {
            // Unreadable (a damaged file, or a missing key): kept aside, never overwritten.
            let aside = dataFile.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).vault")
            do {
                try FileManager.default.moveItem(at: dataFile, to: aside)
                NSLog("Ufolio: the password vault couldn't be read; it was kept at \(aside.path)")
            } catch {
                // Not moved: left exactly where it is, and nothing is saved over it this session.
                NSLog("Ufolio: the password vault couldn't be read or kept aside (\(error.localizedDescription)); it's left as it is")
                return contents
            }
        }
        cache = contents
        return contents
    }

    /// Changes what's saved and writes it straight away (encrypted, readable only by you).
    @discardableResult
    static func update(_ change: (inout Contents) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !fillOnly else { NSLog("Ufolio: not saving to The Vault, as it's open only to fill"); return false }
        // Refused while a vault that's there couldn't be read (its key unreadable just now, say):
        // what's written would replace it with only this change.
        guard cache != nil || !FileManager.default.fileExists(atPath: dataFile.path) || loadedCleanly() else {
            NSLog("Ufolio: not saving to the password vault, as it couldn't be read just now")
            return false
        }
        var contents = loadLocked()
        change(&contents)
        if isSetUp {
            guard let key = openKey, cache != nil else {
                NSLog("Ufolio: not saving to The Vault, as it's locked")
                return false
            }
            guard let plain = try? JSONEncoder().encode(contents), let sealed = try? VaultCrypto.seal(plain, with: key, context: contentsContext),
                  saveSealed(sealed) else { return false }
            cache = contents
            lastHosts = contents.logins.map(\.host)
            return true
        }
        guard let key = key() else { return false }
        let sealed: Data
        do {
            let plain = try JSONEncoder().encode(contents)
            guard let combined = try AES.GCM.seal(plain, using: key).combined else {
                NSLog("Ufolio: the password vault couldn't be sealed")
                return false
            }
            sealed = combined
        } catch {
            NSLog("Ufolio: the password vault couldn't be encrypted (\(error.localizedDescription))")
            return false
        }
        // Flushed to the disk before it replaces the old one, as the key is.
        let temp = dataFile.appendingPathExtension("tmp")
        guard FileManager.default.createFile(atPath: temp.path, contents: sealed, attributes: [.posixPermissions: 0o600]),
              (try? FileHandle(forWritingTo: temp)).map({ handle in defer { try? handle.close() }; return (try? handle.synchronize()) != nil }) == true else {
            NSLog("Ufolio: the password vault couldn't be written")
            try? FileManager.default.removeItem(at: temp)
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: dataFile.path) {
                _ = try FileManager.default.replaceItemAt(dataFile, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: dataFile)
            }
        } catch {
            NSLog("Ufolio: the password vault couldn't be saved (\(error.localizedDescription))")
            do { try FileManager.default.removeItem(at: temp) } catch {
                NSLog("Ufolio: the password vault's unsaved copy couldn't be removed (\(error.localizedDescription))")
            }
            return false
        }
        cache = contents
        return true
    }

    /// Reads the vault now (with the lock held) and says whether it's in memory afterwards.
    private static func loadedCleanly() -> Bool {
        _ = loadLocked()
        return cache != nil
    }

    // MARK: Passwords still in the keychain, moved one at a time as they're used

    /// Ufolio's passwords still in the keychain (names only, which macOS never asks about),
    /// leaving out ones already in the vault or deleted in Ufolio.
    static func keychainLogins(for host: String? = nil) -> [SavedLogin] {
        guard usesKeychain, !isLocked else { return [] }
        var query: [String: Any] = [kSecClass as String: kSecClassInternetPassword, kSecAttrCreator as String: creator,
                                    kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
        if let host { query[kSecAttrServer as String] = host }
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return [] }
        let contents = read()
        let hidden = Set(contents.hiddenKeychain ?? [])
        return items.compactMap { item -> SavedLogin? in
            guard let server = item[kSecAttrServer as String] as? String, let account = item[kSecAttrAccount as String] as? String,
                  !hidden.contains(server + "\u{0}" + account),
                  !contents.logins.contains(where: { $0.host == server && $0.account == account }) else { return nil }
            return SavedLogin(host: server, account: account, modified: item[kSecAttrModificationDate as String] as? Date)
        }
    }

    /// Reads one password from the keychain (macOS asks this once) and moves it into the vault.
    static func takeFromKeychain(host: String, account: String) -> String? {
        guard usesKeychain, !isLocked else { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassInternetPassword, kSecAttrCreator as String: creator,
                                    kSecAttrServer as String: host, kSecAttrAccount as String: account,
                                    kSecMatchLimit as String: kSecMatchLimitOne, kSecReturnData as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let password = String(data: data, encoding: .utf8) else { return nil }
        let moved = update { contents in
            if !contents.logins.contains(where: { $0.host == host && $0.account == account }) {
                contents.logins.append(Login(host: host, account: account, password: password, modified: Date()))
            }
        }
        // In The Vault now: the keychain's copy goes, so it no longer opens with just the Mac's password.
        if moved { forgetInKeychain(host: host, account: account) }
        return password
    }

    /// Cards still in the keychain (their labels only, which macOS never asks about).
    static func keychainCards() -> [CardVault.Summary] {
        guard usesKeychain, !isLocked else { return [] }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: cardService,
                                    kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return [] }
        let hidden = Set(read().hiddenKeychain ?? [])
        return items.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String, let id = UUID(uuidString: account),
                  !hidden.contains("card\u{0}" + account) else { return nil }
            return CardVault.Summary(id: id, label: item[kSecAttrLabel as String] as? String ?? "Card")
        }
    }

    /// Reads one card from the keychain (macOS asks this once) and moves it into the vault.
    static func takeCardFromKeychain(_ id: UUID) -> SavedCard? {
        guard usesKeychain, !isLocked else { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: cardService,
                                    kSecAttrAccount as String: id.uuidString, kSecMatchLimit as String: kSecMatchLimitOne,
                                    kSecReturnData as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        let card: SavedCard
        do { card = try JSONDecoder().decode(SavedCard.self, from: data) } catch {
            NSLog("Ufolio: a card in the keychain couldn't be read (\(error.localizedDescription))")
            return nil
        }
        if update({ contents in if !contents.cards.contains(where: { $0.id == card.id }) { contents.cards.append(card) } }) {
            forgetInKeychain(host: "card", account: id.uuidString)
        }
        return card
    }

    /// Removes an older copy from the keychain (`host` "card" for a card): one moved into The Vault, or deleted in Ufolio.
    /// It was only hidden, and anyone with the Mac's password could still read it in Keychain Access.
    @discardableResult
    static func forgetInKeychain(host: String, account: String) -> Bool {
        guard usesKeychain else { return false }
        let query: [String: Any] = host == "card"
            ? [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: cardService, kSecAttrAccount as String: account]
            : [kSecClass as String: kSecClassInternetPassword, kSecAttrCreator as String: creator,
               kSecAttrServer as String: host, kSecAttrAccount as String: account]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Passwords saved before The Vault, in their old file (with its key beside it) or the keychain.
    static var hasOlderStore: Bool {
        FileManager.default.fileExists(atPath: dataFile.path) || !keychainLoginsListed().isEmpty
    }
    private static func keychainLoginsListed() -> [String] {
        guard usesKeychain else { return [] }
        let query: [String: Any] = [kSecClass as String: kSecClassInternetPassword, kSecAttrCreator as String: creator,
                                    kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrServer as String] as? String }
    }

    /// Every password and card still in the keychain is moved into The Vault, and the keychain's copy removed (with
    /// only the Mac's password, Keychain Access showed them, The Vault locked or not). macOS may ask about each one.
    /// How many moved, and how many are left (refused, or unreadable).
    static func moveAllFromKeychain() -> (moved: Int, left: Int) {
        guard usesKeychain, !isLocked else { return (0, 0) }
        var moved = 0
        for login in keychainLogins(for: nil) where takeFromKeychain(host: login.host, account: login.account) != nil { moved += 1 }
        for card in keychainCards() where takeCardFromKeychain(card.id) != nil { moved += 1 }
        return (moved, keychainLogins(for: nil).count + keychainCards().count)
    }

    /// Copies deleted in Ufolio before they were removed from the keychain too: removed now, and no longer listed as
    /// hidden once they're gone. Off the main thread, while open.
    static func forgetHiddenInKeychain() {
        guard usesKeychain, !isLocked else { return }
        let hidden = read().hiddenKeychain ?? []
        guard !hidden.isEmpty else { return }
        let gone = Set(hidden.filter { key in
            let parts = key.components(separatedBy: "\u{0}")
            return parts.count == 2 && forgetInKeychain(host: parts[0], account: parts[1])
        })
        guard !gone.isEmpty else { return }
        update { $0.hiddenKeychain = ($0.hiddenKeychain ?? []).filter { !gone.contains($0) } }
    }

    /// Stops showing a keychain password that was deleted in Ufolio: noted inside the change that deletes it (one
    /// write rather than two).
    static func hide(host: String, account: String, in contents: inout Contents) {
        var hidden = contents.hiddenKeychain ?? []
        let key = host + "\u{0}" + account
        if !hidden.contains(key) { hidden.append(key) }
        contents.hiddenKeychain = hidden
    }

    /// Every purpose derivedKey is asked for (kept through a new key).
    static let fingerprintPurposes = ["used lately", "breach fingerprints", "breach check"]

    /// A key for one purpose, worked out from The Vault's own (so it changes if The Vault is erased
    /// and set up again), for fingerprints that mustn't be guessable from outside it. Nil while
    /// The Vault is locked; before it's set up, worked out from the older Vault.key.
    static func derivedKey(for purpose: String) -> SymmetricKey? {
        lock.lock(); defer { lock.unlock() }
        if isSetUp, openKey != nil, let kept = loadSealedLocked().fingerprintKeys?[purpose] { return SymmetricKey(data: kept) }
        guard let base = isSetUp ? openKey.map({ key in loadSealedLocked().fingerprintBase.map { SymmetricKey(data: $0) } ?? key }) : key() else { return nil }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: base, info: Data("Ufolio \(purpose)".utf8), outputByteCount: 32)
    }

    // MARK: Documents, each sealed in a file of its own
    //
    // A passport scan can be several megabytes: kept inside TheVault.sealed it would be read and
    // rewritten every time a password changed. Each lives in TheVault.documents instead, sealed with
    // The Vault's key, so it opens only while The Vault does (and Erase Everything takes the folder too).

    private static var documentsFolder: URL { folder.appendingPathComponent("TheVault.documents", isDirectory: true) }

    /// Seals a document's contents with The Vault's key. False while it's locked or not set up.
    static func sealDocument(_ data: Data, id: UUID) -> Bool {
        // Only the key is taken under the lock: sealing and writing up to 50 MB inside it held up AutoFill and every
        // other Vault read until the document was on disk.
        lock.lock()
        let key = openKey
        var generation = keyGeneration
        lock.unlock()
        guard isSetUp, let key, var sealed = try? VaultCrypto.seal(data, with: key, context: documentContext(id.uuidString)) else { return false }
        do { try FileManager.default.createDirectory(at: documentsFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch {
            NSLog("Ufolio: the folder for documents in The Vault couldn't be made (\(error.localizedDescription))")
            return false
        }
        // Put in place under the lock, sealed again if a new key came in meanwhile (sealed with the old one, it was listed
        // and never opened again, and the old codes opened it).
        lock.lock(); defer { lock.unlock() }
        while generation != keyGeneration {
            generation = keyGeneration
            guard let now = openKey, let again = try? VaultCrypto.seal(data, with: now, context: documentContext(id.uuidString)) else { return false }
            sealed = again
        }
        guard openKey != nil, !fillOnly else { return false }
        return writeDurably(sealed, to: documentsFolder.appendingPathComponent(id.uuidString))
    }

    /// A document's contents, or nil while The Vault is locked (or the document is gone).
    static func openDocument(_ id: UUID) -> Data? {
        lock.lock()
        let key = fillOnly ? nil : openKey   // open only to fill: documents stay shut
        lock.unlock()
        guard let key else { return nil }
        let url = documentsFolder.appendingPathComponent(id.uuidString)
        let context = documentContext(id.uuidString)
        // Read and opened outside the lock, as sealing is.
        // Only while that key is still the open one: locked meanwhile, the empty contents read as "no contexts yet", and
        // the document opened without its context (after a new key, the old one opens nothing anyway).
        guard let legacy = lock.withLock({ () -> Bool? in
            guard let now = openKey, !fillOnly, VaultCrypto.sameKey(now, key) else { return nil }
            return (cache ?? loadSealedLocked()).contextsEverywhere != true
        }) else { return nil }
        if isRegularFile(url), let sealed = try? Data(contentsOf: url), let open = try? VaultCrypto.open(sealed, with: key, context: context, legacy: legacy) { return open }
        // A new key cut short by a crash: its copy is finished first.
        guard FileManager.default.fileExists(atPath: nextFile(url).path) else { return nil }
        lock.withLock { settleNext(with: key) }
        guard isRegularFile(url) else { return nil }
        return (try? Data(contentsOf: url)).flatMap { try? VaultCrypto.open($0, with: key, context: context, legacy: legacy) }
    }

    /// Removes a document's sealed contents for good (and any new copy of it, so a new key can't bring it back).
    static func destroyDocument(_ id: UUID) {
        let url = documentsFolder.appendingPathComponent(id.uuidString)
        lock.withLock {
            // Moved aside under the lock (quick), overwritten outside it: up to 50 MB held up AutoFill meanwhile.
            let aside = documentsFolder.appendingPathComponent("\(UUID().uuidString).gone")
            if (try? FileManager.default.moveItem(at: url, to: aside)) != nil {
                DispatchQueue.global(qos: .utility).async { destroy(aside) }
            }
            destroy(nextFile(url))
        }
    }

    /// Seals every older file again with what it is (once, after the first unlock since contexts came in), then says
    /// so inside The Vault: from then on nothing opens without its context, so an older document copied over another
    /// (or over the contents) is refused.
    static func sealContextsEverywhere() {
        // One document at a time, each under the lock (all at once held up locking, and the browser, for as long as it
        // took). Marked done only once every one was sealed again: one that couldn't be (a full disk) never opened again.
        lock.lock()
        guard let first = openKey, !fillOnly, loadedCleanly(), loadSealedLocked().contextsEverywhere != true else { lock.unlock(); return }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: documentsFolder.path)) ?? []).filter { UUID(uuidString: $0) != nil }
        lock.unlock()
        for name in names {
            lock.lock()
            defer { lock.unlock() }
            guard let key = openKey, !fillOnly, VaultCrypto.sameKey(key, first) else { return }
            let url = documentsFolder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }   // deleted meanwhile
            guard isRegularFile(url), let data = try? Data(contentsOf: url) else { return }   // tried again next time
            if (try? VaultCrypto.open(data, with: key, context: documentContext(name), legacy: false)) != nil { continue }
            guard let plain = try? VaultCrypto.open(data, with: key, context: documentContext(name)) else { continue }   // damaged already
            guard let again = try? VaultCrypto.seal(plain, with: key, context: documentContext(name)), writeDurably(again, to: url) else { return }
        }
        lock.lock(); defer { lock.unlock() }
        guard let key = openKey, !fillOnly, VaultCrypto.sameKey(key, first) else { return }
        var contents = loadSealedLocked()
        contents.contextsEverywhere = true
        guard let plain = try? JSONEncoder().encode(contents),
              let sealed = try? VaultCrypto.seal(plain, with: key, context: contentsContext), saveSealed(sealed) else { return }
        cache = contents
    }

    /// Sealed files no document in The Vault lists (left by a crash mid-delete) are removed. Only ones over an hour
    /// old: a document being added has its file written just before it's listed.
    static func tidyDocuments() {
        let fm = FileManager.default
        lock.lock()
        // Only against a list that was really read: The Vault locking just then, or its file not readable just now, gave
        // an empty list, and every document in it would have been destroyed.
        guard isSetUp, openKey != nil, fm.fileExists(atPath: sealedFile.path), loadedCleanly() else { lock.unlock(); return }
        let listed = Set(cache?.documents?.map(\.id.uuidString) ?? [])
        lock.unlock()
        // Overwritten outside the lock, as destroyDocument's are: up to 50 MB each held up AutoFill and every other Vault
        // read. (Nothing lists them, and a new document never takes an old one's name.)
        // A half-written copy ("<id>.tmp", left by a crash mid-seal) goes too: only whole names were looked at, so up to
        // 50 MB of it stayed in the folder for good.
        func isDocumentFile(_ name: String) -> Bool {
            UUID(uuidString: name) != nil || (name.hasSuffix(".tmp") && UUID(uuidString: String(name.dropLast(4))) != nil)
                || (name.hasSuffix(".gone") && UUID(uuidString: String(name.dropLast(5))) != nil)
                || (name.hasSuffix(".next.tmp") && UUID(uuidString: String(name.dropLast(9))) != nil)   // a crash mid new key
        }
        for name in (try? fm.contentsOfDirectory(atPath: documentsFolder.path)) ?? [] where !listed.contains(name) && isDocumentFile(name) {
            let url = documentsFolder.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date()
            if Date().timeIntervalSince(modified) > 3600 { destroy(url) }
        }
    }

    /// Every document's file overwritten and removed (Erase Everything).
    private static func destroyAllDocuments() {
        // A link in place of the folder is only removed (what it pointed at is someone else's).
        guard isRealFolder(documentsFolder) else { try? FileManager.default.removeItem(at: documentsFolder); return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: documentsFolder.path)) ?? [] {
            destroy(documentsFolder.appendingPathComponent(name))
        }
        try? FileManager.default.removeItem(at: documentsFolder)
    }

    // The keychain's old Ufolio items (each comes across when first used).
    private static let creator = NSNumber(value: 0x4855_5348) // 'HUSH', as the keychain items were tagged
    private static let cardService = "Hush Browser Card"
}
