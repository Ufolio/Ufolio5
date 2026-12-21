import CryptoKit
import Foundation

/// The Vault: codes, recovery key, moving in what was saved before, and nothing readable while locked.
/// Each test keeps The Vault in a folder of its own, never Ufolio's real one.
func registerTheVaultTests() {
    let fm = FileManager.default
    let pin = "4821", password = "Correct-Horse-9-Battery"

    func withVaultFolder(_ body: (URL) throws -> Void) rethrows {
        let folder = fm.temporaryDirectory.appendingPathComponent("thevault-\(UUID())", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        Vault.useFolder(folder)
        defer { Vault.useFolder(nil); try? fm.removeItem(at: folder) }
        try body(folder)
    }

    test("The Vault: code and password rules") {
        expect(VaultCrypto.isValidPIN("0000"), "four digits")
        expect(!VaultCrypto.isValidPIN("123"), "three digits")
        expect(!VaultCrypto.isValidPIN("12a4"), "a letter")
        expect(!VaultCrypto.isValidPIN("١٢٣٤"), "other scripts' digits")
        expect(VaultCrypto.passwordNeeds(password).isEmpty, "a good password")
        expect(!VaultCrypto.passwordNeeds("Short-9").isEmpty, "too short")
        expect(!VaultCrypto.passwordNeeds("nouppercase-123456").isEmpty, "no capital")
        expect(!VaultCrypto.passwordNeeds("NoNumberHere-abcdef").isEmpty, "no number")
        expect(!VaultCrypto.passwordNeeds("NoSymbolHere123456").isEmpty, "no symbol")
    }

    test("The Vault: sealed contents open with their key only, and any change is caught") {
        let key = SymmetricKey(size: .bits256)
        let sealed = try VaultCrypto.seal(Data("top secret".utf8), with: key)
        expect(String(data: try VaultCrypto.open(sealed, with: key), encoding: .utf8) == "top secret", "opens")
        expect(sealed.range(of: Data("top secret".utf8)) == nil, "not readable as it is")
        expect((try? VaultCrypto.open(sealed, with: SymmetricKey(size: .bits256))) == nil, "another key fails")
        var tampered = sealed
        tampered[tampered.count - 5] ^= 0x01
        expect((try? VaultCrypto.open(tampered, with: key)) == nil, "a changed byte fails")
        let again = try VaultCrypto.seal(Data("top secret".utf8), with: key)
        expect(again != sealed, "sealed fresh each time")
    }

    test("The Vault: a lock file changed to ask for billions of rounds is refused, not worked through") {
        let lock = VaultCrypto.Lock(rounds: .max, salt: Data(count: 32), byCodes: Data(), byRecovery: Data(),
                                    recoverySalt: Data(count: 32), created: Date(), changed: Date())
        let start = Date()
        expect(VaultCrypto.open(lock, pin: pin, password: password) == nil, "refused")
        expect(Date().timeIntervalSince(start) < 5, "at once")
    }

    test("The Vault: recovery keys read back however they're typed") {
        let made = try VaultCrypto.makeRecoveryKey()
        expect(made.bytes.count == 20, "160 bits")
        expect(VaultCrypto.parseRecoveryKey(made.text) == made.bytes, "as shown")
        expect(VaultCrypto.parseRecoveryKey(made.text.lowercased().replacingOccurrences(of: "-", with: " ")) == made.bytes, "lower case, spaces")
        expect(VaultCrypto.parseRecoveryKey(made.text.replacingOccurrences(of: "0", with: "O").replacingOccurrences(of: "1", with: "I")) == made.bytes, "O for 0, I for 1")
        expect(VaultCrypto.parseRecoveryKey("ABCD") == nil, "too short")
        expect(VaultCrypto.parseRecoveryKey(made.text + "X") == nil, "too long")
    }

    test("The Vault: setting up moves passwords in, and the old files go for good") {
        try withVaultFolder { folder in
            expect(PasswordVault.save(host: "example.com", account: "dan", password: "hunter2"), "saved the old way")
            expect(fm.fileExists(atPath: folder.appendingPathComponent("Passwords.vault").path), "old vault there")
            expect((try? Vault.setUp(pin: "12", password: password)) == nil, "a weak code is refused")
            let recovery = try Vault.setUp(pin: pin, password: password)
            expect(VaultCrypto.parseRecoveryKey(recovery) != nil, "recovery key given")
            expect(Vault.isSetUp && !Vault.isLocked, "set up and open")
            expect(!fm.fileExists(atPath: folder.appendingPathComponent("Passwords.vault").path), "old vault gone")
            expect(!fm.fileExists(atPath: folder.appendingPathComponent("Vault.key").path), "old key gone")
            let sealed = try Data(contentsOf: folder.appendingPathComponent("TheVault.sealed"))
            expect(sealed.range(of: Data("hunter2".utf8)) == nil && sealed.range(of: Data("example.com".utf8)) == nil, "nothing readable on disk")
            let login = PasswordVault.logins(for: "example.com").first
            expect(login.flatMap { PasswordVault.password(for: $0) } == "hunter2", "the password moved in")
            expect((try? Vault.setUp(pin: pin, password: password)) == nil, "can't be set up twice")
        }
    }

    test("The Vault: locked, nothing can be read or changed") {
        try withVaultFolder { _ in
            _ = try Vault.setUp(pin: pin, password: password)
            expect(PasswordVault.save(host: "bank.example", account: "me", password: "s3cret"), "saved while open")
            expect(VaultItems.save(VaultItem(kind: .pin, title: "Door")), "an item saved")
            Vault.lockNow()
            expect(Vault.isLocked, "locked")
            expect(PasswordVault.logins().isEmpty, "no logins while locked")
            expect(VaultItems.all().isEmpty, "no items while locked")
            expect(!PasswordVault.save(host: "other.example", account: "x", password: "y"), "no saving while locked")
            expect(!Vault.unlock(pin: "0000", password: password), "wrong code")
            expect(!Vault.unlock(pin: pin, password: password + "x"), "wrong password")
            expect(Vault.isLocked, "still locked")
            expect(Vault.unlock(pin: pin, password: password), "right codes")
            expect(PasswordVault.logins().count == 1 && VaultItems.all().count == 1, "all there, nothing extra")
        }
    }

    test("The Vault: the recovery key opens it with new codes; changing codes keeps everything") {
        try withVaultFolder { _ in
            let recovery = try Vault.setUp(pin: pin, password: password)
            expect(VaultItems.save(VaultItem(kind: .note, title: "Plans")), "saved")
            Vault.lockNow()
            let newPassword = "Another-Long-Pass-77"
            expect(!Vault.recover(recoveryKey: "AAAA-BBBB", pin: "1111", password: newPassword), "a wrong key")
            expect(Vault.recover(recoveryKey: recovery, pin: "1111", password: newPassword), "recovered")
            expect(VaultItems.all().first?.title == "Plans", "contents kept")
            Vault.lockNow()
            expect(!Vault.unlock(pin: pin, password: password), "old codes stop working")
            expect(Vault.unlock(pin: "1111", password: newPassword), "new codes work")
            expect(Vault.changeCodes(pin: "1111", password: newPassword, newPIN: "2222", newPassword: password) != nil, "changed")
            expect(Vault.newRecoveryKey(pin: "2222", password: password + "x") == nil, "not without the codes")
            let fresh = Vault.newRecoveryKey(pin: "2222", password: password)
            expect(fresh != nil, "a new recovery key")
            Vault.lockNow()
            expect(Vault.unlock(pin: "2222", password: password), "changed codes work")
            Vault.lockNow()
            expect(!Vault.recover(recoveryKey: recovery, pin: "3333", password: password), "the old recovery key stops working")
            expect(Vault.recover(recoveryKey: fresh ?? "", pin: "3333", password: password), "the new one works")
            Vault.lockNow()   // as if the Mac slept while new codes were being worked out
            expect(Vault.changeCodes(pin: "3333", password: password, newPIN: "4444", newPassword: password) != nil && Vault.isLocked,
                   "codes changed as it locked leave it locked")
        }
    }

    test("The Vault: erasing leaves nothing behind") {
        try withVaultFolder { folder in
            _ = try Vault.setUp(pin: pin, password: password)
            Vault.eraseEverything()
            expect(!Vault.isSetUp && !Vault.isLocked, "gone")
            expect(((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("TheVault") }.isEmpty, "no files")
        }
    }
}
