import Foundation

func registerSupportTests() {
    test("support folder is Ufolio2's") {
        expect(AppPaths.support.path.hasSuffix("Application Support/Hush Browser"), AppPaths.support.path)
    }
    test("site groups subdomains like Ufolio2") {
        expect(Domains.site("www.news.bbc.co.uk") == "bbc.co.uk", "bbc.co.uk")
        expect(Domains.site("WWW.Example.com") == "example.com", "example.com")
        expect(Domains.site("a.b.example.com") == "example.com", "example.com from a.b")
        expect(Domains.site("192.168.1.1") == "192.168.1.1", "IP kept whole")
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
