import Foundation

/// Files being written off the main thread that quitting must wait for: a page saved with Save As or Export as PDF,
/// then ⌘Q straight away, quit mid-write on a slow disk, and the file was never there (and no error said so).
enum PendingWrites {
    private static let group = DispatchGroup()

    /// Runs `work` on a background queue, counted until it ends.
    static func run(qos: DispatchQoS.QoSClass = .userInitiated, _ work: @escaping @Sendable () -> Void) {
        group.enter()
        DispatchQueue.global(qos: qos).async {
            defer { group.leave() }
            work()
        }
    }

    /// Waits for writes under way, never longer than `seconds`. True when none were left.
    @discardableResult
    static func wait(seconds: Double = 5) -> Bool {
        group.wait(timeout: .now() + seconds) == .success
    }
}
