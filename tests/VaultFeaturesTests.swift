import CryptoKit
import Foundation

/// The Vault's newer features: two-factor codes, passkeys, Breach Alerts, Password Health, the
/// rules-aware generator, importing, throwaway email and documents. Nothing here reaches the network:
/// every service is answered by the test.
func registerVaultFeaturesTests() {
    let fm = FileManager.default
    let pin = "4821", password = "Correct-Horse-9-Battery"

    func withVault(setUp: Bool = true, _ body: (URL) throws -> Void) throws {
        let folder = fm.temporaryDirectory.appendingPathComponent("vaultfeatures-\(UUID())", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        Vault.useFolder(folder)
        defer { Vault.useFolder(nil); try? fm.removeItem(at: folder) }
        if setUp { _ = try Vault.setUp(pin: pin, password: password) }
        try body(folder)
    }

    /// Runs async code to the end (the tests run on a plain thread, never the main actor).
    func wait<T>(_ body: @escaping () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<T, Error>!
        Task.detached {
            do { result = .success(try await body()) } catch { result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try result.get()
    }

    // MARK: Two-factor codes

    test("2FA: the codes match RFC 6238's own test values") {
        let sha1 = Data("12345678901234567890".utf8)
        let sha256 = Data("12345678901234567890123456789012".utf8)
        let sha512 = Data("1234567890123456789012345678901234567890123456789012345678901234".utf8)
        let t59 = Date(timeIntervalSince1970: 59)
        expect(OneTimeCodes.totp(secret: sha1, time: t59, digits: 8) == "94287082", "SHA-1 at 59s")
        expect(OneTimeCodes.totp(secret: sha256, time: t59, algorithm: .sha256, digits: 8) == "46119246", "SHA-256 at 59s")
        expect(OneTimeCodes.totp(secret: sha512, time: t59, algorithm: .sha512, digits: 8) == "90693936", "SHA-512 at 59s")
        expect(OneTimeCodes.totp(secret: sha1, time: Date(timeIntervalSince1970: 1111111109), digits: 8) == "07081804", "leading zero kept")
        expect(OneTimeCodes.totp(secret: sha1, time: Date(timeIntervalSince1970: 20000000000), digits: 8) == "65353130", "far future")
    }

    test("2FA: setup links and pasted secrets are read the way sites write them") {
        let code = try OneTimeCodes.parse("otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub&digits=6&period=30", host: "github.com")
        expect(code.issuer == "GitHub" && code.account == "octocat" && code.digits == 6, "label and issuer")
        expect(code.secret == Data("Hello!".utf8) + Data([0xde, 0xad, 0xbe, 0xef]), "base32 secret")
        expect(try OneTimeCodes.parse("jbsw y3dp ehpk 3pxp").secret == code.secret, "spaces and lowercase don't matter")
        expect((try? OneTimeCodes.parse("otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP")) == nil, "counter-based codes are turned down")
        do { _ = try OneTimeCodes.parse("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&digits=5"); expect(false, "five digits taken") }
        catch { expect(error as? OneTimeCodes.Problem == .unusual, "five digits: not called counter-based") }
        expect((try? OneTimeCodes.parse("ABC")) == nil, "a secret too short to be real")
        let again = try OneTimeCodes.parse(code.setupURL)
        expect(again.secret == code.secret && again.issuer == "GitHub" && again.account == "octocat", "a code's own setup link reads back")
        expect(code.secondsLeft(at: Date(timeIntervalSince1970: 61)) == 29, "countdown")
    }

    // MARK: Passkeys

    test("Passkeys: only the page's own site, over https") {
        let page = URL(string: "https://login.example.com/signin")!
        expect(PasskeyAuthenticator.mayUse(rpID: "example.com", origin: page), "a parent that's the site")
        expect(PasskeyAuthenticator.mayUse(rpID: "login.example.com", origin: page), "its own host")
        expect(!PasskeyAuthenticator.mayUse(rpID: "com", origin: page), "never a bare suffix")
        expect(!PasskeyAuthenticator.mayUse(rpID: "other.com", origin: page), "never another site")
        expect(!PasskeyAuthenticator.mayUse(rpID: "co.uk", origin: URL(string: "https://bank.co.uk")!), "never a country suffix")
        expect(!PasskeyAuthenticator.mayUse(rpID: "example.com", origin: URL(string: "http://example.com")!), "not over plain http")
        expect(PasskeyAuthenticator.mayUse(rpID: "localhost", origin: URL(string: "http://localhost:3000")!), "localhost for developers")
        expect(!PasskeyAuthenticator.mayUse(rpID: "example.com", origin: URL(string: "https://example.com.evil.net")!), "not a look-alike")
    }

    test("Passkeys: what's made and signed is what a site checks") {
        let origin = URL(string: "https://example.com")!
        let challenge = Data((0..<32).map { UInt8($0) })
        let (passkey, reg) = try PasskeyAuthenticator.register(origin: origin, rpID: "example.com", rpName: "Example", userName: "dan",
                                                               userDisplayName: "Dan", userHandle: Data([9, 9]), challenge: challenge,
                                                               algorithms: [-8, -7, -257], excluding: [], existing: [], verified: true)
        // The client data names the real origin and the challenge.
        let client = try JSONSerialization.jsonObject(with: reg.clientDataJSON) as! [String: Any]
        expect(client["type"] as? String == "webauthn.create" && client["origin"] as? String == "https://example.com", "client data")
        expect(PasskeyAuthenticator.fromBase64url(client["challenge"] as! String) == challenge, "challenge echoed")
        // authData: the site's hash, flags with "attested data", and the credential id inside.
        let auth = reg.authenticatorData
        expect(auth.prefix(32) == Data(SHA256.hash(data: Data("example.com".utf8))), "rpIdHash")
        expect(auth[32] & 0x41 == 0x41, "user present + attested data")
        expect(auth[32] & 0x04 == 0x04, "user verified when it was checked")
        expect(auth[32] & 0x18 == 0, "never backup eligible or backed up: The Vault stays on this Mac")
        expect(auth.subdata(in: 37..<53) == PasskeyAuthenticator.aaguid && auth.subdata(in: 53..<55) == Data([0, 16]) && auth.subdata(in: 55..<71) == reg.credentialID, "credential id")
        expect(reg.attestationObject.prefix(1) == Data([0xa3]), "attestation is a three-entry map")
        expect(PasskeyAuthenticator.coseKey(try P256.Signing.PrivateKey(rawRepresentation: passkey.privateKey).publicKey).prefix(3) == Data([0xa5, 0x01, 0x02]), "COSE EC2 key")

        // Signing in: the signature verifies with the public key the site was given.
        let signIn = Data([7, 7, 7])
        let found = PasskeyAuthenticator.candidates(rpID: "example.com", origin: origin, allowed: [], in: [passkey])
        expect(found.count == 1, "found for its site")
        expect(PasskeyAuthenticator.candidates(rpID: "example.com", origin: URL(string: "https://evil.com")!, allowed: [], in: [passkey]).isEmpty, "not for another")
        let assertion = try PasskeyAuthenticator.assert(with: passkey, origin: origin, rpID: "example.com", challenge: signIn, verified: false)
        expect(assertion.authenticatorData[32] & 0x04 == 0, "not verified when it wasn't checked")
        let publicKey = try P256.Signing.PublicKey(derRepresentation: reg.publicKeyDER)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: assertion.signature)
        expect(publicKey.isValidSignature(signature, for: assertion.authenticatorData + Data(SHA256.hash(data: assertion.clientDataJSON))), "signature verifies")
        expect(assertion.userHandle == Data([9, 9]), "user handle")

        expect((try? PasskeyAuthenticator.register(origin: origin, rpID: "example.com", rpName: "", userName: "", userDisplayName: "",
                                                   userHandle: Data(), challenge: challenge, algorithms: [-257], excluding: [], existing: [], verified: true)) == nil,
               "RSA-only sites are told no")
        expect((try? PasskeyAuthenticator.register(origin: origin, rpID: "example.com", rpName: "", userName: "", userDisplayName: "",
                                                   userHandle: Data(), challenge: challenge, algorithms: [], excluding: [passkey.credentialID],
                                                   existing: [passkey], verified: true)) == nil, "not made twice")
    }

    test("Passkeys: CBOR encodes the canonical way") {
        expect(CBOR.int(-7).encoded == Data([0x26]), "-7")
        expect(CBOR.int(24).encoded == Data([0x18, 24]), "24")
        expect(CBOR.int(500).encoded == Data([0x19, 0x01, 0xf4]), "500")
        expect(CBOR.text("fmt").encoded == Data([0x63, 0x66, 0x6d, 0x74]), "text")
        expect(CBOR.bytes(Data(repeating: 1, count: 32)).encoded.prefix(2) == Data([0x58, 32]), "bytes")
    }

    // MARK: Breach Alerts

    test("Breach Alerts: only 5 characters of the hash leave the Mac") {
        let (prefix, suffix) = BreachCheck.hashParts("password")
        expect(prefix == "5BAA6" && suffix == "1E4C9B93F3F0682250B6CF8331B7EE68FD8", "SHA-1 split")
        let range = "0018A45C4D1DEF81644B54AB7F969B88D65:1\r\n1E4C9B93F3F0682250B6CF8331B7EE68FD8:9545824\r\nFFFF:0"
        expect(BreachCheck.count(of: suffix, in: range) == 9545824, "found")
        expect(BreachCheck.count(of: "ABC", in: range) == 0, "not found")
    }

    test("Breach Alerts: checked once a week, one request per prefix, results kept when offline") {
        nonisolated(unsafe) var asked: [String] = []
        let saved = BreachCheck.fetchRange
        defer { BreachCheck.fetchRange = saved }
        let askedLock = NSLock()   // asked from several requests at once
        BreachCheck.fetchRange = { prefix in
            askedLock.withLock { asked.append(prefix) }
            return prefix == "5BAA6" ? "1E4C9B93F3F0682250B6CF8331B7EE68FD8:42" : ""
        }
        let key = SymmetricKey(size: .bits256)
        let now = Date()
        let logins = [Vault.Login(host: "a.com", account: "x", password: "password", modified: now),
                      Vault.Login(host: "b.com", account: "y", password: "password", modified: now),
                      Vault.Login(host: "c.com", account: "z", password: "Vq8-strong-Unique", modified: now)]
        let first = try wait { await BreachCheck.checkAll(logins: logins, previous: [], key: key, now: now) }
        expect(first.filter { $0.timesSeen == 42 }.count == 2 && first.count == 3, "both copies found, the other clean")
        expect(asked.count == 2, "the shared prefix was asked once")
        expect(!first[0].fingerprint.contains("password"), "nothing readable kept")
        asked = []
        let second = try wait { await BreachCheck.checkAll(logins: logins, previous: first, key: key, now: now.addingTimeInterval(3600)) }
        expect(asked.isEmpty && second == first, "not asked again within a week")
        var changed = logins
        changed[2].password = "password"
        _ = try wait { await BreachCheck.checkAll(logins: changed, previous: first, key: key, now: now.addingTimeInterval(3600)) }
        expect(asked == ["5BAA6"], "a changed password is checked again")
        BreachCheck.fetchRange = { _ in throw URLError(.notConnectedToInternet) }
        let offline = try wait { await BreachCheck.checkAll(logins: logins, previous: first, key: key, now: now.addingTimeInterval(30 * 86400)) }
        expect(offline == first, "offline: the last answer stands")
    }

    // MARK: Password Health

    test("Password Health: weak, reused, breached and old, worst first") {
        let now = Date()
        let old = now.addingTimeInterval(-400 * 86400)
        let logins = [
            Vault.Login(host: "bank.com", account: "me", password: "kT7-pq9vZ-mwx4rB", modified: now),
            Vault.Login(host: "shop.com", account: "me", password: "Summer2024!", modified: now),
            Vault.Login(host: "forum.com", account: "me", password: "Summer2024!", modified: old),
            Vault.Login(host: "www.news.com", account: "me", password: "gh5-Qw2rt-Lp8zx", modified: now),
            Vault.Login(host: "login.news.com", account: "me", password: "gh5-Qw2rt-Lp8zx", modified: now),
            Vault.Login(host: "mail.com", account: "me", password: "nG4-xc8Vb-q2Wty", modified: now),
        ]
        let breaches = [BreachCheck.Result(host: "mail.com", account: "me", fingerprint: "", timesSeen: 3, checked: now)]
        let reports = PasswordHealth.reports(for: logins, breaches: breaches, now: now)
        expect(reports.first?.host == "mail.com" && reports.first?.issues == [.breached], "breached first")
        let forum = reports.first { $0.host == "forum.com" }
        expect(forum?.issues == [.reused, .weak, .old] && forum?.sharedWith == ["shop.com"], "reused, weak and old")
        expect(!reports.contains { $0.host.hasSuffix("news.com") }, "the same password on one site's addresses isn't reuse")
        expect(!reports.contains { $0.host == "bank.com" }, "a strong unique password has no report")
        expect(PasswordHealth.score(reports, total: logins.count) == 50, "score")
        expect(PasswordHealth.changePasswordURL(for: "bank.com")?.absoluteString == "https://bank.com/.well-known/change-password", "change link")
    }

    test("Password Health: strength isn't fooled by length alone") {
        expect(PasswordHealth.strength(of: "password123") == .weak, "common word + digits")
        expect(PasswordHealth.strength(of: "aaaaaaaaaaaaaaaa") == .weak, "one character repeated")
        expect(PasswordHealth.strength(of: "qwertyuiop12345") == .weak, "keyboard runs")
        expect(PasswordHealth.strength(of: "dropbox2024dropbox", host: "dropbox.com") == .weak, "the site's own name")
        expect(PasswordHealth.strength(of: PasswordGenerator.make()) == .strong, "Ufolio's own")
        expect(PasswordHealth.strength(of: "Tr0ub4dor&3") >= .fair, "a decent one")
    }

    // MARK: Generator

    test("Generator: follows the page's passwordrules") {
        let rules = PasswordRules.parse("required: upper; required: digit; required: [!#]; allowed: lower; minlength: 10; maxlength: 12; max-consecutive: 2;")
        expect(rules.minLength == 10 && rules.maxLength == 12 && rules.required.count == 3 && rules.maxConsecutive == 2, "parsed")
        for _ in 0..<200 {
            let p = PasswordGenerator.make(following: rules)
            expect(PasswordGenerator.accepts(p, rules), "accepted: \(p)")
        }
        let digitsOnly = PasswordRules.parse("required: digit; minlength: 6; maxlength: 6;")
        let pin = PasswordGenerator.make(following: digitsOnly)
        expect(pin.count == 6 && pin.allSatisfy(\.isNumber), "a six-digit passcode site")
        let noHyphen = PasswordRules.parse("required: lower; required: upper; required: digit; allowed: [_];")
        expect(!PasswordGenerator.make(following: noHyphen).contains("-"), "no hyphen where it isn't allowed")
        let short = PasswordRules.forField(host: "x.com", attribute: nil, fieldMaxLength: 12)
        expect(PasswordGenerator.make(following: short).count <= 12, "the field's maxlength")
        expect(PasswordGenerator.make(following: PasswordRules()).count == 20, "no rules: Ufolio's usual")
        let weird = PasswordRules.parse("required: []-]; allowed: lower, digit; nonsense: 4; minlength: x;")
        expect(weird.required.first == Set("]-"), "a ] first in a custom set")
        let huge = PasswordRules.parse("required: digit; minlength: 999999999999;")
        expect(PasswordGenerator.make(following: huge).count <= 128, "a page's huge minlength is capped")
    }

    // MARK: Import

    test("Import: Chrome's CSV, with commas, quotes and line breaks in it") {
        let csv = "name,url,username,password,note\n" +
            "Example,https://www.example.com/login,dan@x.com,\"pa,ss\"\"word\",\"line one\nline two\"\n" +
            "App,android://abc@com.app/,dan,secret,\n" +
            ",,,,\n" +
            "Example,https://www.example.com/,dan@x.com,\"pa,ss\"\"word\",\n"
        let plan = try VaultImport.plan(data: Data(csv.utf8), existing: Vault.Contents())
        expect(plan.source == .chrome, "recognised")
        expect(plan.logins.count == 1 && plan.logins[0].host == "example.com" && plan.logins[0].password == "pa,ss\"word", "quoted fields")
        expect(plan.skipped == 1 && plan.alreadySaved == 1, "app logins skipped, the repeat counted once")
    }

    test("Import: Safari's CSV brings its two-factor codes") {
        let csv = "Title,URL,Username,Password,Notes,OTPAuth\r\n" +
            "github.com (octo),https://github.com/,octo,hunter2-long-Pass,,otpauth://totp/GitHub:octo?secret=JBSWY3DPEHPK3PXP&issuer=GitHub\r\n"
        let plan = try VaultImport.plan(data: Data(("\u{FEFF}" + csv).utf8), existing: Vault.Contents())
        expect(plan.source == .safari && plan.logins.count == 1 && plan.codes.count == 1, "login and code")
        expect(plan.codes.first?.host == "github.com" && plan.codes.first?.account == "octo", "code tied to the login")
    }

    test("Import: Firefox's dates decide conflicts; nothing older replaces something newer") {
        let now = Date()
        var existing = Vault.Contents()
        existing.logins = [Vault.Login(host: "a.com", account: "me", password: "old", modified: now.addingTimeInterval(-86400)),
                           Vault.Login(host: "b.com", account: "me", password: "fresh", modified: now)]
        let newer = Int(now.addingTimeInterval(-60).timeIntervalSince1970 * 1000)
        let older = Int(now.addingTimeInterval(-90 * 86400).timeIntervalSince1970 * 1000)
        let csv = "\"url\",\"username\",\"password\",\"httpRealm\",\"formActionOrigin\",\"guid\",\"timeCreated\",\"timeLastUsed\",\"timePasswordChanged\"\n" +
            "\"https://a.com\",\"me\",\"new\",,\"\",\"{1}\",\"1\",\"1\",\"\(newer)\"\n" +
            "\"https://b.com\",\"me\",\"stale\",,\"\",\"{2}\",\"1\",\"1\",\"\(older)\"\n"
        let plan = try VaultImport.plan(data: Data(csv.utf8), existing: existing)
        expect(plan.source == .firefox && plan.conflicts.count == 1 && plan.alreadySaved == 1, "only the newer one counts as an update")
        try withVault { _ in
            Vault.update { $0 = existing }
            VaultImport.apply(plan)
            expect(Vault.read().logins.first { $0.host == "a.com" }?.password == "old", "nothing replaced unless you choose to")
            VaultImport.apply(plan, replacing: true)
            let after = Vault.read().logins
            expect(after.first { $0.host == "a.com" }?.password == "new", "the newer import wins when you choose")
            expect(after.first { $0.host == "b.com" }?.password == "fresh", "an older export never overwrites")
        }
    }

    test("Import: Bitwarden's JSON brings logins, cards, notes and addresses") {
        let json = """
        {"encrypted":false,"items":[
          {"type":1,"name":"Site","login":{"username":"me","password":"pw-123-long","totp":"JBSWY3DPEHPK3PXP","uris":[{"uri":"https://site.com/x"}]}},
          {"type":2,"name":"Wi-Fi","notes":"router pass"},
          {"type":3,"name":"Visa","card":{"cardholderName":"D H","number":"4111 1111 1111 1111","expMonth":"7","expYear":"29"}},
          {"type":4,"name":"Home","identity":{"firstName":"Dan","lastName":"H","postalCode":"AB1 2CD","email":"d@x.com"}}
        ]}
        """
        let plan = try VaultImport.plan(data: Data(json.utf8), existing: Vault.Contents())
        expect(plan.logins.count == 1 && plan.codes.count == 1 && plan.cards.count == 1 && plan.items.count == 2, plan.summary)
        expect(plan.cards.first?.expYear == 2029 && plan.cards.first?.digits == "4111111111111111", "card")
        expect(plan.items.first { $0.kind == .identity }?.value(for: "name") == "Dan H", "address")
        expect((try? VaultImport.plan(data: Data("{\"encrypted\":true}".utf8), existing: Vault.Contents())) == nil, "encrypted export explained")
        expect((try? VaultImport.plan(data: Data("a,b\n1,2".utf8), existing: Vault.Contents())) == nil, "no password column")
    }

    test("Import: passwords kept exactly, the newer of two kept, and no made-up dates") {
        let csv = "name,url,username,password\nA,https://a.com/,me, ends with a space \n"
        expect(try VaultImport.plan(data: Data(csv.utf8), existing: Vault.Contents()).logins.first?.password == " ends with a space ", "spaces are part of a password")
        let json = """
        {"encrypted":false,"items":[
          {"type":1,"name":"Old","login":{"username":"me","password":"old-one-123","passwordRevisionDate":"2021-03-03T12:34:56Z","totp":"JBSWY3DPEHPK3PXP","uris":[{"uri":"https://www.site.com/"}]}},
          {"type":1,"name":"New","login":{"username":"me","password":"new-one-456","passwordRevisionDate":"2024-03-03T12:34:56.789Z","totp":"JBSWY3DPEHPK3PXP","uris":[{"uri":"https://site.com/"}]}},
          {"type":3,"name":"Card","card":{"cardholderName":"D H","number":"4111111111111111"}},
          {"type":3,"name":"Card again","card":{"cardholderName":"D H","number":"4111 1111 1111 1111"}}
        ]}
        """
        let plan = try VaultImport.plan(data: Data(json.utf8), existing: Vault.Contents())
        expect(plan.logins.map(\.password) == ["new-one-456"], "the newer password, not the first one")
        expect((plan.logins.first?.modified ?? .distantPast) > Date(timeIntervalSince1970: 1_700_000_000), "with its date")
        expect(plan.codes.count == 1 && plan.cards.count == 1, "the same code and card once: \(plan.summary)")
        expect(plan.cards.first?.expMonth == 0 && plan.cards.first?.expYear == 0, "no expiry in the file, none made up")
    }

    test("Import: hosts from whatever the export wrote") {
        expect(VaultImport.host(from: "example.com") == "example.com", "bare host")
        expect(VaultImport.host(from: "HTTPS://www.Example.com/a?b") == "example.com", "full address, as AutoFill keeps it")
        expect(VaultImport.host(from: "https://example.com:8443/") == "example.com:8443", "a port kept")
        expect(VaultImport.host(from: "android://x@com.app") == nil, "app")
        expect(VaultImport.host(from: "androidapp://com.app,https://a.com/x,https://b.com") == "a.com", "several in one cell: the first website")
        expect(VaultImport.host(from: "My Bank") == nil, "a title isn't a host")
        expect(VaultImport.date("1700000000000") == Date(timeIntervalSince1970: 1_700_000_000), "Firefox milliseconds")
    }

    // MARK: Throwaway email (Guerrilla Mail)

    test("Throwaway email: the site gets the alias, a session that ended is opened again, and burning empties it") {
        let saved = EmailAliases.send
        defer { EmailAliases.send = saved }
        nonisolated(unsafe) var sent: [[String: String]] = [], live = Set<String>(), made = 0, inbox = "", deleted = false
        let mails = #"{"mail_id":1,"mail_from":"no-reply@guerrillamail.com","mail_timestamp":0},"#
            + #"{"mail_id":"7","mail_from":"a@shop.test","mail_subject":"You&#039;re in","mail_excerpt":"Hi","mail_timestamp":"1700000000","mail_read":0}"#
        EmailAliases.send = { request in
            expect(request.url?.query == nil && request.url?.scheme == "https", "nothing in the address")
            var form = URLComponents()
            form.percentEncodedQuery = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            let f = Dictionary(uniqueKeysWithValues: (form.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            sent.append(f)
            func answer(_ text: String) -> (Int, Data) { (200, Data(text.utf8)) }
            if f["f"] == "set_email_user" {
                made += 1; inbox = f["email_user"] ?? ""; live = ["s\(made)"]
                return answer(#"{"alias":"124rd1b+eq4r06","email_addr":"\#(inbox)@guerrillamailblock.com","sid_token":"s\#(made)"}"#)
            }
            let on = live.contains(f["sid_token"] ?? "")
            switch f["f"] ?? "" {
            case "get_email_list":
                if !on { return answer(#"{"error":"Please call get_email_address or set_email_user first"}"#) }
                return answer(#"{"email":"\#(inbox)@guerrillamailblock.com","list":["# + (deleted ? "" : mails) + "]}")
            case "fetch_email": return answer(on && f["email_id"] == "7" ? #"{"mail_id":7,"mail_body":"<p>Your code is <b>482913</b></p>"}"# : "false")
            case "del_email":
                deleted = Set(f.filter { $0.key.hasPrefix("email_ids[") }.values) == ["1", "7"]
                return answer("{}")
            case "forget_me": return answer("true")
            default: return (500, Data())
            }
        }
        let alias = try wait { try await EmailAliases.create(for: "shop.example.co.uk") }
        expect(alias.address == "124rd1b+eq4r06@guerrillamailblock.com" && !alias.address.contains(alias.inbox), "the alias, never the inbox's name")
        expect(alias.host == "example.co.uk", "remembered by site")
        live = []   // the session ends, unused for 18 minutes
        let list = try wait { try await EmailAliases.messages(for: alias) }
        expect(made == 2 && sent.filter { $0["f"] == "set_email_user" }.allSatisfy { $0["email_user"] == alias.inbox && $0["sid_token"] == nil }, "opened again by name")
        expect(list.map(\.subject) == ["You're in"] && list.first?.received == Date(timeIntervalSince1970: 1_700_000_000), "its email, not the welcome")
        guard let first = list.first else { return }
        let body = try wait { try await EmailAliases.body(of: first, in: alias) }
        expect(EmailAliases.confirmationCode(in: body) == "482913", "its words: \(body)")
        var old = first
        old.id = "99"
        let gone = old
        do { _ = try wait { try await EmailAliases.body(of: gone, in: alias) }; expect(false, "an email that's gone") }
        catch { expect(error as? EmailAliases.Problem == .gone, "said to be gone") }
        try wait { try await EmailAliases.deleteRemote(alias) }
        expect(deleted && sent.last?["f"] == "forget_me", "its emails deleted, then the address let go")
        expect(!sent.contains { $0.values.contains { $0.contains("example") } || $0["ip"] != nil || $0["agent"] != nil }, "nothing of the site or you is sent")
    }

    test("Throwaway email: codes and confirm links found in what arrives") {
        expect(EmailAliases.confirmationCode(in: "Hi!\nYour verification code is 482913.\nThanks, £2500 off") == "482913", "near the word code")
        expect(EmailAliases.confirmationCode(in: "Order 2024-11-02 total $1999") == nil, "dates and prices aren't codes")
        let html = "<html><head><style>p{}</style></head><body><p>Welcome&nbsp;&amp; hi</p><a href=\"https://x.com/confirm?t=1\">Confirm</a><img src=\"https://track.me/p.gif\"></body></html>"
        let text = EmailAliases.plainText(fromHTML: html)
        expect(text.contains("Welcome & hi") && !text.contains("track.me") && !text.contains("p{}"), "markup and pictures gone")
        expect(EmailAliases.confirmLink(in: text)?.absoluteString == "https://x.com/confirm?t=1", "confirm link kept")
        expect(EmailAliases.plainText(fromHTML: "<HEADER>Hi</HEADER><br/>there<SCRIPT>x()</SCRIPT><!-- no --><A HREF='https://y.com/a'>Go</a>")
               == "Hi\nthere https://y.com/a Go", "any case; a header isn't a head")
        expect(EmailAliases.plainText(fromHTML: "a < b and c") == "a < b and c", "a < with no > is a word")
        let start = Date()
        for trap in ["<", "<!--", "<a ", "<style"] { _ = EmailAliases.plainText(fromHTML: String(repeating: trap, count: 100_000)) }
        expect(Date().timeIntervalSince(start) < 5, "an email of unclosed tags is read in a moment: \(Date().timeIntervalSince(start))s")
    }

    // MARK: Documents

    test("Documents: sealed with The Vault's key, unreadable when locked, destroyed when deleted") {
        try withVault { folder in
            let secret = Data("PASSPORT 123456789".utf8)
            let doc = try VaultDocuments.add(secret, name: "passport.pdf", type: "com.adobe.pdf")
            let file = folder.appendingPathComponent("TheVault.documents").appendingPathComponent(doc.id.uuidString)
            let onDisk = try Data(contentsOf: file)
            expect(onDisk.range(of: Data("PASSPORT".utf8)) == nil, "encrypted on disk")
            expect(VaultDocuments.contents(of: doc) == secret, "opens while unlocked")
            expect(VaultDocuments.all().first?.isPDF == true, "listed with its type")
            Vault.lockNow()
            expect(VaultDocuments.contents(of: doc) == nil, "nothing while locked")
            expect((try? VaultDocuments.add(secret, name: "x", type: "public.data")) == nil, "can't add while locked")
            expect(Vault.unlock(pin: pin, password: password), "unlock")
            expect(VaultDocuments.delete(doc.id) && !fm.fileExists(atPath: file.path), "deleted for good")
            _ = try VaultDocuments.add(secret, name: "b", type: "public.data")
            Vault.eraseEverything()
            expect(!fm.fileExists(atPath: folder.appendingPathComponent("TheVault.documents").path), "Erase Everything takes them too")
        }
    }

    test("Documents: tidying up never touches them when The Vault's list can't be read") {
        try withVault { folder in
            let doc = try VaultDocuments.add(Data("PASSPORT".utf8), name: "passport.pdf", type: "com.adobe.pdf")
            let documents = folder.appendingPathComponent("TheVault.documents"), file = documents.appendingPathComponent(doc.id.uuidString)
            let stray = documents.appendingPathComponent(UUID().uuidString)
            try Data("left by a crash".utf8).write(to: stray)
            let old = Date(timeIntervalSinceNow: -7200)
            for url in [file, stray] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }

            Vault.lockNow()
            Vault.tidyDocuments()
            expect(fm.fileExists(atPath: file.path) && fm.fileExists(atPath: stray.path), "nothing goes while it's locked")

            // Open, with its file gone for a moment (a disk that's slow to wake): the list read is empty, not the truth.
            expect(Vault.unlock(pin: pin, password: password), "unlock")
            let sealed = folder.appendingPathComponent("TheVault.sealed"), aside = folder.appendingPathComponent("aside")
            expect(fm.fileExists(atPath: sealed.path), "the sealed file is where this test thinks")
            try fm.moveItem(at: sealed, to: aside)
            Vault.tidyDocuments()
            expect(fm.fileExists(atPath: file.path), "kept while the list can't be read")
            try fm.moveItem(at: aside, to: sealed)

            Vault.tidyDocuments()
            expect(fm.fileExists(atPath: file.path) && !fm.fileExists(atPath: stray.path), "only the stray one goes")
            expect(VaultDocuments.contents(of: doc) == Data("PASSPORT".utf8), "and the document still opens")
        }
    }

    test("Vault: the new kinds of thing survive locking, and older files still open") {
        try withVault { _ in
            let code = try OneTimeCodes.parse("JBSWY3DPEHPK3PXP", host: "a.com", account: "me")
            expect(OneTimeCodes.save(code), "saved")
            Vault.lockNow()
            expect(OneTimeCodes.all().isEmpty, "hidden while locked")
            expect(Vault.unlock(pin: pin, password: password), "unlock")
            expect(OneTimeCodes.codes(for: "login.a.com").first?.secret == code.secret, "found by site after unlocking")
        }
        // A vault written before these fields existed reads as before.
        let old = #"{"logins":[{"host":"a.com","account":"me","password":"p","modified":0}],"cards":[]}"#
        let contents = try JSONDecoder().decode(Vault.Contents.self, from: Data(old.utf8))
        expect(contents.logins.count == 1 && contents.passkeys == nil && contents.oneTimeCodes == nil, "older contents decode")
    }

    test("Quick fill: locked for being left alone, it reopens without codes; locked fully, it doesn't") {
        try withVault { _ in
            Vault.update { $0.logins = [Vault.Login(host: "a.com", account: "me", password: "pw", modified: Date())] }
            Vault.lockNow(keepForFilling: true)
            expect(Vault.isLocked && Vault.canReopenFromMemory, "locked, key kept aside")
            expect(Vault.read().logins.isEmpty, "nothing readable while locked")
            expect(Vault.loginsKeptForFilling(for: "a.com").map(\.account) == ["me"], "usernames listed for AutoFill")
            // Open only to read the fill: still locked to everything else (Round 2).
            expect(Vault.reopenFromMemory() && Vault.isLocked && Vault.canRead && Vault.read().logins.first?.password == "pw", "reopened for the fill")
            Vault.lockNow()
            expect(!Vault.canReopenFromMemory && Vault.loginsKeptForFilling(for: "a.com").isEmpty && !Vault.reopenFromMemory(), "a full lock drops it")
            expect(!Vault.isRememberedOnThisMac && !Vault.rememberOnThisMac(pin: pin, password: password), "tests never touch the keychain")
        }
    }
}
