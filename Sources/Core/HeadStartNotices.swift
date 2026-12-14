import Foundation

/// Sites you've muted with the Head Start notice's Mute button ("… is ready to go").
/// When the notice shows (each time a page loaded ahead is used, at most every 10 minutes) is up
/// to the window; Settings › Performance › Head Start notices (or the notice's Turn Off button)
/// stops it everywhere.
enum HeadStartNotices {
    private static let mutedKey = "headStartNoticeMuted"

    /// The notice's Mute button: never again for this site (other sites carry on).
    static func mute(_ site: String, store: UserDefaults = .standard) {
        let muted = Set(store.stringArray(forKey: mutedKey) ?? []).union([site])
        store.set(muted.sorted(), forKey: mutedKey)
        store.removeObject(forKey: "headStartNoticeCounts")   // the old every-third counts, no longer used
    }

    static func isMuted(_ site: String, store: UserDefaults = .standard) -> Bool {
        store.stringArray(forKey: mutedKey)?.contains(site) ?? false
    }
}
