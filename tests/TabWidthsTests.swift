import Foundation

func registerTabWidthsTests() {
    test("Tab row: tabs share the room equally, never wider than 240") {
        expect(TabWidths.widths(room: 1000, count: 2) == TabWidths.Sizes(selected: 240, other: 240), "two tabs: 240 each")
        expect(TabWidths.widths(room: 900, count: 5) == TabWidths.Sizes(selected: 180, other: 180), "five tabs: 180 each")
        expect(TabWidths.widths(room: 100, count: 1) == TabWidths.Sizes(selected: 100, other: 100), "one tab: the room it has")
        expect(TabWidths.widths(room: 500, count: 0) == TabWidths.Sizes(selected: 0, other: 0), "no tabs")
    }

    test("Tab row: crowded, the selected tab keeps room for its title and the others shrink") {
        // 10 tabs in 1000: 100 each would be too narrow; the selected one gets 180, the others share the rest.
        let sizes = TabWidths.widths(room: 1000, count: 10)
        expect(sizes.selected == 180, "selected: 180")
        expect(abs(sizes.other - 820.0 / 9) < 0.001, "the others share what's left")
        expect(TabWidths.widths(room: 400, count: 20).other == 36, "never narrower than 36")
    }

    test("Tab row: everything shows while it fits") {
        let row = TabWidths.fit(count: 6, selected: 2, room: 1000)
        expect(row.shown == 0..<6, "all six")
    }

    test("Tab row: too many to fit shows a run around the selected tab, the rest in +N") {
        // (500 - 40 - 120) / 36 = 9.4, so 10 tabs show: the selected one at 120, the others at 36.
        let row = TabWidths.fit(count: 40, selected: 20, room: 500)
        expect(row.shown.count == 10, "ten show")
        expect(row.shown.contains(20), "the selected tab is among them")
        expect(row.shown == 16..<26, "centred on it")
        expect(row.sizes == TabWidths.Sizes(selected: 120, other: 36), "the narrowest sizes")
        expect(TabWidths.fit(count: 40, selected: 0, room: 500).shown == 0..<10, "at the start: the first ten")
        expect(TabWidths.fit(count: 40, selected: 39, room: 500).shown == 30..<40, "at the end: the last ten")
        expect(TabWidths.fit(count: 40, selected: 5, room: 100).shown == 5..<6, "no room at all: the selected tab alone")
    }

    test("Tab row: the gaps between tabs count against the room (a crowded row ran past the bar's edge)") {
        for count in [5, 13, 27, 40] {
            let row = TabWidths.fit(count: count, selected: count / 2, room: 1000, gap: 2)
            let n = row.shown.count
            let overflow = n < count ? TabWidths.overflowButton + 6 : 0
            let width = row.sizes.selected + Double(n - 1) * row.sizes.other + Double(n - 1) * 2 + overflow
            expect(width <= 1001, "\(count) tabs fit in 1000 (took \(width))")
        }
    }

    test("Tab row: a width that isn't a number (mid-resize) never crashes") {
        expect(TabWidths.fit(count: 5, selected: 0, room: .nan).shown == 0..<5, "shows them all")
        expect(TabWidths.fit(count: 5, selected: 0, room: .infinity).shown == 0..<5, "shows them all")
    }
}
