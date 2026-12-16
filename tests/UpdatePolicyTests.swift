import Foundation

func registerUpdatePolicyTests() {
    test("updates: from the kept previous version, the update goes to Applications, never over it") {
        let kept = URL(fileURLWithPath: "/Users/u/Library/Application Support/Hush Browser/Previous Version.noindex/Ufolio Browser.app")
        expect(UpdatePolicy.installTarget(running: kept, kept: kept).path == "/Applications/Ufolio Browser.app", "the kept copy isn't replaced")
        let installed = URL(fileURLWithPath: "/Applications/Ufolio Browser.app")
        expect(UpdatePolicy.installTarget(running: installed, kept: kept) == installed, "an installed copy updates in place")
        let elsewhere = URL(fileURLWithPath: "/Users/u/Desktop/Ufolio Browser.app")
        expect(UpdatePolicy.installTarget(running: elsewhere, kept: kept) == elsewhere, "wherever else it runs from, in place")
    }
    let day: TimeInterval = 86_400
    let downloaded = Date(timeIntervalSince1970: 1_800_000_000)

    test("updates: an important one installs at once, whatever you chose") {
        expect(UpdatePolicy.decide(now: downloaded, firstReady: downloaded, installsByItself: false, mandatory: true) == .installNow,
               "mandatory installs straight away")
    }
    test("updates: an optional one waits 7 days from its first download, then installs") {
        expect(UpdatePolicy.decide(now: downloaded.addingTimeInterval(day), firstReady: downloaded, installsByItself: true, mandatory: false)
               == .wait(until: downloaded.addingTimeInterval(7 * day)), "a day in: waits until the 7th")
        expect(UpdatePolicy.decide(now: downloaded.addingTimeInterval(7 * day), firstReady: downloaded, installsByItself: true, mandatory: false)
               == .installNow, "7 days on: installs")
    }
    test("updates: with automatic installs off, an optional one waits for you") {
        expect(UpdatePolicy.decide(now: downloaded.addingTimeInterval(30 * day), firstReady: downloaded, installsByItself: false, mandatory: false)
               == .whenYouChoose, "no deadline")
    }
    test("updates: a newer one keeps the first one's clock") {
        expect(UpdatePolicy.firstReady(stored: downloaded, now: downloaded.addingTimeInterval(3 * day)) == downloaded,
               "the clock doesn't start again")
        expect(UpdatePolicy.firstReady(stored: nil, now: downloaded) == downloaded, "the first one starts it")
    }
}
