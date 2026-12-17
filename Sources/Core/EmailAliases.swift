import Security
import Foundation

/// A throwaway email address for signing up to a site, made with mail.tm's free service
/// (https://api.mail.tm). The site never learns your real address, so it can't spam it, sell it or
/// link you to other sites, and a breach of the site leaks only an address you'll never use again.
///
/// mail.tm addresses are real inboxes, not forwarders: the confirmation emails sites send arrive
/// there, and Ufolio shows them in The Vault. Its password lives in The Vault and nowhere else.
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
        for attempt in 0..<4 {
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
    static func plainText(fromHTML html: String) -> String {
        guard !html.isEmpty else { return "" }
        var text = String(html.prefix(400_000))
        func replace(_ pattern: String, _ with: String) {
            text = text.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        replace("<(script|style|head)[^>]*>[\\s\\S]*?</\\1\\s*>", " ")
        replace("<!--[\\s\\S]*?-->", " ")
        replace("<(br|/p|/div|/tr|/li|/h[1-6])[^>]*>", "\n")
        // A link's address stays next to its words, so the confirmation link can be found in the text.
        replace("<a\\s[^>]*href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>", " $1 ")
        replace("<[^>]+>", " ")
        for (entity, char) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: char, options: .caseInsensitive)
        }
        replace("[ \\t]+", " ")
        replace("\\s*\n\\s*", "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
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

    // MARK: Kept in The Vault (off the main thread, only while it's unlocked)

    static func all() -> [EmailAlias] { (Vault.read().aliases ?? []).sorted { $0.created > $1.created } }

    /// Makes an address for the site and keeps it in The Vault, ready to fill the sign-up form.
    static func makeAlias(for host: String) async throws -> EmailAlias {
        let alias = try await create(for: host)
        let kept = Vault.update { contents in
            var list = contents.aliases ?? []
            list.append(alias)
            contents.aliases = list
        }
        // Locked meanwhile: the inbox would be filled in with its password lost, so it's deleted instead.
        guard kept else {
            try? await deleteRemote(alias)
            throw Problem.unavailable("The Vault locked before the address could be kept. Unlock it and try again.")
        }
        return alias
    }

    /// Deletes the inbox at mail.tm and forgets it. If mail.tm already removed it, it's forgotten anyway.
    static func remove(_ alias: EmailAlias) async throws {
        do { try await deleteRemote(alias) } catch Problem.gone {}
        guard Vault.update({ $0.aliases?.removeAll { $0.id == alias.id } }) else {
            throw Problem.unavailable("The address was deleted, but The Vault locked before it could forget it. Unlock it and remove it again.")
        }
    }
}
