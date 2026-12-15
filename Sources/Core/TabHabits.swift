import Foundation

/// Settings › Tabs choices about where tabs open, which tab takes over when one closes, and
/// what ⌘Z does. No views: the window asks these.
enum TabHabits {
    /// The tab a new tab goes after: the one asked for, else the current tab ("next to the
    /// current tab"), else none (the end of the list).
    static func placeAfter(asked: TabID?, current: TabID?, nextToCurrent: Bool) -> TabID? {
        asked ?? (nextToCurrent ? current : nil)
    }

    /// The tab you used most recently among those shown, leaving out the ones closing.
    static func lastUsed(in shown: [TabState], closing: Set<TabID>) -> TabID? {
        shown.filter { !closing.contains($0.id) }.max { $0.lastSelected < $1.lastSelected }?.id
    }

    /// What ⌘Z does.
    enum Undo: Equatable { case undo, reopenTab }

    /// Typing (a text field, or an editable part of a page) or anything left to undo: Undo as
    /// ever. Otherwise, with the setting on and a tab to bring back, the last closed tab reopens.
    static func commandZ(enabled: Bool, editingText: Bool, canUndo: Bool, hasClosedTab: Bool) -> Undo {
        enabled && !editingText && !canUndo && hasClosedTab ? .reopenTab : .undo
    }

    /// A bookmark opens in a new tab when you asked for one (⌘-click) or Settings says so.
    static func bookmarkInNewTab(asked: Bool, setting: Bool = Prefs.bool(Prefs.bookmarksInNewTabs)) -> Bool {
        asked || setting
    }
}

extension TabList {
    /// The tab that takes over when `closing` go: as `selectionAfterClosing`, except that with
    /// "go back to the last tab you used" the most recently used tab shown takes over (Split
    /// View's other side still comes first).
    func selectionAfterClosing(_ closing: Set<TabID>, shown: [TabState], lastUsed: Bool) -> TabID? {
        let usual = selectionAfterClosing(closing, shown: shown.map(\.id))
        guard lastUsed, let selected = selectedID, closing.contains(selected) else { return usual }
        if let partner = split?.partner(of: selected), !closing.contains(partner), index(of: partner) != nil { return usual }
        return TabHabits.lastUsed(in: shown, closing: closing) ?? usual
    }
}
