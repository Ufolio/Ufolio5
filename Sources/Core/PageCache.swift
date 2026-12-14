import Foundation
import WebKit

/// The saved copies of pages, pictures and scripts that make sites open faster. Kept between
/// sessions for speed, and cleared as Ufolio quits only once it has grown past 300 MB
/// (Settings › Performance). Clearing it never touches sign-ins, cookies, passwords, AutoFill
/// or sites' own storage.
enum PageCache {
    static let limit: Int64 = 300_000_000

    /// What's cleared: the caches, nothing else.
    static let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]

    static func needsClearing(bytes: Int64) -> Bool { bytes > limit }

    /// Where WebKit keeps every profile's cache: the network cache under Caches, and each site's
    /// fetch cache (CacheStorage) among its website data.
    static var folders: [URL] {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let id = Bundle.main.bundleIdentifier ?? "com.danxharvard.hushbrowser"
        var folders = [library.appendingPathComponent("Caches/\(id)/WebKit")]
        let websiteData = library.appendingPathComponent("WebKit/\(id)")
        if let walk = FileManager.default.enumerator(at: websiteData, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let url as URL in walk where url.lastPathComponent == "CacheStorage" {
                folders.append(url)
                walk.skipDescendants()
            }
        }
        return folders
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
