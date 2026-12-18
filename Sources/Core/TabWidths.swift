import Foundation

/// How the tabs along the top share their row: equally while there's room, never wider than 240.
/// Crowded, the selected tab keeps room for its title and the others shrink towards icons; when
/// they can't all fit even at their narrowest, a run of them around the selected tab shows and the
/// rest go in the "+N" menu (they used to run off the edge, out of reach).
enum TabWidths {
    struct Sizes: Equatable {
        var selected: Double
        var other: Double
    }

    static let widest = 240.0
    /// Below this the selected tab is given its own, wider share.
    static let crowded = 150.0
    static let selectedCrowded = 180.0
    static let narrowest = 36.0
    /// Crowded past fitting: the selected tab's width, and the room the "+N" button takes.
    static let selectedOverflowing = 120.0
    static let overflowButton = 40.0

    static func widths(room: Double, count: Int) -> Sizes {
        guard count > 0 else { return Sizes(selected: 0, other: 0) }
        let even = min(widest, room / Double(count))
        guard even < crowded, count > 1 else { return Sizes(selected: max(even, 40), other: max(even, 40)) }
        let selected = min(selectedCrowded, max(even, room - Double(count - 1) * 40))
        return Sizes(selected: selected, other: max(narrowest, (room - selected) / Double(count - 1)))
    }

    /// Which of `count` tabs (pinned ones aside) show, and how wide.
    /// `gap`: the space between neighbouring tabs, part of the room too (left out, a crowded row ran past the bar's
    /// edge: 27 tabs took 52 points more than they'd been given).
    static func fit(count: Int, selected: Int?, room: Double, gap: Double = 0) -> (shown: Range<Int>, sizes: Sizes) {
        let usable = room - gap * Double(max(count - 1, 0))
        let sizes = widths(room: usable, count: count)
        let needed = count == 0 ? 0 : sizes.selected + Double(count - 1) * sizes.other
        // (A width that isn't a real number, mid-resize, would crash the sum below.)
        guard room.isFinite, needed > usable + 1, count > 1 else { return (0..<count, sizes) }
        let capacity = max(1, min(count, Int((room - overflowButton - 6 - selectedOverflowing) / (narrowest + gap)) + 1))
        let current = min(max(selected ?? 0, 0), count - 1)
        let start = max(0, min(current - (capacity - 1) / 2, count - capacity))
        return (start..<start + capacity, Sizes(selected: selectedOverflowing, other: narrowest))
    }
}
