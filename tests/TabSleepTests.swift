import Foundation

func registerTabSleepTests() {
    test("Never (0 minutes) means tabs never sleep") {
        expect(TabSleepPolicy.idleAfter(minutes: 0) == nil, "0 → never")
        expect(TabSleepPolicy.idleAfter(minutes: -5) == nil, "negative → never")
        expect(TabSleepPolicy.idleAfter(minutes: 60) == 3600, "60 min → 3600 s")
    }
    test("background tabs beyond the recent ones open asleep") {
        expect(!TabSleepPolicy.opensAsleep(selected: false, liveCount: 10), "10 live: open awake")
        expect(TabSleepPolicy.opensAsleep(selected: false, liveCount: 11), "11 live: open asleep")
        expect(!TabSleepPolicy.opensAsleep(selected: true, liveCount: 200), "selected always awake")
    }
    test("memory pressure keeps only the last few awake") {
        expect(TabSleepPolicy.underPressure(critical: true) == (keepRecent: 3, idleAfter: 0), "critical")
        expect(TabSleepPolicy.underPressure(critical: false) == (keepRecent: 3, idleAfter: 120), "warning")
    }
}
