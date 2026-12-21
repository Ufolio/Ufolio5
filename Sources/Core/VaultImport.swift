import Foundation

/// Bringing passwords, cards, notes and two-factor codes into The Vault from another browser or
/// password manager, from the file it exports:
///
/// - Chrome, Edge, Brave, Opera, Arc: Passwords › Export (CSV)
/// - Safari and Apple's Passwords app: File › Export All Passwords (CSV, with two-factor codes)
/// - Firefox: Passwords › ⋯ › Export (CSV)
/// - 1Password: File › Export (CSV)
/// - Bitwarden: Tools › Export Vault (CSV or unencrypted JSON, which brings cards and notes too)
/// - Anything else with columns named something like URL, Username and Password
///
/// Nothing is saved until you've seen what will come in. The exported file holds every password
/// in plain text, so once it's imported you're asked whether to move it to the Bin.
enum VaultImport {
    enum Source: String, CaseIterable {
        case chrome, safari, firefox, onePassword, bitwarden, bitwardenJSON, generic
        var title: String {
            switch self {
            case .chrome: "Chrome"
            case .safari: "Safari or Passwords"
            case .firefox: "Firefox"
            case .onePassword: "1Password"
            case .bitwarden, .bitwardenJSON: "Bitwarden"
            case .generic: "a spreadsheet"
            }
        }
    }

    enum Problem: Error, Equatable {
        case unreadable
        /// It's a file Ufolio can't read (1Password's .1pux, or an encrypted Bitwarden export).
        case unsupported(String)
        /// No column looked like a password.
        case noPasswords
    }

    /// What a file holds, before anything's saved.
    struct Plan {
        var source: Source
        var logins: [Vault.Login] = []
        var cards: [SavedCard] = []
        var items: [VaultItem] = []
        var codes: [OneTimeCode] = []
        /// Logins already in The Vault exactly as they are: left alone.
        var alreadySaved = 0
        /// Logins in The Vault with a different password: the newer one is kept (the import's date if
        /// it gives one, otherwise what's in The Vault, so an old export never overwrites a fresh change).
        var conflicts: [(saved: Vault.Login, imported: Vault.Login)] = []
        /// Rows with no site or password (app logins from Android, empty rows): counted, not brought in.
        var skipped = 0
        /// Passwords and cards with something the file alone still has: notes, a two-factor code that can't be read, or a
        /// different password with no date to say which is newer. Said before the export goes to the Bin.
        var leftOut = 0

        var isEmpty: Bool { logins.isEmpty && cards.isEmpty && items.isEmpty && codes.isEmpty && conflicts.isEmpty }
        var summary: String {
            var parts: [String] = []
            func add(_ n: Int, _ one: String, _ many: String) { if n > 0 { parts.append("\(n) \(n == 1 ? one : many)") } }
            add(logins.count, "password", "passwords")
            add(conflicts.count, "password that differs from what’s saved", "passwords that differ from what’s saved")
            add(cards.count, "card", "cards")
            add(codes.count, "two-factor code", "two-factor codes")
            add(items.count, "note", "notes")
            return parts.isEmpty ? "Nothing new to import" : parts.joined(separator: ", ")
        }
    }

    // MARK: Reading a file

    static func plan(file: URL, existing: Vault.Contents) throws -> Plan {
        let ext = file.pathExtension.lowercased()
        if ext == "1pux" { throw Problem.unsupported("1Password’s .1pux files can’t be read yet. In 1Password, choose File › Export and pick CSV instead.") }
        // Turned down before it's read: any file reads as Latin-1 text, so a film picked by mistake was read whole and
        // gone through character by character as if it were a spreadsheet. (A big export is a few megabytes.)
        if let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 64 * 1024 * 1024 { throw Problem.unreadable }
        guard let data = try? Data(contentsOf: file) else { throw Problem.unreadable }
        return try plan(data: data, existing: existing)
    }

    static func plan(data: Data, existing: Vault.Contents) throws -> Plan {
        // Exports are UTF-8, sometimes with a byte-order mark; older Windows ones are Latin-1.
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw Problem.unreadable }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var plan: Plan
        if trimmed.hasPrefix("{") {
            plan = try bitwardenJSON(trimmed)
        } else {
            // Only line breaks off the end: the last row's password could end with a space.
            plan = try csv(text.trimmingCharacters(in: .newlines))
        }
        return merge(plan, into: existing)
    }

    /// Sorts what was read into new, already saved and changed, against what's in The Vault.
    static func merge(_ read: Plan, into existing: Vault.Contents) -> Plan {
        var plan = read
        plan.logins = []
        // The same login twice in one file (Chrome exports www and non-www separately): once, with the newer password
        // where the file has dates (the first was taken, even when it was the old one).
        var order: [String] = [], newest: [String: Vault.Login] = [:]
        for login in read.logins {
            let key = login.host + "\u{0}" + login.account
            if let earlier = newest[key] {
                plan.alreadySaved += 1
                if login.modified > earlier.modified { newest[key] = login }
                else if login.modified == earlier.modified, login.password != earlier.password { plan.leftOut += 1 }
            } else {
                order.append(key)
                newest[key] = login
            }
        }
        // Looked up by site and username, not searched for each row: a big export against a big Vault compared every
        // row with every login (millions of comparisons before the preview showed).
        var savedByKey: [String: Vault.Login] = [:]
        for saved in existing.logins where savedByKey[saved.host + "\u{0}" + saved.account] == nil {
            savedByKey[saved.host + "\u{0}" + saved.account] = saved
        }
        for login in order.compactMap({ newest[$0] }) {
            if let saved = savedByKey[login.host + "\u{0}" + login.account] {
                // Changed only when the export says its password is newer: Chrome, Safari and 1Password exports carry
                // no dates, and counting those as "updated" promised changes that were never made.
                if saved.password != login.password, login.modified != .distantPast, login.modified > saved.modified {
                    plan.conflicts.append((saved, login))
                } else {
                    plan.alreadySaved += 1
                    if saved.password != login.password, login.modified == .distantPast { plan.leftOut += 1 }
                }
            } else {
                plan.logins.append(login)
            }
        }
        // Notes and details already here (the same export brought in again) aren't added twice.
        // Nor the same one twice in the file itself, and looked up rather than searched for each one.
        var savedItems = Set((existing.items ?? []).map { Self.sameness($0) })
        plan.items = read.items.filter { savedItems.insert(Self.sameness($0)).inserted }
        // Nor the same card or code twice in the file itself (a login's two entries each bring its code).
        var cards = Set(existing.cards.map(\.digits))
        plan.cards = read.cards.filter { cards.insert($0.digits).inserted }
        var secrets = Set((existing.oneTimeCodes ?? []).map(\.secret))
        plan.codes = read.codes.filter { secrets.insert($0.secret).inserted }
        return plan
    }

    /// What makes two notes or details the same one: kind, title, notes and fields, not when they were made.
    private static func sameness(_ item: VaultItem) -> String {
        ([item.kind.rawValue, item.title, item.notes] + item.fields.map { "\($0.label)=\($0.value)" }).joined(separator: "\u{0}")
    }

    /// Saves everything in the plan to The Vault in one go. Conflicts: what's saved stays unless `replacing` (you chose
    /// to, seeing each site), and then only by a newer password (a made-up file quietly put its own password in place
    /// of your bank's, dated just now).
    @discardableResult
    static func apply(_ plan: Plan, replacing: Bool = false) -> Bool {
        // An export with no dates: dated today, so Password Health doesn't call every one of them old.
        func dated(_ login: Vault.Login) -> Vault.Login {
            var l = login
            if l.modified == .distantPast { l.modified = Date() }
            return l
        }
        return Vault.update { contents in
            // Not one already there: a login saved (or imported) between the preview and Import was added a second time.
            var have = Set(contents.logins.map { $0.host + "\u{0}" + $0.account })
            contents.logins.append(contentsOf: plan.logins.filter { have.insert($0.host + "\u{0}" + $0.account).inserted }.map(dated))
            for (saved, imported) in plan.conflicts where replacing && imported.modified > saved.modified {
                // Against what's saved now: one changed since the preview isn't replaced by an older password.
                if let i = contents.logins.firstIndex(where: { $0.host == saved.host && $0.account == saved.account }),
                   imported.modified > contents.logins[i].modified {
                    contents.logins[i] = imported
                }
            }
            var cards = Set(contents.cards.map(\.digits))
            contents.cards.append(contentsOf: plan.cards.filter { cards.insert($0.digits).inserted })
            // As the logins: Import pressed twice, or notes saved since the preview, added every note a second time.
            var notes = Set((contents.items ?? []).map { Self.sameness($0) })
            let items = plan.items.filter { notes.insert(Self.sameness($0)).inserted }
            if !items.isEmpty { contents.items = (contents.items ?? []) + items }
            var secrets = Set((contents.oneTimeCodes ?? []).map(\.secret))
            let codes = plan.codes.filter { secrets.insert($0.secret).inserted }
            if !codes.isEmpty { contents.oneTimeCodes = (contents.oneTimeCodes ?? []) + codes }
        }
    }

    // MARK: CSV

    /// The header names each export uses, so the right columns are read whichever app made the file.
    private static let urlNames = ["url", "login_uri", "website", "web site", "login url", "uri", "hostname", "site", "address"]
    private static let userNames = ["username", "login_username", "login", "user", "email", "user name", "login name", "email address", "account"]
    private static let passwordNames = ["password", "login_password", "pass"]
    private static let titleNames = ["title", "name"]
    private static let noteNames = ["notes", "note", "extra", "comments"]
    private static let emailNames = ["email", "email address"]
    private static let totpNames = ["otpauth", "login_totp", "totp", "one-time password", "otp", "otpurl", "otpsecret"]
    private static let typeNames = ["type"]
    private static let extraNames = ["fields"]   // Bitwarden's custom fields, all in one cell
    private static let changedNames = ["timepasswordchanged", "modified", "last modified", "lastmodified", "password changed"]

    static func csv(_ text: String) throws -> Plan {
        let rows = parseCSV(text)
        guard let header = rows.first?.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) else { throw Problem.noPasswords }
        func column(_ names: [String]) -> Int? { names.lazy.compactMap { header.firstIndex(of: $0) }.first }
        guard let pw = column(passwordNames) else { throw Problem.noPasswords }
        let url = column(urlNames), user = column(userNames), email = column(emailNames), title = column(titleNames)
        let note = column(noteNames), totp = column(totpNames), type = column(typeNames), changed = column(changedNames)
        let extra = column(extraNames)

        let source: Source
        if header.contains("login_uri") { source = .bitwarden }
        else if header.contains("httprealm") { source = .firefox }
        else if header.contains("otpauth") && header.first == "title" && header.contains("favorite") { source = .onePassword }
        else if header.contains("otpauth") { source = .safari }
        else if header == ["name", "url", "username", "password"] || header == ["name", "url", "username", "password", "note"] { source = .chrome }
        else { source = .generic }

        var plan = Plan(source: source)
        for row in rows.dropFirst() {
            func cell(_ i: Int?) -> String { i.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespacesAndNewlines) : nil } ?? "" }
            if row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            // Bitwarden's secure notes come in the same file as its logins.
            if cell(type) == "note" {
                var item = VaultItem(kind: .note, title: cell(title).isEmpty ? "Imported Note" : cell(title))
                item.notes = [cell(note), cell(extra)].filter { !$0.isEmpty }.joined(separator: "\n")
                plan.items.append(item)
                continue
            }
            // Exactly as exported: a space at either end is part of the password.
            let password = pw < row.count ? row[pw] : ""
            guard !cell(pw).isEmpty, let host = host(from: cell(url).isEmpty ? cell(title) : cell(url)) else { plan.skipped += 1; continue }
            // Proton Pass has a column for each, usually only the email filled in: the login came in with no username.
            let account = cell(user).isEmpty ? cell(email) : cell(user)
            let modified = date(cell(changed)) ?? .distantPast
            plan.logins.append(Vault.Login(host: host, account: account, password: password, modified: modified))
            let secret = cell(totp)
            // Bitwarden's other addresses for a login are in the same cell, with commas between: only the first is kept.
            let sites = source == .bitwarden ? Set(cell(url).split(separator: ",").compactMap { Self.host(from: String($0)) }) : []
            var left = !cell(note).isEmpty || !cell(extra).isEmpty || sites.count > 1
            if !secret.isEmpty {
                if let code = try? OneTimeCodes.parse(secret, host: host, account: account) { plan.codes.append(code) } else { left = true }
            }
            if left { plan.leftOut += 1 }
        }
        return plan
    }

    /// RFC 4180: commas inside quotes, quotes doubled inside quotes, and line breaks inside quotes
    /// (notes often have them) all kept as part of the field.
    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = text.makeIterator()
        var pending: Character? = nil
        func next() -> Character? {
            if let p = pending { pending = nil; return p }
            return chars.next()
        }
        while let c = next() {
            // No more than any real export has: a file of millions of tiny rows took gigabytes while the sheet waited.
            if rows.count >= 200_000 { break }
            if quoted {
                if c == "\"" {
                    if let after = next() {
                        if after == "\"" { field.append("\"") } else { quoted = false; pending = after }
                    } else { quoted = false }
                } else { field.append(c) }
                continue
            }
            switch c {
            case "\"" where field.isEmpty: quoted = true
            case ",": if row.count < 200 { row.append(field) }; field = ""   // fields past any real export's are dropped
            case "\n", "\r\n", "\r":
                row.append(field); field = ""
                rows.append(row); row = []
            default: field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    // MARK: Bitwarden JSON (logins, cards, notes and addresses)

    static func bitwardenJSON(_ text: String) throws -> Plan {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw Problem.unreadable }
        if object["encrypted"] as? Bool == true {
            throw Problem.unsupported("This Bitwarden export is encrypted. Export it again choosing “JSON” (not “JSON (Encrypted)”).")
        }
        guard let entries = object["items"] as? [[String: Any]] else { throw Problem.noPasswords }
        var plan = Plan(source: .bitwardenJSON)
        // As many as any real export: a file of a million tiny items made a million and saved them.
        for entry in entries.prefix(200_000) {
            let name = entry["name"] as? String ?? ""
            let notes = entry["notes"] as? String ?? ""
            // Your own fields on an entry (type 1 is hidden, 3 only points at another): brought in with notes and
            // addresses. They were dropped without a word, and "Everything's in The Vault" said of the file.
            let custom = (entry["fields"] as? [[String: Any]] ?? []).compactMap { field -> VaultItem.Field? in
                guard let value = field["value"] as? String, !value.isEmpty else { return nil }
                return VaultItem.Field(label: field["name"] as? String ?? "Field", value: value, secret: field["type"] as? Int == 1)
            }
            switch entry["type"] as? Int {
            case 1:
                guard let login = entry["login"] as? [String: Any], let password = login["password"] as? String, !password.isEmpty,
                      let host = ((login["uris"] as? [[String: Any]])?.compactMap { $0["uri"] as? String }.compactMap(host(from:)).first ?? host(from: name))
                else { plan.skipped += 1; continue }
                let account = login["username"] as? String ?? ""
                // Never changed, the password is as old as the login, not its last edit: one merely renamed yesterday
                // replaced the newer password in The Vault with its old one.
                let modified = (login["passwordRevisionDate"] as? String ?? entry["creationDate"] as? String ?? entry["revisionDate"] as? String)
                    .flatMap { date($0) } ?? .distantPast
                plan.logins.append(Vault.Login(host: host, account: account, password: password, modified: modified))
                let sites = Set((login["uris"] as? [[String: Any]] ?? []).compactMap { $0["uri"] as? String }.compactMap(Self.host(from:)))
                var left = !notes.isEmpty || sites.count > 1 || (entry["fields"] as? [Any])?.isEmpty == false
                    || (login["fido2Credentials"] as? [Any])?.isEmpty == false
                if let totp = login["totp"] as? String, !totp.isEmpty {
                    if let code = try? OneTimeCodes.parse(totp, host: host, account: account) { plan.codes.append(code) } else { left = true }
                }
                if left { plan.leftOut += 1 }
            case 2:
                var item = VaultItem(kind: .note, title: name.isEmpty ? "Imported Note" : name)
                item.notes = notes
                item.fields += custom
                plan.items.append(item)
            case 3:
                guard let card = entry["card"] as? [String: Any], let number = (card["number"] as? String)?.filter(\.isNumber),
                      SavedCard.isValidNumber(number) else { plan.skipped += 1; continue }
                // No expiry in the export: none here (0), rather than one made up, "01/00".
                var month = Int(card["expMonth"] as? String ?? "") ?? 0
                var year = Int(card["expYear"] as? String ?? "") ?? 0
                if (1...99).contains(year) { year += 2000 }
                // Its security code too, which Ufolio never keeps.
                if !notes.isEmpty || !custom.isEmpty || (card["code"] as? String)?.isEmpty == false { plan.leftOut += 1 }
                if !(1...12).contains(month) || year < 2000 { month = 0; year = 0 }
                plan.cards.append(SavedCard(name: card["cardholderName"] as? String ?? "", number: number, expMonth: month, expYear: year))
            case 4:
                guard let id = entry["identity"] as? [String: Any] else { continue }
                var item = VaultItem(kind: .identity, title: name.isEmpty ? "Imported Address" : name)
                let full = [id["firstName"], id["middleName"], id["lastName"]].compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: " ")
                let values: [String: String?] = [
                    "name": full, "email": id["email"] as? String, "tel": id["phone"] as? String,
                    "organization": id["company"] as? String, "address-line1": id["address1"] as? String,
                    "address-line2": id["address2"] as? String, "address-level2": id["city"] as? String,
                    "address-level1": id["state"] as? String, "postal-code": id["postalCode"] as? String,
                    "country-name": id["country"] as? String,
                ]
                for i in item.fields.indices { if let key = item.fields[i].key, let v = values[key] ?? nil { item.fields[i].value = v } }
                // The rest of what Bitwarden keeps there too: passport and licence numbers were dropped without a word.
                for (key, label, secret) in [("address3", "Address Line 3", false), ("username", "Username", false), ("ssn", "Social Security Number", true),
                                             ("passportNumber", "Passport Number", true), ("licenseNumber", "Licence Number", true)] {
                    if let v = id[key] as? String, !v.isEmpty { item.fields.append(VaultItem.Field(label: label, value: v, secret: secret)) }
                }
                item.notes = notes
                item.fields += custom
                plan.items.append(item)
            default:
                plan.skipped += 1
            }
        }
        return plan
    }

    // MARK: Helpers

    /// A saved login's host from whatever the export wrote: a full address, a bare host, or a host
    /// with a path. App logins (android://, iOS app ids) have no website and aren't brought in.
    static func host(from text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        // Bitwarden puts a login's addresses in one cell, with commas between: the first that's a website. (Read as one
        // address, the login was brought in under a site that doesn't exist and never filled.)
        let several = t.split(whereSeparator: { $0 == "," || $0.isNewline }).map(String.init)
        if several.count > 1 { return several.lazy.compactMap { host(from: $0) }.first }
        let lower = t.lowercased()
        if lower.hasPrefix("android://") || lower.hasPrefix("androidapp://") || lower.hasPrefix("ios://") { return nil }
        if lower.contains("://"), !(lower.hasPrefix("http://") || lower.hasPrefix("https://")) { return nil }
        // As every other saved login is kept (no "www.", a port kept), so imported ones fill and don't sit beside
        // the same login saved here.
        return PasswordVault.host(from: t)
    }

    /// The dates exports use: Firefox's milliseconds since 1970, or ISO 8601.
    static func date(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        // Never one past tomorrow ("inf", microseconds read as milliseconds): it won every conflict for ever after,
        // and one that wasn't a real number couldn't be saved, so the whole import failed.
        func plausible(_ d: Date) -> Date? { d.timeIntervalSince1970.isFinite && d < Date().addingTimeInterval(86_400) ? d : nil }
        if let ms = Double(text), ms > 1_000_000_000_000 { return plausible(Date(timeIntervalSince1970: ms / 1000)) }
        if let s = Double(text), s > 1_000_000_000 { return plausible(Date(timeIntervalSince1970: s)) }
        if let d = iso.date(from: text) { return plausible(d) }
        return isoFractional.date(from: text).flatMap(plausible)
    }
    // Made once: two were made for every row of an export with dates (thousands, for a big Bitwarden file).
    private static let iso = ISO8601DateFormatter()
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
