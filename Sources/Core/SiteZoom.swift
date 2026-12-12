import Foundation

/// View › Zoom In / Zoom Out / Actual Size: Safari's levels, remembered for each site (a zoom
/// set on news.bbc.co.uk applies across bbc.co.uk). The normal size (Settings' page zoom)
/// isn't stored.
enum SiteZoom {
    static let levels: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.15, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
    private static let key = "siteZoom"

    /// The next level up (`by: 1`) or down (`by: -1`) from `zoom`, stopping at the ends.
    static func step(_ zoom: Double, by direction: Int) -> Double {
        if direction > 0 { return levels.first { $0 > zoom + 0.001 } ?? levels.last! }
        return levels.last { $0 < zoom - 0.001 } ?? levels.first!
    }

    static func zoom(for host: String, store: UserDefaults = .standard) -> Double? {
        (store.dictionary(forKey: key) as? [String: Double])?[Domains.site(host)]
    }

    static func set(_ zoom: Double, for host: String, normal: Double = 1, store: UserDefaults = .standard) {
        var all = store.dictionary(forKey: key) as? [String: Double] ?? [:]
        all[Domains.site(host)] = abs(zoom - normal) < 0.001 ? nil : zoom
        store.set(all, forKey: key)
    }
}
