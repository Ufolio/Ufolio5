import Foundation
import WebKit

/// The saved copies of pages, pictures and scripts that make sites open faster. Kept between
/// sessions for speed, and cleared as Ufolio quits only once it has grown past 1 GB
/// (Settings › Performance). Clearing it never touches sign-ins, cookies, passwords, AutoFill
/// or sites' own storage.
enum PageCache {
    /// 1 GB: 300 MB is soon passed, and every launch after a clear
    /// started cold, every picture and script fetched again (Safari never clears its cache).
    /// 1 GB, unless PushQuick moves it (`cache.limitMB`, 200 MB to 10 GB).
    static var limit: Int64 { Int64(Live.number("cache.limitMB", 1_000, 200...10_000) * 1_000_000) }

    /// What's cleared: the network cache, nothing else. Web apps' own offline copies (the fetch
    /// cache, CacheStorage, and their service workers) stay: they're what make Gmail, YouTube and
    /// the like open at once, and clearing them made those apps load from scratch after a quit.
    static let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]

    static func needsClearing(bytes: Int64) -> Bool { bytes > limit }

    /// Where WebKit keeps the network cache. Only what clearing removes is measured: counting
    /// the web apps' CacheStorage too (which is kept) would clear the network cache at every quit
    /// once those alone passed the limit.
    static var folders: [URL] {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let id = Bundle.main.bundleIdentifier ?? "com.danxharvard.hushbrowser"
        return [library.appendingPathComponent("Caches/\(id)/WebKit")]
    }

    /// The space the files in `folders` take on disk (a missing folder counts as nothing).
    static func size(of folders: [URL]) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        var total: Int64 = 0
        for folder in folders {
            guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { continue }
            for case let url as URL in walk {
                guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
                total += Int64(values.totalFileAllocatedSize ?? 0)
            }
        }
        return total
    }
}
