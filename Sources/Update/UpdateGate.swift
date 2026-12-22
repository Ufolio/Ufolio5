import SwiftUI
import AppKit

/// Stops very old versions of Ufolio from being used (after a security fix, say).
///
/// A small file in Ufolio's repository says the lowest version still allowed on each channel and
/// when that was set. It only counts if it carries Ufolio's own signature (the key that signs
/// updates) and is at least as new as the last one seen, so nobody else can lock people out, or
/// undo a lock by replaying an old file. A version below the minimum gets three days' warning
/// (a banner); after that, an update screen covers the window until it updates.
///
/// If the file can't be fetched (no internet, GitHub down), Ufolio always lets you in.
final class UpdateGate: ObservableObject {
    static let shared = UpdateGate()

    enum State: Equatable {
        case ok
        case warning(until: Date)   // below the minimum, still in the grace period
        case blocked
    }

    @Published private(set) var state: State = .ok
    @Published var bannerClosed = false   // the warning can be put away until next launch
    @Published private(set) var updateProblem: String?
    @Published private(set) var updating = false

    static let gracePeriod: TimeInterval = 3 * 86_400
    static let signingPrefix = Data("ufolio-minimum-version\n".utf8)
    private static let remote = URL(string: "https://raw.githubusercontent.com/\(Signing.repo)/main/rules/minimum-version.json")!
    static let releasesPage = URL(string: "https://github.com/\(Signing.repo)/releases")!
    private static let issuedKey = "minimumVersionIssued"

    /// Test copies (another bundle ID) only: UFOLIO_MINIMUM_URL points at a local file instead.
    private static var source: URL {
        if Bundle.main.bundleIdentifier != "com.danxharvard.hushbrowser",
           let path = TestHooks.value("UFOLIO_MINIMUM_URL"), let url = URL(string: path) { return url }
        return remote
    }

    private var timer: Timer?

    /// Checks a few seconds after launch, then every 6 hours.
    @MainActor
    func start() {
        updateProblem = Updater.shared.installProblem   // the last try didn't go in: the update screen says so
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Task { await self.check() } }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3_600, repeats: true) { _ in Task { await self.check() } }
        timer?.tolerance = 600
        // Timers stand still while the Mac sleeps, and don't follow the clock being changed: a deadline slept
        // through (or now behind the clock) is looked at on waking, or when the clock changes.
        let look: @Sendable (Notification) -> Void = { _ in
            Task { @MainActor in
                if case .warning(let until) = UpdateGate.shared.state { UpdateGate.shared.deadlineReached(until) }
            }
        }
        clockWatches = [
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: look),
            NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main, using: look),
        ]
    }
    private var clockWatches: [NSObjectProtocol] = []

    struct Minimum: Decodable {
        let issued: Int        // goes up every time the file changes
        let stable: String
        let beta: String
        let since: Date        // when this minimum was set: the grace period starts here
    }

    @MainActor
    func check() async {
        var request = URLRequest(url: Self.source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await Signing.session.data(for: request),
              (response as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? true, data.count < 10_000,
              // The signature is fetched fresh too: a cached older one wouldn't match a new file.
              let (sigData, _) = try? await Signing.session.data(for: URLRequest(url: Self.source.appendingPathExtension("sig"),
                  cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)),
              let sig = Data(base64Encoded: String(decoding: sigData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              Signing.isSigned(Self.signingPrefix + data, signature: sig) else { return }   // can't tell: let them in
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let minimum = try? decoder.decode(Minimum.self, from: data) else { return }
        // An older file than one already seen is ignored (it could be replayed to lift a lock).
        let seen = UserDefaults.standard.integer(forKey: Self.issuedKey)
        guard minimum.issued >= seen else { return }
        UserDefaults.standard.set(minimum.issued, forKey: Self.issuedKey)

        let required = Updater.channel != .stable ? minimum.beta : minimum.stable
        let current = Updater.shared.currentVersion
        let next: State
        if !AppVersion.isNewer(required, than: current) {
            next = .ok
        } else {
            let deadline = minimum.since.addingTimeInterval(Self.gracePeriod)
            next = Date() < deadline ? .warning(until: deadline) : .blocked
        }
        if next != state { state = next; scheduleDeadline() }
    }

    /// The banner's deadline passing only turned into the update screen at the next 6-hour check,
    /// so the banner went on showing a day already past. A one-shot timer at the deadline the
    /// signed file set does it on time; it is replaced whenever the state changes.
    private var deadlineTimer: Timer?

    @MainActor
    private func scheduleDeadline() {
        deadlineTimer?.invalidate(); deadlineTimer = nil
        guard case .warning(let until) = state else { return }
        let timer = Timer(fire: until, interval: 0, repeats: false) { _ in
            Task { @MainActor in UpdateGate.shared.deadlineReached(until) }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        deadlineTimer = timer
    }

    /// Acts only if the state is still the warning with this same deadline, and it has really passed
    /// (a timer can fire early after the clock changes): otherwise it waits again.
    @MainActor
    private func deadlineReached(_ until: Date) {
        guard state == .warning(until: until) else { return }
        // Invalidated, not only let go: reached on waking or a clock change, the timer was still waiting to fire.
        if Date() >= until { state = .blocked; deadlineTimer?.invalidate(); deadlineTimer = nil } else { scheduleDeadline() }
    }

    /// Downloads and installs the newest version, then restarts Ufolio.
    @MainActor
    func updateNow() async {
        guard !updating else { return }
        updating = true; updateProblem = nil
        defer { updating = false }
        let updater = Updater.shared
        if case .ready = updater.state {
            updater.restartToUpdate()
            // Its files had been cleared from the temporary folder: fetched again below, and then installed. It stopped
            // here, so Update Now downloaded it and never restarted.
            if updater.hasPendingUpdate { return }
        }
        await updater.check(userInitiated: true)
        // Already checking or downloading by itself: check() returns at once, so wait for it.
        while true {
            switch updater.state {
            case .checking, .downloading: try? await Task.sleep(nanoseconds: 250_000_000); continue
            default: break
            }
            break
        }
        if case .available = updater.state { await updater.download() }
        switch updater.state {
        case .ready: updater.restartToUpdate()
        case .failed(let message): updateProblem = message
        default: updateProblem = "Ufolio couldn’t download the update just now."
        }
    }

    static func deadlineText(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}
