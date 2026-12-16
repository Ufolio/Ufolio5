import Foundation

/// Rules Head Start uses to decide what to load ahead.
enum PageRules {
    /// The same page, however it was written (trailing slash, #section, www).
    static func same(_ a: URL, _ b: URL) -> Bool {
        func key(_ u: URL) -> String {
            guard var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u.absoluteString }
            c.fragment = nil
            c.scheme = c.scheme?.lowercased()
            c.host = c.host?.lowercased().strippingWWW
            var s = c.string ?? u.absoluteString
            if s.hasSuffix("/") { s.removeLast() }
            return s
        }
        return key(a) == key(b)
    }

    /// Links that do something rather than show something are never loaded early.
    static func hasSideEffects(_ url: URL) -> Bool {
        let text = (url.path + "?" + (url.query ?? "")).lowercased()
        if ["action=", "token=", "/api/"].contains(where: text.contains) { return true }
        // Words read without - _ or . between them: "sign_out", "log.out" and "Sign-Off" were missed,
        // and loading one ahead signed you out.
        let words = text.filter { $0 != "-" && $0 != "_" && $0 != "." }
        return ["logout", "signout", "logoff", "signoff", "unsubscribe", "delete", "remove",
                "cancel", "confirm"].contains { words.contains($0) }
    }

}
