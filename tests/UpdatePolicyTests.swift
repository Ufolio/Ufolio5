import Foundation

func registerUpdatePolicyTests() {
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
