import Foundation
import CryptoKit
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
    }

    private static let lock = NSLock()
    private static var cache: Contents?
    /// Set by tests only: the vault's files go in this folder instead, and the keychain is left alone.
    private static var testFolder: URL?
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
    private static var openKey: SymmetricKey?

    /// The Vault has been set up (it has codes).
    static var isSetUp: Bool { FileManager.default.fileExists(atPath: lockFile.path) }

    /// Set up and not unlocked: nothing in it can be read or changed.
    static var isLocked: Bool {
        lock.lock(); defer { lock.unlock() }
        return isSetUp && openKey == nil
    }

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
        let existing = read()
        lock.lock()
        let readable = cache != nil || !FileManager.default.fileExists(atPath: dataFile.path)
        lock.unlock()
        guard readable else { throw SetUpProblem.unreadable }

        let key = SymmetricKey(size: .bits256)
        let recovery = try VaultCrypto.makeRecoveryKey()
        let newLock = try VaultCrypto.makeLock(for: key, pin: pin, password: password, recovery: recovery.bytes)

        lock.lock(); defer { lock.unlock() }
        guard !isSetUp else { throw SetUpProblem.alreadySetUp }
        let sealed: Data, lockData: Data
        do {
            sealed = try VaultCrypto.seal(try JSONEncoder().encode(existing), with: key)
            lockData = try JSONEncoder().encode(newLock)
        } catch { throw SetUpProblem.couldNotSave }
        // The contents first, then the lock: until the lock is there, nothing has changed.
        guard writeDurably(sealed, to: sealedFile), writeDurably(lockData, to: lockFile) else {
            try? FileManager.default.removeItem(at: sealedFile)
            try? FileManager.default.removeItem(at: lockFile)
            throw SetUpProblem.couldNotSave
        }
        // Read back and opened both ways before anything old goes.
        guard let backLock = (try? Data(contentsOf: lockFile)).flatMap({ try? JSONDecoder().decode(VaultCrypto.Lock.self, from: $0) }),
              let byRecovery = VaultCrypto.open(backLock, recovery: recovery.bytes),
              byRecovery.withUnsafeBytes({ Data($0) }) == key.withUnsafeBytes({ Data($0) }),
              let backSealed = try? Data(contentsOf: sealedFile),
              let plain = try? VaultCrypto.open(backSealed, with: key),
              (try? JSONDecoder().decode(Contents.self, from: plain)) != nil else {
            try? FileManager.default.removeItem(at: lockFile)
            try? FileManager.default.removeItem(at: sealedFile)
            throw SetUpProblem.failedCheck
        }
        openKey = key
        cache = existing
        lastHosts = existing.logins.map(\.host)
        // The old key could open the old file: both go for good (overwritten first, not just unlinked).
        destroy(keyFile)
        destroy(dataFile)
        return recovery.text
    }

    /// Opens The Vault with your codes. False: they're not right (or it isn't set up). Slow: off the main thread.
    static func unlock(pin: String, password: String) -> Bool {
        guard let saved = readLock(), let key = VaultCrypto.open(saved, pin: pin, password: password) else { return false }
        lock.lock(); defer { lock.unlock() }
        openKey = key
        cache = nil
        return true
    }

    /// Locks The Vault: its key and everything read from it leave memory.
    static func lockNow() {
        lock.lock(); defer { lock.unlock() }
        guard isSetUp else { return }
        openKey = nil
        cache = nil
        lastHosts = []
    }

    /// Forgotten codes: opened with the recovery key, and given new codes. Slow: off the main thread.
    static func recover(recoveryKey: String, pin: String, password: String) -> Bool {
        guard VaultCrypto.isValidPIN(pin), VaultCrypto.passwordNeeds(password).isEmpty else { return false }
        guard let bytes = VaultCrypto.parseRecoveryKey(recoveryKey), let saved = readLock(),
              let key = VaultCrypto.open(saved, recovery: bytes),
              let relocked = try? VaultCrypto.relock(saved, key: key, pin: pin, password: password),
              let data = try? JSONEncoder().encode(relocked) else { return false }
        lock.lock(); defer { lock.unlock() }
        guard writeDurably(data, to: lockFile) else { return false }
        openKey = key
        cache = nil
        return true
    }

    /// New codes, given the current ones. Slow: off the main thread.
    static func changeCodes(pin: String, password: String, newPIN: String, newPassword: String) -> Bool {
        guard VaultCrypto.isValidPIN(newPIN), VaultCrypto.passwordNeeds(newPassword).isEmpty else { return false }
        guard let saved = readLock(), let key = VaultCrypto.open(saved, pin: pin, password: password),
              let relocked = try? VaultCrypto.relock(saved, key: key, pin: newPIN, password: newPassword),
              let data = try? JSONEncoder().encode(relocked) else { return false }
        lock.lock(); defer { lock.unlock() }
        guard writeDurably(data, to: lockFile) else { return false }
        openKey = key
        return true
    }

    /// A new recovery key (the old one stops working), while The Vault is unlocked.
    static func newRecoveryKey() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let key = openKey, var saved = readLock(), let recovery = try? VaultCrypto.makeRecoveryKey(),
              let salt = try? VaultCrypto.random(32),
              let wrapped = try? VaultCrypto.wrap(key, with: VaultCrypto.recoveryKey(recovery.bytes, salt: salt)) else { return nil }
        saved.recoverySalt = salt
        saved.byRecovery = wrapped
        saved.changed = Date()
        guard let data = try? JSONEncoder().encode(saved), writeDurably(data, to: lockFile) else { return nil }
        return recovery.text
    }

    /// Erases The Vault and everything in it, for good (forgotten codes and no recovery key, or
    /// Reset Ufolio). Afterwards it can be set up again, empty.
    static func eraseEverything() {
        lock.lock(); defer { lock.unlock() }
        openKey = nil
        cache = nil
        lastHosts = []
        for file in [sealedFile, lockFile, keyFile, dataFile] { destroy(file) }
        if let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
            for name in names where name.hasPrefix("TheVault.") || name.hasPrefix("Passwords.damaged-") || name.hasPrefix("Vault.key.damaged-") {
                destroy(folder.appendingPathComponent(name))
            }
        }
    }

    /// Overwrites a file with random bytes and removes it.
    private static func destroy(_ file: URL) {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        if let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue, size > 0,
           let handle = try? FileHandle(forWritingTo: file) {
            if let noise = try? VaultCrypto.random(size) { try? handle.write(contentsOf: noise) }
            try? handle.synchronize()
            try? handle.close()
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
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]),
              (try? FileHandle(forWritingTo: temp)).map({ handle in defer { try? handle.close() }; return (try? handle.synchronize()) != nil }) == true else {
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
            return true
        } catch {
            NSLog("Ufolio: \(file.lastPathComponent) couldn't be saved (\(error.localizedDescription))")
            try? FileManager.default.removeItem(at: temp)
            return false
        }
    }

    /// The Vault's contents, read with its key (with `lock` held). Empty and not kept while it's
    /// locked, or while the file can't be read: then nothing is saved over it.
    private static func loadSealedLocked() -> Contents {
        if let cache { return cache }
        guard let key = openKey else { return Contents() }
        guard FileManager.default.fileExists(atPath: sealedFile.path) else {
            cache = Contents()
            return Contents()
        }
        guard let sealed = try? Data(contentsOf: sealedFile),
              let plain = try? VaultCrypto.open(sealed, with: key),
              let decoded = try? JSONDecoder().decode(Contents.self, from: plain) else {
            NSLog("Ufolio: The Vault couldn't be read just now; it's left exactly as it is")
            return Contents()
        }
        cache = decoded
        lastHosts = decoded.logins.map(\.host)
        return decoded
    }
    /// The keychain's older Ufolio items are only ever looked at by the real app, never by tests.
    private static var usesKeychain: Bool { lock.lock(); defer { lock.unlock() }; return testFolder == nil }

    /// For tests: keeps the vault in `folder` (nil: back to Ufolio's own folder), forgets what was
    /// read, and leaves the keychain alone. The app never calls it.
    static func useFolder(_ folder: URL?) {
        lock.lock(); defer { lock.unlock() }
        testFolder = folder
        cache = nil
        openKey = nil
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
    /// The sites in the vault when last asked (only touched while holding `lock`'s try above).
    nonisolated(unsafe) private static var lastHosts: [String] = []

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
            guard let plain = try? JSONEncoder().encode(contents), let sealed = try? VaultCrypto.seal(plain, with: key),
                  writeDurably(sealed, to: sealedFile) else { return false }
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
        update { contents in
            if !contents.logins.contains(where: { $0.host == host && $0.account == account }) {
                contents.logins.append(Login(host: host, account: account, password: password, modified: Date()))
            }
        }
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
        update { contents in if !contents.cards.contains(where: { $0.id == card.id }) { contents.cards.append(card) } }
        return card
    }

    /// Stops showing a keychain password that was deleted in Ufolio.
    @discardableResult
    static func hideKeychainLogin(host: String, account: String) -> Bool {
        update { contents in
            var hidden = contents.hiddenKeychain ?? []
            let key = host + "\u{0}" + account
            if !hidden.contains(key) { hidden.append(key) }
            contents.hiddenKeychain = hidden
        }
    }

    // The keychain's old Ufolio items (each comes across when first used).
    private static let creator = NSNumber(value: 0x4855_5348) // 'HUSH', as the keychain items were tagged
    private static let cardService = "Hush Browser Card"
}
