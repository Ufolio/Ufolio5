import Foundation

/// When tabs let go of their web pages. Same rules as Ufolio2: the Memory Saver minutes
/// (0 = Never), and only your last few tabs stay awake when the Mac is short of memory.
enum TabSleepPolicy {
    static let keepRecent = 10

    /// Seconds idle before a tab sleeps; nil when the user chose Never.
    static func idleAfter(minutes: Double) -> TimeInterval? { minutes > 0 ? minutes * 60 : nil }

    /// A tab opened in the background starts asleep once the recent tabs are already awake,
    /// so opening many links at once doesn't load them all together.
    static func opensAsleep(selected: Bool, liveCount: Int) -> Bool { !selected && liveCount > keepRecent }

    static func underPressure(critical: Bool) -> (keepRecent: Int, idleAfter: TimeInterval) {
        (3, critical ? 0 : 120)
    }
}
