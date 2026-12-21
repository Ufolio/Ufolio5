import Foundation
import Security

// MARK: - Asking before filling

/// Touch ID or the Mac's password (the asking itself is in Window/AutofillCenter.swift). Filling a
/// saved login or card follows Settings › Passwords (by default it never asks: save a password
/// once and it simply fills). Seeing or copying your passwords in Settings always asks.
enum UserAuth {
    /// `erase`: erasing or putting back The Vault, asked every time (a Mac password typed a minute ago for something
    /// else let a passer-by erase it).
    enum Purpose { case fill, reveal, erase }

    /// Settings › Passwords › "Ask for Touch ID or your Mac password before filling". The raw
    /// values are Ufolio2's, kept in `Prefs.passwordFillLock`.
    enum FillLock: String, CaseIterable, Identifiable {
        case never, session, quarterHour, always
        var id: String { rawValue }
        var label: String {
            switch self {
            case .never: return "Never"
            case .session: return "Once each time Ufolio opens"
            case .quarterHour: return "After 15 minutes away"
            case .always: return "Every time"
            }
        }
        static var current: FillLock { FillLock(rawValue: Prefs.string(Prefs.passwordFillLock)) ?? .never }
    }
}

// MARK: - Passwords (Ufolio's own vault)

struct SavedLogin: Identifiable, Hashable {
    let host: String
    let account: String
    var modified: Date?
    var id: String { host + "\u{0}" + account }
}

/// Saved passwords, in Ufolio's own encrypted vault (see Vault). Everything here reads or writes
/// the vault (and older passwords may come from the keychain): call it off the main thread.
enum PasswordVault {
    /// A username as a page sent it, made safe to show in Ufolio's own dialog: one line, no
    /// invisible or control characters, at most 45 characters.
    static func shownName(_ name: String) -> String {
        var out = ""
        var space = false
        for scalar in name.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { space = !out.isEmpty; continue }
            if CharacterSet.controlCharacters.contains(scalar) || scalar.properties.generalCategory == .format { continue }
            if space { out.unicodeScalars.append(" "); space = false }
            out.unicodeScalars.append(scalar)
        }
        return out.count > 45 ? String(out.prefix(45)) + "…" : out
    }
    /// The site a login belongs to: a website by its name (https only), plus its port when it isn't
    /// the usual 443, so a login for example.com never fills on another server at example.com:8443.
    /// Logins saved without a port are the 443 ones, as before. A server on this Mac always by its
    /// port too, so one local app's password never goes to another. Nil: never.
    static func site(host: String, port: Int, secure: Bool) -> String? {
        let name = ContentBlocker.normalize(host)
        guard !name.isEmpty else { return nil }
        guard ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) else {
            guard secure else { return nil }
            return withPort(name, port)
        }
        // This Mac's IPv6 address in brackets, however the page gave it ("::1" or "[::1]"), as Settings writes it
        // ("[::1]:3000"): kept as "::1:3000", a login typed in Settings never filled.
        let bare = name.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let shown = bare.contains(":") ? "[\(bare)]" : bare
        return "\(shown):\(port > 0 ? port : (secure ? 443 : 80))"
    }
    /// A website's name with any port other than https's own (0: none given).
    private static func withPort(_ name: String, _ port: Int) -> String {
        guard port > 0, port != 443 else { return name }
        // An IPv6 address is bracketed, or its port would read as part of it.
        return name.contains(":") && !name.hasPrefix("[") ? "[\(name)]:\(port)" : "\(name):\(port)"
    }
    /// The same website without its port ("example.com:8443" → "example.com"); nil when it has
    /// none, or is a server on this Mac (always kept by its port).
    static func withoutPort(_ site: String) -> String? {
        let name: Substring
        if site.hasPrefix("["), let close = site.firstIndex(of: "]") {   // [IPv6]:port
            guard site[site.index(after: close)...].hasPrefix(":") else { return nil }
            name = site[site.index(after: site.startIndex)..<close]
        } else {
            guard let colon = site.lastIndex(of: ":"), site.filter({ $0 == ":" }).count == 1 else { return nil }
            name = site[..<colon]
        }
        guard !name.isEmpty, !["localhost", "127.0.0.1", "::1"].contains(name.lowercased()) else { return nil }
        return String(name)
    }

    /// Saved logins: the vault's, plus any older ones still in the keychain (which move into the
    /// vault the first time they're used, so macOS asks once per password, and only when needed).
    /// For you to pick from only, never to fill by itself: a site on a port of its own
    /// (example.com:8443) also lists the site's logins with no port, as logins saved before
    /// ports counted were kept without one.
    static func logins(for host: String? = nil) -> [SavedLogin] {
        let hosts = host.map { [$0] + (withoutPort($0).map { [$0] } ?? []) }
        let own = Vault.read().logins
            .filter { hosts == nil || hosts!.contains($0.host) }
            .map { SavedLogin(host: $0.host, account: $0.account, modified: $0.modified) }
        let older = hosts.map { $0.flatMap { Vault.keychainLogins(for: $0) } } ?? Vault.keychainLogins(for: nil)
        return (own + older).sorted { ($0.host, $0.account) < ($1.host, $1.account) }
    }

    static func password(for login: SavedLogin) -> String? {
        if let saved = Vault.read().logins.first(where: { $0.host == login.host && $0.account == login.account }) {
            return saved.password
        }
        return Vault.takeFromKeychain(host: login.host, account: login.account)
    }

    @discardableResult
    static func save(host: String, account: String, password: String) -> Bool {
        Vault.update { contents in
            if let i = contents.logins.firstIndex(where: { $0.host == host && $0.account == account }) {
                // The date is the password's own, as `replace` keeps it: the same password saved again made an old one
                // look new, and Password Health stopped saying so.
                if contents.logins[i].password != password { contents.logins[i].modified = Date() }
                contents.logins[i].password = password
            } else {
                contents.logins.append(Vault.Login(host: host, account: account, password: password, modified: Date()))
            }
        }
    }

    /// Settings › Passwords › Edit: the login may move to another site or username. The old one
    /// goes in the same write, so it's never saved twice or lost in between.
    @discardableResult
    static func replace(_ old: SavedLogin, host: String, account: String, password: String) -> Bool {
        let moved = old.host != host || old.account != account
        let saved = Vault.update { contents in
            // The date is the password's own: only the site or username edited, an old password no longer counted as old.
            let before = contents.logins.first { $0.host == old.host && $0.account == old.account }
            let changed = before?.password == password ? before?.modified ?? Date() : Date()
            if moved {
                contents.logins.removeAll { $0.host == old.host && $0.account == old.account }
                // An older copy in the keychain under the old name stays there, but isn't shown again. In the same
                // write: a second one sealed and flushed the whole Vault to disk again.
                Vault.hide(host: old.host, account: old.account, in: &contents)
            }
            if let i = contents.logins.firstIndex(where: { $0.host == host && $0.account == account }) {
                contents.logins[i].password = password
                contents.logins[i].modified = changed
            } else {
                contents.logins.append(Vault.Login(host: host, account: account, password: password, modified: changed))
            }
        }
        return saved
    }

    @discardableResult
    static func delete(_ login: SavedLogin) -> Bool {
        // An older copy in the keychain is noted as hidden in the same write (two writes sealed the whole Vault twice, and
        // a crash between them left a deleted password showing again from the keychain), then removed from the keychain.
        let deleted = Vault.update { contents in
            contents.logins.removeAll { $0.host == login.host && $0.account == login.account }
            Vault.hide(host: login.host, account: login.account, in: &contents)
        }
        if deleted { Vault.forgetHiddenInKeychain() }
        return deleted
    }

    /// The site a password belongs to, from what you type in Settings ("https://www.Example.com/login"
    /// → "example.com"), written the way AutoFill matches pages. nil: not a website.
    static func host(from typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        let withScheme = text.contains("://") ? text : "https://" + text
        // As the web has it: "bücher.de" is xn--bcher-kva.de, the name pages sign in from (kept in Unicode, it never filled).
        guard let parts = URLComponents(string: withScheme), let host = parts.encodedHost ?? parts.host, !host.isEmpty,
              host.contains(".") || host.contains(":") || host == "localhost" else { return nil }
        // This Mac's own server is kept with its port, as AutoFill matches it ("localhost:3000").
        if ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) {
            return site(host: host, port: parts.port ?? 0, secure: parts.scheme?.lowercased() != "http")
        }
        // A website on a port of its own keeps it, as AutoFill matches it ("example.com:8443"). Its final dot goes too
        // ("example.com."), as `site` drops it from the page's: kept, the password never filled.
        let name = ContentBlocker.normalize(host)
        guard !name.isEmpty else { return nil }
        return withPort(name, parts.port ?? 0)
    }

    // Sites the user said never to save passwords for.
    static var neverSave: [String] {
        get { UserDefaults.standard.stringArray(forKey: Prefs.neverSavePasswordHosts) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Prefs.neverSavePasswordHosts) }
    }
}

// MARK: - Strong passwords

/// Makes Safari-style strong passwords: three groups of six, like "kipzot-4hamwe-Rybfud".
/// 20 characters from a secure random source, with a digit and a capital for picky sites.
enum PasswordGenerator {
    static func make() -> String {
        let letters = Array("abcdefghijkmnopqrstuvwxyz")   // no "l", easily confused with "1"
        let digits = Array("23456789")
        var groups: [[Character]] = (0..<3).map { _ in (0..<6).map { _ in letters[random(letters.count)] } }
        let g = random(3)
        groups[g][random(6)] = digits[random(digits.count)]
        var other = random(3)
        if other == g { other = (g + 1) % 3 }
        let i = random(6)
        groups[other][i] = Character(groups[other][i].uppercased())
        return groups.map { String($0) }.joined(separator: "-")
    }

    /// A uniformly random number below `bound` from the system's secure random generator.
    private static func random(_ bound: Int) -> Int {
        var value: UInt32 = 0
        let limit = UInt32.max - UInt32.max % UInt32(bound)
        repeat {
            let status = withUnsafeMutableBytes(of: &value) { buffer -> OSStatus in
                guard let base = buffer.baseAddress else { return errSecParam }
                return SecRandomCopyBytes(kSecRandomDefault, 4, base)
            }
            // Never happens in practice; the system generator is secure too (arc4random).
            if status != errSecSuccess {
                var system = SystemRandomNumberGenerator()
                return Int.random(in: 0..<bound, using: &system)
            }
        } while value >= limit
        return Int(value % UInt32(bound))
    }
}

// MARK: - Credit cards (Ufolio's own vault)

struct SavedCard: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var number: String
    var expMonth: Int
    var expYear: Int

    var digits: String { number.filter(\.isNumber) }
    var last4: String { String(digits.suffix(4)) }

    var brand: String {
        let d = digits
        if d.hasPrefix("4") { return "Visa" }
        if d.hasPrefix("34") || d.hasPrefix("37") { return "American Express" }
        if let two = Int(d.prefix(2)), (51...55).contains(two) { return "Mastercard" }
        if let four = Int(d.prefix(4)), (2221...2720).contains(four) { return "Mastercard" }
        if d.hasPrefix("6011") || d.hasPrefix("65") { return "Discover" }
        return "Card"
    }

    var label: String { "\(brand) •••• \(last4)" }
    var expiry: String { String(format: "%02d/%02d", expMonth, expYear % 100) }

    /// The standard check-digit test every real card number passes.
    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard var d = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }

    /// Plain 0–9 only, 12 to 19 of them, passing the check: full-width digits (some keyboards,
    /// pasted text) passed a looser check but were filled into checkout forms as characters sites reject.
    static func isValidNumber(_ digits: String) -> Bool {
        (12...19).contains(digits.count) && digits.allSatisfy { $0.isASCII && $0.isNumber } && luhn(digits)
    }
}

enum CardVault {
    struct Summary: Identifiable, Hashable {
        let id: UUID
        let label: String
    }

    /// The vault's cards, plus older ones still in the keychain (moved in when first used).
    static func list() -> [Summary] {
        // A card kept without an expiry is listed without one (it said "00/00").
        let own = Vault.read().cards.map { Summary(id: $0.id, label: $0.expMonth == 0 ? $0.label : "\($0.label) · \($0.expiry)") }
        let ownIDs = Set(own.map(\.id))
        return (own + Vault.keychainCards().filter { !ownIDs.contains($0.id) }).sorted { $0.label < $1.label }
    }

    static func card(_ id: UUID) -> SavedCard? {
        Vault.read().cards.first { $0.id == id } ?? Vault.takeCardFromKeychain(id)
    }

    @discardableResult
    static func save(_ card: SavedCard) -> Bool {
        Vault.update { contents in
            if let i = contents.cards.firstIndex(where: { $0.id == card.id }) { contents.cards[i] = card } else { contents.cards.append(card) }
        }
    }

    @discardableResult
    static func delete(_ id: UUID) -> Bool {
        let deleted = Vault.update { contents in
            contents.cards.removeAll { $0.id == id }
            Vault.hide(host: "card", account: id.uuidString, in: &contents)   // one write, as a login's
        }
        if deleted { Vault.forgetHiddenInKeychain() }
        return deleted
    }
}
