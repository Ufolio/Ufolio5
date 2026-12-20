import Foundation

/// Head Start for links to pages of the site you're on: which are fetched when the pointer rests on them.
///
/// WebKit uses a page fetched early only if its site lets copies be kept for a while (Cache-Control's max-age); any
/// other is asked for twice and opens no sooner. The page you're on tells: its site answers for the next one much as it
/// did for this one, so nothing is fetched to find out.
enum LinkAhead {
    /// The site lets its pages be kept for at least this many seconds: long enough to go from resting on a link to its click.
    static let minimumAge = 10

    /// Whether a page that came with these headers could have been fetched early and still been used.
    static func isReusable(cacheControl: String?, vary: String?) -> Bool {
        let rules = (cacheControl ?? "").lowercased().split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !rules.contains(where: { $0.hasPrefix("no-store") || $0.hasPrefix("no-cache") }),
              let age = rules.first(where: { $0.hasPrefix("max-age=") }).flatMap({ Int($0.dropFirst(8).trimmingCharacters(in: ["\""])) }),
              age >= minimumAge else { return false }
        // A page that varies by what is asked for: an early fetch asks for anything, a click for a page, so it's never used.
        let varies = (vary ?? "").lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return !varies.contains("accept") && !varies.contains("*")
    }

    /// A page it does no harm to ask for unclicked: never one that does something (as Head Start's own rule), puts
    /// something in a basket or votes, nor a file. Leaving out too many only means those open as they always did.
    static func mayFetch(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, !PageRules.hasSideEffects(url) else { return false }
        let text = (url.path + "?" + (url.query ?? "")).lowercased().filter { $0 != "-" && $0 != "_" && $0 != "." }
        guard !["addto", "cart", "basket", "checkout", "purchase", "download", "vote", "subscribe", "approve", "accept", "signin", "login",
                "oauth", "verify", "activate", "reset", "wpadmin"].contains(where: text.contains) else { return false }
        return ["", "html", "htm", "php", "asp", "aspx", "jsp"].contains(url.pathExtension.lowercased())
    }
}
