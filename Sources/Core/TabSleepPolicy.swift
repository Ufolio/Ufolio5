import Foundation

/// When tabs let go of their web pages. Same rules as Ufolio2: the Memory Saver minutes
/// (0 = Never), and only your last few tabs stay awake when the Mac is short of memory.
enum TabSleepPolicy {
    /// Tabs kept awake before background tabs open asleep (PushQuick tuning `sleep.keepAwake`).
    /// The Performance mode's number unless PushQuick tunes it.
    static var keepRecent: Int { Int(Live.number("sleep.keepAwake", Double(PerformanceMode.current.keepAwake), 3...40)) }

    /// Seconds idle before a tab sleeps; nil when the user chose Never.
    static func idleAfter(minutes: Double) -> TimeInterval? { minutes > 0 ? minutes * 60 : nil }

    /// A tab opened in the background starts asleep once the recent tabs are already awake,
    /// so opening many links at once doesn't load them all together.
    static func opensAsleep(selected: Bool, liveCount: Int) -> Bool { !selected && liveCount > keepRecent }

    /// Links opened together from another app: behind the one shown, this many load ready and
    /// the others wait asleep.
    static let batchAwake = 2
    /// Links arriving within this many seconds of the last count as opened together.
    static let burstWindow: TimeInterval = 0.6

    static func underPressure(critical: Bool) -> (keepRecent: Int, idleAfter: TimeInterval) {
        (Int(Live.number("sleep.keepAwakeLowMemory", 3, 1...10)), critical ? 0 : Live.number("sleep.idleLowMemory", 120, 0...900))
    }
}
