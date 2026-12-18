import AppKit

/// Report a Broken Site: a new GitHub issue, opened in your default browser and filled in with
/// the site and Ufolio's version, for you to add to and send yourself. Only the site's scheme and
/// host go in it, never the page's path or query (those can hold names, searches or tokens).
enum BrokenSiteReport {
    static let newIssue = "https://github.com/Ufolio/Ufolio5/issues/new"

    /// "https://example.com", or "https://example.com:8443": the page's address without the rest.
    static func origin(of page: URL) -> String? {
        guard let parts = URLComponents(url: page, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let port = parts.port.map { ":\($0)" } ?? ""
        // An IPv6 address, readable back. URLComponents already gives it in brackets: they were doubled ("[[::1]]").
        let shown = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(shown)\(port)"
    }

    /// The new-issue address, its title, body and label written out. Each value is encoded
    /// strictly: URLComponents would leave "&", "=" and "+" in a value as they are, and GitHub
    /// would read them as the next field or a space.
    static func url(for page: URL, version: String) -> URL? {
        guard let origin = origin(of: page), let host = page.host?.lowercased() else { return nil }
        let fields = [
            ("title", "Broken site: \(Domains.site(host))"),
            ("body", "Site: \(origin)\n\nUfolio \(version)\n\n(Describe what’s broken, if you like.)"),
            ("labels", "broken-site"),
        ]
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#/")
        let query = fields.compactMap { name, value in value.addingPercentEncoding(withAllowedCharacters: allowed).map { "\(name)=\($0)" } }
        return URL(string: newIssue + "?" + query.joined(separator: "&"))
    }

    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "(unknown version)"
    }

    /// Opens the report for `page` in your default browser; false if it couldn't.
    @discardableResult
    static func open(_ page: URL?) -> Bool {
        guard let page, let url = url(for: page, version: appVersion) else { return false }
        return NSWorkspace.shared.open(url)
    }
}
