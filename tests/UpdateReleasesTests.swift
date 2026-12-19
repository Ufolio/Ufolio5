import Foundation

func registerUpdateReleasesTests() {
    func release(_ tag: String, prerelease: Bool = true, draft: Bool = false, names: [String]? = nil) -> [String: Any] {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let files = names ?? ["UfolioBrowser-\(version).zip", "UfolioBrowser-\(version).zip.sig", "UfolioBrowser-\(version).dmg"]
        return ["tag_name": tag, "prerelease": prerelease, "draft": draft, "body": "Notes for \(version)",
                "html_url": "https://github.com/Ufolio/Ufolio5/releases/tag/\(tag)",
                "assets": files.map { ["name": $0, "digest": "sha256:\($0)",
                                       "browser_download_url": "https://github.com/Ufolio/Ufolio5/releases/download/\(tag)/\($0)"] }]
    }
    func pick(_ list: [[String: Any]], beta: Bool, skipping: Set<String> = []) -> UpdateReleases.Found? {
        try? UpdateReleases.fromAPI(try! JSONSerialization.data(withJSONObject: list), beta: beta, skipping: skipping)
    }
    let feed = [release("v5.0.0-beta.9"), release("v5.0.0-beta.14"), release("v5.0.0-beta.13"),
                release("v5.0.0-beta.15", draft: true), release("v5.1.0-exp.1"), release("v0.66.1", prerelease: false)]

    test("a beta copy that never chose a channel follows Beta, whatever the built-in default says") {
        let key = "zzUpdateChannelProbe"
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.register(defaults: [key: false])   // as Prefs registers betaUpdates: false
        expect(UpdateReleases.savedChoice(key) == nil, "the registered default isn't a choice")
        expect(AppVersion.followsBeta("5.0.0-beta.13", chosen: UpdateReleases.savedChoice(key)),
               "Beta 13 with no choice made follows Beta (Betas 11 to 13 took the default for Stable)")
        UserDefaults.standard.set(false, forKey: key)
        expect(UpdateReleases.savedChoice(key) == false, "chose Stable: Stable")
        expect(!AppVersion.followsBeta("5.0.0-beta.13", chosen: UpdateReleases.savedChoice(key)), "and it stays on Stable")
        UserDefaults.standard.set(true, forKey: key)
        expect(UpdateReleases.savedChoice(key) == true, "chose Beta: Beta")
        UserDefaults.standard.removeObject(forKey: key)
        expect(UpdateReleases.savedChoice(key) == nil, "choice taken away: none again")
    }
    test("Beta is offered the newest beta: never a draft or an experimental build") {
        let found = pick(feed, beta: true)
        expect(found?.version == "5.0.0-beta.14", "beta.14, not the draft beta.15 or 5.1.0-exp.1 (got \(found?.version ?? "nothing"))")
        expect(found?.asset?.lastPathComponent == "UfolioBrowser-5.0.0-beta.14.zip", "the update zip")
        expect(found?.signature?.lastPathComponent == "UfolioBrowser-5.0.0-beta.14.zip.sig", "and its signature")
        expect(found?.digest == "sha256:UfolioBrowser-5.0.0-beta.14.zip", "the zip's own fingerprint")
        expect(found?.notes == "Notes for 5.0.0-beta.14", "its notes")
    }
    test("Stable is offered finished releases only") {
        expect(pick(feed, beta: false)?.version == "0.66.1", "the one finished release")
        expect(pick(feed.filter { ($0["prerelease"] as? Bool) == true }, beta: false) == nil, "betas only: nothing for Stable")
    }
    test("a release that failed its checks is passed over for the one before") {
        expect(pick(feed, beta: true, skipping: ["5.0.0-beta.14"])?.version == "5.0.0-beta.13", "beta.13 instead")
    }
    test("releases with only the old file names still update, and half a pair isn't used") {
        let old = release("v5.0.0-beta.14", names: ["HushBrowser-5.0.0-beta.14.zip", "HushBrowser-5.0.0-beta.14.zip.sig"])
        expect(pick([old], beta: true)?.asset?.lastPathComponent == "HushBrowser-5.0.0-beta.14.zip", "the old name")
        let unsigned = release("v5.0.0-beta.14", names: ["UfolioBrowser-5.0.0-beta.14.zip"])
        let found = pick([unsigned], beta: true)
        expect(found?.version == "5.0.0-beta.14" && found?.signature == nil, "found, but no signature: not installed")
    }
    test("a tag that isn't a plain version is never put into a download address") {
        let odd = [release("v5.0.0-beta.99/../../evil"), release("v5.0.0 beta 98"), release("v5.0.0-beta.12")]
        expect(pick(odd, beta: true)?.version == "5.0.0-beta.12", "only the plain version")
        expect(!UpdateReleases.isVersion(String(repeating: "1", count: 40) + ".0.0"), "no very long ones")
    }
    test("the one latest release, as /releases/latest answers, is read too") {
        let data = try! JSONSerialization.data(withJSONObject: release("v5.0.1", prerelease: false))
        expect((try? UpdateReleases.fromAPI(data, beta: false))??.version == "5.0.1", "5.0.1")
        expect((try? UpdateReleases.fromAPI(Data("[]".utf8), beta: true)) ?? nil == nil, "nothing published: nothing")
    }
    test("betas count up properly") {
        expect(AppVersion.isNewer("5.0.0-beta.14", than: "5.0.0-beta.13"), "14 after 13")
        expect(AppVersion.isNewer("5.0.0-beta.14", than: "5.0.0-beta.9"), "14 after 9, as numbers")
        expect(AppVersion.isNewer("5.0.0", than: "5.0.0-beta.14"), "the finished 5.0.0 after every beta")
    }
}
