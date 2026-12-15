import Foundation

/// What the address bar does with what was typed: open it as an address, or search for it.
enum AddressInput {
    static func resolve(_ text: String, search: (String) -> URL) -> URL? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        // Spaces make it a search, except in an address written out in full
        // ("https://example.com/my file.pdf"), which opens with them encoded.
        if s.contains(" "), !(hasScheme(s) && s.contains("://")) { return search(s) }
        if hasScheme(s), let url = URL(string: s) { return url }
        if s.contains(" ") { return search(s) }

        let host = String(s.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        var name = host.split(separator: ":", maxSplits: 1).first.map(String.init) ?? host
        if name.hasSuffix(".") { name.removeLast() }   // "example.com." is example.com, as typed in Safari
        if isLocal(name) { return URL(string: "http://" + s) }
        if looksLikeDomain(name) { return URL(string: "https://" + s) ?? search(s) }
        return search(s)
    }

    /// Typed text that would open as an address rather than a search.
    static func isAddress(_ text: String) -> Bool {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return resolve(s, search: { _ in URL(string: "search:")! })?.scheme != "search"
    }

    /// This Mac or the local network (opened over http, never warned about).
    static func isLocal(_ host: String) -> Bool {
        let name = host.lowercased()
        return name == "localhost" || name.hasSuffix(".localhost") || name.hasSuffix(".local") || isIPv4(name)
    }

    private static func hasScheme(_ s: String) -> Bool {
        guard let colon = s.firstIndex(of: ":") else { return false }
        let scheme = s[..<colon].lowercased()
        if ["http", "https", "file", "about", "data", "blob", "mailto"].contains(scheme) { return true }
        return false
    }

    private static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    /// Has a dot and ends in a top-level domain of two or more letters, e.g. "example.com".
    private static func looksLikeDomain(_ s: String) -> Bool {
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2,
              tld.allSatisfy({ $0.isLetter }) else { return false }
        return labels.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }
    }
}
