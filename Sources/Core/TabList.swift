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
    /// The Orbit it belongs to (a window shows one Orbit's tabs at a time).
    var orbit: OrbitID = OrbitStore.firstID
    /// The pinned page this tab is the pinned tab for, if any.
    var pinnedPage: UUID?
}

/// The tabs of one window, in order, and which one is selected. No views: the window reads it.
final class TabList {
    private(set) var tabs: [TabState] = []
    private(set) var selectedID: TabID?

    func index(of id: TabID) -> Int? { tabs.firstIndex { $0.id == id } }

    @discardableResult
    func open(_ url: URL?, after: TabID?, select: Bool, now: Date, orbit: OrbitID = OrbitStore.firstID) -> TabID {
        let tab = TabState(id: TabID(), url: url, title: "", lastSelected: now, isSuspended: false, orbit: orbit)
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
    /// Never the tab in front, and never a pinned tab.
    func unseenTabs(now: Date, after: TimeInterval) -> [TabID] {
        tabs.filter { $0.id != selectedID && $0.pinnedPage == nil && now.timeIntervalSince($0.lastSelected) >= after }.map(\.id)
    }

    // MARK: Orbits

    /// The tabs a window shows for this Orbit: its pinned tabs first, in the Orbit's order, then
    /// the rest in the order they were opened or dragged to.
    func visible(in orbit: Orbit) -> [TabState] {
        let mine = tabs.filter { $0.orbit == orbit.id }
        let pinnedOrder = Dictionary(orbit.pinned.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let pinned = mine.filter { $0.pinnedPage.flatMap { pinnedOrder[$0] } != nil }
            .sorted { pinnedOrder[$0.pinnedPage!]! < pinnedOrder[$1.pinnedPage!]! }
        let pinnedIDs = Set(pinned.map(\.id))
        return pinned + mine.filter { !pinnedIDs.contains($0.id) }
    }

    /// Gives every pinned page of the Orbit a tab (asleep: no page loads until you click it). A
    /// tab whose page was unpinned elsewhere goes if it was never opened here, and otherwise stays
    /// as an ordinary tab. Returns the tabs it made.
    @discardableResult
    func ensurePinned(_ orbit: Orbit, now: Date) -> [TabID] {
        let pages = Set(orbit.pinned.map(\.id))
        let gone = { (tab: TabState) in tab.orbit == orbit.id && tab.pinnedPage.map { !pages.contains($0) } == true }
        tabs.removeAll { gone($0) && $0.lastSelected == .distantPast && $0.id != selectedID }
        for i in tabs.indices where gone(tabs[i]) { tabs[i].pinnedPage = nil }
        let have = Set(tabs.compactMap(\.pinnedPage))
        var made: [TabID] = []
        for page in orbit.pinned where !have.contains(page.id) {
            let tab = TabState(id: TabID(), url: page.url, title: page.title, lastSelected: .distantPast,
                               isSuspended: true, orbit: orbit.id, pinnedPage: page.id)
            tabs.append(tab)
            made.append(tab.id)
        }
        return made
    }

    /// The tab you last had in front in this Orbit.
    func lastSelected(in orbit: OrbitID) -> TabID? {
        tabs.filter { $0.orbit == orbit }.max { $0.lastSelected < $1.lastSelected }?.id
    }

    /// An Orbit was deleted: its tabs join another (its pinned tabs become ordinary tabs).
    func moveTabs(from old: OrbitID, to new: OrbitID) {
        for i in tabs.indices where tabs[i].orbit == old {
            tabs[i].orbit = new
            tabs[i].pinnedPage = nil
        }
    }

    /// The tab to show after `closing` go, as Safari picks: the right neighbour in the order
    /// shown, or the left one when there's none. nil when nothing is left in that order.
    static func neighbour(of id: TabID, in shown: [TabID], closing: Set<TabID>) -> TabID? {
        guard let i = shown.firstIndex(of: id) else { return shown.first { !closing.contains($0) } }
        return shown[(i + 1)...].first { !closing.contains($0) } ?? shown[..<i].last { !closing.contains($0) }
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
