import Foundation

func registerForceFieldVisitTests() {
    test("A private window's site choices stay in private windows") {
        let host = "private-choice-test.example"
        let shields = ShieldSettings.shared, allow = SiteAllowances.shared
        shields.update(host, privately: true) { $0.scripts = ScriptPolicy.blockAll.rawValue }
        allow.set(["tracker.example"], allowed: true, on: host, privately: true)
        expect(shields.overrides(for: host, privately: true).scripts == ScriptPolicy.blockAll.rawValue, "private windows get it")
        expect(shields.overrides(for: host).isEmpty, "normal windows keep the saved settings")
        expect(allow.domains(for: host, privately: true) == ["tracker.example"], "private windows let it through")
        expect(allow.domains(for: host).isEmpty, "normal windows don't")
        ContentBlocker.shared.setShields(false, for: host, privately: true)
        expect(ContentBlocker.shared.isShieldsDown(host, privately: true), "Force Field off in private windows")
        expect(!ContentBlocker.shared.isShieldsDown(host), "and still on in normal ones")
        shields.stealthEnded(); ContentBlocker.shared.stealthEnded()
        expect(shields.overrides(for: host, privately: true).isEmpty && allow.domains(for: host, privately: true).isEmpty
               && !ContentBlocker.shared.isShieldsDown(host, privately: true), "all gone with the last private window")
    }
    test("Force Field switched back on in a private window covers the whole site, there only") {
        let site = "stealth-on-test.example", blocker = ContentBlocker.shared
        defer { blocker.setShields(true, for: site); blocker.stealthEnded() }
        blocker.setShields(false, for: site)
        blocker.setShields(true, for: "news." + site, privately: true)
        expect(!blocker.isShieldsDown("www." + site, privately: true) && !blocker.isShieldsDown("news." + site, privately: true),
               "on for the site's other pages in private windows too")
        expect(blocker.isShieldsDown("www." + site), "still off in normal windows")
        blocker.setShields(false, for: site, privately: true)
        expect(blocker.isShieldsDown("news." + site, privately: true), "off again in private windows")
        blocker.setShields(true, for: site, privately: true)
        blocker.stealthEnded()
        expect(blocker.isShieldsDown("news." + site, privately: true), "the saved choice back once private windows are gone")
    }
    test("report a broken site: only the scheme and host are sent, encoded") {
        let page = URL(string: "https://Shop.Example.co.uk/basket/checkout?token=secret&name=Ann#pay")!
        guard let url = BrokenSiteReport.url(for: page, version: "5.0.0-beta.5"),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { expect(false, "a report address"); return }
        expect(url.absoluteString.hasPrefix("https://github.com/Ufolio/Ufolio5/issues/new?"), "the new-issue page (\(url))")
        let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        expect(items["title"] == "Broken site: example.co.uk", "title (\(items["title"] ?? "-"))")
        expect(items["body"] == "Site: https://shop.example.co.uk\n\nUfolio 5.0.0-beta.5\n\n(Describe what’s broken, if you like.)",
               "body (\(items["body"] ?? "-"))")
        expect(items["labels"] == "broken-site", "label")
        for leak in ["basket", "checkout", "token", "secret", "Ann", "pay"] {
            expect(!url.absoluteString.contains(leak), "no \(leak) from the page's path, query or fragment")
        }
        expect(!(parts.percentEncodedQuery ?? "").contains("\n") && !(parts.percentEncodedQuery ?? "").contains(" "), "encoded")
    }

    test("report a broken site: a port is kept, a page without a host has no report") {
        expect(BrokenSiteReport.origin(of: URL(string: "http://localhost:8080/a?b=c")!) == "http://localhost:8080", "port kept")
        let v6 = BrokenSiteReport.origin(of: URL(string: "http://[::1]:8080/a")!)
        expect(v6 == "http://[::1]:8080", "an IPv6 address in one pair of brackets (\(v6 ?? "-"))")
        expect(BrokenSiteReport.url(for: URL(string: "about:blank")!, version: "1") == nil, "no host, no report")
        let plus = BrokenSiteReport.url(for: URL(string: "https://a.com")!, version: "1+2")!
        let body = URLComponents(url: plus, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "body" }?.value ?? ""
        expect(body.contains("Ufolio 1+2"), "a plus stays a plus (\(body))")
    }

    test("lower for this visit: kept on the site, raised on another") {
        var visits = VisitLowering<Int>()
        visits.lower(1, on: "www.example.com")
        visits.lower(2, on: "news.bbc.co.uk")
        expect(visits.isLowered(1) && visits.isLowered(2), "lowered")
        expect(!visits.navigated(1, to: "shop.example.com"), "another page of the same site keeps it lowered")
        expect(!visits.navigated(1, to: nil) && !visits.navigated(1, to: ""), "a page with no host isn't leaving")
        expect(visits.isLowered(1), "still lowered")
        expect(visits.navigated(1, to: "example.org"), "another site raises it")
        expect(!visits.isLowered(1), "raised")
        expect(visits.isLowered(2), "other tabs keep theirs")
        expect(!visits.navigated(3, to: "a.com"), "a tab never lowered has nothing to raise")
        visits.raise(2)
        expect(!visits.isLowered(2), "raised by hand")
    }

    test("videos wait for a click: a site follows Settings unless it has its own choice") {
        let host = "autoplay-test.example"
        let store = ShieldSettings.shared
        defer { store.reset(host); UserDefaults.standard.removeObject(forKey: Prefs.autoplayWaits) }
        UserDefaults.standard.set(false, forKey: Prefs.autoplayWaits)
        expect(!store.effective(for: host).autoplayWaits, "off by default")
        store.update(host) { $0.autoplayWaits = "on" }
        expect(store.effective(for: "www." + host).autoplayWaits, "on for the site")
        expect(!store.effective(for: "other.example").autoplayWaits, "not for other sites")
        expect(!store.overrides(for: host).isEmpty, "counts as the site's own setting")
        UserDefaults.standard.set(true, forKey: Prefs.autoplayWaits)
        store.update(host) { $0.autoplayWaits = "off" }
        expect(!store.effective(for: host).autoplayWaits, "off for the site with Settings on")
        expect(store.effective(for: "other.example").autoplayWaits, "Settings for other sites")
        store.update(host) { $0.autoplayWaits = nil }
        expect(store.overrides(for: host).isEmpty && store.effective(for: host).autoplayWaits, "back to following Settings")
    }

    test("blocked on this page: counted by site, capped, grouped by company") {
        let ads = BuiltInRules.ads.identifier, trackers = BuiltInRules.trackers.identifier
        var table: [String: PageBlockedDomains.Entry] = [:]
        table = PageBlockedDomains.adding("securepubads.g.doubleclick.net", by: ads, to: table)
        table = PageBlockedDomains.adding("stats.g.doubleclick.net", by: ads, to: table)
        table = PageBlockedDomains.adding("www.google-analytics.com", by: trackers, to: table)
        table = PageBlockedDomains.adding("cdn.unknown-tracker.io", by: "hush-list-abc", to: table)
        expect(table["doubleclick.net"]?.count == 2 && table["doubleclick.net"]?.ads == 2, "by site (\(table))")
        expect(table["unknown-tracker.io"]?.viaFilterList == true, "a filter list's block is marked")
        var full: [String: PageBlockedDomains.Entry] = [:]
        for i in 0..<5 { full = PageBlockedDomains.adding("t\(i).com", by: trackers, to: full, limit: 3) }
        full = PageBlockedDomains.adding("t0.com", by: trackers, to: full, limit: 3)
        expect(full.count == 3 && full["t0.com"]?.count == 2, "capped, but those kept still count (\(full.keys.sorted()))")

        let rows = BlockedCompany.rows(PageBlockedDomains.sorted(table), allowed: ["facebook.net"])
        expect(rows.map(\.name) == ["Google", "unknown-tracker.io", "Meta"], "grouped, most first (\(rows.map(\.name)))")
        expect(rows.first?.domains == ["doubleclick.net", "google-analytics.com"] && rows.first?.count == 3, "Google's sites together")
        expect(rows.first?.allowed == false, "not allowed")
        expect(rows.last?.allowed == true && rows.last?.count == 0, "one let through stays listed, to block again")
        let partly = BlockedCompany.rows(PageBlockedDomains.sorted(table), allowed: ["doubleclick.net"])
        expect(partly.first?.allowed == false, "a company is allowed only once all its sites are")
        let withAdService = PageBlockedDomains.adding("adservice.google.com", by: ads, to: table)
        let google = BlockedCompany.rows(PageBlockedDomains.sorted(withAdService), allowed: []).filter { $0.domains.contains("google.com") }
        expect(google.count == 1 && google.first?.name == "Google", "adservice.google.com is Google's too, in the one row")
    }

    test("letting a company through: an exception after the list's own rules") {
        expect(AllowRules.exempts(BuiltInRules.ads.identifier) && AllowRules.exempts(BuiltInRules.trackers.identifier)
               && AllowRules.exempts("ufolio-remote-7"), "Force Field's own lists")
        expect(!AllowRules.exempts("hush-list-x") && !AllowRules.exempts(BuiltInRules.httpsUpgrade.identifier)
               && !AllowRules.exempts(BuiltInRules.thirdPartyCookies.identifier), "not filter lists, upgrades or cookies")
        let json = AllowRules.merged(BuiltInRules.trackers.json, letting: ["google-analytics.com"]) ?? ""
        let rules = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] ?? []
        let last = rules.last
        expect((last?["action"] as? [String: String])?["type"] == "ignore-previous-rules", "the exception comes last")
        expect(((last?["trigger"] as? [String: Any])?["url-filter"] as? String) == FilterConverter.domainFilter("google-analytics.com"), "for the company's site")
        expect(rules.count == BuiltInRules.trackerDomains.count + 1, "every rule kept")
        expect(!json.contains("example"), "no site named")
        expect(AllowRules.variantID(of: "a", letting: ["x.com", "y.com"]) == AllowRules.variantID(of: "a", letting: ["y.com", "x.com"]),
               "the same companies share a copy")
    }
}
