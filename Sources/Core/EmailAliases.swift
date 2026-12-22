import Foundation
import os

/// A throwaway email address for signing up to a site, made with Guerrilla Mail's free service
/// (https://www.guerrillamail.com). The site never learns your real address, so it can't spam it, sell it or
/// link you to other sites, and a breach of the site leaks only an address you'll never use again.
///
/// These are real inboxes, not forwarders: the confirmation emails sites send arrive there, are kept for an hour, and
/// Ufolio shows them in Throwaway Email (the ⋯ menu). Throwaway: kept in memory only, nothing to do with
/// The Vault or the keychain (whose password prompt came up each time), and gone when Ufolio quits.
struct EmailAlias: Codable, Identifiable, Hashable {
    var id = UUID()
    /// What the site is given: Guerrilla Mail's scrambled alias for the inbox.
    var address: String
    /// The inbox's own name (random, made by Ufolio). Never shown or given out: it has no password, so anyone who knows
    /// the name can open the inbox.
    var inbox: String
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
        /// Guerrilla Mail turned the request down: too many at once, or it's busy.
        case busy
        /// The email is gone (Guerrilla Mail keeps each for an hour).
        case gone
        case unavailable(String)
    }

    static let server = URL(string: "https://api.guerrillamail.com/ajax.php")!
    /// No cookies, no cache: Guerrilla Mail learns only what each request says, and one address isn't tied to the next by
    /// a cookie. One for every request (a new one each time was never let go).
    private static let session: URLSession = {
        let plain = URLSessionConfiguration.ephemeral
        plain.httpCookieStorage = nil
        plain.httpShouldSetCookies = false
        plain.urlCache = nil
        return URLSession(configuration: plain)
    }()

    /// Sends a request and gives back the status and body. Real requests by default; tests replace it.
    nonisolated(unsafe) static var send: (URLRequest) async throws -> (Int, Data) = { request in
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    // MARK: Guerrilla Mail's API (https://www.guerrillamail.com/GuerrillaMailAPI.html)

    /// Makes a new inbox for `host`, with a random name. Nothing about you or the site goes to Guerrilla Mail (its
    /// documentation asks for your IP address and browser too: it answers without them, and they aren't sent).
    static func create(for host: String) async throws -> EmailAlias {
        let inbox = randomName()
        let (alias, token) = try await open(inbox)
        let made = EmailAlias(address: alias, inbox: inbox, host: Domains.site(host))
        tokens.withLock { $0[made.id] = token }
        return made
    }

    /// The emails in the inbox, newest first.
    static func messages(for alias: EmailAlias) async throws -> [AliasMessage] {
        try await list(for: alias).compactMap { m -> AliasMessage? in
            guard let id = text(m["mail_id"]), let from = m["mail_from"] as? String else { return nil }
            // Its own welcome, which says the inbox's real name.
            if from.lowercased() == "no-reply@guerrillamail.com" { return nil }
            let sent = text(m["mail_timestamp"]).flatMap(Double.init) ?? 0
            // Its subject and first lines come with their characters coded ("&#039;").
            return AliasMessage(id: id, from: from, fromName: "", subject: BookmarkImport.decode(m["mail_subject"] as? String ?? ""),
                                intro: BookmarkImport.decode(m["mail_excerpt"] as? String ?? ""),
                                received: sent > 0 ? Date(timeIntervalSince1970: sent) : Date(), seen: text(m["mail_read"]) == "1")
        }.sorted { $0.received > $1.received }
    }

    /// One email's text (its words, which is what a confirmation code or link needs).
    static func body(of message: AliasMessage, in alias: EmailAlias) async throws -> String {
        let full = try await inSession(alias) { token in
            try await call("fetch_email", ["email_id": message.id], token: token) as? [String: Any]   // "false" when it hasn't it
        }
        guard let full else { throw Problem.gone }
        return plainText(fromHTML: full["mail_body"] as? String ?? "")
    }

    /// The link to confirm or verify the address, if the email has one (shown as a button: opening it
    /// is up to you).
    static func confirmLink(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let words = ["verify", "verif", "confirm", "activate", "activation", "validate"]
        let text = String(text.prefix(searchedLength))   // as the code: only the start of a huge email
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
            if ["script", "style", "head"].contains(name), let end = next(Array("</\(name)".utf8), from: close + 1) {
                // No ">" after its closing tag: the rest is the script's. (Noted as missing from there, the ">" was then
                // taken as missing from here too, and the script, tags and all, was shown as the email's words.)
                guard let endClose = next([UInt8(ascii: ">")], from: end) else { out.append(32); break }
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
        // Numbered character codes too, in one pass (BookmarkImport.decode): only a few named ones were turned back, so
        // most emails read "We&#8217;re" and "&#169; 2026".
        text = BookmarkImport.decode(text)
        // Every kind of space, not only the ordinary ones: a long run of "&nbsp;" was left for the next line, which took
        // minutes over a big email made of them.
        replace("[^\\S\\n]+", " ")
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
                        // Up to the quote it opened with: an address in double quotes with an apostrophe in it was cut off there.
                        let quote = tag[j], start = j + 1
                        var end = start
                        while end < tag.count, tag[end] != quote { end += 1 }
                        if end < tag.count, end > start { return Array(tag[start..<end]) }
                    }
                }
            }
            i += 1
        }
        return nil
    }

    /// Deletes the emails in the inbox at Guerrilla Mail, and has it forget the address. (There's no deleting the address
    /// itself: later emails to it are dropped after an hour, in an inbox whose name nobody was given.)
    static func deleteRemote(_ alias: EmailAlias) async throws {
        // It lists 20 at a time: a few rounds, or an inbox filling up as it's emptied would go on for good.
        for _ in 0..<10 {
            let ids = Set(try await list(for: alias).compactMap { text($0["mail_id"]) })
            if ids.isEmpty { break }
            let named = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ("email_ids[\($0.offset)]", $0.element) })
            _ = try await inSession(alias) { token in try await call("del_email", named, token: token) }
        }
        _ = try await inSession(alias) { token in try await call("forget_me", ["email_addr": alias.inbox], token: token) }
    }

    /// The most likely confirmation code in an email: 4 to 8 digits standing on their own, nearest to
    /// a word like "code". Shown with a Copy button; never filled anywhere without you.
    static func confirmationCode(in text: String) -> String? {
        // Only the start of a long email: run on the main thread as it opens, a sender's megabytes of numbers and
        // "code"s were each measured against every other, and held Ufolio up.
        let ns = String(text.prefix(searchedLength)) as NSString
        let matches = codePattern.matches(in: ns as String, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        let hints = codeKeywords.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)).map(\.range.location)
        guard !hints.isEmpty else { return matches.count == 1 ? ns.substring(with: matches[0].range) : nil }
        // Both lists are in the order they're found: each code's nearest hint is found walking along the hints once.
        var h = 0, best = matches[0], bestGap = Int.max
        for match in matches {
            let at = match.range.location
            while h + 1 < hints.count, hints[h + 1] <= at { h += 1 }
            var gap = abs(hints[h] - at)
            if h + 1 < hints.count { gap = min(gap, abs(hints[h + 1] - at)) }
            if gap < bestGap { best = match; bestGap = gap }
        }
        return ns.substring(with: best.range)
    }

    /// How much of an email the code and link are looked for in.
    private static let searchedLength = 200_000

    // Made once: they were compiled again for every email opened.
    // After a letter or two and a dash ("G-482913", as Google sends them) or a word's colon ("Code:482913") too.
    private static let codePattern = try! NSRegularExpression(pattern: "(?:(?<![\\d£$€.,:/-])|(?<=\\b[A-Z]{1,2}-)|(?<=[A-Za-z]:))\\d{4,8}(?![\\d,:/-]|\\.\\d|%)")
    private static let codeKeywords = try! NSRegularExpression(pattern: "code|verif|confirm|one.?time|otp|pin", options: .caseInsensitive)

    /// Each address's session at Guerrilla Mail: it ends after about 18 minutes unused, and is then opened again by name.
    private static let tokens = OSAllocatedUnfairLock<[UUID: String]>(initialState: [:])

    /// Opens an inbox by name in a session of its own, so no two addresses are ever in one: its alias and the session.
    private static func open(_ inbox: String) async throws -> (alias: String, token: String) {
        guard let answer = try await call("set_email_user", ["email_user": inbox, "lang": "en"]) as? [String: Any],
              let token = answer["sid_token"] as? String, !token.isEmpty,
              let alias = answer["alias"] as? String, !alias.isEmpty,
              let parts = (answer["email_addr"] as? String)?.split(separator: "@"), parts.count == 2,
              parts[0].lowercased() == inbox else { throw Problem.unavailable("Guerrilla Mail didn’t make the address. Try again.") }
        return ("\(alias)@\(parts[1])", token)
    }

    /// Does something in the address's session, once more in a fresh one if it had ended (`work` gives nil).
    private static func inSession<T>(_ alias: EmailAlias, _ work: (String) async throws -> T?) async throws -> T? {
        if let token = tokens.withLock({ $0[alias.id] }), let done = try await work(token) { return done }
        let token = try await open(alias.inbox).token
        tokens.withLock { $0[alias.id] = token }
        return try await work(token)
    }

    /// The newest emails (20 at most), as Guerrilla Mail lists them.
    private static func list(for alias: EmailAlias) async throws -> [[String: Any]] {
        let found = try await inSession(alias) { token -> [[String: Any]]? in
            // Another inbox's list, should a session ever be given a new address, is never shown as this one's.
            guard let page = try await call("get_email_list", ["offset": "0"], token: token) as? [String: Any],
                  let owner = (page["email"] as? String)?.split(separator: "@").first, owner.lowercased() == alias.inbox else { return nil }
            return page["list"] as? [[String: Any]] ?? []
        }
        guard let found else { throw Problem.unavailable("Guerrilla Mail couldn’t open this inbox just now. Try again.") }
        return found
    }

    /// A number or a word, as either comes ("mail_id":1 or "1").
    private static func text(_ value: Any?) -> String? { (value as? String) ?? (value as? NSNumber)?.stringValue }

    private static func call(_ function: String, _ values: [String: String], token: String? = nil) async throws -> Any? {
        // In the body, not the address: the session and the inbox's name are its only keys.
        var values = values
        values["f"] = function
        if let token { values["sid_token"] = token }
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")
        var request = URLRequest(url: server)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(values.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: safe) ?? "")=\(value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")"
        }.joined(separator: "&").utf8)
        let (status, data) = try await send(request)
        switch status {
        case 200...299: break
        case 429, 503: throw Problem.busy
        default: throw Problem.unavailable("Guerrilla Mail isn’t answering properly just now (\(status)). Try again later.")
        }
        return try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }

    /// Twelve random lowercase letters and digits: nothing that says who you are or which site it's for.
    static func randomName() -> String {
        // The system's secure generator, each character picked evenly: the answer of SecRandomCopyBytes was ignored (had it
        // failed, every address was "aaaaaaaaaaaa"), and 256 isn't a multiple of these 33 characters, so some came up more.
        let chars = Array("abcdefghijkmnopqrstuvwxyz23456789")
        var system = SystemRandomNumberGenerator()
        return String((0..<12).map { _ in chars[Int.random(in: 0..<chars.count, using: &system)] })
    }

    // MARK: Kept in memory for this session (see AliasStore): no keychain, no Vault, nothing on disk

    /// Posted on the main thread when the addresses change, so every list of them reads them again.
    static let changed = Notification.Name("ufolioThrowawayEmailChanged")

    static func all() -> [EmailAlias] { AliasStore.load().sorted { $0.created > $1.created } }

    /// Makes an address for the site and keeps it, ready to fill the sign-up form.
    static func makeAlias(for host: String) async throws -> EmailAlias {
        let alias = try await create(for: host)
        AliasStore.change { $0.append(alias) }
        announce()
        return alias
    }

    /// Deletes its emails at Guerrilla Mail and forgets it.
    static func remove(_ alias: EmailAlias) async throws {
        try await deleteRemote(alias)
        tokens.withLock { $0[alias.id] = nil }
        AliasStore.change { $0.removeAll { $0.id == alias.id } }
        announce()
    }

    /// Forgets every address on this Mac (Reset Ufolio); their emails go from Guerrilla Mail within the hour.
    static func forgetAll() {
        tokens.withLock { $0.removeAll() }
        AliasStore.change { $0.removeAll() }
        announce()
    }

    private static func announce() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
    }
}

/// The addresses this session has made, in memory alone: nothing is written to disk, the keychain or The Vault.
enum AliasStore {
    private static let list = OSAllocatedUnfairLock<[EmailAlias]>(initialState: [])

    static func load() -> [EmailAlias] { list.withLock { $0 } }

    static func change(_ edit: (inout [EmailAlias]) -> Void) { list.withLock { edit(&$0) } }
}
