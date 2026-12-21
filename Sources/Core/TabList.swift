import Foundation

struct TabID: Hashable, Codable {
    let raw: UUID
    init() { raw = UUID() }
}

/// Whether a tab is making sound, for the speaker on its tab.
enum TabAudio: String, Codable { case silent, playing, muted }

/// Whether a tab is using the camera or microphone, or waiting for you to say whether it may use
/// them or your location: the mark on its tab (it takes the speaker's place).
enum TabCapture: Equatable {
    /// `asking`: what the question waiting is about (the camera first, then the microphone).
    case none, asking(PermissionKind), camera, microphone, cameraAndMicrophone

    /// A live camera or microphone outranks a question still waiting.
    static func mark(cameraOn: Bool, microphoneOn: Bool, asking: Set<PermissionKind>) -> TabCapture {
        switch (cameraOn, microphoneOn) {
        case (true, true): .cameraAndMicrophone
        case (true, false): .camera
        case (false, true): .microphone
        case (false, false): asking.isEmpty ? .none
            : .asking(asking.contains(.camera) ? .camera : asking.contains(.microphone) ? .microphone : .location)
        }
    }

    /// The mark's symbol: filled while in use, outlined while asking.
    var symbol: String? {
        switch self {
        case .none: nil
        case .asking(let kind): kind == .camera ? "video" : kind == .microphone ? "mic" : "location"
        case .camera, .cameraAndMicrophone: "video.fill"
        case .microphone: "mic.fill"
        }
    }

    /// What VoiceOver and the tooltip say.
    var label: String? {
        switch self {
        case .none: nil
        case .asking(let kind): "Asking to use your \(kind.noun)"
        case .camera: "Using your camera"
        case .microphone: "Using your microphone"
        case .cameraAndMicrophone: "Using your camera and microphone"
        }
    }

    /// In use: the tab never sleeps or closes by itself (it would cut off a call).
    var isLive: Bool { self == .camera || self == .microphone || self == .cameraAndMicrophone }
}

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
    /// Using the camera or microphone right now: true of this page only, so never saved.
    var capture: TabCapture = .none

    private enum CodingKeys: String, CodingKey {
        case id, url, title, lastSelected, isSuspended, scrollY, audio, orbit, pinnedPage
    }
}

/// The tabs of one window, in order, and which one is selected. No views: the window reads it.
final class TabList {
    private(set) var tabs: [TabState] = []
    private(set) var selectedID: TabID?
    /// Split View's two tabs, kept while you select a tab outside them (going back to either
    /// shows them side by side again). Ends when either closes.
    private(set) var split: SplitPair?
    /// A page floating over a tab (Glance): a tab of its own, so everything that looks after a tab's page looks after
    /// it, but in no list until it's opened as a tab. It shows while the tab under it does.
    private(set) var glance: Glance?
    struct Glance: Equatable { var tab: TabID, over: TabID }
    func setGlance(_ glance: Glance?) { self.glance = glance }
    /// The left side's share of the width in Split View (see SplitLayout), kept between splits.
    var splitRatio = SplitLayout.even { didSet { splitRatio = SplitLayout.clamped(splitRatio) } }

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
    /// Closing the selected tab selects its right neighbour, or its left one when it was last (as
    /// Safari does), or the other side of Split View when it was one side.
    @discardableResult
    func close(_ id: TabID) -> TabID? {
        guard let i = index(of: id) else { return selectedID }
        // Closing a tab of the pair ends the split; the selected side closing shows the other.
        let partner = split?.partner(of: id)
        if partner != nil { split = nil }
        let orbit = tabs[i].orbit
        tabs.remove(at: i)
        // Its own page closed, or the tab under it: the page that was over it is an ordinary tab from here.
        let floating = glance?.tab
        if glance?.tab == id || glance?.over == id { glance = nil }
        if selectedID == id {
            // A neighbour in the same Orbit, or none: another Orbit's tab, taken as the one being left, had its media
            // paused (or floated) when a new tab opened in place of the last one here.
            selectedID = partner ?? (tabs[i...].first { $0.orbit == orbit && $0.id != floating }
                ?? tabs[..<i].last { $0.orbit == orbit && $0.id != floating })?.id
        }
        return selectedID
    }

    func select(_ id: TabID, now: Date) {
        guard let i = index(of: id) else { return }
        if glance?.tab == id { glance = nil }   // gone to: it's a tab like any other now
        // The tab you're leaving was seen until now, not only when you went to it: a tab read all day was closed by
        // Automatically close tabs (and slept) as if unseen since the morning. Just before now, so "last used" order
        // still puts the new one first.
        if let previous = selectedID, previous != id, !(shownSplit.map { $0.contains(previous) && $0.contains(id) } ?? false) {
            update(previous) { $0.lastSelected = max($0.lastSelected, now.addingTimeInterval(-0.001)) }
            // A Glance open over it was being read too: its clock stayed at when it opened, so it was slept (or closed)
            // as unseen as soon as you went to another tab.
            if let open = glance, open.over == previous, open.tab != id {
                update(open.tab) { $0.lastSelected = max($0.lastSelected, now.addingTimeInterval(-0.001)) }
            }
        }
        // Leaving the split: the other side goes out of sight now too, so its idle clock starts
        // now (not when it was last the selected side).
        if let shown = shownSplit, !shown.contains(id), let other = selectedID.flatMap(shown.partner(of:)) {
            update(other) { $0.lastSelected = now }
        }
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
    /// Never a tab on screen (the one in front or the other side of Split View), and never a pinned tab.
    func unseenTabs(now: Date, after: TimeInterval) -> [TabID] {
        tabs.filter { !isOnScreen($0.id) && $0.pinnedPage == nil && Self.idle($0.lastSelected, now: now, for: after) }.map(\.id)
    }

    // MARK: Orbits

    /// The tabs a window shows for this Orbit: its pinned tabs first, in the Orbit's order, then
    /// the rest in the order they were opened or dragged to.
    func visible(in orbit: Orbit) -> [TabState] {
        let mine = tabs.filter { $0.orbit == orbit.id && $0.id != glance?.tab }
        let pinnedOrder = Dictionary(orbit.arranged.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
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
        // Never one in the split, even if it was never selected: it may be on screen beside it.
        // Nor one woken in the background (by an extension): its page is open, and went on playing with no tab.
        tabs.removeAll { gone($0) && $0.lastSelected == .distantPast && $0.isSuspended && $0.id != selectedID && split?.contains($0.id) != true }
        if let split, index(of: split.left) == nil || index(of: split.right) == nil { self.split = nil }
        for i in tabs.indices where gone(tabs[i]) {
            tabs[i].pinnedPage = nil
            // Only ever opened behind: counted as seen now, or Automatically close tabs took it at once.
            if tabs[i].lastSelected == .distantPast { tabs[i].lastSelected = now }
        }
        // Pin This Page Instead, in another window (or on another Mac): a tab not opened here shows and opens the new page.
        let byID = Dictionary(orbit.pinned.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in tabs.indices where tabs[i].orbit == orbit.id && tabs[i].isSuspended && tabs[i].lastSelected == .distantPast {
            guard let page = tabs[i].pinnedPage.flatMap({ byID[$0] }), tabs[i].url != page.url else { continue }
            tabs[i].url = page.url
            tabs[i].title = page.title
        }
        var have = Set(tabs.compactMap(\.pinnedPage))
        var made: [TabID] = []
        // Once per page, even if the Orbit lists one twice (a sync or an older file): two tabs were made for it, and
        // `visible` showed both as its pinned tab.
        for page in orbit.pinned where have.insert(page.id).inserted {
            let tab = TabState(id: TabID(), url: page.url, title: page.title, lastSelected: .distantPast,
                               isSuspended: true, orbit: orbit.id, pinnedPage: page.id)
            tabs.append(tab)
            made.append(tab.id)
        }
        return made
    }

    /// The tab you last had in front in this Orbit.
    func lastSelected(in orbit: OrbitID) -> TabID? {
        tabs.filter { $0.orbit == orbit && $0.id != glance?.tab }.max { $0.lastSelected < $1.lastSelected }?.id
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

    /// Tabs whose web views can be let go: not on screen (selected, or the other side of the
    /// Split View showing), not among the `keepRecent` most recently selected, idle for at least
    /// `idleAfter` seconds, and not already suspended.
    func suspendCandidates(now: Date, keepRecent: Int, idleAfter: TimeInterval) -> [TabID] {
        let recent = Set(tabs.sorted { $0.lastSelected > $1.lastSelected }.prefix(keepRecent).map(\.id))
        return tabs.filter {
            !isOnScreen($0.id) && !recent.contains($0.id) && !$0.isSuspended
                && Self.idle($0.lastSelected, now: now, for: idleAfter)
        }.map(\.id)
    }

    /// Not looked at for `after` seconds. A time well ahead of now (chosen while the clock ran fast) counts too: it was
    /// never closed or put to sleep until the clock got back there, months on.
    static func idle(_ lastSelected: Date, now: Date, for after: TimeInterval) -> Bool {
        let since = now.timeIntervalSince(lastSelected)
        return since >= after || -since > max(after, 86_400)
    }

    // MARK: Split View

    /// Shows `other` beside the selected tab (selected on the left). Replaces any split already
    /// open. Returns false when there's no selected tab, or `other` is it or isn't a tab here.
    @discardableResult
    func openSplit(with other: TabID, now: Date) -> Bool {
        guard let selected = selectedID, other != selected, let i = index(of: other) else { return false }
        if split?.contains(selected) == true && split?.contains(other) == true { return true }   // already side by side
        // A side of the split showing that's replaced goes out of sight: its idle clock starts.
        if let old = shownSplit, let replaced = old.partner(of: selected), replaced != other { update(replaced) { $0.lastSelected = now } }
        split = SplitPair(left: selected, right: other)
        tabs[i].isSuspended = false   // it's on screen: the window wakes it
        tabs[i].lastSelected = now   // and it's been seen: a pinned tab never selected isn't "never opened"
        return true
    }

    /// Closes one side: its tab stays open (out of sight) and the other side is shown alone.
    /// Returns the tab left showing; nil when `id` isn't in the split.
    @discardableResult
    func closeSplitSide(_ id: TabID, now: Date) -> TabID? {
        guard let other = split?.partner(of: id) else { return nil }
        split = nil
        update(id) { $0.lastSelected = now }   // out of sight from now: its idle clock starts
        if selectedID == id { select(other, now: now) }
        return other
    }

    /// Ends Split View, keeping the selected side on screen.
    func closeSplit(now: Date) {
        guard let split else { return }
        self.split = nil
        if let hidden = selectedID.flatMap(split.partner(of:)) { update(hidden) { $0.lastSelected = now } }
    }

    /// The two sides change places.
    func swapSplit() {
        guard let split else { return }
        self.split = SplitPair(left: split.right, right: split.left)
    }
}
