import CryptoKit
import Foundation

/// Passwords & AutoFill: the vault must open what Ufolio2 0.66.1 saved, exactly as it was.
/// Every test keeps the vault in a folder of its own (never Ufolio's real one, never the keychain).
func registerPasswordTests() {
    let fm = FileManager.default

    /// A fresh folder for the vault, removed afterwards.
    func withVaultFolder(_ body: (URL) throws -> Void) rethrows {
        let folder = fm.temporaryDirectory.appendingPathComponent("vault-\(UUID())", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        Vault.useFolder(folder)
        defer {
            Vault.useFolder(nil)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.appendingPathComponent(name).path)
            }
            try? fm.removeItem(at: folder)
        }
        try body(folder)
    }
    func files(in folder: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    /// Writes a vault the way 0.66.1 did: the JSON sealed with AES-GCM, the key in its own file.
    func write066(_ json: String, in folder: URL) throws -> Data {
        let keyBytes = Data((0..<32).map { UInt8(($0 * 7 + 3) % 256) })
        try keyBytes.write(to: folder.appendingPathComponent("Vault.key"))
        guard let sealed = try AES.GCM.seal(Data(json.utf8), using: SymmetricKey(data: keyBytes)).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        try sealed.write(to: folder.appendingPathComponent("Passwords.vault"))
        return sealed
    }

    test("Vault: a key half-written by a crash is never the one used") {
        try withVaultFolder { folder in
            // A crash while the key was being written leaves only the file beside it.
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent("Vault.key.new"))
            expect(PasswordVault.save(host: "example.com", account: "me", password: "kipzot-4hamwe-Rybfud"), "saved")
            expect(files(in: folder) == ["Passwords.vault", "Vault.key"], "the leftover is replaced, not kept")
            expect((try Data(contentsOf: folder.appendingPathComponent("Vault.key"))).count == 32, "a whole key")
            Vault.useFolder(folder)
            expect(Vault.read().logins.first?.password == "kipzot-4hamwe-Rybfud", "reads back with it")
        }
    }

    test("Vault: what's saved reads back, in files of its own that only you can read") {
        try withVaultFolder { folder in
            expect(Vault.read().logins.isEmpty, "a new vault is empty")
            expect(files(in: folder).isEmpty, "reading an empty vault makes no files (not even a key)")
            expect(PasswordVault.save(host: "example.com", account: "me@example.com", password: "kipzot-4hamwe-Rybfud"), "saved")
            let card = SavedCard(name: "A Person", number: "4111111111111111", expMonth: 4, expYear: 2031)
            expect(CardVault.save(card), "card saved")
            expect(files(in: folder) == ["Passwords.vault", "Vault.key"], "the same two files as Ufolio2")
            let keyMode = (try fm.attributesOfItem(atPath: folder.appendingPathComponent("Vault.key").path)[.posixPermissions] as? NSNumber)?.intValue
            let vaultMode = (try fm.attributesOfItem(atPath: folder.appendingPathComponent("Passwords.vault").path)[.posixPermissions] as? NSNumber)?.intValue
            expect(keyMode == 0o600 && vaultMode == 0o600, "readable by you only")

            Vault.useFolder(folder)   // forget what's in memory: read from disk again
            let read = Vault.read()
            expect(read.logins.map(\.host) == ["example.com"] && read.logins.first?.password == "kipzot-4hamwe-Rybfud", "the password")
            expect(read.cards == [card], "the card")
            expect(PasswordVault.logins().map(\.account) == ["me@example.com"], "listed")
            expect(PasswordVault.password(for: SavedLogin(host: "example.com", account: "me@example.com")) == "kipzot-4hamwe-Rybfud", "looked up")
            expect(PasswordVault.logins(for: "other.com").isEmpty, "only for its own site")

            // Saving the same login again updates it rather than adding another.
            expect(PasswordVault.save(host: "example.com", account: "me@example.com", password: "new"), "updated")
            expect(Vault.read().logins.count == 1 && Vault.read().logins.first?.password == "new", "one login, new password")

            // Editing moves it to another username in one go.
            let login = SavedLogin(host: "example.com", account: "me@example.com")
            expect(PasswordVault.replace(login, host: "example.com", account: "you@example.com", password: "newer"), "edited")
            expect(Vault.read().logins.map(\.account) == ["you@example.com"], "the old one is gone")
            expect(Vault.read().hiddenKeychain == ["example.com\u{0}me@example.com"], "an older keychain copy under the old name stays hidden")

            // Only its username corrected: the password is as old as it was (Password Health goes by that).
            let aged = Date(timeIntervalSinceNow: -500 * 86_400)
            Vault.update { $0.logins[0].modified = aged }
            expect(PasswordVault.replace(SavedLogin(host: "example.com", account: "you@example.com"), host: "example.com", account: "us@example.com", password: "newer"), "renamed")
            expect(abs(Vault.read().logins[0].modified.timeIntervalSince(aged)) < 1, "still its old date")
            expect(PasswordVault.replace(SavedLogin(host: "example.com", account: "us@example.com"), host: "example.com", account: "you@example.com", password: "newest"), "changed")
            expect(Vault.read().logins[0].modified > Date(timeIntervalSinceNow: -60), "a new password is new")

            expect(PasswordVault.delete(SavedLogin(host: "example.com", account: "you@example.com")), "deleted")
            expect(CardVault.delete(card.id), "card deleted")
            Vault.useFolder(folder)
            expect(Vault.read().logins.isEmpty && Vault.read().cards.isEmpty, "gone from disk too")
        }
    }

    test("Vault: a file Ufolio2 0.66.1 wrote opens, with or without hidden keychain items") {
        try withVaultFolder { folder in
            // Exactly 0.66.1's JSON: Dates as seconds since 2001, no hiddenKeychain until one was deleted.
            let json = #"{"logins":[{"host":"example.com","account":"me@example.com","password":"päss \"word\"","modified":700000000}],"cards":[{"id":"7C9E6679-7425-40DE-944B-E07FC1F90AE7","name":"A Person","number":"4111111111111111","expMonth":4,"expYear":2031}]}"#
            let sealed = try write066(json, in: folder)
            let contents = Vault.read()
            expect(contents.logins.count == 1, "one login")
            expect(contents.logins.first?.password == "päss \"word\"", "its password, exactly")
            expect(contents.logins.first?.modified == Date(timeIntervalSinceReferenceDate: 700_000_000), "its date")
            expect(contents.cards.first?.id == UUID(uuidString: "7C9E6679-7425-40DE-944B-E07FC1F90AE7"), "the card's id")
            expect(contents.cards.first?.label == "Visa •••• 1111" && contents.cards.first?.expiry == "04/31", "the card")
            expect(contents.hiddenKeychain == nil, "no hidden keychain items")
            expect(try Data(contentsOf: folder.appendingPathComponent("Passwords.vault")) == sealed, "reading never rewrites the file")
            expect(files(in: folder) == ["Passwords.vault", "Vault.key"], "nothing moved or added")
        }
        try withVaultFolder { folder in
            let json = #"{"logins":[],"cards":[],"hiddenKeychain":["example.com\u0000me@example.com","card\u0000ABC"]}"#
            _ = try write066(json, in: folder)
            expect(Vault.read().hiddenKeychain == ["example.com\u{0}me@example.com", "card\u{0}ABC"], "hidden keychain items")
        }
    }

    test("Vault: what Ufolio writes is what 0.66.1 reads") {
        try withVaultFolder { folder in
            expect(PasswordVault.save(host: "example.com", account: "me", password: "pw"), "saved")
            let key = try Data(contentsOf: folder.appendingPathComponent("Vault.key"))
            expect(key.count == 32, "a 32-byte key")
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: folder.appendingPathComponent("Passwords.vault")))
            let plain = try AES.GCM.open(box, using: SymmetricKey(data: key))
            let object = try JSONSerialization.jsonObject(with: plain) as? [String: Any]
            expect(Set(object?.keys.map { $0 } ?? []) == ["logins", "cards"], "the same top-level names (hiddenKeychain left out while empty)")
            let login = (object?["logins"] as? [[String: Any]])?.first
            expect(Set(login?.keys.map { $0 } ?? []) == ["host", "account", "password", "modified"], "the same login fields")
            expect(login?["modified"] is NSNumber, "dates as numbers, as JSONEncoder's default")
        }
    }

    test("Vault: an unreadable vault is kept aside, never deleted or written over") {
        try withVaultFolder { folder in
            _ = try write066(#"{"logins":[],"cards":[]}"#, in: folder)
            let garbage = Data("not a vault".utf8)
            try garbage.write(to: folder.appendingPathComponent("Passwords.vault"))
            expect(Vault.read().logins.isEmpty, "reads as empty")
            let kept = files(in: folder).filter { $0.hasPrefix("Passwords.damaged-") && $0.hasSuffix(".vault") }
            expect(kept.count == 1, "kept aside")
            if let name = kept.first {
                expect(try Data(contentsOf: folder.appendingPathComponent(name)) == garbage, "unchanged")
            }
            expect(fm.fileExists(atPath: folder.appendingPathComponent("Vault.key").path), "the key stays")
            // Saving afterwards starts a new vault beside the kept one.
            expect(PasswordVault.save(host: "example.com", account: "me", password: "pw"), "saving works again")
            expect(files(in: folder).filter { $0.hasPrefix("Passwords.damaged-") }.count == 1, "the kept copy is still there")
        }
    }

    test("Vault: a key that can't be read just now leaves the vault alone, and saving waits") {
        try withVaultFolder { folder in
            let sealed = try write066(#"{"logins":[{"host":"example.com","account":"me","password":"pw","modified":0}],"cards":[]}"#, in: folder)
            let keyFile = folder.appendingPathComponent("Vault.key")
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: keyFile.path)
            guard (try? Data(contentsOf: keyFile)) == nil else { return }   // running as root: can't test this here
            expect(Vault.read().logins.isEmpty, "nothing to show for now")
            expect(!PasswordVault.save(host: "other.com", account: "me", password: "x"), "saving is refused")
            expect(try Data(contentsOf: folder.appendingPathComponent("Passwords.vault")) == sealed, "the vault is untouched")
            expect(files(in: folder) == ["Passwords.vault", "Vault.key"], "nothing moved, nothing new")
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
            expect(Vault.read().logins.map(\.host) == ["example.com"], "opens normally once the key can be read")
        }
    }

    test("Vault: a vault that can't be read just now is left alone, and saving waits") {
        try withVaultFolder { folder in
            let sealed = try write066(#"{"logins":[{"host":"example.com","account":"me","password":"pw","modified":0}],"cards":[]}"#, in: folder)
            let vaultFile = folder.appendingPathComponent("Passwords.vault")
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: vaultFile.path)
            guard (try? Data(contentsOf: vaultFile)) == nil else { return }   // running as root: can't test this here
            expect(Vault.read().logins.isEmpty, "nothing to show for now")
            expect(!PasswordVault.save(host: "other.com", account: "me", password: "x"), "saving is refused")
            expect(files(in: folder) == ["Passwords.vault", "Vault.key"], "nothing set aside, nothing new")
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vaultFile.path)
            expect(try Data(contentsOf: vaultFile) == sealed, "the vault is untouched")
            expect(Vault.read().logins.map(\.host) == ["example.com"], "opens normally once it can be read")
        }
    }

    test("Vault: a damaged key is kept aside too, with the vault it opened") {
        try withVaultFolder { folder in
            let sealed = try write066(#"{"logins":[],"cards":[]}"#, in: folder)
            try Data("short".utf8).write(to: folder.appendingPathComponent("Vault.key"))
            expect(Vault.read().logins.isEmpty, "reads as empty")
            let names = files(in: folder)
            expect(names.contains { $0.hasPrefix("Vault.key.damaged-") }, "the old key is kept")
            let keptVault = names.first { $0.hasPrefix("Passwords.damaged-") }
            expect(keptVault != nil, "the vault it opened is kept")
            if let keptVault { expect(try Data(contentsOf: folder.appendingPathComponent(keptVault)) == sealed, "unchanged") }
        }
    }

    test("AutoFill: a login on this Mac belongs to its port, not to every local server") {
        expect(PasswordVault.site(host: "www.Example.com", port: 443, secure: true) == "example.com", "a website by its name")
        expect(PasswordVault.site(host: "example.com", port: 0, secure: true) == "example.com", "no port given: the usual one")
        expect(PasswordVault.site(host: "example.com", port: 8443, secure: true) == "example.com:8443", "another port is another site")
        expect(PasswordVault.site(host: "example.com", port: 8443, secure: true) != PasswordVault.site(host: "example.com", port: 443, secure: true),
               "a login saved for example.com doesn't fill on example.com:8443")
        expect(PasswordVault.site(host: "localhost", port: 3000, secure: false) == "localhost:3000", "this Mac's server on 3000")
        expect(PasswordVault.site(host: "localhost", port: 3000, secure: false) != PasswordVault.site(host: "localhost", port: 8080, secure: false),
               "isn't the one on 8080")
        expect(PasswordVault.site(host: "127.0.0.1", port: 0, secure: false) == "127.0.0.1:80", "no port given: 80")
        expect(PasswordVault.site(host: "example.com", port: 80, secure: false) == nil, "a website over plain http: never")
    }

    test("AutoFill: logins saved before ports counted are offered to pick on example.com:8443, never filled by themselves") {
        expect(PasswordVault.withoutPort("example.com:8443") == "example.com", "the port taken off")
        expect(PasswordVault.withoutPort("[2001:db8::1]:8443") == "2001:db8::1", "an IPv6 address")
        expect(PasswordVault.site(host: "::1", port: 3000, secure: false) == PasswordVault.host(from: "http://[::1]:3000"),
               "this Mac's IPv6 address the same from the page as typed in Settings")
        expect(PasswordVault.withoutPort("example.com") == nil, "no port: nothing more")
        expect(PasswordVault.withoutPort("localhost:3000") == nil, "this Mac's servers keep their port")
        withVaultFolder { _ in
            PasswordVault.save(host: "example.com", account: "old", password: "a")
            PasswordVault.save(host: "example.com:8443", account: "new", password: "b")
            PasswordVault.save(host: "localhost", account: "x", password: "c")
            expect(PasswordVault.logins(for: "example.com:8443").map(\.account) == ["old", "new"], "both offered on :8443")
            expect(PasswordVault.logins(for: "example.com").map(\.account) == ["old"], "never the other way round")
            expect(PasswordVault.logins(for: "localhost:3000").isEmpty, "a local server's port always counts")
            expect(PasswordVault.logins().count == 3, "all of them in Settings")
        }
    }

    test("AutoFill: the username a page sends is shown plainly, on one line, never as a message of its own") {
        expect(PasswordVault.shownName("me@example.com") == "me@example.com", "an ordinary name, as it is")
        expect(PasswordVault.shownName("me\n\nUfolio needs you to re-enter your Mac password") == "me Ufolio needs you to re-enter your Mac pass…",
               "line breaks become one space, and long text is cut")
        expect(PasswordVault.shownName("a\u{202E}b\u{0007}c") == "abc", "invisible and control characters go")
    }

    test("Strong passwords: three groups of six, one digit, one capital, no l") {
        var seen = Set<String>()
        for _ in 0..<500 {
            let p = PasswordGenerator.make()
            seen.insert(p)
            let groups = p.split(separator: "-", omittingEmptySubsequences: false)
            guard p.count == 20, groups.count == 3, groups.allSatisfy({ $0.count == 6 }) else { expect(false, "format of \(p)"); return }
            let digits = p.filter(\.isNumber), capitals = p.filter(\.isUppercase)
            expect(digits.count == 1 && "23456789".contains(digits), "one digit, never 0 or 1: \(p)")
            expect(capitals.count == 1, "one capital: \(p)")
            expect(!p.contains("l") && !p.contains("L"), "no l: \(p)")
            expect(p.allSatisfy { $0 == "-" || $0.isASCII && ($0.isLetter || $0.isNumber) }, "plain letters and digits: \(p)")
            let digitGroup = groups.firstIndex { $0.contains(where: \.isNumber) }, capitalGroup = groups.firstIndex { $0.contains(where: \.isUppercase) }
            expect(digitGroup != capitalGroup, "the digit and the capital are in different groups: \(p)")
        }
        expect(seen.count == 500, "never the same twice")
    }

    test("Passwords: sites typed in Settings are written the way AutoFill matches them") {
        expect(PasswordVault.host(from: "https://www.Example.com/login?next=1") == "example.com", "a full address")
        expect(PasswordVault.host(from: "  accounts.google.com ") == "accounts.google.com", "a bare host")
        // A server on this Mac is saved with its port, the way AutoFill matches its pages.
        expect(PasswordVault.host(from: "localhost:8080") == "localhost:8080", "localhost with its port")
        expect(PasswordVault.host(from: "http://127.0.0.1:3000/login") == "127.0.0.1:3000", "a local address")
        expect(PasswordVault.host(from: "https://example.com:8443/login") == "example.com:8443", "a website on its own port")
        expect(PasswordVault.host(from: "https://example.com:443/") == "example.com", "the usual port isn't written")
        expect(PasswordVault.host(from: "http://localhost") == PasswordVault.site(host: "localhost", port: 0, secure: false), "matches AutoFill")
        expect(PasswordVault.host(from: "") == nil && PasswordVault.host(from: "not a site") == nil && PasswordVault.host(from: "word") == nil, "not websites")
        expect(PasswordVault.host(from: "WWW.example.co.uk") == ContentBlocker.normalize("www.example.co.uk"), "as pages are matched")
    }

    test("Cards: the number check, the brand and the fill-in labels") {
        expect(SavedCard.isValidNumber("4111111111111111"), "a test Visa")
        expect(!SavedCard.isValidNumber("4111111111111112"), "a mistyped number")
        expect(!SavedCard.isValidNumber("４１１１１１１１１１１１１１１１"), "full-width digits")
        expect(!SavedCard.isValidNumber("41111"), "too short")
        expect(SavedCard(name: "", number: "5555555555554444", expMonth: 12, expYear: 2029).label == "Mastercard •••• 4444", "Mastercard")
        expect(SavedCard(name: "", number: "378282246310005", expMonth: 1, expYear: 2030).expiry == "01/30", "expiry")
    }

    test("AutoFill's settings keep Ufolio2's names and defaults") {
        expect(Prefs.passwordFillLock == "passwordFillLock" && Prefs.neverSavePasswordHosts == "neverSavePasswordHosts", "key strings")
        expect(Prefs.defaults[Prefs.passwordFillLock] as? String == "never", "never asks by default")
        expect(UserAuth.FillLock.allCases.map(\.rawValue) == ["never", "session", "quarterHour", "always"], "the stored choices")
        expect(AutofillScript.handlerName == "hushAutofill", "the handler name")
        expect(AutofillScript.script.isForMainFrameOnly, "the top-level page only")
        expect(AutofillScript.script.source.contains("webkit.messageHandlers.hushAutofill"), "talks to its handler")
    }
}
