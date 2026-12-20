import Foundation
import CryptoKit

/// Password Health: which saved passwords are weak, used on more than one site, old, or found in a
/// breach, each with what to do about it and a button that opens the site's change-password page.
enum PasswordHealth {
    enum Issue: String, Codable, CaseIterable, Comparable {
        /// In a known breach: anyone can try it. Worst first.
        case breached
        /// The same password on another site: one breach opens both.
        case reused
        case weak
        /// Not changed in over a year (only worth a mention, not a warning).
        case old

        var title: String {
            switch self {
            case .breached: "Found in a Data Breach"
            case .reused: "Reused"
            case .weak: "Weak"
            case .old: "Not Changed in Over a Year"
            }
        }
        var advice: String {
            switch self {
            case .breached: "This password has appeared in a data breach, so attackers will try it. Change it now, and anywhere else you use it."
            case .reused: "You use this password on other sites too. If one of them is breached, all of them are at risk."
            case .weak: "This password is easy to guess. Change it to a strong one Ufolio makes for you."
            case .old: "This password hasn’t been changed in over a year. Consider changing it, especially for important accounts."
            }
        }
        var symbol: String {
            switch self {
            case .breached: "exclamationmark.shield.fill"
            case .reused: "arrow.triangle.2.circlepath"
            case .weak: "lock.open.fill"
            case .old: "clock.fill"
            }
        }
        static func < (a: Issue, b: Issue) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    }

    enum Strength: Int, Comparable {
        case weak, fair, strong
        static func < (a: Strength, b: Strength) -> Bool { a.rawValue < b.rawValue }
    }

    struct Report: Identifiable, Hashable {
        var host: String
        var account: String
        var issues: [Issue]
        var strength: Strength
        /// The other sites sharing this password (for "Also used on …").
        var sharedWith: [String]
        var timesBreached: Int
        var id: String { host + "\u{0}" + account }
        /// Where to change it: the site's standard change-password address (sites that support it send
        /// you straight to the form; others to their home page, which is no worse than a bookmark).
        var changeURL: URL? { PasswordHealth.changePasswordURL(for: host) }
    }

    /// Every saved login's report, the ones needing attention first. Logins with no issues are left
    /// out unless `includeHealthy`.
    /// `breachKey`: The Vault's key for breach fingerprints. With it, a breach found for a login counts only while
    /// its password is still the one that was checked (changing it cleared nothing until the next check).
    static func reports(for logins: [Vault.Login], breaches: [BreachCheck.Result], breachKey: SymmetricKey? = nil,
                        now: Date = Date(), includeHealthy: Bool = false) -> [Report] {
        // Each host's site worked out once, and each login's breach looked up: both were redone for every pair of logins
        // sharing a password (a password used on 300 sites was 90,000 site look-ups) and every login against every check.
        var sites: [String: String] = [:]
        func site(_ host: String) -> String {
            if let known = sites[host] { return known }
            let found = Domains.site(PasswordVault.withoutPort(host) ?? host)
            sites[host] = found
            return found
        }
        var checks: [String: BreachCheck.Result] = [:]
        for check in breaches where checks[check.host + "\u{0}" + check.account] == nil { checks[check.host + "\u{0}" + check.account] = check }
        var byPassword: [String: [Vault.Login]] = [:]
        for login in logins where !login.password.isEmpty { byPassword[login.password, default: []].append(login) }
        let yearAgo = now.addingTimeInterval(-365 * 24 * 3600)
        var out: [Report] = []
        for login in logins where !login.password.isEmpty {
            var issues: [Issue] = []
            let found = checks[login.host + "\u{0}" + login.account]
            let stillSame = breachKey.map { found?.fingerprint == BreachCheck.fingerprint(login.password, key: $0) } ?? true
            let seen = stillSame ? (found?.timesSeen ?? 0) : 0
            if seen > 0 { issues.append(.breached) }
            // The same password on two addresses of one site (www and login, say) isn't reuse. Nor on one of its ports
            // (example.com:8443): Domains.site takes a name with a colon whole, so that was called reuse.
            let others = (byPassword[login.password] ?? []).filter { site($0.host) != site(login.host) }
            if !others.isEmpty { issues.append(.reused) }
            let strength = strength(of: login.password, host: login.host, account: login.account)
            if strength == .weak { issues.append(.weak) }
            if login.modified < yearAgo { issues.append(.old) }
            guard includeHealthy || !issues.isEmpty else { continue }
            out.append(Report(host: login.host, account: login.account, issues: issues.sorted(), strength: strength,
                              sharedWith: Array(Set(others.map { site($0.host) })).sorted(), timesBreached: seen))
        }
        return out.sorted { a, b in
            let wa = a.issues.first ?? .old, wb = b.issues.first ?? .old
            if (a.issues.isEmpty) != (b.issues.isEmpty) { return !a.issues.isEmpty }
            return wa != wb ? wa < wb : a.host < b.host
        }
    }

    /// A single score out of 100 for the summary at the top: the share of passwords with no
    /// warnings (an old password alone doesn't count against you).
    static func score(_ reports: [Report], total: Int) -> Int {
        guard total > 0 else { return 100 }
        let bad = reports.filter { $0.issues.contains { $0 != .old } }.count
        let score = Int((Double(total - bad) / Double(total) * 100).rounded())
        return bad > 0 ? min(score, 99) : score   // never a perfect 100 beside a breached password (1 in 250 rounded up to it)
    }

    static func changePasswordURL(for host: String) -> URL? {
        URL(string: "https://\(host)/.well-known/change-password")
    }

    // MARK: Strength

    /// How hard a password is to guess, roughly the way zxcvbn thinks about it but much smaller:
    /// common passwords and keyboard runs are weak however long they look, and otherwise it's the
    /// length and mix of characters, less for repeats and anything taken from the site or account.
    static func strength(of password: String, host: String = "", account: String = "") -> Strength {
        let lower = password.lowercased()
        if password.count < 8 || common.contains(lower) { return .weak }
        // Mostly the site's own name, or your username, plus a few characters.
        let name = Domains.site(host).split(separator: ".").first.map(String.init) ?? ""
        let user = account.split(separator: "@").first.map { $0.lowercased() } ?? ""
        var stripped = lower
        for part in [name, user] where part.count >= 3 { stripped = stripped.replacingOccurrences(of: part, with: "") }
        // Common words with numbers or symbols round them ("Password123!", "qwerty2024").
        for word in commonBases { stripped = stripped.replacingOccurrences(of: word, with: "") }
        stripped = collapseRuns(stripped)
        let bits = entropy(of: stripped, mixFrom: password)
        if bits < 36 { return .weak }
        return bits < 60 ? .fair : .strong
    }

    /// Bits of guessing work: length × log2 of the alphabet the password draws on.
    static func entropy(of text: String, mixFrom original: String) -> Double {
        guard !text.isEmpty else { return 0 }
        var pool = 0
        if original.contains(where: \.isLowercase) { pool += 26 }
        if original.contains(where: \.isUppercase) { pool += 26 }
        if original.contains(where: \.isNumber) { pool += 10 }
        if original.contains(where: { !$0.isLetter && !$0.isNumber }) { pool += 33 }
        let unique = Set(text).count
        // A long password of very few different characters ("aaaaaaaabbbb") counts for little.
        let length = Double(min(text.count, unique * 3))
        return length * log2(Double(max(pool, 10)))
    }

    /// "aaaa" → "a", "1234"/"abcd"/"qwer" → their first character: runs add almost nothing.
    static func collapseRuns(_ text: String) -> String {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm", "1234567890", "abcdefghijklmnopqrstuvwxyz"]
        var out: [Character] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            var j = i + 1
            while j < chars.count {
                let a = chars[j - 1], b = chars[j]
                let same = a == b
                let step = rows.contains { row in
                    guard let ia = row.firstIndex(of: a), let ib = row.firstIndex(of: b) else { return false }
                    return abs(row.distance(from: ia, to: ib)) == 1
                }
                guard same || step else { break }
                j += 1
            }
            out.append(chars[i])
            // A run of three or more counts as one character; two in a row are left as they are.
            i = j - i >= 3 ? j : i + 1
        }
        return String(out)
    }

    /// The common ones worth taking out of a longer password, longest first: in the set's own order, which changes each
    /// time Ufolio opens, "password123" could go whole one day and leave "123" the next, and the rating changed with it.
    private static let commonBases = common.filter { $0.count >= 5 }.sorted { ($0.count, $0) > ($1.count, $1) }

    /// The most common passwords and their bases, from the published breach top lists.
    static let common: Set<String> = [
        "123456", "123456789", "12345678", "password", "qwerty", "123123", "111111", "12345", "1234567890",
        "1234567", "qwerty123", "000000", "1q2w3e", "aa12345678", "abc123", "password1", "1234", "qwertyuiop",
        "123321", "password123", "1q2w3e4r", "iloveyou", "654321", "666666", "987654321", "123", "dragon",
        "monkey", "letmein", "football", "baseball", "welcome", "login", "admin", "princess", "sunshine",
        "master", "shadow", "superman", "michael", "trustno1", "passw0rd", "starwars", "whatever", "freedom",
        "qazwsx", "zaq12wsx", "liverpool", "arsenal", "chelsea", "charlie", "jordan", "hello", "secret",
        "summer", "winter", "spring", "autumn", "flower", "computer", "internet", "cheese", "pokemon",
        "batman", "soccer", "hockey", "killer", "hunter", "ranger", "buster", "thomas", "robert", "tigger",
        "jennifer", "michelle", "daniel", "andrew", "joshua", "matthew", "ashley", "nicole", "jessica",
        "q1w2e3r4", "asdfgh", "zxcvbnm", "1qaz2wsx", "abcdef", "abcd1234", "pass", "test", "guest",
        "changeme", "default", "access", "mustang", "qwerty1", "lovely", "loveme", "mypassword",
    ]
}
