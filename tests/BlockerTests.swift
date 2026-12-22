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
        // 22 and 7: example.com#@#.ad-banner is kept (.ad-banner hidden everywhere but there); .promo, hidden on two sites, is a rule for each.
        expect(out.ruleCount == 22 && out.skipped == 7, "22 rules, 7 skipped (got \(out.ruleCount), \(out.skipped))")
    }
    test("converter skips rules both on and off a domain (WebKit can't say both)") {
        let list = """
        a.example,~shop.a.example##.ad
        ||ads.example^$domain=a.example|~shop.a.example
        a.example##.banner
        ||track.example^$domain=~safe.example
        """
        let out = try FilterConverter.convert(list)
        expect(out.ruleCount == 2 && out.skipped == 2, "2 rules, 2 skipped (got \(out.ruleCount), \(out.skipped))")
        expect(!out.json.contains("shop.a.example") && !out.json.contains(".ad\""), "neither mixed rule half-kept: \(out.json)")
    }
    test("a list's lean copy leaves out only what can't matter on most pages") {
        let scoped = (0..<20).map { "/ad\($0)/*.js$domain=site\($0).example" }.joined(separator: "\n")
        let out = try FilterConverter.convert("""
        ||ads.example^
        @@||ads.example/ok.js$domain=news.example
        \(scoped)
        shop.example##.promo
        ! email tracking
        /click.*/j/*$image
        ||pixel.example^$image
        """)
        let lean = out.leanJSON ?? ""
        expect(out.json.contains("click") && out.json.contains("news.example"), "the whole list keeps everything")
        expect(!lean.isEmpty && !lean.contains("if-domain") && !lean.contains("click"), "no one-site or email rules: \(lean)")
        expect(lean.contains("ads\\\\.example") && lean.contains("pixel") && lean.contains(".promo"), "everything else stays")
        let sites = Set(out.fullSites)
        for host in ["news.example", "www.site3.example", "SITE3.example.", "mail.google.com", "outlook.live.com"] {
            expect(FilterConverter.needsFull(host, sites: sites), "\(host) gets the whole list")
        }
        for host in [nil, "", "example", "othernews.example", "bbc.co.uk", "mail.example"] {
            expect(!FilterConverter.needsFull(host, sites: sites), "\(host ?? "no site") gets the lean copy")
        }
        let small = try FilterConverter.convert("||a.example^\n/b/*$domain=c.example")
        expect(small.leanJSON == nil, "no second copy for one rule")
    }
    test("wildcard rules that start with a site's address are tied to it, and block the same") {
        func matches(_ rule: String, _ address: String) -> Bool {
            FilterConverter.urlFilter(rule, allowMatchAll: false).map { address.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil } ?? false
        }
        expect(matches(".click/*?s=", "https://ab.cd.click/x/y?s=1") && matches(".click/*?s=", "http://ad.click/?s=1"), "any .click site")
        expect(matches("://a.*/click/", "https://a.ads.example/x/click/1") && !matches("://a.*/click/", "https://b.example/click/1"), "://a.")
        expect(FilterConverter.urlFilter(".click/*?s=", allowMatchAll: false)?.hasPrefix("^") == true, "tied to the start")
        for loose in [".php?*&sid=", "/vast/*.php", ".go/*?id=", ".click/ad.js", ".js/*/ad"] {
            expect(FilterConverter.urlFilter(loose, allowMatchAll: false)?.hasPrefix("^") == false, "left as it was: \(loose)")
        }
    }
    test("rules whose options WebKit can't do aren't kept as part of the address") {
        let out = try FilterConverter.convert("""
        ||video.example/watch?$xhr,1p,replace=/"ads"/"no_ads"/
        ||cdn.example/$doc,ipaddress=/^(13\\.2|14$)/
        ||shop.example/a$b/c.js
        ||ads.example^$script
        """)
        expect(out.ruleCount == 2 && out.skipped == 2, "2 rules, 2 skipped (got \(out.ruleCount), \(out.skipped))")
    }
    test("block lists naming international sites are kept, in their punycode form") {
        expect(Punycode.encodeHost("bücher.de") == "xn--bcher-kva.de", "bücher.de")
        expect(Punycode.encodeHost("München.example") == "xn--mnchen-3ya.example", "lower-cased first")
        expect(Punycode.decodeHost(Punycode.encodeHost("пример.рф") ?? "") == "пример.рф", "round trip")
        let out = try FilterConverter.convert("||bücher.de^\n0.0.0.0 tëst.example\nbücher.de##.ad\n")
        expect(out.ruleCount == 3 && out.skipped == 0, "3 rules, none skipped (got \(out.ruleCount), \(out.skipped))")
        expect(out.json.contains("xn--bcher-kva") && out.json.contains("xn--tst-jma"), out.json)
    }
    test("an $elemhide exception undoes element hiding on its pages; a big Safari list keeps its exceptions") {
        let out = try FilterConverter.convert("##.ad\n@@||shop.example^$elemhide\n||x.example^$elemhide\n")
        expect(out.ruleCount == 2 && out.skipped == 1, "hiding plus its exception; a blocking $elemhide skipped (got \(out.ruleCount), \(out.skipped))")
        expect(out.json.contains("\"document\"") && out.json.contains("ignore-previous-rules"), out.json)
        let block = #"{"trigger":{"url-filter":"ad"},"action":{"type":"block"}}"#
        let allow = #"{"trigger":{"url-filter":"ok"},"action":{"type":"ignore-previous-rules"}}"#
        let big = try FilterConverter.convert("[" + Array(repeating: block, count: 150_001).joined(separator: ",") + "," + allow + "]")
        expect(big.json.contains("ignore-previous-rules") && big.ruleCount == 150_000 && big.skipped == 2, "the exception kept, two blocks cut (skipped \(big.skipped))")
    }
    test("converter reads a hosts file's names written with their final dot") {
        let out = try FilterConverter.convert("0.0.0.0 ads.example.com.\n0.0.0.0 track.example.org")
        expect(out.ruleCount == 2 && out.json.contains("ads\\\\.example\\\\.com"), "both blocked (got \(out.ruleCount)): \(out.json)")
    }
    test("converter keeps $important blocks after the list's exceptions, so they still block") {
        let out = try FilterConverter.convert("||ads.example^$important\n@@||ads.example^\n||other.example^")
        let actions = (json(Substring(out.json)) as? [[String: Any]] ?? []).compactMap { ($0["action"] as? [String: Any])?["type"] as? String }
        expect(actions == ["block", "block", "ignore-previous-rules", "ignore-previous-rules", "block", "block"], "block, exception, then the important block (got \(actions))")
        expect(out.ruleCount == 3 && out.skipped == 0, "3 rules (got \(out.ruleCount), \(out.skipped))")
    }
    test("converter blocks a bare file name anywhere, not as a site") {
        let out = try FilterConverter.convert("adframe.js")
        expect(out.json.contains("adframe\\\\.js") && !out.json.contains("[\\/:]\""), out.json)
    }
    test("converter blocks a $script,subdocument rule's scripts in the page itself, not only in frames") {
        let out = try FilterConverter.convert("||ads.example^$script,subdocument")
        let rules = json(Substring(out.json)) as? [[String: Any]] ?? []
        let triggers = rules.compactMap { $0["trigger"] as? [String: Any] }
        expect(triggers.count == 2, "a frame rule and a script rule (got \(out.json))")
        expect(triggers.contains { ($0["resource-type"] as? [String]) == ["script"] && $0["load-context"] == nil }, "scripts anywhere")
        expect(triggers.contains { ($0["resource-type"] as? [String]) == ["document"] && ($0["load-context"] as? [String]) == ["child-frame"] }, "frames")
    }
    test("converter: an exception with no types covers what pages load, never the page itself") {
        let out = try FilterConverter.convert("##.ad\n@@||cdn.example^")
        let rules = json(Substring(out.json)) as? [[String: Any]] ?? []
        let exception = rules.first { ($0["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules" }
        let types = (exception?["trigger"] as? [String: Any])?["resource-type"] as? [String] ?? []
        expect(!types.isEmpty && !types.contains("document"), "typed, so element hiding stays on the page (got \(out.json))")
    }
    test("converter: $badfilter turns off the rule it names, wherever it is in the list") {
        let out = try FilterConverter.convert("||ads.example^$third-party,script\n||other.example^\n||ads.example^$script,third-party,badfilter")
        expect(out.ruleCount == 1 && out.skipped == 2 && !out.json.contains("ads\\\\.example"), "only other.example (got \(out.ruleCount), \(out.skipped)): \(out.json)")
    }
    test("converter skips options holding a slash rather than matching them as an address") {
        let out = try FilterConverter.convert("||a.example^$removeparam=/^utm_/\n||b.example^$domain=/news/\n||c.example^")
        expect(out.ruleCount == 1 && out.skipped == 2, "only c.example (got \(out.ruleCount), \(out.skipped)): \(out.json)")
    }
    test("converter: a generic #@# shows the selector everywhere; a site's exception to a site-only selector is counted") {
        let out = try FilterConverter.convert("##.ad\n#@#.ad\n##.banner\nnews.example##.promo\nother.example#@#.promo")
        expect(!out.json.contains("\".ad\"") && !out.json.contains(".ad,") && out.json.contains(".banner"), out.json)
        expect(out.skipped == 1, "the .promo exception counted as skipped (got \(out.skipped))")
    }
    test("a company let through on a site has its widgets shown, not only its loads") {
        let base = #"[{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":".taboola, [id^='taboola-'], .ad-slot"}},{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":".OUTBRAIN"}}]"#
        let merged = AllowRules.merged(base, letting: ["taboola.com", "outbrain.com"]) ?? ""
        expect(!merged.contains("taboola-") && !merged.contains(".taboola") && !merged.contains("OUTBRAIN") && merged.contains(".ad-slot"), merged)
        expect(AllowRules.selectorParts("a[title='x, y'], .b:not(.c, .d), .e") == ["a[title='x, y']", ".b:not(.c, .d)", ".e"], "split at the top level only")
    }
    test("converter turns away a web page downloaded instead of a list") {
        let page = "<!DOCTYPE html>\n<html><head><style>\n/* login */\n.a { color: red }\n*/\n</style></head></html>"
        expect((try? FilterConverter.convert(page)) == nil, "no rules from a page (a lone */ blocked everything)")
        expect((try? FilterConverter.convert("\u{FEFF}  <?xml version=\"1.0\"?>\n<Error>AccessDenied</Error>")) == nil, "nor an XML error")
    }
    test("converter skips extended selectors WebKit can't run") {
        for selector in [".a:matches-media(print)", ".a:matches-prop(x)", ":spath(/a)"] {
            expect((try? FilterConverter.convert("##" + selector)) == nil, selector)
        }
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
    test("only HaGeZi's own lists are cleaned up, not ones you added") {
        func list(_ url: String) -> FilterList {
            FilterList(name: "x", sourceURL: URL(string: url), ruleCount: 0, skippedCount: 0, format: "adblock")
        }
        let base = "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/"
        expect(HaGeZi.isManaged(list(base + "pro.txt")), "a level is managed")
        expect(HaGeZi.isManaged(list(base + "popupads.txt")), "pop-up ads is managed")
        expect(HaGeZi.isHaGeZi(list(base + "tif.txt")) && !HaGeZi.isManaged(list(base + "tif.txt")), "tif.txt you added is yours")
    }
    test("a rule that is only anchors (\"||\", \"|\") matches nothing, not every address") {
        for bare in ["||", "|", "|*", "||*", "*"] {
            expect(FilterConverter.urlFilter(bare, allowMatchAll: false) == nil, "\(bare) blocks nothing")
            expect(FilterConverter.urlFilter(bare, allowMatchAll: true) == ".*", "\(bare) as a match-all where one is allowed")
        }
        for stray in ["/*", "*/", "^", "|https://", "http://"] {
            expect(FilterConverter.urlFilter(stray, allowMatchAll: false) == nil, "\(stray) blocks nothing")
        }
        expect(FilterConverter.urlFilter("|https://", allowMatchAll: true) != nil, "but one tied to a site or type is kept")
        let out = try FilterConverter.convert("||\n||$third-party\n||ads.example^\n")
        expect(out.ruleCount == 1, "only the real rule (got \(out.ruleCount)): \(out.json)")
        expect(out.json.contains("ads"), "the real rule kept: \(out.json)")
    }
    test("rules with no type take frames too, and leave the page itself alone") {
        func triggers(_ list: String) throws -> [[String: Any]] {
            (json(Substring(try FilterConverter.convert(list).json)) as? [[String: Any]] ?? []).compactMap { $0["trigger"] as? [String: Any] }
        }
        let third = try triggers("||ads.example^$third-party"), any = try triggers("||ads.example^\n@@||ads.example/ok^\n||b.example^$image")
        expect(third.count == 1 && (third[0]["resource-type"] as? [String])?.contains("document") == true, "an ad company's frame is stopped")
        let frames = any.filter { ($0["resource-type"] as? [String]) == ["document"] }
        expect(any.count == 5 && frames.count == 2, "the rule and its exception each have one for frames, the typed rule none (\(any.count))")
        expect(frames.allSatisfy { ($0["load-context"] as? [String]) == ["child-frame"] }, "a page you open yourself isn't blocked")
    }

    test("blocked third-party scripts are counted as trackers") {
        expect(BuiltInRules.category(of: "hush-thirdPartyScripts-abc") == .trackers, "third-party scripts")
        expect(BuiltInRules.category(of: "hush-thirdPartyCookies-abc") == .other, "cookies still not counted")
    }
    test("shields down covers subdomains") {
        expect(ContentBlocker.normalize("WWW.Example.com") == "example.com", "normalize")
        expect(ContentBlocker.normalize("www.example.com.") == "example.com", "the final dot of a name typed in full")
    }
    test("Clean Links skips tracking redirects, never a site's own safety warning") {
        UserDefaults.standard.register(defaults: [Prefs.debounceLinks: true])
        guard Prefs.bool(Prefs.debounceLinks) else { return }   // switched off on this Mac
        let skipped = CleanLinks.skipRedirect(URL(string: "https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.com%2F")!)
        expect(skipped?.absoluteString == "https://example.com/", "a tracking redirect goes straight there")
        for warning in ["https://www.linkedin.com/safety/go?url=https%3A%2F%2Fexample.com",
                        "https://steamcommunity.com/linkfilter/?url=https://example.com",
                        "https://www.youtube.com/redirect?q=https%3A%2F%2Fexample.com"] {
            expect(CleanLinks.skipRedirect(URL(string: warning)!) == nil, "the site's warning page stays: \(warning)")
        }
    }
}
