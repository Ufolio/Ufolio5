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
        guard !selector.isEmpty, !site.isEmpty, selector.count < 500,
              !selector.contains(where: { "{}<".contains($0) }), !selector.contains("/*") else { return }
        var list = sites[site] ?? []
        guard !list.contains(selector) else { return }
        list.append(selector)
        sites[site] = list
        save()
    }

    func remove(_ selector: String, site: String) {
        sites[site]?.removeAll { $0 == selector }
        if sites[site]?.isEmpty == true { sites[site] = nil }
        save()
    }

    func clear(site: String) { sites[site] = nil; save() }

    /// The style sheet that hides them on one site ("" when there's nothing hidden).
    func css(for site: String) -> String {
        selectors(for: site).map { "\($0) { display: none !important; }" }.joined(separator: "\n")
    }

    private func save() { defaults?.set(sites, forKey: Self.key) }
}
