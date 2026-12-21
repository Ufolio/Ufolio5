import Foundation

/// What the address bar does with what was typed: open it as an address, or search for it.
enum AddressInput {
    static func resolve(_ text: String, search: (String) -> URL) -> URL? {
        // Text typed or dropped with line breaks inside is joined as Paste and Go joins it (it was opened or searched
        // for with the breaks in it).
        let s = joiningLines(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !s.isEmpty else { return nil }
        // Spaces make it a search, except in an address written out in full
        // ("https://example.com/my file.pdf"), which opens with them encoded.
        if s.contains(" "), !(hasScheme(s) && s.contains("://")) { return search(s) }
        if hasScheme(s), let url = URL(string: s) { return url }
        if s.contains(" ") { return search(s) }

        var host = String(s.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        // A name and password before the host ("admin:secret@192.168.1.1"): judged by the host after them. Read as
        // "admin" with a bad port, it was searched for, and the password went to the search engine as you typed.
        if let at = host.lastIndex(of: "@"), host[..<at].contains(":") { host = String(host[host.index(after: at)...]) }
        // An IPv6 address, "[::1]:8080" or "[fe80::1]/admin": opened (it used to be searched for, sent to the search engine).
        if host.hasPrefix("["), host.contains("]") { return URL(string: "http://" + s) ?? search(s) }
        var name = host.split(separator: ":", maxSplits: 1).first.map(String.init) ?? host
        if name.hasSuffix(".") { name.removeLast() }   // "example.com." is example.com, as typed in Safari
        if isLocal(name) || isIPv4(name) { return URL(string: "http://" + s) ?? search(s) }   // "localhost:abc": Enter did nothing   // a bare IP address rarely has https
        if looksLikeDomain(name) { return URL(string: "https://" + s) ?? search(s) }
        // A device on your network by its name and port ("nas:5000", "devbox:8080"): opened, not searched for.
        let parts = host.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port), !name.isEmpty,
           name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) { return URL(string: "http://" + s) ?? search(s) }
        return search(s)
    }

    /// An address broken over lines (as mail wraps a long link) joined up, as Safari does; other text's line breaks
    /// become spaces.
    static func joiningLines(_ text: String) -> String {
        guard text.rangeOfCharacter(from: .newlines) != nil else { return text }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let isAddress = (lines.first.map { $0.contains("://") || $0.lowercased().hasPrefix("www.") } ?? false) && !lines.contains { $0.contains(" ") }
        return isAddress ? lines.joined() : lines.joined(separator: " ")
    }

    /// Typed text that would open as an address rather than a search.
    static func isAddress(_ text: String) -> Bool {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Nothing (or only spaces) isn't an address: resolve's nil compared as "not a search", so it counted as one.
        guard let url = resolve(s, search: { _ in URL(string: "search:")! }) else { return false }
        return url.scheme != "search"
    }

    /// This Mac or the local network (opened over http, never warned about).
    static func isLocal(_ host: String) -> Bool {
        let name = host.lowercased()
        // IPv6 loopback and local-network ones too, and home-network names ("router.lan"): they were upgraded
        // to https, and the router or dev server didn't answer.
        let bare = name.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if bare == "::1" || bare.hasPrefix("fe80:") || bare.hasPrefix("fc") && bare.contains(":") || bare.hasPrefix("fd") && bare.contains(":") { return true }
        return name == "localhost" || name.hasSuffix(".localhost") || name.hasSuffix(".local") || name.hasSuffix(".lan")
            || name.hasSuffix(".home.arpa") || name.hasSuffix(".internal") || name.hasSuffix(".home") || isPrivateIPv4(name)
    }

    /// 0.x, 10.x, 127.x, 169.254.x, 172.16–31.x and 192.168.x: this Mac and the network you're on. Any IPv4 address
    /// counted, so a server out on the internet (203.0.113.9) was never warned about over plain http.
    private static func isPrivateIPv4(_ s: String) -> Bool {
        guard isIPv4(s) else { return false }
        let p = s.split(separator: ".").compactMap { Int($0) }
        // 0.x too: 0.0.0.0 reaches this Mac, so a redirect there counted as out on the internet.
        return p[0] == 0 || p[0] == 10 || p[0] == 127 || (p[0] == 169 && p[1] == 254) || (p[0] == 172 && (16...31).contains(p[1]))
            || (p[0] == 192 && p[1] == 168)
    }

    private static func hasScheme(_ s: String) -> Bool {
        guard let colon = s.firstIndex(of: ":") else { return false }
        let scheme = s[..<colon].lowercased()
        if ["http", "https", "file", "about", "data", "blob", "mailto"].contains(scheme) { return true }
        return false
    }

    private static func isPunycodeLabel(_ label: Substring) -> Bool {
        label.lowercased().hasPrefix("xn--") && label.count > 4
            && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    /// Has a dot and ends in a top-level domain of two or more letters, e.g. "example.com".
    private static func looksLikeDomain(_ s: String) -> Bool {
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        // Letters, or an international ending written in ASCII ("xn--p1ai", .рф), which has digits and hyphens.
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2,
              tld.allSatisfy({ $0.isLetter }) || isPunycodeLabel(tld) else { return false }
        // "_" too, below the ending ("dev_box.corp.example.com"): such names were sent to the search engine.
        return labels.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
    }
}
