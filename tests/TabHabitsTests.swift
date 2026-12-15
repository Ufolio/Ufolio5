import Foundation

func registerTabHabitsTests() {
    test("Tabs: a new tab opens next to the current tab, or at the end") {
        let list = TabList()
        let now = Date()
        let a = list.open(nil, after: nil, select: true, now: now)
        let b = list.open(nil, after: nil, select: false, now: now)
        list.select(a, now: now)
        let near = list.open(nil, after: TabHabits.placeAfter(asked: nil, current: list.selectedID, nextToCurrent: true), select: false, now: now)
        expect(list.tabs.map(\.id) == [a, near, b], "next to the current tab")
        let end = list.open(nil, after: TabHabits.placeAfter(asked: nil, current: list.selectedID, nextToCurrent: false), select: false, now: now)
        expect(list.tabs.last?.id == end, "at the end")
        expect(TabHabits.placeAfter(asked: b, current: a, nextToCurrent: false) == b, "a place asked for wins")
        expect(Prefs.tabDefaults[Prefs.newTabsNextToCurrent] as? Bool == true, "next to the current tab, as before")
    }

    test("Tabs: closing the current tab goes back to the last one used, or its neighbour") {
        let list = TabList()
        let t0 = Date(timeIntervalSince1970: 1000)
        let a = list.open(nil, after: nil, select: true, now: t0)
        let b = list.open(nil, after: a, select: false, now: t0)
        let c = list.open(nil, after: b, select: false, now: t0)
        list.select(a, now: t0.addingTimeInterval(10))
        list.select(c, now: t0.addingTimeInterval(20))
        list.select(b, now: t0.addingTimeInterval(30))
        let shown = list.tabs
        expect(list.selectionAfterClosing([b], shown: shown, lastUsed: false) == c, "off: the right neighbour")
        expect(list.selectionAfterClosing([b], shown: shown, lastUsed: true) == c, "on: c was used last")
        list.select(a, now: t0.addingTimeInterval(40))
        list.select(b, now: t0.addingTimeInterval(50))
        expect(list.selectionAfterClosing([b], shown: list.tabs, lastUsed: true) == a, "on: a was used last")
        expect(list.selectionAfterClosing([b, a], shown: list.tabs, lastUsed: true) == c, "never one that's closing")
        expect(list.selectionAfterClosing([c], shown: list.tabs, lastUsed: true) == b, "a background tab: the selection stays")
        expect(TabHabits.lastUsed(in: [], closing: []) == nil, "nothing left")
    }

    test("Tabs: ⌘Z undoes typing, and reopens a closed tab only when there's nothing else") {
        expect(TabHabits.commandZ(enabled: true, editingText: false, canUndo: false, hasClosedTab: true) == .reopenTab, "nothing to undo")
        expect(TabHabits.commandZ(enabled: true, editingText: true, canUndo: false, hasClosedTab: true) == .undo, "typing in a field")
        expect(TabHabits.commandZ(enabled: true, editingText: false, canUndo: true, hasClosedTab: true) == .undo, "something to undo")
        expect(TabHabits.commandZ(enabled: false, editingText: false, canUndo: false, hasClosedTab: true) == .undo, "setting off")
        expect(TabHabits.commandZ(enabled: true, editingText: false, canUndo: false, hasClosedTab: false) == .undo, "no closed tab")
        expect(Prefs.tabDefaults[Prefs.commandZReopensTab] as? Bool == true, "on by default")
    }

    test("Tabs: bookmarks open in a new tab when asked, or when Settings says so") {
        expect(TabHabits.bookmarkInNewTab(asked: true, setting: false), "⌘-click")
        expect(TabHabits.bookmarkInNewTab(asked: false, setting: true), "the setting")
        expect(!TabHabits.bookmarkInNewTab(asked: false, setting: false), "otherwise this tab")
        let d = Prefs.tabDefaults
        expect(d[Prefs.bookmarksInNewTabs] as? Bool == false && d[Prefs.confirmClosePinned] as? Bool == false
               && d[Prefs.closeGoesToLastUsed] as? Bool == false && d[Prefs.escapeKeepsFullScreen] as? Bool == false
               && d[Prefs.correctSpellingAutomatically] as? Bool == false, "off by default")
        expect(d[Prefs.commandOptionNumberFavourites] as? Bool == true && d[Prefs.confirmClosePictureInPicture] as? Bool == true
               && d[Prefs.checkSpellingWhileTyping] as? Bool == true, "on by default")
    }
}
