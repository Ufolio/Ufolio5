import Foundation

/// When the "Opened instantly with Head Start" notice shows: on every sixth instant open of a
/// site (the 6th, the 12th…), so it's a reminder now and then, never a nag. Settings ›
/// Performance › Head Start notices (or the notice's Turn Off button) stops it.
enum HeadStartNotices {
    static let every = 6
    private static let key = "headStartNoticeCounts"

    /// Counts one instant open of `site`; true when this one should show the notice.
    /// Each site keeps only its place in the count of six.
    static func recordOpen(_ site: String, store: UserDefaults = .standard) -> Bool {
        var counts = store.dictionary(forKey: key) as? [String: Int] ?? [:]
        let count = (counts[site] ?? 0) + 1
        counts[site] = count % every
        store.set(counts, forKey: key)
        return count == every
    }
}
