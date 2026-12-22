import Foundation
import JavaScriptCore
import WebKit

func registerForceFieldExtrasTests() {
    // MARK: Shred a site when I close it

    test("forgetting never clears a kept site, nor the sign-in sites that keep it signed in") {
        let kept: Set<String> = ["example.com"]
        expect(!ForgetPolicy.mayClear("example.com", kept: kept, chosenForSite: false), "a kept site stays")
        expect(!ForgetPolicy.mayClear("example.com", kept: kept, chosenForSite: true), "even chosen to forget, a kept site stays")
        expect(!ForgetPolicy.mayClear("google.com", kept: kept, chosenForSite: false), "Google sign-in kept while a site is kept")
        expect(!ForgetPolicy.mayClear("microsoftonline.com", kept: kept, chosenForSite: false), "Microsoft sign-in kept")
        expect(ForgetPolicy.mayClear("google.com", kept: kept, chosenForSite: true), "unless forgetting was chosen for Google itself")
        expect(ForgetPolicy.mayClear("google.com", kept: [], chosenForSite: false), "nothing kept: sign-in sites are cleared like any other")
        expect(ForgetPolicy.mayClear("news.example.org", kept: kept, chosenForSite: false), "any other site is cleared")
        expect(!ForgetPolicy.mayClear("", kept: [], chosenForSite: false), "no site, nothing to clear")
        expect(!ForgetPolicy.mayClear("substack.com", kept: ["name.substack.com"], chosenForSite: false), "nor the host a kept address is on")
        expect(ForgetPolicy.mayClear("other.substack.com", kept: ["name.substack.com"], chosenForSite: false), "another address there is cleared")
    }
    test("sign-in sites are known by site, as Domains names them") {
        for host in ["accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com",
                     "github.com", "acme.okta.com", "acme.auth0.com", "www.facebook.com"] {
            expect(ForgetPolicy.isIdentitySite(Domains.site(host)), "\(host) is a sign-in site")
        }
        expect(!ForgetPolicy.isIdentitySite(Domains.site("www.bbc.co.uk")), "a news site isn't")
    }
    test("the wait before forgetting is one of the choices, else ten minutes") {
        expect(ForgetPolicy.when(60) == .after(60), "1 minute")
        expect(ForgetPolicy.when(600) == .after(600), "10 minutes")
        expect(ForgetPolicy.when(3600) == .after(3600), "1 hour")
        expect(ForgetPolicy.when(-1) == .atQuit, "when Ufolio quits")
        expect(ForgetPolicy.when(0) == .after(600), "unset: the default, never at once")
        expect(ForgetPolicy.when(7) == .after(600), "an odd value: the default")
    }
    test("a closed site's clear is planned, and called off if it's opened again") {
        let all: (String) -> Bool = { _ in true }
        var c = ForgetPolicy.changes(wasOpen: ["a.com", "b.com"], open: ["b.com"], waiting: [], forget: all)
        expect(c.plan == ["a.com"] && c.callOff.isEmpty, "a.com closed: planned")
        c = ForgetPolicy.changes(wasOpen: ["b.com"], open: ["a.com", "b.com"], waiting: ["a.com"], forget: all)
        expect(c.plan.isEmpty && c.callOff == ["a.com"], "a.com back: called off")
        c = ForgetPolicy.changes(wasOpen: ["a.com"], open: [], waiting: ["a.com"], forget: all)
        expect(c.plan.isEmpty, "already waiting: its first time stands")
        c = ForgetPolicy.changes(wasOpen: ["a.com", "b.com"], open: [], waiting: [], forget: { $0 == "b.com" })
        expect(c.plan == ["b.com"], "only the sites to be forgotten")
    }
    test("what's owed at quit: clears waiting and sites still open, to be forgotten") {
        let owed = ForgetPolicy.owedAtQuit(open: ["open.com", "kept.com"], waiting: ["closed.com"]) { $0 != "kept.com" }
        expect(owed == ["closed.com", "open.com"], "\(owed)")
    }

    // MARK: Heavy-page guard

    test("a background page is named once it averages over 60% of a core for 30 seconds") {
        var samples: [HeavyPageGuard.Sample] = []
        samples = HeavyPageGuard.adding(.init(at: 0, cpu: 0), to: samples)
        samples = HeavyPageGuard.adding(.init(at: 15, cpu: 12), to: samples)
        expect(HeavyPageGuard.share(samples) == nil, "15 seconds isn't long enough")
        samples = HeavyPageGuard.adding(.init(at: 30, cpu: 24), to: samples)
        expect(HeavyPageGuard.share(samples) == 0.8, "80% over 30 seconds")
        let now = Date()
        expect(HeavyPageGuard.shouldWarn(samples, ignored: false, lastWarned: nil, now: now), "warned")
        expect(!HeavyPageGuard.shouldWarn(samples, ignored: true, lastWarned: nil, now: now), "not once ignored")
        expect(!HeavyPageGuard.shouldWarn(samples, ignored: false, lastWarned: now.addingTimeInterval(-1800), now: now), "not twice in an hour")
        expect(HeavyPageGuard.shouldWarn(samples, ignored: false, lastWarned: now.addingTimeInterval(-3601), now: now), "again after an hour")
        expect(HeavyPageGuard.shouldWarn(samples, ignored: false, lastWarned: now.addingTimeInterval(7200), now: now), "and with the clock put back")
        let calm = [HeavyPageGuard.Sample(at: 0, cpu: 0), .init(at: 30, cpu: 9)]
        expect(!HeavyPageGuard.shouldWarn(calm, ignored: false, lastWarned: nil, now: now), "30% isn't busy")
    }
    test("busy-page samples keep just enough history, and start again for a new process") {
        var samples: [HeavyPageGuard.Sample] = []
        for i in 0..<10 { samples = HeavyPageGuard.adding(.init(at: Double(i) * 15, cpu: Double(i) * 10), to: samples) }
        expect(samples.count == 3, "kept: three looks span 30 seconds (\(samples.count))")
        expect(samples.first?.at == 105 && samples.last?.at == 135, "the newest ones")
        samples = HeavyPageGuard.adding(.init(at: 150, cpu: 1), to: samples)
        expect(samples.count == 1, "less time used than before: a new process, a new record")
    }
    test("a process's processor time can be read") {
        let me = getpid()
        let before = HeavyPageGuard.cpuTime(me) ?? -1
        var x = 0.0
        for i in 0..<3_000_000 { x += sin(Double(i)) }
        let after = HeavyPageGuard.cpuTime(me) ?? -1
        expect(before >= 0 && after > before && x.isFinite, "it grows as work is done (\(before) → \(after))")
        expect(after < ProcessInfo.processInfo.systemUptime, "in seconds, not clock ticks")
        expect(HeavyPageGuard.cpuTime(0) == nil, "no process")
    }
    test("the busy-page notice names the site") {
        let notice = Notice.busyPage("example.com")
        expect(notice.title == "example.com is keeping your Mac busy", notice.title)
        expect(notice.detail == "It’s working hard in the background.", notice.detail)
        expect(notice.kind == .busyPage("example.com"), "kind")
    }
    test("the crypto-miner rules are valid and compile") {
        let json = BuiltInRules.miners.json
        let rules = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] ?? []
        expect(rules.count == HeavyPageGuard.minerDomains.count + HeavyPageGuard.minerFiles.count, "one rule each")
        expect(json.contains("coinhive"), "Coinhive")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rules-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var result: Error?? = nil
        MainActor.assumeIsolated {
            WKContentRuleListStore(url: folder).compileContentRuleList(forIdentifier: "miners", encodedContentRuleList: json) { _, error in
                result = .some(error)
            }
        }
        let deadline = Date().addingTimeInterval(20)
        while result == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        expect(result != nil, "compiled in time")
        if case .some(.some(let error)) = result { expect(false, "WebKit refused them: \(error)") }
    }

    // MARK: Page cleanups

    test("the page-cleanup script is valid JavaScript in every combination") {
        let context = JSContext()!
        for (walls, banners) in [(true, true), (true, false), (false, true)] {
            let source = PageCleanups.source(adWall: walls, appBanners: banners)
            context.exception = nil
            // Compiled, not run: a Function made from the text checks its syntax without a page.
            context.objectForKeyedSubscript("Function").call(withArguments: [source])
            expect(context.exception == nil, "walls \(walls), banners \(banners): \(context.exception?.toString() ?? "")")
        }
        expect(PageCleanups.script(adWall: false, appBanners: false) == nil, "neither: no script at all")
    }
    test("the ad-wall and app-banner words catch the walls, not ordinary pages") {
        let context = JSContext()!
        let source = PageCleanups.source(adWall: true, appBanners: true)
        func regex(_ name: String) -> JSValue {
            let start = source.range(of: "var \(name) = ")!.upperBound
            let end = source[start...].range(of: ";\n")!.lowerBound
            return context.evaluateScript(String(source[start..<end]))
        }
        let wall = regex("WALL_WORDS"), app = regex("APP_WORDS")
        func says(_ re: JSValue, _ text: String) -> Bool { re.invokeMethod("test", withArguments: [text]).toBool() }
        for text in ["It looks like you're using an ad blocker.", "Please disable your AdBlock to continue",
                     "Bitte deaktivieren Sie Ihren Werbeblocker", "Vous utilisez un bloqueur de publicité",
                     "Desactiva tu bloqueador de anuncios", "Turn off your ad-blocker"] {
            expect(says(wall, text), "wall: \(text)")
        }
        for text in ["Subscribe to our newsletter", "Sign in to continue", "Adblue for diesel engines"] {
            expect(!says(wall, text), "not a wall: \(text)")
        }
        for text in ["Open in app", "Get the app", "Continue in app", "Use the app", "Open in the Reddit app", "Download our free app"] {
            expect(says(app, text), "app banner: \(text)")
        }
        for text in ["Apply now", "This app is great", "Read more"] {
            expect(!says(app, text), "not an app banner: \(text)")
        }
    }
    test("ad walls and app banners can be switched off remotely") {
        expect(LivePack.features.isSuperset(of: ["adWall", "appBanners"]), "both are PushQuick switches")
        expect(LivePack(folder: nil).isOn("appBanners"), "on unless switched off")
    }
}
