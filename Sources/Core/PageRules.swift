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
        return ["logout", "log-out", "signout", "sign-out", "logoff", "unsubscribe", "delete", "remove",
                "cancel", "confirm", "action=", "token=", "/api/"].contains { text.contains($0) }
    }

}
