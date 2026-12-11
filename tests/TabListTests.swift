import Foundation

func registerTabListTests() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func three() -> (TabList, TabID, TabID, TabID) {
        let list = TabList()
        let a = list.open(nil, after: nil, select: true, now: t0)
        let b = list.open(nil, after: a, select: false, now: t0)
        let c = list.open(nil, after: b, select: false, now: t0)
        return (list, a, b, c)
    }

    test("close selects right neighbour") {
        let (list, _, b, c) = three()
        list.select(b, now: t0)
        expect(list.close(b) == c, "C selected")
        expect(list.selectedID == c, "selectedID is C")
    }
    test("close last-positioned selects left") {
        let (list, _, b, c) = three()
        list.select(c, now: t0)
        expect(list.close(c) == b, "B selected")
    }
    test("close only tab returns nil") {
        let list = TabList()
        let a = list.open(nil, after: nil, select: true, now: t0)
        expect(list.close(a) == nil, "nil")
        expect(list.tabs.isEmpty, "no tabs left")
    }
    test("close unselected tab keeps selection") {
        let (list, a, b, _) = three()
        list.select(a, now: t0)
        expect(list.close(b) == a, "A still selected")
    }
    test("open after inserts next to it") {
        let list = TabList()
        let a = list.open(nil, after: nil, select: true, now: t0)
        let b = list.open(nil, after: a, select: false, now: t0)
        let x = list.open(nil, after: a, select: false, now: t0)
        expect(list.tabs.map(\.id) == [a, x, b], "A, X, B")
    }
    test("move reorders") {
        let (list, a, b, c) = three()
        list.move(a, to: 2)
        expect(list.tabs.map(\.id) == [b, c, a], "B, C, A")
    }
    test("suspend candidates at 250 tabs") {
        let list = TabList()
        var ids: [TabID] = []
        for i in 0..<250 {
            let id = list.open(nil, after: ids.last, select: false, now: t0)
            list.select(id, now: t0.addingTimeInterval(Double(i)))
            ids.append(id)
        }
        let now = t0.addingTimeInterval(249 + 3600)
        let got = Set(list.suspendCandidates(now: now, keepRecent: 10, idleAfter: 600))
        expect(got.count == 240, "240 candidates, got \(got.count)")
        expect(!got.contains(ids[249]), "selected kept")
        expect(got.isDisjoint(with: ids[240...]), "10 most recent kept")
        list.markSuspended(Array(got))
        expect(list.suspendCandidates(now: now, keepRecent: 10, idleAfter: 600).isEmpty, "already-suspended skipped")
    }
    test("recently used tabs are not suspended") {
        let (list, a, _, _) = three()
        list.select(a, now: t0)
        expect(list.suspendCandidates(now: t0.addingTimeInterval(60), keepRecent: 0, idleAfter: 600).isEmpty, "none idle yet")
    }
}
