import CryptoKit
import Foundation

/// Breach Alerts: whether a saved password has turned up in a known data breach, checked against
/// Have I Been Pwned's list of over 900 million leaked passwords without your password, or even
/// enough to work it out, ever leaving your Mac.
///
/// How: the password is hashed (SHA-1) here, and only the first 5 of the hash's 40 characters are
/// sent. The service answers with every leaked hash starting with those 5 (hundreds of them, padded
/// with decoys so even the answer's size says nothing), and Ufolio looks for the rest of the hash
/// in that list itself. This is the "k-anonymity" check Firefox, 1Password and Bitwarden use too.
enum BreachCheck {
    /// What was found for one saved password. Kept in The Vault (it says which of your passwords are
    /// leaked) and tied to the password by a keyed fingerprint, so a changed password is checked again.
    struct Result: Codable, Hashable {
        var host: String
        var account: String
        /// HMAC of the password under a key only The Vault holds: changes when the password does,
        /// and reveals nothing about it on its own.
        var fingerprint: String
        /// How many times it's in the breach list (0: not found).
        var timesSeen: Int
        var checked: Date
    }

    /// Asks the service for the hashes starting with `prefix`. Real requests by default; tests replace it.
    nonisolated(unsafe) static var fetchRange: (String) async throws -> String = { prefix in
        var request = URLRequest(url: URL(string: "https://api.pwnedpasswords.com/range/\(prefix)")!)
        // Padding: the answer is always a similar size, so nobody watching learns how many matched.
        request.setValue("true", forHTTPHeaderField: "Add-Padding")
        request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return String(decoding: data, as: UTF8.self)
    }

    /// One session for every request (one was made, and never let go, for each).
    private static let session = URLSession(configuration: .ephemeral)

    /// The SHA-1 of a password in capitals, split into the 5 characters sent and the 35 kept here.
    static func hashParts(_ password: String) -> (prefix: String, suffix: String) {
        let hex = Insecure.SHA1.hash(data: Data(password.utf8)).map { String(format: "%02X", $0) }.joined()
        return (String(hex.prefix(5)), String(hex.dropFirst(5)))
    }

    /// How many times `suffix` appears in the service's answer (lines of "SUFFIX:COUNT"; padding has count 0).
    static func count(of suffix: String, in range: String) -> Int {
        for line in range.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":")
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).uppercased() == suffix else { continue }
            return Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
        }
        return 0
    }

    /// Checks one password: how many times it's been seen in breaches.
    static func timesSeen(_ password: String) async throws -> Int {
        let (prefix, suffix) = hashParts(password)
        return count(of: suffix, in: try await fetchRange(prefix))
    }

    /// A keyed fingerprint of a password (see Result.fingerprint).
    static func fingerprint(_ password: String, key: SymmetricKey) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(password.utf8), using: key)).base64EncodedString()
    }

    /// Checks every saved password that hasn't been checked in the last week (or has changed since),
    /// a few at a time so the service isn't hammered, and keeps what's found in The Vault. Passwords
    /// that share a hash prefix share one request. Returns the logins now known to be leaked.
    static func checkAll(logins: [Vault.Login], previous: [Result], key: SymmetricKey,
                         now: Date = Date(), maxAge: TimeInterval = 7 * 24 * 3600) async -> [Result] {
        await check(logins: logins, previous: previous, key: key, now: now, maxAge: maxAge).results
    }

    /// As checkAll, and whether any check couldn't reach the service (so "checked" isn't claimed).
    static func check(logins: [Vault.Login], previous: [Result], key: SymmetricKey,
                      now: Date = Date(), maxAge: TimeInterval = 7 * 24 * 3600) async -> (results: [Result], unreachable: Bool) {
        // Each password's fingerprint and its last answer, worked out first; then the prefixes still to ask about.
        struct Pending { let login: Vault.Login; let print: String; let old: Result? }
        var pending: [Pending] = []
        for login in logins where !login.password.isEmpty {
            let print = fingerprint(login.password, key: key)
            let old = previous.first { $0.host == login.host && $0.account == login.account && $0.fingerprint == print }
            pending.append(Pending(login: login, print: print, old: old))
        }
        // abs, as below: with the clock set back, an answer "from the future" was never asked about again, yet
        // wasn't fresh either, so every check said the service couldn't be reached.
        let stale = pending.filter { p in p.old.map { abs(now.timeIntervalSince($0.checked)) >= maxAge } ?? true }
        let prefixes = Array(Set(stale.map { hashParts($0.login.password).prefix }))
        // Four at a time, not one after another: hundreds of passwords took minutes. And it stops when the screen
        // that asked goes away (the task is cancelled), rather than carrying on in the background.
        nonisolated(unsafe) let fetch = fetchRange
        var ranges: [String: String] = [:]
        var failed = false
        await withTaskGroup(of: (String, String?).self) { group in
            var next = 0
            func start() {
                guard next < prefixes.count, !Task.isCancelled else { return }
                let prefix = prefixes[next]
                next += 1
                group.addTask { (prefix, try? await fetch(prefix)) }
            }
            for _ in 0..<4 { start() }
            for await (prefix, range) in group {
                if let range { ranges[prefix] = range } else { failed = true }
                start()
            }
        }
        var unreachable = failed || ranges.count < prefixes.count
        var results: [Result] = []
        for p in pending {
            // abs: a clock set back didn't count as "fresh" for as long as it was out.
            if let old = p.old, abs(now.timeIntervalSince(old.checked)) < maxAge { results.append(old); continue }
            let (prefix, suffix) = hashParts(p.login.password)
            if let range = ranges[prefix] {
                results.append(Result(host: p.login.host, account: p.login.account, fingerprint: p.print,
                                      timesSeen: count(of: suffix, in: range), checked: now))
            } else {
                unreachable = true
                // Offline, the service down, or cancelled: the last answer stands until it can be checked again.
                if let old = p.old { results.append(old) }
            }
        }
        return (results, unreachable)
    }
}

extension BreachCheck {
    /// Checks The Vault's passwords and keeps what's found there (off the main thread, while it's
    /// unlocked). Returns the logins found in breaches, for Breach Alerts to tell you about.
    static func refresh(now: Date = Date(), maxAge: TimeInterval = 7 * 24 * 3600) async -> (breached: [Result], unreachable: Bool) {
        guard !Vault.isLocked, let key = Vault.derivedKey(for: "breach fingerprints") else { return ([], false) }
        let contents = Vault.read()
        let (results, unreachable) = await check(logins: contents.logins, previous: contents.breachChecks ?? [], key: key, now: now, maxAge: maxAge)
        // Only logins still saved: a deleted one's result goes with it. Written only when something changed: opening
        // Password Health within the week found nothing new, and The Vault was sealed and written to disk again anyway.
        func kept(_ logins: [Vault.Login]) -> [Result] {
            results.filter { r in logins.contains { $0.host == r.host && $0.account == r.account } }
        }
        if kept(contents.logins) != (contents.breachChecks ?? []) {
            Vault.update { contents in contents.breachChecks = kept(contents.logins) }
        }
        return (results.filter { $0.timesSeen > 0 }, unreachable)
    }
}
