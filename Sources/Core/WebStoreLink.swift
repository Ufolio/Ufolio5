import Foundation

/// Chrome Web Store links: which extension one is about.
enum WebStoreLink {
    /// The 32-letter extension ID in a Chrome Web Store link (or the ID on its own).
    private static let pattern = try! NSRegularExpression(pattern: "(?:^|[/=])([a-p]{32})(?:$|[/?#&])")   // made once

    /// A bare extension ID: 32 letters from a to p.
    static func isID(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "p") }
    }

    static func id(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = pattern.firstMatch(in: trimmed, range: range),
              let idRange = Range(match.range(at: 1), in: trimmed) else { return nil }
        return String(trimmed[idRange])
    }

    /// The extension a Chrome Web Store page is about (its own page, not a search or a list).
    static func pageID(_ url: URL) -> String? {
        guard url.scheme == "https", let host = url.host?.lowercased(),
              host == "chromewebstore.google.com" || (host == "chrome.google.com" && url.path.hasPrefix("/webstore/")),
              url.path.contains("/detail/") else { return nil }
        return id(from: url.absoluteString)
    }
}
