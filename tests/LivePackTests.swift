import Foundation

func registerLivePackTests() {
    let data = try! Data(contentsOf: URL(fileURLWithPath: "tests/fixtures/live-v7.json"))
    let sig = try! String(contentsOfFile: "tests/fixtures/live-v7.json.sig", encoding: .utf8)

    test("PushQuick takes the published, signed pack") {
        let live = LivePack(folder: nil)
        expect(live.accept(data, signature: sig), "signed pack accepted")
        expect(live.pack.version == 7, "version 7")
        expect(live.isOn("headStart"), "headStart on")
    }
    test("PushQuick refuses altered, unsigned and older packs") {
        let live = LivePack(folder: nil)
        var altered = data
        altered[altered.count - 2] ^= 1
        expect(!live.accept(altered, signature: sig), "altered")
        expect(!live.accept(data, signature: "bm90IGEgc2lnbmF0dXJl"), "wrong signature")
        expect(live.accept(data, signature: sig), "real one")
        expect(!live.accept(data, signature: sig), "same version again")
    }
    test("PushQuick wording only when its names match") {
        let live = LivePack(folder: nil)
        expect(live.text("x", "fallback") == "fallback", "no pack: built-in")
        expect(LivePack.placeholders(in: "{site} and {name}") == ["site", "name"], "names found")
    }
    test("PushQuick tuning stays in range") {
        let live = LivePack(folder: nil)
        expect(live.number("sleep.keepAwake", 10, 3...40) == 10, "default")
        expect(live.isOn("anything", host: "example.com"), "on by default, per site too")
    }
    test("every PushQuick key in the app is documented, and every documented key is used") {
        let readme = (try? String(contentsOfFile: "live/README.md", encoding: .utf8)) ?? ""
        let documented = Set(matches(#"^\| `([A-Za-z0-9.]+)`"#, in: readme, multiline: true))
        var used = Set<String>()
        var switches = Set<String>()
        let files = FileManager.default.enumerator(atPath: "Sources")?.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") } ?? []
        for file in files where !file.hasSuffix("LivePack.swift") {   // (its comments show examples)
            let code = (try? String(contentsOfFile: "Sources/" + file, encoding: .utf8)) ?? ""
            used.formUnion(matches(#"Live\.(?:text|number)\("([A-Za-z0-9.]+)""#, in: code))
            switches.formUnion(matches(#"Live\.isOn\("([A-Za-z0-9.]+)""#, in: code))
        }
        used.formUnion(switches)
        expect(!used.isEmpty, "keys found in Sources")
        let undocumented = used.subtracting(documented), unused = documented.subtracting(used)
        expect(undocumented.isEmpty, "undocumented: \(undocumented.sorted())")
        expect(unused.isEmpty, "documented but unused: \(unused.sorted())")
        expect(switches.isSubset(of: LivePack.features), "switches listed in LivePack.features: \(switches.subtracting(LivePack.features).sorted())")
        expect(LivePack.features.isSubset(of: switches), "every feature has a switch in the app: \(LivePack.features.subtracting(switches).sorted())")
    }
}

private func matches(_ pattern: String, in text: String, multiline: Bool = false) -> [String] {
    let regex = try! NSRegularExpression(pattern: pattern, options: multiline ? [.anchorsMatchLines] : [])
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
        Range($0.range(at: 1), in: text).map { String(text[$0]) }
    }
}

func registerNoticeWordingTests() {
    test("notices keep their own wording until PushQuick sends new wording with the same names") {
        let headStart = Notice.headStart(URL(string: "https://www.wikipedia.org")!, name: "Wikipedia", often: true)
        expect(headStart.title == "Head Start", "built-in title")
        expect(headStart.detail == "Wikipedia is ready to go. Ufolio preloaded it because you visit it often. Mute or turn off anytime.", "built-in line, site filled in")
        expect(Notice.headStart(URL(string: "https://bbc.co.uk")!, name: "BBC", often: false).detail.contains("before you clicked"), "not a regular site")
        expect(Notice.milestone(10_000).title == "10,000 ads abducted", "milestone count filled in")
        expect(Notice.update(version: "5.1", installsOn: nil).title == "Ufolio 5.1 is ready to install", "update version filled in")
        expect(Notice.update(version: "5.1", installsOn: Date()).detail.contains("installs by itself"), "says when it installs by itself")
        expect(Notice.extensionOffer("abc", name: "").title == "Add this extension to Ufolio?", "unnamed offer")
        expect(Notice.extensionDone("abc", added: false, failed: true, status: nil).title == "Couldn’t add it", "failed")
    }
}
