import Foundation

/// What the address bar does with what was typed: open it as an address, or search for it.
enum AddressInput {
    static func resolve(_ text: String, search: (String) -> URL) -> URL? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.contains(" ") { return search(s) }
        if hasScheme(s), let url = URL(string: s) { return url }

        let host = String(s.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        let name = host.split(separator: ":", maxSplits: 1).first.map(String.init) ?? host
        if name == "localhost" || isIPv4(name) || name.hasSuffix(".local") {
            return URL(string: "http://" + s)
        }
        if looksLikeDomain(name) { return URL(string: "https://" + s) ?? search(s) }
        return search(s)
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
