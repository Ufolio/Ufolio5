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

    test("New key: old codes and an old copy of the lock open nothing once the codes change") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            let docID = UUID()
            expect(Vault.sealDocument(Data("Passport 123".utf8), id: docID), "a document")
            let oldLock = try Data(contentsOf: lockFile(folder))
            let changed = Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: "Brand-New-Pass-42!")
            expect(changed != nil && changed?.newRecoveryKey == nil, "changed, recovery key kept")
            expect(PasswordVault.logins().count == 1 && Vault.openDocument(docID) == Data("Passport 123".utf8), "still open, all there")
            // The attacker's way: the old lock (from a backup) and the old codes, against today's files.
            let backup = try JSONDecoder().decode(VaultCrypto.Lock.self, from: oldLock)
            let oldKey = VaultCrypto.open(backup, pin: pin, password: password)
            expect(oldKey != nil, "the old lock still opens with the old codes (it's a backup)")
            let sealed = try Data(contentsOf: sealedFile(folder))
            expect(oldKey.map { (try? VaultCrypto.open(sealed, with: $0)) == nil } ?? false, "but today's contents don't open with that key")
            let doc = try Data(contentsOf: folder.appendingPathComponent("TheVault.documents").appendingPathComponent(docID.uuidString))
            expect(oldKey.map { (try? VaultCrypto.open(doc, with: $0)) == nil } ?? false, "nor today's documents")
            try oldLock.write(to: lockFile(folder))
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password) && Vault.read().logins.isEmpty && !PasswordVault.save(host: "x.example", account: "x", password: "y"),
                   "the old lock put back: opens to nothing, saves nothing")
        }
    }

    test("New key: the recovery key still works after codes change, and a new one retires the old") {
        try withVault { folder in
            Vault.lockNow()
            relaunch(folder)
            let recovery = try { () throws -> String in
                // Set up again to know the recovery key (withVault doesn't keep it).
                Vault.eraseEverything()
                return try Vault.setUp(pin: pin, password: password)
            }()
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            expect(Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password) != nil, "changed")
            Vault.lockNow()
            expect(Vault.recover(recoveryKey: recovery, pin: "8888", password: password), "the same recovery key opens it")
            expect(PasswordVault.logins().count == 1, "all there")
            let lockBefore = try Data(contentsOf: lockFile(folder))
            let fresh = Vault.newRecoveryKey(pin: "8888", password: password)
            expect(fresh != nil, "a new recovery key")
            expect(Vault.isRecoveryKey(fresh ?? "") && !Vault.isRecoveryKey(recovery) && !Vault.isRecoveryKey(""), "only the new one is known as right")
            Vault.lockNow()
            expect(!Vault.recover(recoveryKey: recovery, pin: "9999", password: password), "the old one stops")
            // The old recovery key and the old lock (a backup) against today's files.
            let old = try JSONDecoder().decode(VaultCrypto.Lock.self, from: lockBefore)
            let oldKey = VaultCrypto.parseRecoveryKey(recovery).flatMap { VaultCrypto.open(old, recovery: $0) }
            let sealed = try Data(contentsOf: sealedFile(folder))
            expect(oldKey != nil && (try? VaultCrypto.open(sealed, with: oldKey!)) == nil, "the old recovery key's key opens nothing of today's")
            expect(Vault.recover(recoveryKey: fresh ?? "", pin: "9999", password: password) && PasswordVault.logins().count == 1, "the new one works, all there")
        }
    }

    test("New key: a recovery half swapped into the lock is never used; a new recovery key comes instead") {
        try withVault { folder in
            Vault.lockNow()
            let attacker = try VaultCrypto.makeRecoveryKey()
            guard var lock = Vault.readLock(), let pair = VaultCrypto.recoveryPair(attacker.bytes, salt: lock.recoverySalt) else { expect(false, "lock"); return }
            lock.recoveryPublic = pair.publicKey.rawRepresentation
            try JSONEncoder().encode(lock).write(to: lockFile(folder))
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password), "your codes still open it")
            let changed = Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password)
            expect(changed?.newRecoveryKey != nil, "a new recovery key given, not the swapped one used")
            Vault.lockNow()
            expect(!Vault.recover(recoveryKey: attacker.text, pin: "1111", password: password), "the attacker's recovery key opens nothing")
            expect(Vault.recover(recoveryKey: changed?.newRecoveryKey ?? "", pin: "1111", password: password), "the new one does")
        }
    }

    test("New key: a Vault from before gets a new key and a new recovery key when its codes change") {
        let folder = fm.temporaryDirectory.appendingPathComponent("vaultattack-\(UUID())", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        Vault.useFolder(folder)
        defer { Vault.useFolder(nil); try? fm.removeItem(at: folder) }
        let key = SymmetricKey(size: .bits256)
        let recovery = try VaultCrypto.makeRecoveryKey()
        let salt = try VaultCrypto.random(32), recoverySalt = try VaultCrypto.random(32)
        let old = VaultCrypto.Lock(rounds: 1000, salt: salt, byCodes: try VaultCrypto.wrap(key, with: try VaultCrypto.codesKey(pin: pin, password: password, salt: salt, rounds: 1000)),
                                   byRecovery: try VaultCrypto.wrap(key, with: VaultCrypto.recoveryKey(recovery.bytes, salt: recoverySalt)),
                                   recoverySalt: recoverySalt, created: Date(), changed: Date())
        var contents = Vault.Contents()
        contents.logins = [Vault.Login(host: "old.example", account: "me", password: "pw", modified: Date())]
        try VaultCrypto.seal(try JSONEncoder().encode(contents), with: key).write(to: sealedFile(folder))
        try JSONEncoder().encode(old).write(to: lockFile(folder))
        relaunch(folder)
        expect(Vault.unlock(pin: pin, password: password) && PasswordVault.logins().count == 1, "the old Vault opens")
        let changed = Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password)
        expect(changed?.newRecoveryKey != nil, "a new recovery key with the new key")
        Vault.lockNow()
        expect(!Vault.recover(recoveryKey: recovery.text, pin: "1111", password: password), "the old recovery key opens nothing now")
        expect(Vault.unlock(pin: "7777", password: password) && PasswordVault.logins().count == 1, "the new codes open it, all there")
        // An old Vault opened with its recovery key keeps that key, and gets the new kind of lock.
        Vault.lockNow()
        expect(Vault.recover(recoveryKey: changed?.newRecoveryKey ?? "", pin: "1212", password: password), "recovered")
        expect(Vault.readLock()?.recoveryPublic != nil && Vault.readLock()?.version == 2, "the new kind of lock")
    }

    test("New key: cut short by a crash after the lock was written, it finishes as it opens") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            let docID = UUID()
            expect(Vault.sealDocument(Data("doc".utf8), id: docID), "a document")
            let docURL = folder.appendingPathComponent("TheVault.documents").appendingPathComponent(docID.uuidString)
            let oldSealed = try Data(contentsOf: sealedFile(folder)), oldDoc = try Data(contentsOf: docURL)
            expect(Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password) != nil, "changed")
            Vault.lockNow()
            // As if it crashed after the new lock: the new copies still beside the old ones.
            try fm.moveItem(at: sealedFile(folder), to: sealedFile(folder).appendingPathExtension("next"))
            try fm.moveItem(at: docURL, to: docURL.appendingPathExtension("next"))
            try oldSealed.write(to: sealedFile(folder))
            try oldDoc.write(to: docURL)
            relaunch(folder)
            expect(Vault.unlock(pin: "7777", password: password), "opens")
            expect(PasswordVault.logins().count == 1, "the contents finished")
            expect(Vault.openDocument(docID) == Data("doc".utf8), "the document finished")
            expect(!fm.fileExists(atPath: sealedFile(folder).appendingPathExtension("next").path), "nothing left beside")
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
            expect(Vault.changeCodes(pin: "0000", password: password, newPIN: "1111", newPassword: password) == nil, "codes not changed without the right ones")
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

    // Round 1's fixes, each tried again.

    test("Round 1: after a crash mid-change, old codes open nothing and the new copies are never thrown away") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            let oldSealed = try Data(contentsOf: sealedFile(folder))
            expect(Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password) != nil, "changed")
            Vault.lockNow()
            try fm.moveItem(at: sealedFile(folder), to: sealedFile(folder).appendingPathExtension("next"))
            try oldSealed.write(to: sealedFile(folder))
            relaunch(folder)
            expect(!Vault.unlock(pin: pin, password: password), "the old codes don't open it")
            expect(fm.fileExists(atPath: sealedFile(folder).appendingPathExtension("next").path), "the new copy is still there")
            expect(Vault.unlock(pin: "7777", password: password) && PasswordVault.logins().count == 1, "the new codes open everything")
        }
    }

    test("Round 1: an old key (kept by Touch ID or the keychain) is known as old by the lock") {
        try withVault { folder in
            Vault.lockNow()
            relaunch(folder)
            Vault.eraseEverything()
            let recovery = try Vault.setUp(pin: pin, password: password)
            let before = try JSONDecoder().decode(VaultCrypto.Lock.self, from: Data(contentsOf: lockFile(folder)))
            let oldKey = VaultCrypto.parseRecoveryKey(recovery).flatMap { VaultCrypto.open(before, recovery: $0) }
            expect(oldKey.flatMap { VaultCrypto.isKey($0, of: before) } == true, "its own lock knows it")
            expect(Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password) != nil, "changed")
            let after = try JSONDecoder().decode(VaultCrypto.Lock.self, from: Data(contentsOf: lockFile(folder)))
            expect(oldKey.flatMap { VaultCrypto.isKey($0, of: after) } == false, "the new lock says no to it")
        }
    }

    test("Round 1: a new recovery key replaces the old only once you've kept it") {
        try withVault { folder in
            Vault.lockNow()
            relaunch(folder)
            Vault.eraseEverything()
            let recovery = try Vault.setUp(pin: pin, password: password)
            let lockBefore = try Data(contentsOf: lockFile(folder))
            let pending = Vault.prepareNewRecoveryKey(pin: pin, password: password)
            expect(pending != nil, "worked out")
            expect(try Data(contentsOf: lockFile(folder)) == lockBefore, "nothing changed yet")
            Vault.lockNow()
            expect(pending.map(Vault.commit) == false, "not put in use once locked")
            expect(Vault.recover(recoveryKey: recovery, pin: "8888", password: password), "the old one still works")
        }
    }

    test("Round 1: erasing keeps a sealed copy for a week, and it can be put back") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            Vault.eraseEverything()
            expect(!Vault.isSetUp, "erased")
            let copies = Vault.erasedCopies()
            expect(copies.count == 1, "one copy kept aside")
            expect(Vault.restoreErased(copies[0]), "put back")
            expect(Vault.isSetUp && Vault.unlock(pin: pin, password: password) && PasswordVault.logins().count == 1, "it opens as before")
            Vault.purgeErasedCopies()
        }
    }

    test("Erased with a new-key copy still waiting beside it: put back, it opens with everything in it") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            let waiting = sealedFile(folder).appendingPathExtension("next")
            try Data(contentsOf: sealedFile(folder)).write(to: waiting)
            Vault.eraseEverything()
            expect(!Vault.isSetUp && !fm.fileExists(atPath: waiting.path), "erased, the waiting copy too")
            guard let copy = Vault.erasedCopies().first else { return expect(false, "a copy kept aside") }
            expect(Vault.restoreErased(copy), "put back")
            expect(Vault.unlock(pin: pin, password: password) && PasswordVault.logins().count == 1, "it opens as before")
            Vault.purgeErasedCopies()
        }
    }

    test("Round 1: a time to stay open written into settings alone changes nothing") {
        try withVault { _ in
            UserDefaults.standard.set("day", forKey: Prefs.vaultUnlockPeriod)
            defer { UserDefaults.standard.removeObject(forKey: Prefs.vaultUnlockPeriod) }
            expect(VaultUnlockPeriod.current == .away, "not kept in The Vault: until you step away")
            expect(Vault.update { $0.unlockPeriod = "hour" }, "chosen inside")
            expect(VaultUnlockPeriod.current == .hour, "the shorter of the two")
            Vault.lockNow()
            expect(VaultUnlockPeriod.current == .away, "locked: nothing longer")
        }
    }

    test("Round 1: a link planted as a document is never written through") {
        try withVault { folder in
            let outside = folder.appendingPathComponent("outside.txt")
            try Data("keep me".utf8).write(to: outside)
            let id = UUID()
            let docs = folder.appendingPathComponent("TheVault.documents")
            try fm.createDirectory(at: docs, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: docs.appendingPathComponent(id.uuidString), withDestinationURL: outside)
            Vault.destroyDocument(id)
            Thread.sleep(forTimeInterval: 0.3)
            expect((try? Data(contentsOf: outside)) == Data("keep me".utf8), "what it pointed at is untouched")
        }
    }

    test("Round 1: documents and contents can't be swapped for each other") {
        try withVault { folder in
            let a = UUID(), b = UUID()
            expect(Vault.sealDocument(Data("A".utf8), id: a) && Vault.sealDocument(Data("B".utf8), id: b), "two documents")
            let docs = folder.appendingPathComponent("TheVault.documents")
            let dataA = try Data(contentsOf: docs.appendingPathComponent(a.uuidString))
            try dataA.write(to: docs.appendingPathComponent(b.uuidString))
            expect(Vault.openDocument(b) == nil, "A's file under B's name doesn't open")
            try dataA.write(to: sealedFile(folder))
            Vault.lockNow()
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password), "opens")
            expect(PasswordVault.logins().isEmpty && !Vault.update { _ in }, "a document as the contents is refused, not taken")
        }
    }

    test("Round 1: fingerprints stay the same through new codes") {
        try withVault { _ in
            let before = Vault.derivedKey(for: "breach check").map { $0.withUnsafeBytes { Data($0) } }
            expect(Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password) != nil, "changed")
            let after = Vault.derivedKey(for: "breach check").map { $0.withUnsafeBytes { Data($0) } }
            expect(before != nil && before == after, "the same")
        }
    }

    test("Round 1: two-factor codes stay on their own site, never a neighbour's") {
        try withVault { _ in
            let code = try OneTimeCodes.parse("JBSWY3DPEHPK3PXP", host: "mycorp.okta.com", account: "me")
            expect(OneTimeCodes.save(code), "saved")
            expect(OneTimeCodes.codes(for: "dev-1234.okta.com").isEmpty, "not on another customer's page")
            expect(OneTimeCodes.codes(for: "mycorp.okta.com").count == 1, "on its own")
            let plain = try OneTimeCodes.parse("JBSWY3DPEHPK3PXQ", host: "a.com", account: "me")
            expect(OneTimeCodes.save(plain), "saved")
            expect(OneTimeCodes.codes(for: "login.a.com").count == 1 && OneTimeCodes.codes(for: "www.a.com").count == 1, "on the site's own names")
            expect((try? OneTimeCodes.parse("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&algorithm=MD5", host: "a.com", account: "")) == nil, "an unknown kind is refused")
        }
        expect(Domains.site("bucket.s3.eu-west-2.amazonaws.com") == "bucket.s3.eu-west-2.amazonaws.com", "each S3 bucket its own site")
        expect(Domains.site("x.ondigitalocean.app") == "x.ondigitalocean.app", "each app its own site")
    }

    test("Round 1: a page can't make the strong password tiny") {
        let rules = PasswordRules.forField(host: "a.com", attribute: "max-length: 1;", fieldMaxLength: 2)
        expect(PasswordGenerator.make(following: rules).count >= 6, "6 or more")
    }

    test("Round 2: reopened from the kept key, The Vault is open only to read one fill") {
        try withVault { _ in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            expect(Vault.update { $0.unlockPeriod = "hour" }, "an hour, chosen inside")
            Vault.lockNow(keepForFilling: true)
            expect(Vault.reopenFromMemory(), "reopened for a fill")
            expect(Vault.isLocked && Vault.canRead, "locked to everything, readable for the fill")
            expect(Vault.read().logins.count == 1, "the fill can read its password")
            expect(!Vault.update { $0.unlockPeriod = "day" }, "nothing can be saved")
            expect(VaultUnlockPeriod.current == .away, "and no longer time applies")
            Vault.endFill()
            expect(!Vault.canRead, "shut again")
            expect(Vault.unlock(pin: pin, password: password) && VaultUnlockPeriod.current != .day, "the day was never kept")
        }
    }

    test("Round 2: an edited recovery salt is caught, never quietly sealed for a key that can't open it") {
        try withVault { folder in
            Vault.lockNow()
            relaunch(folder)
            Vault.eraseEverything()
            let recovery = try Vault.setUp(pin: pin, password: password)
            var lock = try JSONDecoder().decode(VaultCrypto.Lock.self, from: Data(contentsOf: lockFile(folder)))
            let realSalt = lock.recoverySalt
            lock.recoverySalt = Data(repeating: 7, count: 32)
            try JSONEncoder().encode(lock).write(to: lockFile(folder))
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password), "the codes still open it")
            _ = realSalt
            let changed = Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password)
            expect(changed?.newRecoveryKey != nil, "caught: a new recovery key is made and shown, not one quietly broken")
            expect(!Vault.recover(recoveryKey: recovery, pin: "8888", password: password), "the old one is no longer offered as working")
            expect(changed?.newRecoveryKey.map { Vault.recover(recoveryKey: $0, pin: "8888", password: password) } == true, "the new one works")
        }
    }

    test("Round 2: a lock with its key check taken out opens nothing the quick ways, until the codes put it back") {
        try withVault { folder in
            var lock = try JSONDecoder().decode(VaultCrypto.Lock.self, from: Data(contentsOf: lockFile(folder)))
            lock.keyCheck = nil
            try JSONEncoder().encode(lock).write(to: lockFile(folder))
            Vault.lockNow(keepForFilling: true)
            expect(!Vault.reopenFromMemory(), "the kept key isn't taken on trust")
            Vault.lockNow()
            relaunch(folder)
            expect(Vault.unlock(pin: pin, password: password), "the codes open it")
            let after = try JSONDecoder().decode(VaultCrypto.Lock.self, from: Data(contentsOf: lockFile(folder)))
            expect(after.keyCheck != nil, "and put the check back")
        }
    }

    test("Round 2: a new-key copy that can't be read just now is kept, not thrown away") {
        try withVault { folder in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved")
            let oldSealed = try Data(contentsOf: sealedFile(folder))
            expect(Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password) != nil, "changed")
            Vault.lockNow()
            let next = sealedFile(folder).appendingPathExtension("next")
            try fm.moveItem(at: sealedFile(folder), to: next)
            try oldSealed.write(to: sealedFile(folder))
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: next.path)
            relaunch(folder)
            _ = Vault.unlock(pin: "7777", password: password)
            expect(fm.fileExists(atPath: next.path), "kept while unreadable")
            Vault.lockNow()
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: next.path)
            relaunch(folder)
            expect(Vault.unlock(pin: "7777", password: password) && PasswordVault.logins().count == 1, "settled once it could be read")
        }
    }

    test("Round 2: erase keeps the wrong tries with the copy it made") {
        try withVault { _ in
            Vault.eraseEverything()
            Vault.keepTries(5, until: 99)
            let copy = Vault.erasedCopies()[0]
            expect(Vault.keptTries(copy).guesses == 5 && Vault.keptTries(copy).until == 99, "kept with the copy")
            Vault.purgeErasedCopies()
        }
    }

    test("Round 2: setting up never takes a longer time to stay open from the settings") {
        try withVault { folder in
            UserDefaults.standard.set("day", forKey: Prefs.vaultUnlockPeriod)
            defer { UserDefaults.standard.removeObject(forKey: Prefs.vaultUnlockPeriod) }
            Vault.lockNow()
            relaunch(folder)
            Vault.eraseEverything()
            _ = try Vault.setUp(pin: pin, password: password)
            expect(Vault.sealedUnlockPeriod == nil && VaultUnlockPeriod.current == .away, "until you step away")
            Vault.purgeErasedCopies()
        }
    }

    test("Round 2: once everything is sealed with what it is, an older file without it doesn't open") {
        let key = SymmetricKey(size: .bits256)
        let old = try VaultCrypto.seal(Data("old".utf8), with: key)
        expect((try? VaultCrypto.open(old, with: key, context: "document x")) != nil, "before: still opens")
        expect((try? VaultCrypto.open(old, with: key, context: "document x", legacy: false)) == nil, "after: refused")
        try withVault { _ in
            Vault.sealContextsEverywhere()
            expect(Vault.read().contextsEverywhere == true, "marked inside The Vault")
        }
    }

    test("Round 2: links and hard links are never written through, and only real folders count as erased copies") {
        try withVault { folder in
            let outside = folder.appendingPathComponent("outside.txt")
            try Data("keep me".utf8).write(to: outside)
            let docs = folder.appendingPathComponent("TheVault.documents")
            try fm.createDirectory(at: docs, withIntermediateDirectories: true)
            let id = UUID()
            try fm.linkItem(at: outside, to: docs.appendingPathComponent(id.uuidString))
            Vault.destroyDocument(id)
            Thread.sleep(forTimeInterval: 0.3)
            expect((try? Data(contentsOf: outside)) == Data("keep me".utf8), "a hard link's other name is untouched")
            let elsewhere = folder.appendingPathComponent("elsewhere", isDirectory: true)
            try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: folder.appendingPathComponent("Erased Vault 2000-01-01"), withDestinationURL: elsewhere)
            expect(Vault.erasedCopies().isEmpty, "a link isn't an erased copy")
        }
    }

    test("Round 3: passwords saved while The Vault was erased don't stop a restore; they're moved in") {
        try withVault { _ in
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret-Pass"), "saved in The Vault")
            Vault.eraseEverything()
            let copy = Vault.erasedCopies()[0]
            expect(PasswordVault.save(host: "new.example", account: "me", password: "Another-pass-1"), "saved the old way since")
            expect(Vault.restoreErased(copy), "put back all the same")
            expect(Vault.unlock(pin: pin, password: password), "opens with its codes")
            expect(Set(PasswordVault.logins().map(\.host)) == ["bank.example", "new.example"], "both there")
            Vault.purgeErasedCopies()
        }
    }

    test("Round 3: changing codes while open only to fill leaves it shut") {
        try withVault { _ in
            Vault.lockNow(keepForFilling: true)
            expect(Vault.reopenFromMemory(), "open to fill")
            expect(Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password) != nil, "changed")
            expect(Vault.isLocked && !Vault.canRead, "shut, not opened fully behind a locked door")
        }
    }

    test("Round 3: a recovery check from before the salt keeps your written recovery key through new codes") {
        try withVault { folder in
            Vault.lockNow()
            relaunch(folder)
            Vault.eraseEverything()
            let recovery = try Vault.setUp(pin: pin, password: password)
            var lock = try JSONDecoder().decode(VaultCrypto.Lock.self, from: Data(contentsOf: lockFile(folder)))
            guard let key = VaultCrypto.parseRecoveryKey(recovery).flatMap({ VaultCrypto.open(lock, recovery: $0) }), let publicKey = lock.recoveryPublic else {
                expect(false, "opened"); return
            }
            lock.recoveryCheck = Data(HMAC<SHA256>.authenticationCode(for: Data("Ufolio The Vault recovery public".utf8) + publicKey, using: key))
            try JSONEncoder().encode(lock).write(to: lockFile(folder))
            relaunch(folder)
            let changed = Vault.changeCodes(pin: pin, password: password, newPIN: "7777", newPassword: password)
            expect(changed != nil && changed?.newRecoveryKey == nil, "no new recovery key needed")
            expect(Vault.recover(recoveryKey: recovery, pin: "8888", password: password), "the written one still works")
        }
    }

    test("Round 2: two-factor codes stay on their own port") {
        try withVault { _ in
            let code = try OneTimeCodes.parse("JBSWY3DPEHPK3PXP", host: "a.com", account: "me")
            expect(OneTimeCodes.save(code), "saved")
            expect(OneTimeCodes.codes(for: "a.com:8443").isEmpty, "not on another port")
            expect(OneTimeCodes.codes(for: "a.com").count == 1, "on its own")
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
