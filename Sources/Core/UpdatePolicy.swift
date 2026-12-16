import Foundation

/// When a downloaded update installs. Updates always download by themselves. An important one
/// (this version is below the signed minimum, after a security fix say) installs at once. Any
/// other installs when you choose (or quit), and by itself 7 days after the first one was ready
/// unless you've turned that off (the Setup Guide's choice, and Settings › Software Update). A
/// newer one arriving in those days takes its place but keeps the clock.
enum UpdatePolicy {
    /// Where an update goes: over the running app, unless that's the kept previous version, when it goes to
    /// Applications (over Ufolio there, if there's one).
    static func installTarget(running: URL, kept: URL) -> URL {
        let here = running.standardizedFileURL.resolvingSymlinksInPath().path
        let previous = kept.standardizedFileURL.resolvingSymlinksInPath().path
        guard here == previous else { return running }
        return URL(fileURLWithPath: "/Applications/Ufolio Browser.app", isDirectory: true)
    }

    static let grace: TimeInterval = 7 * 86_400

    enum Decision: Equatable {
        case installNow
        case wait(until: Date)
        case whenYouChoose
    }

    static func decide(now: Date, firstReady: Date, installsByItself: Bool, mandatory: Bool) -> Decision {
        if mandatory { return .installNow }
        guard installsByItself else { return .whenYouChoose }
        let deadline = firstReady.addingTimeInterval(grace)
        return now >= deadline ? .installNow : .wait(until: deadline)
    }

    /// The clock starts with the first update ready and isn't started again by a newer one.
    static func firstReady(stored: Date?, now: Date) -> Date { stored ?? now }
}
