import Foundation

/// What Head Start fetches into the cache when Ufolio opens: the first six Favourites, in the
/// order they sit in the bar, then the sites you visit most. Each site once, HTTPS only, at most
/// ten. They're loaded out of sight one at a time (CacheWarmer), so opening them later is quick.
enum HeadStartPlan {
    static let favourites = 6
    static let limit = 10
    /// A site needs about this much use (History's score) before it's worth fetching ahead.
    static let minimumScore = 3.0

    /// A site you visit often: its pages' History scores add up to the minimum.
    static func visitedOften(scores: [Double]) -> Bool { scores.reduce(0, +) >= minimumScore }

    static func warmList(favourites marks: [URL], frequent: [(URL, Double)]) -> [URL] {
        var seen = Set<String>()
        var list: [URL] = []
        func add(_ url: URL) {
            // Never a sign-out or "remove" page: fetched ahead at every launch, it signed you out.
            guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !PageRules.hasSideEffects(url),
                  seen.insert(Domains.site(host)).inserted else { return }
            list.append(url)
        }
        for url in marks where list.count < favourites { add(url) }
        for (url, score) in frequent.sorted(by: { $0.1 > $1.1 }) where score >= minimumScore && list.count < limit { add(url) }
        return list
    }
}
