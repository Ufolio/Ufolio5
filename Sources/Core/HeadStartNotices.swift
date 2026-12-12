import Foundation

/// When the "Opened instantly with Head Start" notice shows: on every second instant open of a
/// site, unless you've muted that site with the notice's Mute button. Settings › Performance ›
/// Head Start notices (or the notice's Turn Off button) stops it everywhere.
enum HeadStartNotices {
    static let every = 2
    private static let key = "headStartNoticeCounts"
    private static let mutedKey = "headStartNoticeMuted"

    /// Counts one instant open of `site`; true when this one should show the notice (every
    /// second one, never for a site you've muted). Each site keeps only its place in the count.
    static func recordOpen(_ site: String, store: UserDefaults = .standard) -> Bool {
        guard !isMuted(site, store: store) else { return false }
        var counts = store.dictionary(forKey: key) as? [String: Int] ?? [:]
        let count = (counts[site] ?? 0) + 1
        counts[site] = count % every
        store.set(counts, forKey: key)
        return count == every
    }

    /// The notice's Mute button: never again for this site (other sites carry on).
    static func mute(_ site: String, store: UserDefaults = .standard) {
        let muted = Set(store.stringArray(forKey: mutedKey) ?? []).union([site])
        store.set(muted.sorted(), forKey: mutedKey)
        var counts = store.dictionary(forKey: key) as? [String: Int] ?? [:]
        counts[site] = nil
        store.set(counts, forKey: key)
    }

    static func isMuted(_ site: String, store: UserDefaults = .standard) -> Bool {
        store.stringArray(forKey: mutedKey)?.contains(site) ?? false
    }
}
