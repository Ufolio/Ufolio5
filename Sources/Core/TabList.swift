import Foundation

struct TabID: Hashable, Codable {
    let raw: UUID
    init() { raw = UUID() }
}

/// Whether a tab is making sound, for the speaker on its tab.
enum TabAudio: String, Codable { case silent, playing, muted }

struct TabState: Codable, Equatable {
    var id: TabID
    var url: URL?
    var title: String
    var lastSelected: Date
    var isSuspended: Bool
    /// Where the page was scrolled to when it was put to sleep, to put it back on waking.
    var scrollY: Double = 0
    var audio: TabAudio = .silent
}

/// The tabs of one window, in order, and which one is selected. No views: the window reads it.
final class TabList {
    private(set) var tabs: [TabState] = []
    private(set) var selectedID: TabID?

    func index(of id: TabID) -> Int? { tabs.firstIndex { $0.id == id } }

    @discardableResult
    func open(_ url: URL?, after: TabID?, select: Bool, now: Date) -> TabID {
        let tab = TabState(id: TabID(), url: url, title: "", lastSelected: now, isSuspended: false)
        let at = after.flatMap(index(of:)).map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: at)
        if select || selectedID == nil { self.select(tab.id, now: now) }
        return tab.id
    }

    /// Closes a tab and returns the selected tab afterwards; nil when none are left.
    /// Closing the selected tab selects its right neighbour, or its left one when it was last (as Safari does).
    @discardableResult
    func close(_ id: TabID) -> TabID? {
        guard let i = index(of: id) else { return selectedID }
        tabs.remove(at: i)
        if selectedID == id {
            selectedID = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id
        }
        return selectedID
    }

    func select(_ id: TabID, now: Date) {
        guard let i = index(of: id) else { return }
        selectedID = id
        tabs[i].lastSelected = now
        tabs[i].isSuspended = false
    }

    func move(_ id: TabID, to index: Int) {
        guard let from = self.index(of: id) else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: max(0, min(index, tabs.count)))
    }

    func update(_ id: TabID, _ change: (inout TabState) -> Void) {
        guard let i = index(of: id) else { return }
        change(&tabs[i])
    }

    func markSuspended(_ ids: [TabID]) {
        let set = Set(ids)
        for i in tabs.indices where set.contains(tabs[i].id) { tabs[i].isSuspended = true }
    }

    /// Settings › Tabs › Automatically close tabs: tabs you haven't looked at for `after` seconds.
    /// Never the tab in front.
    func unseenTabs(now: Date, after: TimeInterval) -> [TabID] {
        tabs.filter { $0.id != selectedID && now.timeIntervalSince($0.lastSelected) >= after }.map(\.id)
    }

    /// Tabs whose web views can be let go: not selected, not among the `keepRecent` most recently
    /// selected, idle for at least `idleAfter` seconds, and not already suspended.
    func suspendCandidates(now: Date, keepRecent: Int, idleAfter: TimeInterval) -> [TabID] {
        let recent = Set(tabs.sorted { $0.lastSelected > $1.lastSelected }.prefix(keepRecent).map(\.id))
        return tabs.filter {
            $0.id != selectedID && !recent.contains($0.id) && !$0.isSuspended
                && now.timeIntervalSince($0.lastSelected) >= idleAfter
        }.map(\.id)
    }
}
