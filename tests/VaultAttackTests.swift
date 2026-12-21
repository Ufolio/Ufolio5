import CryptoKit
import Foundation

/// Trying to break into The Vault: near-miss codes, its files changed, swapped or deleted on disk, a hunt for anything
/// readable, everything that works while it's locked, and many tries at once. Each in a folder of its own, never
/// Ufolio's real one.
func registerVaultAttackTests() {
    let fm = FileManager.default
    let pin = "4821", password = "Correct-Horse-9-Battery"

    func withVault(_ body: (URL) throws -> Void) throws {
        let folder = fm.temporaryDirectory.appendingPathComponent("vaultattack-\(UUID())", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        Vault.useFolder(folder)
        defer { Vault.useFolder(nil); try? fm.removeItem(at: folder) }
        _ = try Vault.setUp(pin: pin, password: password)
        try body(folder)
    }
    /// As if Ufolio quit and started again: nothing remembered, read from disk afresh.
    func relaunch(_ folder: URL) { Vault.useFolder(folder) }
    func lockFile(_ folder: URL) -> URL { folder.appendingPathComponent("TheVault.lock") }
    func sealedFile(_ folder: URL) -> URL { folder.appendingPathComponent("TheVault.sealed") }

    test("Break-in: near misses of the code and password never open it") {
        // The same check unlocking makes, on a lock with few rounds so every guess can be tried.
        let key = SymmetricKey(size: .bits256)
        let lock = try VaultCrypto.makeLock(for: key, pin: pin, password: password, recovery: try VaultCrypto.random(20), rounds: 1000)
        expect(VaultCrypto.open(lock, pin: pin, password: password) != nil, "the right codes open it")
        let misses: [(String, String, String)] = [
            ("4822", password, "one digit off"), ("1284", password, "digits backwards"), ("４８２１", password, "full-width digits"),
            (" 4821", password, "a space before the code"), ("4821 ", password, "a space after the code"), ("", password, "no code"),
            (pin, password.lowercased(), "lower case"), (pin, password.uppercased(), "upper case"), (pin, password + " ", "a space after"),
            (pin, " " + password, "a space before"), (pin, String(password.dropLast()), "one character short"), (pin, "", "no password"),
            // The code and password are joined with a nul: moving it about must never make the same secret.
            (pin + "\u{0}" + password, "", "everything in the code box"), ("", pin + "\u{0}" + password, "everything in the password box"),
            ("482", "1\u{0}" + password, "the join moved"), (pin + "\u{0}", password, "a nul after the code"),
        ]
        for (p, w, what) in misses { expect(VaultCrypto.open(lock, pin: p, password: w) == nil, what) }
        // Every one of the 10,000 codes with the right password but one: no code works without it.
        var opened = 0
        for n in 0..<10_000 where VaultCrypto.open(lock, pin: String(format: "%04d", n), password: password + "!") != nil { opened += 1 }
        expect(opened == 0, "no code opens it with the wrong password")
    }

    test("Break-in: each guess costs at least a million rounds") {
        try withVault { _ in
            let saved = Vault.readLock()
            expect((saved?.rounds ?? 0) >= VaultCrypto.minimumRounds, "a new lock asks for a million rounds or more")
            let start = Date()
            expect(!Vault.unlock(pin: "0000", password: password), "a wrong guess")
            expect(Date().timeIntervalSince(start) > 0.15, "and it takes real time (\(Date().timeIntervalSince(start))s)")
        }
    }

    test("Break-in: a lock changed on disk never lets a wrong code in, and changed back it still opens") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            Vault.lockNow()
            let original = try Data(contentsOf: lockFile(folder))
            guard let good = Vault.readLock() else { expect(false, "the lock reads"); return }
            var changes: [(String, Data)] = []
            func variant(_ what: String, _ change: (inout VaultCrypto.Lock) -> Void) {
                var lock = good
                change(&lock)
                changes.append((what, (try? JSONEncoder().encode(lock)) ?? Data()))
            }
            variant("one round") { $0.rounds = 1 }
            variant("no rounds") { $0.rounds = 0 }
            variant("too many rounds") { $0.rounds = VaultCrypto.mostRounds + 1 }
            variant("no salt") { $0.salt = Data() }
            variant("the recovery key's box as the codes'") { $0.byCodes = $0.byRecovery; $0.salt = $0.recoverySalt }
            variant("the codes' box cut short") { $0.byCodes = $0.byCodes.prefix(20) }
            variant("the codes' box emptied") { $0.byCodes = Data() }
            variant("the codes' box flipped") { $0.byCodes[$0.byCodes.count - 1] ^= 1 }
            variant("a later version") { $0.version = 99 }
            changes.append(("garbage", Data("not a lock".utf8)))
            changes.append(("empty", Data()))
            changes.append(("JSON with negative rounds", Data(#"{"version":1,"rounds":-1}"#.utf8)))
            for (what, data) in changes {
                try data.write(to: lockFile(folder))
                relaunch(folder)
                expect(!Vault.unlock(pin: "0000", password: "Wrong-Guess-123!"), "\(what): wrong codes refused")
                expect(Vault.isLocked && Vault.read().logins.isEmpty, "\(what): nothing readable")
                expect(!PasswordVault.save(host: "evil.example", account: "x", password: "y"), "\(what): nothing saved")
            }
            try original.write(to: lockFile(folder))
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password), "the real lock put back opens")
            expect(PasswordVault.logins().map(\.host) == ["bank.example"], "everything still there")
        }
    }

    test("Break-in: a stranger's lock swapped in opens nothing of yours, and can't save over it") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            Vault.lockNow()
            let original = try Data(contentsOf: lockFile(folder))
            let sealedBefore = try Data(contentsOf: sealedFile(folder))
            let theirs = try VaultCrypto.makeLock(for: SymmetricKey(size: .bits256), pin: "0000", password: "Their-Own-Pass-1!",
                                                  recovery: try VaultCrypto.random(20), rounds: 1000)
            try JSONEncoder().encode(theirs).write(to: lockFile(folder))
            relaunch(folder)
            _ = Vault.unlock(pin: "0000", password: "Their-Own-Pass-1!")
            expect(Vault.read().logins.isEmpty && PasswordVault.logins().isEmpty, "nothing of yours to read")
            expect(!PasswordVault.save(host: "evil.example", account: "x", password: "y"), "nothing saved over yours")
            expect(Vault.derivedKey(for: "test") == nil || (try? Data(contentsOf: sealedFile(folder))) == sealedBefore, "yours untouched")
            expect((try? Data(contentsOf: sealedFile(folder))) == sealedBefore, "the sealed file is exactly as it was")
            try original.write(to: lockFile(folder))
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password) && PasswordVault.logins().count == 1, "yours opens, all there")
        }
    }

    test("Break-in: deleting the lock doesn't turn The Vault off or save anything outside it") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            Vault.lockNow()
            let lockData = try Data(contentsOf: lockFile(folder))
            let sealedBefore = try Data(contentsOf: sealedFile(folder))
            try fm.removeItem(at: lockFile(folder))
            relaunch(folder)
            expect(Vault.isSetUp && Vault.isLocked, "still set up, still locked")
            expect(!PasswordVault.save(host: "new.example", account: "me", password: "typed-after"), "a new password isn't saved the old, weaker way")
            expect(!fm.fileExists(atPath: folder.appendingPathComponent("Vault.key").path), "no old-style key made")
            expect(!fm.fileExists(atPath: folder.appendingPathComponent("Passwords.vault").path), "no old-style vault made")
            expect((try? Vault.setUp(pin: "0000", password: "Their-Own-Pass-1!")) == nil, "can't be set up again over it")
            expect((try? Data(contentsOf: sealedFile(folder))) == sealedBefore, "the sealed file is exactly as it was")
            try lockData.write(to: lockFile(folder))
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password) && PasswordVault.logins().map(\.host) == ["bank.example"], "the lock put back opens it, all there")
        }
    }

    test("Break-in: with the sealed file taken away, the right codes open an empty Vault that saves nothing") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            Vault.lockNow()
            let sealed = try Data(contentsOf: sealedFile(folder))
            try fm.removeItem(at: sealedFile(folder))
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password), "opens")
            expect(!PasswordVault.save(host: "new.example", account: "me", password: "typed-after"), "nothing saved into a fresh one")
            expect(Vault.isUnreadable() || !fm.fileExists(atPath: sealedFile(folder).path), "and none made")
            Vault.lockNow()
            try sealed.write(to: sealedFile(folder))
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password) && PasswordVault.logins().map(\.host) == ["bank.example"], "put back, all there")
        }
    }

    test("Break-in: a new recovery key needs the codes, not just an open Vault") {
        try withVault { _ in
            expect(Vault.newRecoveryKey(pin: "0000", password: password) == nil, "a wrong code")
            expect(Vault.newRecoveryKey(pin: pin, password: "") == nil, "no password")
            expect(Vault.codesAreRight(pin: pin, password: password) && !Vault.codesAreRight(pin: "1111", password: password), "checked")
            expect(Vault.newRecoveryKey(pin: pin, password: password) != nil, "the right codes")
        }
    }

    test("Break-in: nothing readable anywhere on disk, and only you can read its files") {
        try withVault { folder in
            let secrets = ["Zebra-Password-771", "secret-bank.example", "agent-smith", "Launch codes in the shed"]
            expect(PasswordVault.save(host: secrets[1], account: secrets[2], password: secrets[0]), "a password")
            var note = VaultItem(kind: .note, title: "Plans")
            note.notes = secrets[3]
            expect(VaultItems.save(note), "a note")
            expect(Vault.sealDocument(Data("Passport 123456789".utf8), id: UUID()), "a document")
            Vault.lockNow()
            var found: [String] = []
            for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: nil) ?? FileManager.DirectoryEnumerator() {
                guard let data = try? Data(contentsOf: url) else { continue }
                for s in secrets + ["Passport 123456789", "Plans"] where data.range(of: Data(s.utf8)) != nil { found.append("\(s) in \(url.lastPathComponent)") }
                if url.pathExtension == "tmp" { found.append("left behind: \(url.lastPathComponent)") }
                let perms = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
                if url.hasDirectoryPath == false, perms & 0o077 != 0 { found.append("others can read \(url.lastPathComponent) (\(String(perms, radix: 8)))") }
            }
            expect(found.isEmpty, "nothing found: \(found)")
        }
    }

    test("Break-in: locked, every way in says no") {
        try withVault { _ in
            let id = UUID()
            expect(Vault.sealDocument(Data("doc".utf8), id: id), "a document while open")
            expect(PasswordVault.save(host: "a.example", account: "me", password: "pw-123"), "a password while open")
            Vault.lockNow()
            expect(Vault.derivedKey(for: "anything") == nil, "no keys made from it")
            expect(Vault.openDocument(id) == nil, "documents stay shut")
            expect(!Vault.sealDocument(Data("x".utf8), id: UUID()), "no documents added")
            expect(Vault.newRecoveryKey(pin: pin, password: password) == nil, "no new recovery key, even with the codes")
            expect(!Vault.reopenFromMemory() && !Vault.canReopenFromMemory, "nothing kept aside")
            expect(Vault.loadedHosts().isEmpty && Vault.loginsKeptForFilling(for: "a.example").isEmpty, "not even the sites")
            expect(Vault.keychainLogins().isEmpty, "nothing from the keychain")
            expect(!Vault.changeCodes(pin: "0000", password: password, newPIN: "1111", newPassword: password), "codes not changed without the right ones")
            for key in [String(repeating: "0", count: 32), String(repeating: "Z", count: 32), String(repeating: "0", count: 31),
                        String(repeating: "0", count: 33), "", "----"] {
                expect(!Vault.recover(recoveryKey: key, pin: "1111", password: password), "recovery with \(key.count) characters refused")
            }
            expect(Vault.isLocked, "still locked after all that")
            expect(Vault.unlock(pin: pin, password: password), "the right codes still open it")
        }
    }

    test("Break-in: many tries at once open it only for the right codes") {
        try withVault { _ in
            Vault.lockNow()
            let group = DispatchGroup()
            let results = TryResults()
            for i in 0..<6 {
                group.enter()
                DispatchQueue.global().async {
                    let ok = i == 5 ? Vault.unlock(pin: pin, password: password) : Vault.unlock(pin: String(format: "%04d", i), password: password)
                    results.add(i, ok)
                    group.leave()
                }
            }
            group.wait()
            expect(results.opened == [5], "only the right one opened it (\(results.opened))")
            // Locking while a right guess is being worked out: whichever lands last wins, never half of each.
            Vault.lockNow()
            group.enter()
            DispatchQueue.global().async { _ = Vault.unlock(pin: pin, password: password); group.leave() }
            Vault.lockNow()
            group.wait()
            expect(Vault.isLocked || Vault.read().logins.isEmpty == PasswordVault.logins().isEmpty, "either locked or fully open")
        }
    }
}

/// The results of tries made at once.
private final class TryResults: @unchecked Sendable {
    private let lock = NSLock()
    private var got: [Int: Bool] = [:]
    func add(_ i: Int, _ ok: Bool) { lock.lock(); got[i] = ok; lock.unlock() }
    var opened: [Int] { lock.lock(); defer { lock.unlock() }; return got.filter(\.value).keys.sorted() }
}
