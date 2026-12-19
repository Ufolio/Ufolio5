import WebKit

/// The one WebKit process pool every page shares, set up as Safari's is: a fresh page process kept ready, so a new tab
/// or site doesn't wait for one to start, and recent sites' processes kept a little while, so going back to them doesn't
/// start from nothing. (Ufolio 0.61 had this; Ufolio 5 began without it, and each page made a pool of its own, cold.)
///
/// The private calls are checked for first: if a macOS drops one, pages share a plain pool instead.
@MainActor
enum PagePool {
    /// UFOLIO_OWN_POOLS (test copies only): a pool for each page as before, to measure against.
    static let isOn = TestHooks.value("UFOLIO_OWN_POOLS") == nil

    static let shared: WKProcessPool = tuned() ?? WKProcessPool()

    private static func tuned() -> WKProcessPool? {
        guard let kind = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type else { return nil }
        let config = kind.init()
        for key in ["usesWebProcessCache", "prewarmsProcessesAutomatically", "suspendsWebProcessesAggressivelyOnMemoryPressure"] {
            let setter = NSSelectorFromString("set" + key.prefix(1).uppercased() + key.dropFirst() + ":")
            if config.responds(to: setter) { config.setValue(true, forKey: key) }
        }
        let initialiser = NSSelectorFromString("_initWithConfiguration:")
        guard let method = class_getInstanceMethod(WKProcessPool.self, initialiser) else { return nil }
        typealias Alloc = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
        typealias Init = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<AnyObject>?
        let alloc = NSSelectorFromString("alloc")
        let raw = unsafeBitCast((WKProcessPool.self as AnyClass).method(for: alloc), to: Alloc.self)(WKProcessPool.self, alloc)
        return unsafeBitCast(method_getImplementation(method), to: Init.self)(raw.takeUnretainedValue(), initialiser, config)?
            .takeRetainedValue() as? WKProcessPool
    }

    /// Lets go of the processes kept for sites you've left: short of memory, or a site's data is being cleared (a kept
    /// page of it would still be signed in).
    static func letGo() {
        trimming?.cancel()
        trimming = nil
        let clear = NSSelectorFromString("_clearWebProcessCache")
        if isOn, shared.responds(to: clear) { shared.perform(clear) }
    }

    /// A tab closed: its process stays half a minute (Reopen Last Closed Tab is then quick), then goes. Kept for good,
    /// 30 closed tabs held about 2 GB (measured in 0.61).
    static func letGoSoon() {
        trimming?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { letGo() } }
        trimming = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }
    private static var trimming: DispatchWorkItem?
}
