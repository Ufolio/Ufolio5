import Foundation

/// Split View: two tabs of one window shown side by side. The selected tab is the active side
/// (the address field, Find and the menus act on it); the other is its partner.
struct SplitPair: Equatable {
    var left: TabID
    var right: TabID

    func contains(_ id: TabID?) -> Bool { id == left || id == right }

    /// The tab on the other side, or nil when `id` isn't in the pair.
    func partner(of id: TabID) -> TabID? {
        id == left ? right : id == right ? left : nil
    }
}

/// How the page area is shared between the two sides.
enum SplitLayout {
    /// Both sides the same width (where a double-click on the divider puts it back).
    static let even = 0.5
    /// The left side's share is kept between a fifth and four fifths of the width.
    static let ratios = 0.2...0.8
    /// Each side gets at least this many points, or half the room when there isn't that much.
    static let minimumSide = 220.0

    static func clamped(_ ratio: Double) -> Double {
        ratio.isFinite ? min(max(ratio, ratios.lowerBound), ratios.upperBound) : even
    }

    /// The left side's width out of `room` (the width less the divider). A narrow window keeps
    /// both sides at least `minimumSide` wide, or half each when even that won't fit.
    static func leftWidth(room: Double, ratio: Double) -> Double {
        guard room > 0 else { return 0 }
        let least = min(minimumSide, room / 2)
        return min(max(room * clamped(ratio), least), room - least)
    }
}

extension TabList {
    /// The pair to show now: the split, while the selected tab is one of its two.
    var shownSplit: SplitPair? {
        guard let split, split.contains(selectedID) else { return nil }
        return split
    }

    /// The tab is on screen: the one in front, or the other side of the split showing.
    func isOnScreen(_ id: TabID) -> Bool {
        if id == selectedID || shownSplit?.contains(id) == true { return true }
        return glance.map { $0.tab == id && ($0.over == selectedID || shownSplit?.contains($0.over) == true) } ?? false
    }

    /// Which tab Split View pairs the selected one with when none is named: the next tab in the
    /// order shown, or nil when it's the last (a new tab is then opened for the other side).
    static func splitPartner(for id: TabID, in shown: [TabID]) -> TabID? {
        guard let i = shown.firstIndex(of: id), i + 1 < shown.count else { return nil }
        return shown[i + 1]
    }

    /// The tab to select after `closing` go: the other side of the split when the selected tab
    /// was in it (as closing one side leaves the other), otherwise as `neighbour` picks.
    func selectionAfterClosing(_ closing: Set<TabID>, shown: [TabID]) -> TabID? {
        guard let selected = selectedID, closing.contains(selected) else { return selectedID }
        if let partner = split?.partner(of: selected), !closing.contains(partner), index(of: partner) != nil { return partner }
        return Self.neighbour(of: selected, in: shown, closing: closing)
    }
}
