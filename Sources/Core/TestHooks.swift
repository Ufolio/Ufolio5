import Foundation

/// Testing switches read from the environment (UFOLIO_NOTICE_TEST and the like). Only test copies
/// built with UFOLIO_TESTS=1 read them: in the app people download every one is off.
enum TestHooks {
    static func value(_ name: String) -> String? {
        #if UFOLIO_TESTS
        return ProcessInfo.processInfo.environment[name]
        #else
        return nil
        #endif
    }
}
