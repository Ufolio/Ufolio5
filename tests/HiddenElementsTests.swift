import Foundation

func registerHiddenElementsTests() {
    test("hidden elements: kept per site, once each, and removable") {
        let store = HiddenElements(defaults: nil)
        store.add("#promo", site: "example.com")
        store.add(" #promo ", site: "example.com")
        store.add(".banner", site: "example.com")
        store.add(".banner", site: "other.org")
        expect(store.selectors(for: "example.com") == ["#promo", ".banner"], "per site (\(store.selectors(for: "example.com")))")
        store.remove("#promo", site: "example.com")
        expect(store.selectors(for: "example.com") == [".banner"], "removed")
        store.clear(site: "other.org")
        expect(store.sites["other.org"] == nil, "cleared")
    }
    test("hidden elements: a selector can't break out of its rule") {
        let store = HiddenElements(defaults: nil)
        store.add("div} body{display:none", site: "example.com")
        store.add("</style><script>", site: "example.com")
        expect(store.selectors(for: "example.com").isEmpty, "refused (\(store.selectors(for: "example.com")))")
        store.add("div.ad > a", site: "example.com")
        expect(store.css(for: "example.com") == "div.ad > a { display: none !important; }", "css (\(store.css(for: "example.com")))")
    }
}
