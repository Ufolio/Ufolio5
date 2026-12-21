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
        expect(headStart.detail == "Wikipedia is ready to go. Ufolio preloaded it because you visit it often. Mute or turn off any time.", "built-in line, site filled in")
        expect(Notice.headStart(URL(string: "https://bbc.co.uk")!, name: "BBC", often: false).detail.contains("before you clicked"), "not a regular site")
        expect(Notice.milestone(10_000).title == "10,000 ads abducted", "milestone count filled in")
        expect(Notice.update(version: "5.1", installsOn: nil).title == "Ufolio 5.1 is ready to install", "update version filled in")
        expect(Notice.update(version: "5.1", installsOn: Date()).detail.contains("installs by itself"), "says when it installs by itself")
        expect(Notice.extensionOffer("abc", name: "").title == "Add this extension to Ufolio?", "unnamed offer")
        expect(Notice.extensionDone("abc", added: false, failed: true, status: nil).title == "Couldn’t add it", "failed")
    }
}

func registerAnnouncementTests() {
    func pack(_ items: [[String: Any]]) -> LivePack.Pack {
        let json = try! JSONSerialization.data(withJSONObject: ["version": 9, "announcements": items])
        return try! JSONDecoder().decode(LivePack.Pack.self, from: json)
    }
    let day = DateFormatter()
    day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
    let today = day.date(from: "2026-12-19")!
    func ids(_ p: LivePack.Pack, version: String = "5.0.0-beta.14", beta: Bool = true) -> [String] {
        LivePack.announcements(in: p, version: version, beta: beta, today: today).compactMap(\.id)
    }

    test("PushQuick announcements reach the versions and channels they're for") {
        let p = pack([
            ["id": "all", "title": "Hello", "detail": "For everyone."],
            ["id": "stuck", "title": "Switch to Beta", "detail": "Betas 11 to 13.",
             "audience": ["minVersion": "5.0.0-beta.11", "maxVersion": "5.0.0-beta.13", "channels": ["stable"]],
             "button": ["title": "Switch to Beta", "action": "update:beta"]],
            ["id": "betas", "title": "Beta news", "detail": "Betas only.", "audience": ["channels": ["beta"]]],
        ])
        expect(ids(p) == ["all", "betas"], "Beta 14 on Beta: \(ids(p))")
        expect(ids(p, version: "5.0.0-beta.12", beta: false) == ["all", "stuck"], "Beta 12 stuck on Stable: \(ids(p, version: "5.0.0-beta.12", beta: false))")
        expect(ids(p, version: "5.0.0-beta.10", beta: false) == ["all"], "older than the range: not for it")
    }
    test("PushQuick announcements end on their last day, and a bad one is left out alone") {
        let p = pack([
            ["id": "today", "title": "Last day", "detail": "Still on.", "until": "2026-12-19"],
            ["id": "gone", "title": "Over", "detail": "Yesterday's.", "until": "2026-12-18"],
            ["id": "typo", "title": "Typo", "detail": "Not a date.", "until": "19/12/2026"],
            ["id": "words", "title": "No words"],
            ["title": "No id", "detail": "Never shown."],
            ["id": "long", "title": String(repeating: "x", count: 81), "detail": "Too long a title."],
            ["id": "badButton", "title": "Bad", "detail": "Its button can't work.", "button": ["title": "Go", "action": "file:///etc/passwd"]],
            ["id": "http", "title": "Plain", "detail": "Not https.", "button": ["title": "Go", "action": "http://example.com"]],
            ["id": "fine", "title": "Fine", "detail": "With a link.", "button": ["title": "Read", "action": "https://ufoliobrowser.com/releases/"],
             "colour": "green", "symbol": "sparkles"],
        ])
        expect(ids(p) == ["today", "fine"], "only the whole, current ones: \(ids(p))")
    }
    test("PushQuick announcement buttons can only do what Ufolio allows") {
        expect(LivePack.Action("update:beta") == .followBeta, "switch to Beta")
        expect(LivePack.Action("update:check") == .checkForUpdates, "check for updates")
        expect(LivePack.Action("settings:updates") == .settings("updates"), "a Settings pane")
        expect(LivePack.Action("settings:../x") == nil, "not a pane name")
        expect(LivePack.Action("https://ufoliobrowser.com") == .open(URL(string: "https://ufoliobrowser.com")!), "a web page")
        expect(LivePack.Action("javascript:alert(1)") == nil && LivePack.Action("ufolio://x") == nil, "nothing else")
        expect(LivePack.symbol("sparkles") == "sparkles" && LivePack.symbol("Bad Name!") == "megaphone.fill", "symbols checked")
    }
    test("the old app's announcements in the pack still read") {
        let data = try! Data(contentsOf: URL(fileURLWithPath: "tests/fixtures/live-v7.json"))
        let old = try? JSONDecoder().decode(LivePack.Pack.self, from: data)
        expect(old != nil, "pack v7 still decodes")
        expect(old.map { LivePack.announcements(in: $0, version: "5.0.0-beta.14", beta: true, today: today).isEmpty } == true,
               "its test announcement ended on 10 December")
    }
}
