import Foundation

/// Memory Saver (Settings › Performance): Ufolio keeps itself under a memory limit, your choice or
/// a quarter of this Mac's memory. Over it, background tabs sleep, the biggest and longest-idle
/// first (one sleeping web app frees more than five articles), until it's back under.
enum MemoryLimit {
    static let gigabyte: UInt64 = 1_073_741_824

    /// Your limit, or this Mac's memory divided by the Performance mode's share (at least 1 GB).
    static func bytes(chosenGB: Double, installed: UInt64, share: UInt64 = 4) -> UInt64 {
        // Kept to what's installed: a stored value too big for a whole number (1e300) crashed Memory Saver.
        if chosenGB > 0, chosenGB.isFinite { return UInt64(min(chosenGB, Double(max(installed, gigabyte) / gigabyte)) * Double(gigabyte)) }
        return max(gigabyte, installed / max(1, share))
    }

    /// From here up to the limit, background tabs give back what they can rebuild (Light Sleep) ahead of its time, so
    /// fewer have to sleep outright and load again when you go back to them.
    static func isNear(total: UInt64, limit: UInt64) -> Bool { Double(total) >= Double(limit) * 0.8 }
    /// How long a tab is left alone before it's asked early: not one you're going back and forth to.
    static let earlyLightSleep: TimeInterval = 300

    /// The tabs to put to sleep, in order, from those allowed to sleep.
    static func toSleep<ID>(_ tabs: [(id: ID, bytes: UInt64, idle: TimeInterval)], total: UInt64, limit: UInt64) -> [ID] {
        var over = Int64(total) - Int64(limit)
        guard over > 0 else { return [] }
        func cost(_ tab: (id: ID, bytes: UInt64, idle: TimeInterval)) -> Double { tab.idle * (Double(tab.bytes) / 1_048_576 + 50) }
        var chosen: [ID] = []
        for tab in tabs.sorted(by: { cost($0) > cost($1) }) where over > 0 {
            chosen.append(tab.id)
            over -= Int64(tab.bytes)
        }
        return chosen
    }
}

/// Light Sleep: a background tab left alone for half an hour gives back the memory its page can
/// rebuild (caches, decoded images), once per idle spell, while staying awake exactly as it was.
/// Never for a tab whose page process also serves a busy one (the tab in front, one playing
/// sound, or still loading): that would pause what you're using.
enum LightSleep {
    struct Tab<ID> {
        let id: ID
        let idle: TimeInterval
        let pid: Int32
        let busy: Bool
        let releasedThisSpell: Bool
    }

    /// Tabs idle at least `after` (the Performance mode's time) are due.
    /// `alsoBusy`: page processes busy in other windows (a popup and its opener can share one).
    static func due<ID>(_ tabs: [Tab<ID>], after: TimeInterval = PerformanceMode.cruise.lightSleepAfter,
                        alsoBusy: Set<Int32> = []) -> [ID] {
        let busyProcesses = Set(tabs.filter(\.busy).map(\.pid)).union(alsoBusy)
        return tabs.filter { !$0.busy && !$0.releasedThisSpell && $0.idle >= after && $0.pid > 0 && !busyProcesses.contains($0.pid) }
            .map(\.id)
    }
}
