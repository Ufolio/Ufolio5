import Foundation

func registerAutoCloseTabsTests() {
    test("a tab last chosen while the clock ran well ahead still counts as unseen once it's put right") {
        let now = Date()
        expect(TabList.idle(now.addingTimeInterval(90 * 86_400), now: now, for: 3_600), "months ahead: idle")
        expect(!TabList.idle(now.addingTimeInterval(60), now: now, for: 3_600), "a minute ahead (clock drift): not idle")
        expect(!TabList.idle(now.addingTimeInterval(-60), now: now, for: 3_600), "a minute ago: not idle")
        expect(TabList.idle(now.addingTimeInterval(-7_200), now: now, for: 3_600), "two hours ago: idle")
    }
    test("auto-close tabs: manually closes nothing; the choices are a day, a week, a month") {
        expect(TabAutoClose.after("manually") == nil, "manually")
        expect(TabAutoClose.after("") == nil, "unset")
        expect(TabAutoClose.after("day") == 86_400, "a day")
        expect(TabAutoClose.after("week") == 7 * 86_400, "a week")
        expect(TabAutoClose.after("month") == 30 * 86_400, "a month")
    }
    test("auto-close tabs: only tabs not looked at for that long, never the one in front") {
        let list = TabList()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let old = list.open(URL(string: "https://old.com"), after: nil, select: true, now: start)
        // Left for the fresh one soon after: unseen from then.
        let fresh = list.open(URL(string: "https://fresh.com"), after: nil, select: true, now: start.addingTimeInterval(1_000))
        let later = start.addingTimeInterval(90_000)
        expect(list.unseenTabs(now: later, after: 86_400) == [old], "the old one (\(list.unseenTabs(now: later, after: 86_400)))")
        list.select(old, now: start)   // in front, however long ago it was chosen
        expect(!list.unseenTabs(now: later, after: 86_400).contains(old), "never the selected tab")
        _ = fresh
    }
    test("auto-close tabs: a tab is seen until you leave it, not only when you go to it") {
        let list = TabList()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let read = list.open(URL(string: "https://read.com"), after: nil, select: true, now: start)
        let next = list.open(URL(string: "https://next.com"), after: nil, select: true, now: start.addingTimeInterval(86_000))
        expect(list.unseenTabs(now: start.addingTimeInterval(90_000), after: 86_400).isEmpty, "read all day, left just now: kept")
        _ = (read, next)
    }
}
