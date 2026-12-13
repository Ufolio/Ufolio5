import Foundation

func registerSplitViewTests() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    /// Three tabs a, b, c in order, with a selected.
    func three() -> (TabList, TabID, TabID, TabID) {
        let list = TabList()
        let a = list.open(nil, after: nil, select: true, now: t0)
        let b = list.open(nil, after: a, select: false, now: t0)
        let c = list.open(nil, after: b, select: false, now: t0)
        return (list, a, b, c)
    }

    test("Split View: opening pairs the selected tab (left) with the next one, or none when it's last") {
        let (list, a, b, c) = three()
        let shown = list.tabs.map(\.id)
        expect(TabList.splitPartner(for: a, in: shown) == b, "the next tab")
        expect(TabList.splitPartner(for: c, in: shown) == nil, "the last tab: a new tab is opened instead")
        list.update(b) { $0.isSuspended = true }
        expect(list.openSplit(with: b, now: t0), "opens")
        expect(list.split == SplitPair(left: a, right: b), "selected on the left")
        expect(list.shownSplit == list.split, "showing")
        expect(list.tabs.first { $0.id == b }?.isSuspended == false, "the other side wakes")
        expect(!list.openSplit(with: a, now: t0), "not with itself")
        expect(list.openSplit(with: b, now: t0) && list.split == SplitPair(left: a, right: b), "already paired: unchanged")
        list.openSplit(with: c, now: t0.addingTimeInterval(5))
        expect(list.split == SplitPair(left: a, right: c), "a new partner replaces the old one")
        expect(list.tabs.first { $0.id == b }?.lastSelected == t0.addingTimeInterval(5), "the replaced side's idle clock starts")
    }

    test("Split View: selecting inside the pair keeps it showing, outside shows that tab alone, back shows it again") {
        let (list, a, b, c) = three()
        list.openSplit(with: b, now: t0)
        list.select(b, now: t0)
        expect(list.shownSplit == SplitPair(left: a, right: b), "the other side of the pair: still split")
        expect(list.isOnScreen(a) && list.isOnScreen(b) && !list.isOnScreen(c), "both sides on screen")
        let later = t0.addingTimeInterval(60)
        list.select(c, now: later)
        expect(list.shownSplit == nil, "a tab outside: shown alone")
        expect(list.split != nil, "the pair is kept")
        expect(!list.isOnScreen(a) && !list.isOnScreen(b), "neither side on screen")
        expect(list.tabs.first { $0.id == a }?.lastSelected == later, "the side left behind starts its idle clock too")
        list.select(a, now: later)
        expect(list.shownSplit == SplitPair(left: a, right: b), "back to the pair: split again")
    }

    test("Split View: the other side showing never sleeps or closes by itself") {
        let (list, a, b, c) = three()
        list.openSplit(with: b, now: t0)
        let later = t0.addingTimeInterval(7200)
        let sleepy = list.suspendCandidates(now: later, keepRecent: 0, idleAfter: 60)
        expect(!sleepy.contains(b) && !sleepy.contains(a) && sleepy.contains(c), "only the tab out of sight")
        let unseen = list.unseenTabs(now: later, after: 60)
        expect(!unseen.contains(b) && unseen.contains(c), "auto-close leaves it too")
        list.select(c, now: later)
        expect(list.suspendCandidates(now: later.addingTimeInterval(7200), keepRecent: 0, idleAfter: 60).contains(b), "out of sight, it can sleep again")
    }

    test("Split View: closing a tab of the pair ends the split and shows the other side") {
        let (list, a, b, c) = three()
        list.openSplit(with: b, now: t0)
        let shown = list.tabs.map(\.id)
        expect(list.selectionAfterClosing([a], shown: shown) == b, "the other side, not the neighbour")
        list.close(a)
        expect(list.split == nil, "split over")
        expect(list.selectedID == b, "the other side is selected")
        let (list2, a2, b2, c2) = three()
        list2.openSplit(with: b2, now: t0)
        list2.select(c2, now: t0)
        list2.close(b2)
        expect(list2.split == nil, "closing a side out of sight ends it too")
        expect(list2.selectedID == c2 && list2.index(of: a2) != nil, "and nothing else changes")
        _ = c
    }

    test("Split View: closing a side keeps its tab open and shows the other alone") {
        let (list, a, b, _) = three()
        list.openSplit(with: b, now: t0)
        let later = t0.addingTimeInterval(30)
        expect(list.closeSplitSide(a, now: later) == b, "b is left showing")
        expect(list.split == nil && list.index(of: a) != nil, "a is still a tab")
        expect(list.selectedID == b, "the selected side closed: the other is selected")
        expect(list.tabs.first { $0.id == a }?.lastSelected == later, "its idle clock starts")
        list.select(a, now: later)
        list.openSplit(with: b, now: later)
        expect(list.closeSplitSide(b, now: later) == a && list.selectedID == a, "closing the other side keeps the selection")
        expect(list.closeSplitSide(a, now: later) == nil, "no split: nothing to close")
        list.openSplit(with: b, now: later)
        list.closeSplit(now: later)
        expect(list.split == nil && list.selectedID == a, "Close Split View keeps the selected side")
    }

    test("Split View: swap changes sides") {
        let (list, a, b, _) = three()
        list.openSplit(with: b, now: t0)
        list.swapSplit()
        expect(list.split == SplitPair(left: b, right: a), "swapped")
        expect(list.selectedID == a, "the selection stays")
        expect(SplitPair(left: a, right: b).partner(of: a) == b && SplitPair(left: a, right: b).partner(of: b) == a, "partners")
    }

    test("Split View: the ratio is kept between a fifth and four fifths, and each side has room") {
        let list = TabList()
        expect(list.splitRatio == SplitLayout.even, "even to begin with")
        list.splitRatio = 0.05
        expect(list.splitRatio == 0.2, "clamped up")
        list.splitRatio = 0.97
        expect(list.splitRatio == 0.8, "clamped down")
        list.splitRatio = .nan
        expect(list.splitRatio == SplitLayout.even, "nonsense: even")
        list.splitRatio = 0.3
        expect(list.splitRatio == 0.3, "within range: kept")
        expect(SplitLayout.leftWidth(room: 1000, ratio: 0.3) == 300, "a share of the room")
        expect(SplitLayout.leftWidth(room: 1000, ratio: 0.2) == 220, "never under the minimum side")
        expect(SplitLayout.leftWidth(room: 1000, ratio: 0.8) == 780, "nor the other side under it")
        expect(SplitLayout.leftWidth(room: 300, ratio: 0.8) == 150, "too narrow for both minimums: half each")
        expect(SplitLayout.leftWidth(room: 0, ratio: 0.5) == 0, "no room")
    }
}
