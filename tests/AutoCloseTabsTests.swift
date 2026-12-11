import Foundation

func registerAutoCloseTabsTests() {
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
        let fresh = list.open(URL(string: "https://fresh.com"), after: nil, select: true, now: start.addingTimeInterval(80_000))
        let later = start.addingTimeInterval(90_000)
        expect(list.unseenTabs(now: later, after: 86_400) == [old], "the old one (\(list.unseenTabs(now: later, after: 86_400)))")
        list.select(old, now: start)   // in front, however long ago it was chosen
        expect(!list.unseenTabs(now: later, after: 86_400).contains(old), "never the selected tab")
        _ = fresh
    }
}
