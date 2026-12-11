import Foundation

func registerPrivateSearchTests() {
    test("private search: same engine unless Private Browsing has its own") {
        let d = UserDefaults.standard
        let keys = [Prefs.searchEngine, Prefs.privateSearchEngine, Prefs.privateSearchSame]
        let saved = keys.map { d.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { d.set(v, forKey: k) } }
        d.set("google", forKey: Prefs.searchEngine)
        d.set("duckduckgo", forKey: Prefs.privateSearchEngine)
        d.set(true, forKey: Prefs.privateSearchSame)
        expect(SearchEngine.currentPrivate == .google, "same engine when shared")
        d.set(false, forKey: Prefs.privateSearchSame)
        expect(SearchEngine.currentPrivate == .duckduckgo, "its own engine")
        expect(Prefs.privateSearchURL(for: "mac").host?.contains("duckduckgo") == true, "private searches use it")
        expect(Prefs.searchURL(for: "mac").host?.contains("google") == true, "normal searches don't")
    }
}
