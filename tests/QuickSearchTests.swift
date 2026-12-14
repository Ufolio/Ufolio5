import Foundation

func registerQuickSearchTests() {
    func fresh() -> UserDefaults {
        let d = UserDefaults(suiteName: "quicksearch.tests")!
        d.removePersistentDomain(forName: "quicksearch.tests")
        return d
    }
    test("quick search: names come from the site, not www or a language") {
        expect(QuickSearch.name(of: "en.wikipedia.org") == "wikipedia", "wikipedia")
        expect(QuickSearch.name(of: "www.youtube.com") == "youtube", "youtube")
        expect(QuickSearch.name(of: "www.amazon.co.uk") == "amazon", "amazon")
        expect(QuickSearch.name(of: "github.com") == "github", "github")
    }
    test("quick search: learns a site's search from its own search box, keeping only the query") {
        let d = fresh()
        QuickSearch.learn(from: URL(string: "https://www.bbc.co.uk/search?q=weather&d=HOMEPAGE_GNL&sid=x123")!, defaults: d)
        let hit = QuickSearch.url(forTyped: "bbc rain today", defaults: d)
        expect(hit?.absoluteString == "https://www.bbc.co.uk/search?q=rain%20today", "bbc (\(String(describing: hit)))")
        QuickSearch.learn(from: URL(string: "https://example.com/page?id=4")!, defaults: d)
        expect(!QuickSearch.all(defaults: d).contains { $0.host == "example.com" }, "no search field, nothing learned")
    }
    test("quick search: needs the site's name and words to search for") {
        let d = fresh()
        expect(QuickSearch.url(forTyped: "wikipedia mac", defaults: d)?.host == "en.wikipedia.org", "a starter site")
        expect(QuickSearch.url(forTyped: "Wikipedia  mac", defaults: d) != nil, "any case, extra spaces")
        expect(QuickSearch.url(forTyped: "wikipedia", defaults: d) == nil, "nothing to search for")
        expect(QuickSearch.url(forTyped: "mac wikipedia", defaults: d) == nil, "name must come first")
        expect(QuickSearch.url(forTyped: "pie recipe", defaults: d) == nil, "not a site")
    }
    test("quick search: removed sites stay removed, starters included") {
        let d = fresh()
        QuickSearch.remove("en.wikipedia.org", defaults: d)
        expect(QuickSearch.url(forTyped: "wikipedia mac", defaults: d) == nil, "removed")
        QuickSearch.removeAll(defaults: d)
        expect(QuickSearch.all(defaults: d).isEmpty, "all removed")
    }
    test("quick search: sites saved elsewhere (Sync) are seen at once") {
        let d = fresh()
        expect(QuickSearch.url(forTyped: "github mac", defaults: d) != nil, "a starter, read once")
        let synced = [QuickSearch.Site(host: "duckduckgo.com", template: "https://duckduckgo.com/?q={query}")]
        d.set(try! JSONEncoder().encode(synced), forKey: QuickSearch.key)
        expect(QuickSearch.all(defaults: d) == synced, "the synced list")
        expect(QuickSearch.url(forTyped: "github mac", defaults: d) == nil, "the old list isn't kept")
    }
}
