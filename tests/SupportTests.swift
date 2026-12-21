import Foundation

func registerSupportTests() {
    test("support folder is Ufolio2's") {
        expect(AppPaths.support.path.hasSuffix("Application Support/Hush Browser"), AppPaths.support.path)
    }
    test("site groups subdomains like Ufolio2") {
        expect(Domains.site("www.news.bbc.co.uk") == "bbc.co.uk", "bbc.co.uk")
        expect(Domains.site("WWW.Example.com") == "example.com", "example.com")
        expect(Domains.site("a.b.example.com") == "example.com", "example.com from a.b")
        expect(Domains.site("www.netlify.app") == "www.netlify.app", "www on a shared host is one customer, not the host")
        expect(Domains.site("www.shop.netlify.app") == "shop.netlify.app", "a customer of a shared host, www dropped")
        expect(Domains.site("192.168.1.1") == "192.168.1.1", "IP kept whole")
        expect(Domains.site("shop.example.com.vn") == "example.com.vn", "com.vn")
        expect(Domains.site("alice.github.io") == "alice.github.io", "each github.io site its own")
        expect(Domains.site("docs.app.vercel.app") == "app.vercel.app", "vercel.app")
        expect(Domains.site("github.io") == "github.io", "github.io alone")
        expect(Domains.site("alice.web.core.windows.net") == "alice.web.core.windows.net", "each Azure site its own")
        expect(Domains.site("bob.blob.core.windows.net") != Domains.site("alice.blob.core.windows.net"), "Azure storage")
    }
    test("layout defaults to tabs along the top") {
        let d = UserDefaults(suiteName: "ufolio-tests-\(UUID().uuidString)")!
        expect(TabLayout.current(d) == .top, "top")
        d.set("side", forKey: Prefs.tabLayout)
        expect(TabLayout.current(d) == .side, "side")
    }
    test("blocking is on by default") {
        let d = UserDefaults(suiteName: "ufolio-tests-\(UUID().uuidString)")!
        Prefs.register(d)
        expect(d.bool(forKey: Prefs.adBlockEnabled), "adBlockEnabled")
        expect(d.string(forKey: Prefs.blockingMode) == "strict", "strict")
        expect(d.string(forKey: Prefs.searchEngine) == "google", "google")
    }
    test("search URL") {
        expect(SearchEngine.duckduckgo.searchURL("a b")?.absoluteString == "https://duckduckgo.com/?q=a%20b", "ddg")
        expect(SearchEngine.google.searchURL("c++")?.absoluteString == "https://www.google.com/search?q=c%2B%2B", "plus kept")
    }
    test("signed forcefield accepted, tampered rejected") {
        let file = URL(fileURLWithPath: "rules/forcefield.json")
        let data = try Data(contentsOf: file)
        let sigText = try String(contentsOf: URL(fileURLWithPath: "rules/forcefield.json.sig"), encoding: .utf8)
        let sig = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines))!
        let prefix = Data("ufolio-forcefield\n".utf8)
        expect(Signing.isSigned(prefix + data, signature: sig), "genuine")
        var bad = data; bad[bad.startIndex] ^= 1
        expect(!Signing.isSigned(prefix + bad, signature: sig), "tampered")
    }
}
