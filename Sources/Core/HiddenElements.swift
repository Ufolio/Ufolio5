import Foundation

/// Things you've hidden on sites with "Hide an Element": a CSS selector for each, kept per site
/// (example.com, so on its every page and subdomain). Used on the main thread, as the other stores.
final class HiddenElements: ObservableObject {
    static let shared = HiddenElements(defaults: .standard)
    static let key = "hiddenElements"

    @Published private(set) var sites: [String: [String]] = [:]
    private let defaults: UserDefaults?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        sites = defaults?.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
    }

    /// A private window's: what you'd hidden already still hidden there, and anything hidden in
    /// it forgotten when it closes (never saved, nor listed in Settings).
    init(privateOver base: HiddenElements) {
        defaults = nil
        sites = base.sites
    }

    func selectors(for site: String) -> [String] { sites[site] ?? [] }

    func add(_ selector: String, site: String) {
        let selector = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a selector: a brace could end the rule and style the page, and "<" end the style tag. And no "/*",
        // which commented out every rule after it: the site's other hidden things came back.
        guard !selector.isEmpty, !site.isEmpty, Self.isSafe(selector) else { return }
        var list = sites[site] ?? []
        guard !list.contains(selector) else { return }
        list.append(selector)
        sites[site] = list
        save()
    }

    static func isSafe(_ selector: String) -> Bool {
        selector.count < 500 && !selector.contains(where: { "{}<".contains($0) }) && !selector.contains("/*") && isClosed(selector)
    }

    /// Every "[", "(" and quote closed: one left open (`a[title="x`) swallowed the rules after it, as "/*" did, and
    /// the site's other hidden things came back.
    private static func isClosed(_ selector: String) -> Bool {
        var open: [Character] = [], quote: Character?, escaped = false
        for c in selector {
            if escaped { escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if let q = quote { if c == q { quote = nil }; continue }
            switch c {
            case "\"", "'": quote = c
            case "[", "(": open.append(c)
            case "]": guard open.popLast() == "[" else { return false }
            case ")": guard open.popLast() == "(" else { return false }
            default: break
            }
        }
        return open.isEmpty && quote == nil && !escaped
    }

    func remove(_ selector: String, site: String) {
        sites[site]?.removeAll { $0 == selector }
        if sites[site]?.isEmpty == true { sites[site] = nil }
        save()
    }

    func clear(site: String) { sites[site] = nil; save() }

    /// The style sheet that hides them on one site ("" when there's nothing hidden).
    func css(for site: String) -> String {
        // Ones kept before these checks came in are left out here too: one still broke every rule after it.
        selectors(for: site).filter(Self.isSafe).map { "\($0) { display: none !important; }" }.joined(separator: "\n")
    }

    private func save() { defaults?.set(sites, forKey: Self.key) }
}
