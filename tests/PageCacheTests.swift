import Foundation
import WebKit

func registerPageCacheTests() {
    test("Page cache: cleared on quit only once it's over 300 MB") {
        expect(!PageCache.needsClearing(bytes: 0), "empty: kept")
        expect(!PageCache.needsClearing(bytes: 300_000_000), "exactly 300 MB: kept")
        expect(PageCache.needsClearing(bytes: 300_000_001), "just over: cleared")
    }

    test("Page cache: clearing it never touches sign-ins, passwords or AutoFill") {
        expect(PageCache.types == [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache],
               "only the three caches")
        for kept in [WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeIndexedDBDatabases,
                     WKWebsiteDataTypeSessionStorage, WKWebsiteDataTypeServiceWorkerRegistrations] {
            expect(!PageCache.types.contains(kept), "\(kept) kept")
        }
    }

    test("Page cache: its size adds up every file in its folders, missing folders count as nothing") {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pagecache-\(UUID().uuidString)")
        let inner = root.appendingPathComponent("NetworkCache/Records")
        try? FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        FileManager.default.createFile(atPath: inner.appendingPathComponent("a").path, contents: Data(count: 10_000))
        FileManager.default.createFile(atPath: root.appendingPathComponent("b").path, contents: Data(count: 5_000))
        let missing = root.appendingPathComponent("nothing-here")
        let size = PageCache.size(of: [root, missing])
        expect(size >= 15_000 && size < 40_000, "about 15 KB on disk (got \(size))")
        expect(PageCache.size(of: [missing]) == 0, "a missing folder: 0")
    }
}
