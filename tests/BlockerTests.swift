import Foundation

func registerBlockerTests() {
    func file(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }
    func text(_ path: String) throws -> String { try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) }
    func json(_ s: Substring) -> NSArray? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? NSArray
    }

    test("converter matches Ufolio2 exactly") {
        let out = try FilterConverter.convert(text("tests/fixtures/filters.txt"))
        let got = ([out.json] + out.extraParts).compactMap { json(Substring($0)) }
        let want = try text("tests/fixtures/filters.expected.json").split(separator: "\n").compactMap(json)
        expect(!want.isEmpty && got == want, "converted rules differ from Ufolio2's")
        expect(out.ruleCount == 20 && out.skipped == 8, "20 rules, 8 skipped (got \(out.ruleCount), \(out.skipped))")
    }
    test("YouTube scripts' signatures accepted, tampered rejected") {
        for (name, script) in [("youtube-ads", YouTubeAds.shared), ("youtube-shield", YouTubeAds.shield)] {
            let data = try file("rules/\(name).js"), sig = try text("rules/\(name).js.sig")
            expect(script.isSigned(data, signature: sig), "\(name) genuine")
            var bad = data; bad[bad.startIndex] ^= 1
            expect(!script.isSigned(bad, signature: sig), "\(name) tampered")
            expect(!YouTubeAds.shield.isSigned(try file("rules/youtube-ads.js"), signature: try text("rules/youtube-ads.js.sig")),
                   "one script's signature never passes for the other")
        }
    }
    test("forcefield pack signature accepted, tampered rejected") {
        let data = try file("rules/forcefield.json"), sig = try text("rules/forcefield.json.sig")
        expect(RemoteRules.shared.isSigned(data, signature: sig), "genuine")
        var bad = data; bad[bad.startIndex] ^= 1
        expect(!RemoteRules.shared.isSigned(bad, signature: sig), "tampered")
    }
    test("rule fingerprint is stable across launches") {
        // FNV-1a: the same rules always get the same name, so WebKit's compiled copy is reused
        // at launch instead of being compiled again.
        expect(BuiltInRules.fingerprint("abc") == String(UInt64(0xe71fa2190541574b), radix: 36), "FNV-1a of abc")
        expect(BuiltInRules.ads.json == BuiltInRules.ads.json, "same rules give the same text")
        expect(BuiltInRules.ads.identifier == "hush-ads-" + BuiltInRules.fingerprint(BuiltInRules.ads.json), "ads id")
    }
    test("shields down covers subdomains") {
        expect(ContentBlocker.normalize("WWW.Example.com") == "example.com", "normalize")
    }
}
