import Security
import Foundation
import os

/// A throwaway email address for signing up to a site, made with mail.tm's free service
/// (https://api.mail.tm). The site never learns your real address, so it can't spam it, sell it or
/// link you to other sites, and a breach of the site leaks only an address you'll never use again.
///
/// mail.tm addresses are real inboxes, not forwarders: the confirmation emails sites send arrive
/// there, and Ufolio shows them in Throwaway Email (the ⋯ menu, and in The Vault). Kept in the Mac's login keychain,
/// not The Vault, so they're there without unlocking it.
struct EmailAlias: Codable, Identifiable, Hashable {
    var id = UUID()
    var address: String
    /// The inbox's own password at mail.tm (random, made by Ufolio).
    var password: String
    /// mail.tm's id for the inbox, to delete it later.
    var remoteID: String
    /// The site it was made for.
    var host: String
    var created = Date()
}

/// An email that arrived in a throwaway inbox.
struct AliasMessage: Identifiable, Hashable {
    var id: String
    var from: String
    var fromName: String
    var subject: String
    /// The first line or so, for the list.
    var intro: String
    var received: Date
    var seen: Bool
}

enum EmailAliases {
    enum Problem: Error, Equatable {
        /// mail.tm turned the request down: too many at once (it allows a few a second), or it's busy.
        case busy
        /// The inbox is gone (mail.tm removes ones left unused for a long while).
        case gone
        case unavailable(String)
    }

    static let server = URL(string: "https://api.mail.tm")!
    /// No cookies, no cache: mail.tm learns only what each request says. One for every request (a new one each time
    /// was never let go).
    private static let session = URLSession(configuration: .ephemeral)

    /// Sends a request and gives back the status and body. Real requests by default; tests replace it.
    nonisolated(unsafe) static var send: (URLRequest) async throws -> (Int, Data) = { request in
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    // MARK: mail.tm's API

    /// Makes a new inbox for `host`: picks one of mail.tm's domains, a random name on it, and a
    /// strong random password. Nothing about you or the site goes to mail.tm.
    static func create(for host: String) async throws -> EmailAlias {
        let domains = try await call("GET", "domains")
        guard let list = members(domains).first(where: { ($0["isActive"] as? Bool ?? true) && !($0["isPrivate"] as? Bool ?? false) }),
              let domain = list["domain"] as? String else { throw Problem.unavailable("mail.tm has no addresses to give out just now.") }
        let password = PasswordGenerator.make()
        // mail.tm turns some names down (taken, or on its own block list): a few tries, each a new name.
        for _ in 0..<4 {
            let address = "\(randomName())@\(domain)"
            do {
                let account = try await call("POST", "accounts", body: ["address": address, "password": password])
                guard let remoteID = account["id"] as? String else { throw Problem.unavailable("mail.tm didn’t make the address.") }
                return EmailAlias(address: (account["address"] as? String) ?? address, password: password, remoteID: remoteID, host: Domains.site(host))
            } catch Problem.unavailable(let why) {
                // Even the last try ends in Ufolio's own words below, not mail.tm's.
                NSLog("Ufolio: mail.tm turned an address down (\(why)); trying another")
            }
        }
        throw Problem.unavailable("Couldn’t make an address just now. Try again.")
    }

    /// The emails in the inbox, newest first.
    static func messages(for alias: EmailAlias) async throws -> [AliasMessage] {
        let token = try await signIn(alias)
        let page = try await call("GET", "messages", token: token)
        let formatter = ISO8601DateFormatter()
        return members(page).compactMap { m in
            guard let id = m["id"] as? String else { return nil }
            let from = m["from"] as? [String: Any]
            return AliasMessage(id: id, from: from?["address"] as? String ?? "", fromName: from?["name"] as? String ?? "",
                                subject: m["subject"] as? String ?? "", intro: m["intro"] as? String ?? "",
                                received: (m["createdAt"] as? String).flatMap(formatter.date(from:)) ?? Date(),
                                seen: m["seen"] as? Bool ?? false)
        }.sorted { $0.received > $1.received }
    }

    /// One email's text (the plain version, which is what a confirmation code or link needs).
    static func body(of message: AliasMessage, in alias: EmailAlias) async throws -> String {
        let token = try await signIn(alias)
        let full = try await call("GET", "messages/\(message.id)", token: token)
        if let text = full["text"] as? String, !text.isEmpty { return text }
        return plainText(fromHTML: (full["html"] as? [String])?.joined(separator: "\n") ?? "")
    }

    /// The link to confirm or verify the address, if the email has one (shown as a button: opening it
    /// is up to you).
    static func confirmLink(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let words = ["verify", "verif", "confirm", "activate", "activation", "validate"]
        let links = detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
            .filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        return links.first { url in words.contains { url.absoluteString.lowercased().contains($0) } }
    }

    /// An HTML email's words, without its markup. Done by hand: macOS's HTML reader runs WebKit, which
    /// would fetch the email's pictures (tracking pixels telling the sender it was opened).
    ///
    /// Read in one pass: the regular expressions it used went back over the rest of the email for every "<" or "<!--"
    /// that was never closed, so an email made of them kept a core busy for many minutes.
    static func plainText(fromHTML html: String) -> String {
        guard !html.isEmpty else { return "" }
        let b = Array(String(html.prefix(400_000)).utf8), n = b.count
        var out: [UInt8] = []
        out.reserveCapacity(n)
        func lower(_ c: UInt8) -> UInt8 { (65...90).contains(c) ? c + 32 : c }
        func isLetter(_ c: UInt8) -> Bool { (97...122).contains(lower(c)) || (48...57).contains(c) }
        /// Where `word` (lowercase ASCII) next starts from `start`, any case.
        func find(_ word: [UInt8], from start: Int) -> Int? {
            guard start < n, !word.isEmpty else { return nil }
            var i = start
            while i + word.count <= n {
                if lower(b[i]) == word[0], (1..<word.count).allSatisfy({ lower(b[i + $0]) == word[$0] }) { return i }
                i += 1
            }
            return nil
        }
        // Each closing looked for that isn't there is looked for only once.
        var missing = Set<[UInt8]>()
        func next(_ word: [UInt8], from start: Int) -> Int? {
            if missing.contains(word) { return nil }
            if let found = find(word, from: start) { return found }
            missing.insert(word)
            return nil
        }
        let blocks: Set<String> = ["br", "/p", "/div", "/tr", "/li", "/h1", "/h2", "/h3", "/h4", "/h5", "/h6"]
        var i = 0
        while i < n {
            guard b[i] == UInt8(ascii: "<") else { out.append(b[i]); i += 1; continue }
            if i + 4 <= n, Array(b[i..<(i + 4)]) == Array("<!--".utf8), let end = next(Array("-->".utf8), from: i + 4) {
                out.append(32); i = end + 3; continue
            }
            // No ">" left: the rest is words.
            guard let close = next([UInt8(ascii: ">")], from: i + 1) else { out.append(contentsOf: b[i...]); break }
            var nameEnd = i + 1
            if nameEnd < close, b[nameEnd] == UInt8(ascii: "/") { nameEnd += 1 }
            while nameEnd < close, isLetter(b[nameEnd]) { nameEnd += 1 }
            let name = String(decoding: b[(i + 1)..<nameEnd].map(lower), as: UTF8.self)
            if ["script", "style", "head"].contains(name), let end = next(Array("</\(name)".utf8), from: close + 1),
               let endClose = next([UInt8(ascii: ">")], from: end) {
                out.append(32); i = endClose + 1; continue
            }
            if blocks.contains(name) {
                out.append(10)
            } else if name == "a", let link = Self.href(in: Array(b[nameEnd..<close])) {
                // A link's address stays next to its words, so the confirmation link can be found in the text.
                out.append(32); out.append(contentsOf: link); out.append(32)
            } else {
                out.append(32)
            }
            i = close + 1
        }
        var text = String(decoding: out, as: UTF8.self)
        func replace(_ pattern: String, _ with: String) {
            text = text.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        for (entity, char) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: char, options: .caseInsensitive)
        }
        replace("[ \\t\\r\\f]+", " ")
        replace("\\s*\n\\s*", "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A link tag's address (`href="…"` or `href='…'`), from what follows its name.
    private static func href(in tag: [UInt8]) -> [UInt8]? {
        let lowered = tag.map { (65...90).contains($0) ? $0 + 32 : $0 }
        let space: Set<UInt8> = [32, 9, 10, 13, 12]
        guard let first = tag.first, space.contains(first) else { return nil }
        var i = 0
        while i + 4 <= lowered.count {
            if Array(lowered[i..<(i + 4)]) == Array("href".utf8) {
                var j = i + 4
                while j < tag.count, space.contains(tag[j]) { j += 1 }
                if j < tag.count, tag[j] == UInt8(ascii: "=") {
                    j += 1
                    while j < tag.count, space.contains(tag[j]) { j += 1 }
                    if j < tag.count, tag[j] == UInt8(ascii: "\"") || tag[j] == UInt8(ascii: "'") {
                        let start = j + 1
                        var end = start
                        while end < tag.count, tag[end] != UInt8(ascii: "\""), tag[end] != UInt8(ascii: "'") { end += 1 }
                        if end < tag.count, end > start { return Array(tag[start..<end]) }
                    }
                }
            }
            i += 1
        }
        return nil
    }

    /// Deletes the inbox at mail.tm (and everything in it).
    static func deleteRemote(_ alias: EmailAlias) async throws {
        let token = try await signIn(alias)
        _ = try await call("DELETE", "accounts/\(alias.remoteID)", token: token)
    }

    /// The most likely confirmation code in an email: 4 to 8 digits standing on their own, nearest to
    /// a word like "code". Shown with a Copy button; never filled anywhere without you.
    static func confirmationCode(in text: String) -> String? {
        let pattern = try! NSRegularExpression(pattern: "(?<![\\d£$€.,:/-])\\d{4,8}(?![\\d,:/-]|\\.\\d|%)")
        let ns = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        let keywords = try! NSRegularExpression(pattern: "code|verif|confirm|one.?time|otp|pin", options: .caseInsensitive)
        let hints = keywords.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range.location)
        guard !hints.isEmpty else { return matches.count == 1 ? ns.substring(with: matches[0].range) : nil }
        let best = matches.min { a, b in
            hints.map { abs($0 - a.range.location) }.min()! < hints.map { abs($0 - b.range.location) }.min()!
        }!
        return ns.substring(with: best.range)
    }

    private static func signIn(_ alias: EmailAlias) async throws -> String {
        let answer = try await call("POST", "token", body: ["address": alias.address, "password": alias.password])
        guard let token = answer["token"] as? String else { throw Problem.gone }
        return token
    }

    @discardableResult
    private static func call(_ method: String, _ path: String, body: [String: Any]? = nil, token: String? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: server.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/ld+json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (status, data) = try await send(request)
        switch status {
        case 200...299: break
        case 401, 404: throw Problem.gone
        case 429: throw Problem.busy
        default:
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let detail = object?["hydra:description"] as? String ?? object?["detail"] as? String ?? object?["message"] as? String
            throw Problem.unavailable(detail ?? "mail.tm answered \(status).")
        }
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// A list from mail.tm: "hydra:member" in its JSON-LD answers.
    private static func members(_ object: [String: Any]) -> [[String: Any]] {
        object["hydra:member"] as? [[String: Any]] ?? object["member"] as? [[String: Any]] ?? []
    }

    /// Twelve random lowercase letters and digits: nothing that says who you are or which site it's for.
    static func randomName() -> String {
        let chars = Array("abcdefghijkmnopqrstuvwxyz23456789")
        var bytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    // MARK: Kept in the login keychain (read off the main thread: the keychain can ask once after an update)

    /// Posted on the main thread when the addresses change, so every list of them reads them again.
    static let changed = Notification.Name("ufolioThrowawayEmailChanged")

    static func all() -> [EmailAlias] { AliasStore.load().sorted { $0.created > $1.created } }

    /// Makes an address for the site and keeps it, ready to fill the sign-up form.
    static func makeAlias(for host: String) async throws -> EmailAlias {
        let alias = try await create(for: host)
        // Couldn't be kept: the inbox would be filled in with its password lost, so it's deleted instead.
        guard AliasStore.change({ $0.append(alias) }) else {
            try? await deleteRemote(alias)
            throw Problem.unavailable("The address couldn’t be kept on this Mac. Try again.")
        }
        announce()
        return alias
    }

    /// Deletes the inbox at mail.tm and forgets it. If mail.tm already removed it, it's forgotten anyway.
    static func remove(_ alias: EmailAlias) async throws {
        do { try await deleteRemote(alias) } catch Problem.gone {}
        guard AliasStore.change({ $0.removeAll { $0.id == alias.id } }) else {
            throw Problem.unavailable("The address was deleted, but couldn’t be removed from this Mac. Try again.")
        }
        announce()
    }

    /// Addresses made before they moved out of The Vault: brought out once it's open, then gone from it.
    static func moveOutOfVault() {
        let old = Vault.read().aliases ?? []
        guard !old.isEmpty else { return }
        guard AliasStore.change({ list in for alias in old where !list.contains(where: { $0.id == alias.id }) { list.append(alias) } }) else { return }
        _ = Vault.update { $0.aliases = nil }
        announce()
    }

    /// Forgets every address on this Mac (Reset Ufolio); their inboxes stay at mail.tm until it removes them.
    static func forgetAll() {
        _ = AliasStore.change { $0.removeAll() }
        announce()
    }

    private static func announce() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
    }
}

/// The addresses, as one item in the login keychain (in memory alone while testing).
enum AliasStore {
    private static let service = "Ufolio Throwaway Email"
    private static let account = "addresses"
    /// What the keychain holds, once read; nil until then. Changes go through `change`, under the lock.
    private static let cache = OSAllocatedUnfairLock<[EmailAlias]?>(initialState: nil)

    static func load() -> [EmailAlias] {
        cache.withLock { known in
            if let known { return known }
            let read = Vault.usesKeychain ? readKeychain() : []
            known = read
            return read
        }
    }

    /// Changes the list and writes it; false (and nothing changed) if it couldn't be written.
    static func change(_ edit: (inout [EmailAlias]) -> Void) -> Bool {
        cache.withLock { known in
            var list = known ?? (Vault.usesKeychain ? readKeychain() : [])
            edit(&list)
            guard !Vault.usesKeychain || writeKeychain(list) else { return false }
            known = list
            return true
        }
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static func readKeychain() -> [EmailAlias] {
        var asked = query
        asked[kSecReturnData as String] = true
        asked[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(asked as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return [] }
        return (try? JSONDecoder().decode([EmailAlias].self, from: data)) ?? []
    }

    private static func writeKeychain(_ list: [EmailAlias]) -> Bool {
        guard !list.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        guard let data = try? JSONEncoder().encode(list) else { return false }
        let found = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if found == errSecSuccess { return true }
        guard found == errSecItemNotFound else { return false }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "Ufolio – Throwaway Email"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
