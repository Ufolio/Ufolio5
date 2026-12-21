import WebKit

/// The one WebKit process pool every page shares, set up as Safari's is: a fresh page process kept ready, so a new tab
/// or site doesn't wait for one to start, and recent sites' processes kept a little while, so going back to them doesn't
/// start from nothing. (Ufolio 0.61 had this; Ufolio 5 began without it, and each page made a pool of its own, cold.)
///
/// The private calls are checked for first: if a macOS drops one, pages go without it.
@MainActor
enum PagePool {
    /// UFOLIO_OWN_POOLS (test copies only): a pool for each page as before, to measure against.
    static let isOn = TestHooks.value("UFOLIO_OWN_POOLS") == nil

    /// Held as a plain object: the SDK marks the class as having no effect, but its private settings do (first paint
    /// 340 ms with this pool, 473 ms without, 19 December 2026).
    private static let shared: NSObject? = tuned()

    /// Gives a page the shared pool.
    static func join(_ config: WKWebViewConfiguration) {
        if isOn, let shared { config.setValue(shared, forKey: "processPool") }
    }

    private static func tuned() -> NSObject? {
        guard let pool = NSClassFromString("WKProcessPool") else { return nil }
        guard let kind = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type else { return nil }
        let config = kind.init()
        // pageCacheEnabled: Back and Forward from memory (see WebViewFactory). diskCacheSpeculativeValidationEnabled:
        // what a site's pages usually ask for next is checked for freshness ahead, as Safari does.
        for key in ["usesWebProcessCache", "prewarmsProcessesAutomatically", "suspendsWebProcessesAggressivelyOnMemoryPressure",
                    "pageCacheEnabled", "diskCacheSpeculativeValidationEnabled"] {
            let setter = NSSelectorFromString("set" + key.prefix(1).uppercased() + key.dropFirst() + ":")
            if config.responds(to: setter) { config.setValue(true, forKey: key) }
        }
        let initialiser = NSSelectorFromString("_initWithConfiguration:")
        guard let method = class_getInstanceMethod(pool, initialiser) else { return nil }
        typealias Alloc = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
        typealias Init = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<AnyObject>?
        let alloc = NSSelectorFromString("alloc")
        let raw = unsafeBitCast((pool as AnyObject).method(for: alloc), to: Alloc.self)(pool, alloc)
        return unsafeBitCast(method_getImplementation(method), to: Init.self)(raw.takeUnretainedValue(), initialiser, config)?
            .takeRetainedValue() as? NSObject
    }

    /// A page process got ready now, if none is waiting: called as you start typing in the address bar, so the page you
    /// open doesn't wait for one to start (the pool readies the next by itself only once one has been used). Does nothing
    /// when one is already waiting.
    static func warm() {
        guard isOn, let shared else { return }
        let has = NSSelectorFromString("_hasPrewarmedWebProcess"), warm = NSSelectorFromString("_warmInitialProcess")
        guard shared.responds(to: warm) else { return }
        if shared.responds(to: has), let method = class_getInstanceMethod(type(of: shared), has) {
            typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
            if unsafeBitCast(method_getImplementation(method), to: Getter.self)(shared, has) { return }
        }
        shared.perform(warm)
    }

    /// Lets go of the processes kept for sites you've left: short of memory, or a site's data is being cleared (a kept
    /// page of it would still be signed in).
    static func letGo() {
        trimming?.cancel()
        trimming = nil
        let clear = NSSelectorFromString("_clearWebProcessCache")
        if isOn, let shared, shared.responds(to: clear) { shared.perform(clear) }
        warm()   // the next page still needn't wait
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
