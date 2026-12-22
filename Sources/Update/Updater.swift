import AppKit
import Combine
import CryptoKit
import Security

/// Keeps Hush up to date from the project's GitHub releases.
///
/// 1. Asks GitHub for the latest release of `repo`.
/// 2. If its tag (v0.3.0) is newer than this copy, downloads `UfolioBrowser-<version>.zip`
///    (or `HushBrowser-<version>.zip`, the same file under its old name, on older releases).
/// 3. Checks the download's signature against Hush's own public key (only the holder of the
///    private key can sign an update), then its SHA-256, unzips it, and confirms it's a valid
///    Hush of the expected version.
/// 4. Swaps it in when you restart (or the next time you quit).
///
/// Apple's own update mechanisms need a paid Developer ID, so Hush swaps the app itself.
final class Updater: ObservableObject {
    static let shared = Updater()
    /// Every update must carry Ufolio's signature (see Signing: the private key is a release
    /// secret, kept off GitHub's code). Even someone who could publish a release can't make
    /// Ufolio install it.

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String)
        case downloading(version: String, progress: Double)
        case ready(version: String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastChecked: Date?
    @Published private(set) var releaseNotes: String?
    @Published private(set) var releasePage: URL?

    private var latest: (version: String, asset: URL, digest: String?)?
    private var signatureURL: URL?
    /// The update downloaded and waiting, with its own notes and page (a newer one that then failed
    /// left the waiting one showing the failed one's "What's New").
    /// `requirement`: the code requirement only the copy that passed its checks meets (see `designatedRequirement`).
    private var pending: (version: String, newApp: URL, workDir: URL, notes: String?, page: URL?, requirement: String)?
    private var timer: Timer?
    private var updateNotice: AnyCancellable?

    var currentVersion: String {
        if let fake = Self.testEnv("UFOLIO_FAKE_VERSION") { return fake }
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    /// Testing switches, honoured only in test copies (another bundle ID), never in Ufolio itself.
    private static func testEnv(_ name: String) -> String? {
        guard Bundle.main.bundleIdentifier != "com.danxharvard.hushbrowser" else { return nil }
        return TestHooks.value(name)
    }

    /// Testing only (test copies): what github.com's pages say for each channel, then a full check
    /// through them as if the API were limiting this network.
    @MainActor
    func runTestsIfAsked() {
        guard Self.testEnv("UFOLIO_UPDATE_PROBE") != nil else { return }
        Task { @MainActor in
            for beta in [false, true] {
                let found = try? await Self.fromWebsite(beta: beta)
                FileHandle.standardError.write("probe \(beta ? "beta" : "regular"): \(found.map { "\($0.version) zip=\($0.asset?.absoluteString ?? "not ready") sig=\($0.signature != nil)" } ?? "nothing")\n".data(using: .utf8)!)
            }
            apiPausedUntil = Date().addingTimeInterval(3600)   // as if the API had said no
            await check(userInitiated: true)
            for _ in 0..<120 {
                if case .downloading = state { try? await Task.sleep(nanoseconds: 500_000_000); continue }
                if case .checking = state { try? await Task.sleep(nanoseconds: 500_000_000); continue }
                break
            }
            FileHandle.standardError.write("probe check: \(state)\n".data(using: .utf8)!)
        }
    }

    private init() {
        lastChecked = UserDefaults.standard.object(forKey: "updates.lastChecked") as? Date
    }

    @MainActor func start() {
        AutoInstall.shared.start()   // first: it lets go of a mute left from the version before
        // Every window's notices: once it's downloaded and checked, Restart to Update installs it.
        NoticeBoard.shared.install = { Updater.shared.restartToUpdate() }
        updateNotice = $state.receive(on: RunLoop.main).sink { state in
            MainActor.assumeIsolated {
                guard !NoticeBoard.shared.showingSample else { return }
                let notice: NoticeBoard.Update?
                switch state {
                case .downloading(let version, let progress): notice = .init(version: version, progress: min(progress, 0.99))
                case .ready(let version): notice = .init(version: version, progress: 1)
                default: notice = nil
                }
                // Only a change is written: every check (idle, checking, up to date) set it to nothing again, and each
                // write redrew the notices of every window.
                if NoticeBoard.shared.update != notice { NoticeBoard.shared.update = notice }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { _ in
            Updater.shared.installOnQuit()
        }
        Task { @MainActor in self.runTestsIfAsked() }
        // Updates always download by themselves (when they install is AutoInstall's): soon after
        // Ufolio opens, then every 6 hours.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            Task { @MainActor in await Updater.shared.check(userInitiated: false) }
        }
        // Looked at hourly: a check with no answer (no internet as Ufolio opened) waited six more hours, and a timer
        // stands still while the Mac sleeps, so a laptop opened now and then went days without one.
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.checkIfDue() }
        }
        timer?.tolerance = 600   // the Mac can fold it into another wake-up
        wakeWatch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            // Half a minute on, once the network is back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                Task { @MainActor in
                    AutoInstall.shared.review()   // its 7 days may have passed while the Mac slept
                    await Updater.shared.checkIfDue()
                }
            }
        }
        // The last install didn't go in: said here (and on the update screen) until the next check finds it again.
        if let problem = installProblem { state = .failed(problem) }
    }
    private var wakeWatch: NSObjectProtocol?

    /// Six hours since GitHub last answered (or it never has).
    @MainActor private func checkIfDue() async {
        guard abs(Date().timeIntervalSince(lastChecked ?? .distantPast)) >= 6 * 3600 - 600 else { return }
        await check(userInitiated: false)
    }

    // MARK: Checking

    /// Versions whose download failed its signature check (or wasn't Ufolio, or wasn't the version
    /// it said). Passed over, so the newest one before it can still be installed: otherwise one bad
    /// release stopped every update until a newer one came out. Only versions newer than this copy,
    /// and only for a day: a broken release is often uploaded again, fixed, under the same version,
    /// and it used to be passed over forever. Kept with when each failed (seconds since 1970).
    private static let unverifiedKey = "updates.unverifiedAt"
    private static let unverifiedFor: TimeInterval = 24 * 3600
    private var unverifiedTimes: [String: Double] {
        let all = UserDefaults.standard.dictionary(forKey: Self.unverifiedKey) as? [String: Double] ?? [:]
        let since = Date().timeIntervalSince1970 - Self.unverifiedFor
        return all.filter { $0.value > since && AppVersion.isNewer($0.key, than: currentVersion) }
    }
    private var unverified: Set<String> { Set(unverifiedTimes.keys) }
    private func refuse(_ version: String, _ reason: String) -> UpdateError {
        var kept = unverifiedTimes
        kept[version] = Date().timeIntervalSince1970
        UserDefaults.standard.set(kept, forKey: Self.unverifiedKey)
        // The old list (by version alone, never expiring) isn't read any more.
        UserDefaults.standard.removeObject(forKey: "updates.unverified")
        var reasons = refusedReasons.filter { kept[$0.key] != nil }
        reasons[version] = reason
        UserDefaults.standard.set(reasons, forKey: Self.refusedKey)
        NSLog("Ufolio: update \(version) failed its checks; it's passed over for a day")
        return UpdateError(reason)
    }

    /// Why each was refused: later checks said "Ufolio is up to date", with a newer version out.
    private static let refusedKey = "updates.refusedBecause"
    private var refusedReasons: [String: String] { UserDefaults.standard.dictionary(forKey: Self.refusedKey) as? [String: String] ?? [:] }
    /// What a check that passed over a refused version says, if it finds nothing else.
    private var refusal: String? {
        guard let version = unverified.max(by: { AppVersion.isNewer($1, than: $0) }) else { return nil }
        return "Version \(version) is out, but it wasn’t installed. \(refusedReasons[version] ?? "It didn’t pass Ufolio’s checks.")"
    }
    /// Uploaded again and fine now.
    private func forgetRefusal(of version: String) {
        var kept = unverifiedTimes
        guard kept.removeValue(forKey: version) != nil else { return }
        UserDefaults.standard.set(kept, forKey: Self.unverifiedKey)
    }

    /// `fallingBack`: a second look straight after the newest version failed its checks (once).
    @MainActor
    func check(userInitiated: Bool, fallingBack: Bool = false) async {
        // One look at a time: with an update waiting (.ready) the guard below lets a second
        // through, and the timer's look and yours both downloaded it, the second to finish
        // deleting the first's files. (The look straight after a failed one is part of this one.)
        if !fallingBack {
            guard !isChecking else { return }
            isChecking = true
        }
        defer {
            if !fallingBack {
                isChecking = false
                // The channel changed while this look ran (it looked at the old one): another for the new one.
                if checkAgain { checkAgain = false; Task { @MainActor in await Updater.shared.check(userInitiated: false) } }
            }
        }
        // One already downloaded and waiting: looked past, quietly (its notice stays), for a newer one.
        var waiting: String?
        switch state {
        case .checking, .downloading: return
        // A ready update whose files the Mac cleared from the temporary folder is looked for again.
        case .ready(let version): if !dropVanishedUpdate() { waiting = version }
        default: break
        }
        // Switched to Stable with a beta downloaded and waiting: it's let go, not installed (it still
        // installed itself within the week, or at the next quit).
        if let version = waiting, version.contains("-"), Self.channel == .stable, let pending, pending.version == version {
            self.pending = nil
            Self.discard(pending.workDir)
            waiting = nil
            state = .idle
        }
        defer {
            // Nothing newer (or it failed): the one waiting is still ready.
            if let waiting, let pending, pending.version == waiting {
                switch state {
                case .ready, .downloading: break
                default: restore(pending)   // with its own notes, not those of the newer one just looked at
                }
            }
        }
        // With an update already waiting, what this look finds (nothing newer, or a failure) isn't shown: "up to date"
        // flashed in, put the waiting one back a moment later, and in between every window's update notice went and
        // came back and Auto Install's countdown started over.
        func settle(_ next: State) { if waiting == nil { state = next } }
        // Asked for by you, one refused earlier is tried again: it may have been uploaded afresh, and if not, you're
        // told why again.
        let skipped = userInitiated && !fallingBack ? [] : unverified
        func nothingNewer() { settle(skipped.isEmpty ? .upToDate : refusal.map { State.failed($0) } ?? .upToDate) }
        if waiting == nil { state = .checking }
        do {
            // HUSH_UPDATE_API lets a test point Hush at a local fake server; normal users never set it.
            let api = Self.apiBase
            // The beta channel (Settings, off by default) looks at every recent release, early
            // test builds included; otherwise only the latest finished release. Either way the
            // download has to pass exactly the same signature and fingerprint checks.
            let beta = Self.channel != .stable
            var found: Found?
            // GitHub's API allows 60 questions an hour per network; when it's said no, it isn't
            // asked again until it said it would answer (github.com itself answers meanwhile).
            if Date() >= apiPausedUntil || api != "https://api.github.com" {
                // Stable with a release passed over: the list, to find the finished one before it.
                var request = URLRequest(url: URL(string: beta || !skipped.isEmpty ? "\(api)/repos/\(Signing.repo)/releases?per_page=15"
                                                                               : "\(api)/repos/\(Signing.repo)/releases/latest")!)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = 20
                let (data, response) = try await Self.session.data(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                if status == 403 || status == 429 {
                    let reset = http?.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(Double.init)
                    // At most two hours away: a reset far in the future (or a clock set back) paused GitHub checks indefinitely.
                    let latest = Date().addingTimeInterval(7200)
                    apiPausedUntil = min(reset.map { Date(timeIntervalSince1970: $0) } ?? Date().addingTimeInterval(3600), latest)
                } else {
                    // Only a real answer counts as checked: an error 500 said "Last checked just now".
                    guard status == 200 || status == 404 else { throw UpdateError("GitHub didn’t answer properly (error \(status)).") }
                    lastChecked = Date()
                    UserDefaults.standard.set(lastChecked, forKey: "updates.lastChecked")
                    if status == 404 { settle(.upToDate); return } // nothing published yet
                    found = try Self.fromAPI(data, beta: beta, skipping: skipped)
                    if found == nil { nothingNewer(); return }
                }
            }
            if found == nil {
                // Limited by the API: the same answer from github.com's own pages.
                guard api == "https://api.github.com" else { throw UpdateError("GitHub didn’t answer properly.") }
                guard let fallback = try await Self.fromWebsite(beta: beta, skipping: skipped) else {
                    if !skipped.isEmpty { nothingNewer(); return }   // on Stable, the page only names the one passed over
                    throw UpdateError("GitHub is limiting update checks from your network right now. Ufolio will try again later.")
                }
                lastChecked = Date()
                UserDefaults.standard.set(lastChecked, forKey: "updates.lastChecked")
                found = fallback
            }
            guard let found else { nothingNewer(); return }
            let version = found.version
            guard AppVersion.isNewer(version, than: waiting ?? currentVersion) else { nothingNewer(); return }
            // A version that didn't start and was rolled back is skipped until a newer one is out. Not when
            // this version is too old to use any more: skipping the only update there was locked you out.
            // (Nor during the warning before that: Update Now said it couldn't download.)
            if UserDefaults.standard.string(forKey: Rollback.skipKey) == version, UpdateGate.shared.state == .ok {
                settle(.failed("Version \(version) is out, but it didn’t start properly on this Mac, so Ufolio is skipping it until a newer one comes out."))
                return
            }
            guard let link = found.asset, Self.isTrustedDownload(link) else {
                throw UpdateError("Version \(version) is out, but its download isn’t ready yet.")
            }
            guard let sigLink = found.signature, Self.isTrustedDownload(sigLink) else {
                throw UpdateError("Version \(version) is out, but it isn’t signed, so Ufolio won’t install it.")
            }
            latest = (version, link, found.digest)
            signatureURL = sigLink
            releaseNotes = found.notes
            releasePage = found.page
            state = .available(version: version)

            await download()
            // It failed its checks: look again at once for the newest one that's still fine.
            if !fallingBack, unverified.contains(version) {
                let failure = state
                await check(userInitiated: userInitiated, fallingBack: true)
                // Nothing older to fall back to: still say why this one wasn't installed,
                // not "up to date".
                if state == .upToDate || state == .idle { state = failure }
            }
        } catch {
            settle(userInitiated ? .failed(error.localizedDescription) : .idle)
        }
    }

    // MARK: Where the latest release is

    private typealias Found = UpdateReleases.Found

    /// When GitHub's API said it would answer again, after limiting this network.
    private var apiPausedUntil = Date.distantPast

    /// Every question about updates (and the minimum version) goes through this: no cookies and no cache. Through
    /// URLSession.shared, github.com's cookies were kept in a jar of Ufolio's own and sent with every check (an ID
    /// for each copy), and a signature re-uploaded under the same version could come from the cache, still failing.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Each request's 20 seconds is between bytes: an answer that dripped in held the check (and every check after
        // it, one at a time) for days. Two minutes for the whole of any answer.
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }()

    private static func fromAPI(_ data: Data, beta: Bool, skipping: Set<String> = []) throws -> Found? {
        try UpdateReleases.fromAPI(data, beta: beta, skipping: skipping)
    }

    /// From github.com's own pages, which aren't limited like the API: the latest release from
    /// where /releases/latest points (or, for betas, the newest tag in the releases feed). The
    /// files' addresses follow GitHub's fixed pattern; the download still has to pass the same
    /// signature check. (No fingerprint here: the signature is what proves it genuine.)
    private static func fromWebsite(beta: Bool, skipping: Set<String> = []) async throws -> Found? {
        let site = "https://github.com/\(Signing.repo)"
        var version: String?
        if beta {
            var request = URLRequest(url: URL(string: "\(site)/releases.atom")!, timeoutInterval: 20)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await Self.session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2_000_000,
                  let feed = String(data: data, encoding: .utf8) else { return nil }
            let pattern = try NSRegularExpression(pattern: #"Repository/\d+/v([0-9A-Za-z.\-]+)</id>"#)
            let tags = pattern.matches(in: feed, range: NSRange(feed.startIndex..., in: feed)).compactMap {
                Range($0.range(at: 1), in: feed).map { String(feed[$0]) }
            }
            version = tags.filter { isVersion($0) && !isExperimental($0) && !skipping.contains($0) }.max { AppVersion.isNewer($1, than: $0) }
        } else {
            var request = URLRequest(url: URL(string: "\(site)/releases/latest")!, timeoutInterval: 20)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (_, response) = try? await Self.session.data(for: request, delegate: NoRedirects()),
                  let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode),
                  let location = http.value(forHTTPHeaderField: "Location"),
                  let target = URL(string: location, relativeTo: URL(string: site)),
                  target.host?.lowercased() == "github.com",
                  target.path.hasPrefix("/\(Signing.repo)/releases/tag/v") else { return nil }
            version = String(target.lastPathComponent.dropFirst())
        }
        // Only a plain version number goes into the download address. Stable can't see the release
        // before a passed-over one from here: nothing, until the API answers again.
        // Nor, on Stable, a test build not marked as a pre-release: let go once downloaded, it was fetched every check.
        guard let version, isVersion(version), !skipping.contains(version), beta || !version.contains("-") else { return nil }
        let page = URL(string: "\(site)/releases/tag/v\(version)")
        // Its files might still be uploading: only announced once the signature is there.
        func ready(_ url: URL) async -> Bool {
            var head = URLRequest(url: url, timeoutInterval: 20)
            head.httpMethod = "HEAD"
            return ((try? await Self.session.data(for: head))?.1 as? HTTPURLResponse)?.statusCode == 200
        }
        // Ufolio's own name first, then the old name older releases use.
        for name in ["UfolioBrowser", "HushBrowser"] {
            let file = "\(site)/releases/download/v\(version)/\(name)-\(version).zip"
            guard let asset = URL(string: file), let signature = URL(string: file + ".sig") else { continue }
            if await ready(signature) {
                return Found(version: version, asset: asset, signature: signature, digest: nil, notes: nil, page: page)
            }
        }
        return Found(version: version, asset: nil, signature: nil, digest: nil, notes: nil, page: page)
    }

    /// An experimental build ("0.53.0-exp.1"), from when there was an Experimental channel:
    /// never offered.
    static func isExperimental(_ version: String) -> Bool { UpdateReleases.isExperimental(version) }

    /// Which builds this copy is offered: stored as the `betaUpdates` switch older versions used,
    /// so a copy keeps its channel across the update.
    enum Channel: String, CaseIterable, Identifiable {
        case stable, beta
        var id: String { rawValue }
        var title: String {
            switch self {
            case .stable: return "Stable"
            case .beta: return "Beta"
            }
        }
        var detail: String {
            switch self {
            case .stable: return "Finished releases only. Recommended for everyday browsing."
            case .beta: return "New versions early. If one won’t start, Ufolio offers to go back."
            }
        }
    }

    static var channel: Channel {
        get {
            // Only a channel you chose: not the built-in default (see savedChoice).
            let chosen = UpdateReleases.savedChoice(Prefs.betaUpdates)
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            return AppVersion.followsBeta(version, chosen: chosen) ? .beta : .stable
        }
        set { UserDefaults.standard.set(newValue == .beta, forKey: Prefs.betaUpdates) }
    }

    private static func isVersion(_ text: String) -> Bool { UpdateReleases.isVersion(text) }

    /// Stops at the first answer, so /releases/latest says where it points instead of going there.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    // MARK: Downloading

    @MainActor
    func download() async {
        guard let latest else { return }
        guard canInstallInPlace else {
            state = .failed("Move Ufolio into your Applications folder so it can update itself.")
            return
        }
        state = .downloading(version: latest.version, progress: 0)
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hush-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            let zip = workDir.appendingPathComponent("update.zip")

            let version = latest.version
            try await FileDownload.fetch(latest.asset, to: zip) { progress in
                // Called at whole-percent steps only (see FileDownload).
                Task { @MainActor in
                    if case .downloading(_, let shown) = Updater.shared.state,
                       Int(progress * 100) != Int(shown * 100) {
                        Updater.shared.state = .downloading(version: version, progress: progress)
                    }
                }
            }
            // GitHub publishes a SHA-256 for every release file; refuse anything that doesn't match.
            // (Hashed off the main thread, so the window never stalls.) Checked before the
            // signature: a download damaged on the way is just tried again later, not passed over
            // as if the release itself were bad.
            if let digest = latest.digest, digest.hasPrefix("sha256:") {
                let actual = try await Task.detached(priority: .utility) {
                    let data = try Data(contentsOf: zip, options: .mappedIfSafe)
                    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                }.value
                guard actual == digest.dropFirst(7).lowercased() else { throw UpdateError("The download was damaged. Try again.") }
            }
            // The signature: made with Hush's private key, or it isn't installed. Ever.
            guard let sigURL = signatureURL else { throw UpdateError("This update isn’t signed.") }
            var sigRequest = URLRequest(url: sigURL)
            sigRequest.timeoutInterval = 20
            let (sigData, sigResponse) = try await Self.session.data(for: sigRequest)
            guard (sigResponse as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError("This update’s signature couldn’t be downloaded.") }
            // Downloaded but not a signature at all: as bad as a wrong one.
            guard sigData.count < 1024,
                  let sigText = String(data: sigData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let signature = Data(base64Encoded: sigText) else {
                throw refuse(version, "This update’s signature couldn’t be read.")
            }
            let genuine = try await Task.detached(priority: .utility) {
                let data = try Data(contentsOf: zip, options: .mappedIfSafe)
                return Signing.isSigned(data, signature: signature)
            }.value
            guard genuine else {
                throw refuse(version, "This update isn’t signed by Ufolio, so it wasn’t installed.")
            }

            let unpacked = workDir.appendingPathComponent("unpacked", isDirectory: true)
            try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
            guard let appName = try FileManager.default.contentsOfDirectory(atPath: unpacked.path)
                    .first(where: { $0.hasSuffix(".app") }) else { throw UpdateError("The download didn’t contain Ufolio.") }
            let newApp = unpacked.appendingPathComponent(appName)

            let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
            guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
                throw refuse(version, "The download isn’t Ufolio Browser.")
            }
            guard info?["CFBundleShortVersionString"] as? String == latest.version else {
                throw refuse(version, "The download is the wrong version.")
            }
            // Never install a version this Mac can't open.
            if let minimum = info?["LSMinimumSystemVersion"] as? String {
                let parts = minimum.split(separator: ".").compactMap { Int($0) }
                let needed = OperatingSystemVersion(majorVersion: parts.first ?? 0,
                                                    minorVersion: parts.count > 1 ? parts[1] : 0,
                                                    patchVersion: parts.count > 2 ? parts[2] : 0)
                guard ProcessInfo.processInfo.isOperatingSystemAtLeast(needed) else {
                    // Passed over for a day: it was downloaded again at every check.
                    throw refuse(version, "Ufolio \(latest.version) needs macOS \(minimum) or later. Update macOS in System Settings › General › Software Update to get it.")
                }
            }
            // A signed release whose app fails this check fails it every time: passed over for a day, as the other checks
            // do, or the whole download was fetched again at every check.
            do { try await Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path]) } catch {
                throw refuse(version, error.localizedDescription)
            }
            // The copy just checked, by its code hashes: only it is installed. It waits in the temporary folder, maybe for
            // days, where any app on this Mac can change it, and the installer's own check passed any app that was signed
            // at all (anyone can sign one), so another app put in its place was installed as Ufolio.
            guard let requirement = await Task.detached(priority: .utility, operation: { Self.designatedRequirement(newApp) }).value else {
                throw refuse(version, "The downloaded app couldn’t be verified, so it wasn’t installed.")
            }
            try? FileManager.default.removeItem(at: zip)
            forgetRefusal(of: version)

            // Switched to Stable while a beta downloaded: let go, not installed.
            if latest.version.contains("-"), Self.channel == .stable {
                Self.discard(workDir)
                if let pending, FileManager.default.fileExists(atPath: pending.newApp.path) { restore(pending) } else { state = .idle }
                return
            }
            // A newer one replaces the one that was waiting.
            if let older = pending { Self.discard(older.workDir) }
            pending = (latest.version, newApp, workDir, releaseNotes, releasePage, requirement)
            state = .ready(version: latest.version)
        } catch {
            Self.discard(workDir)
            // A newer version that didn't download leaves the one already waiting ready to install: it showed as
            // "failed", with no Install button, though a good update was there.
            if let pending, FileManager.default.fileExists(atPath: pending.newApp.path) {
                NSLog("Ufolio: update \(latest.version) couldn't be downloaded (\(error.localizedDescription)); \(pending.version) is still ready")
                restore(pending)
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Installing

    /// The waiting update shown again, with its own notes and page.
    private func restore(_ waiting: (version: String, newApp: URL, workDir: URL, notes: String?, page: URL?, requirement: String)) {
        releaseNotes = waiting.notes
        releasePage = waiting.page
        state = .ready(version: waiting.version)
    }

    /// The version the installer couldn't put in place, while this copy is still older than it. Ufolio reopened on the
    /// old version with nothing said, and an important update restarted it again and again.
    private static let installFailedKey = "updates.installFailed"
    var installFailed: String? {
        UserDefaults.standard.string(forKey: Self.installFailedKey).flatMap { AppVersion.isNewer($0, than: currentVersion) ? $0 : nil }
    }
    var installProblem: String? {
        installFailed.map { "Version \($0) couldn’t be put in place, so you’re still on \(currentVersion). Try again, or download it from Ufolio’s website." }
    }

    /// Whether an update is downloaded and waiting to install.
    var hasPendingUpdate: Bool { pending != nil }

    /// Installs the downloaded version and reopens Hush.
    func restartToUpdate() {
        guard pending != nil else { return }
        // Its files were cleared from the temporary folder while it waited: fetch it again.
        if dropVanishedUpdate() {
            Task { @MainActor in await Updater.shared.check(userInitiated: true) }
            return
        }
        // The installer starts only once Ufolio is really quitting (installOnQuit): started
        // here, a cancelled quit left it waiting to swap and reopen on some later quit.
        relaunchOnQuit = true
        UserDefaults.standard.set(true, forKey: Self.restoreOnceKey)
        NSApp.terminate(nil)
        // Quitting can finish a few seconds later (clearing data on quit); still open well after
        // that, it was cancelled: a later quit installs without reopening, as usual.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            Updater.shared.relaunchOnQuit = false
            UserDefaults.standard.removeObject(forKey: Updater.restoreOnceKey)
        }
    }
    /// Set as Ufolio restarts to update: the next launch puts your windows back.
    static let restoreOnceKey = "updates.restoreOnce"
    private var relaunchOnQuit = false
    private var isChecking = false
    private var checkAgain = false

    /// The update channel changed: a look already under way (whose answer was for the old channel) is
    /// followed by another. It used to be dropped, so the new channel wasn't looked at for up to 6 hours.
    @MainActor func channelChanged() {
        if isChecking { checkAgain = true; return }
        Task { @MainActor in await check(userInitiated: false) }
    }

    private func installOnQuit() {
        guard pending != nil, !dropVanishedUpdate() else { return }
        launchSwap(relaunch: relaunchOnQuit)
    }

    /// Restart to Update is quitting Ufolio (so nothing should hold the quit up).
    var isRestartingToUpdate: Bool { relaunchOnQuit }

    /// macOS clears old files from the temporary folder, a downloaded update included. If that
    /// happened, forgets it and goes back to idle so it's downloaded again. True if it was gone.
    private func dropVanishedUpdate() -> Bool {
        // Its executable, not only its folder: macOS clears files unused for days from the temporary folder and can
        // leave the folders, so a gutted copy looked ready, failed the installer's check and reopened the old version.
        guard let pending, !Self.intact(pending.newApp) else { return false }
        NSLog("Ufolio: the downloaded update \(pending.version) was cleared from the temporary folder; it will be downloaded again")
        self.pending = nil
        Self.discard(pending.workDir)
        state = .idle
        return true
    }

    private var currentBundle: URL { Bundle.main.bundleURL }

    private static func intact(_ app: URL) -> Bool {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let exe = info["CFBundleExecutable"] as? String else { return false }
        return FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/\(exe)").path)
    }

    /// GitHub, or a local test server (HUSH_UPDATE_API, accepted only on this Mac).
    private static var apiBase: String {
        if let test = TestHooks.value("HUSH_UPDATE_API"),
           let host = URL(string: test)?.host, host == "127.0.0.1" || host == "localhost" {
            return test
        }
        return "https://api.github.com"
    }

    /// Release files must come from GitHub over HTTPS (or the local test server).
    private static func isTrustedDownload(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        if apiBase != "https://api.github.com" { return host == "127.0.0.1" || host == "localhost" }
        return url.scheme == "https" && (host == "github.com" || host.hasSuffix(".githubusercontent.com"))
    }

    var canInstallInPlace: Bool {
        let bundle = currentBundle
        guard bundle.pathExtension == "app", !bundle.path.hasPrefix("/Volumes/") else { return false }
        let target = UpdatePolicy.installTarget(running: bundle, kept: Rollback.previousApp)
        return FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path)
    }

    /// A tiny script waits for Hush to quit, swaps the app (keeping a backup until the
    /// new one is in place) and optionally reopens it.
    private func launchSwap(relaunch: Bool) {
        guard let pending else { return }
        // A test copy (another bundle ID) is never swapped for a real release, only for a local
        // test server's build.
        guard Bundle.main.bundleIdentifier == "com.danxharvard.hushbrowser" || Self.apiBase != "https://api.github.com" else {
            self.pending = nil
            return
        }
        self.pending = nil
        UserDefaults.standard.removeObject(forKey: Self.installFailedKey)   // the installer sets it again if this one fails
        // The installer's log only ever grew: keep its last couple of hundred lines.
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Ufolio Browser Update.log")
        if let size = (try? log.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 200_000,
           let text = try? String(contentsOf: log, encoding: .utf8) {
            try? text.split(separator: "\n", omittingEmptySubsequences: false).suffix(200).joined(separator: "\n")
                .write(to: log, atomically: true, encoding: .utf8)
        }
        // Running the kept previous version (see Rollback): the update goes to Applications, not over it. Swapped
        // in place, the new version was put where the old one is kept, then replaced by it again: Install only
        // reopened the old version.
        let target = UpdatePolicy.installTarget(running: currentBundle, kept: Rollback.previousApp).path
        let backup = target + ".old-\(Int(Date().timeIntervalSince1970))"
        let source = """
        #!/bin/bash
        PID="$1"; NEW="$2"; TARGET="$3"; BACKUP="$4"; RELAUNCH="$5"; WORK="$6"
        PREVDIR="$7"; BUNDLEID="$8"; NEWVERSION="$9"; OLDVERSION="${10}"; RUNNING="${11}"; REQUIREMENT="${12}"
        PREV="$PREVDIR/Ufolio Browser.app"
        # Not installing after all: Restart to Update still reopens the version you had (it quit and never came back).
        reopen() { [ "$RELAUNCH" = "1" ] || return 0; if [ -e "$TARGET" ]; then open "$TARGET"; else open "$RUNNING"; fi; }
        # Noted for Ufolio to say, and not to restart by itself for this version again.
        failed() { defaults write "$BUNDLEID" updates.installFailed -string "$NEWVERSION"; rm -rf "$WORK"; reopen; }
        exec >> "$HOME/Library/Logs/Ufolio Browser Update.log" 2>&1
        running() {
          ps -axo comm= | { while IFS= read -r EXE; do
            case "$EXE" in "$TARGET/Contents/MacOS/"*) exit 0 ;; esac
          done; exit 1; }
        }
        echo "$(date): installing $NEW over $TARGET"
        for i in $(seq 1 300); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
        # Never swap the app while it's still running (quitting was cancelled): try another time.
        if kill -0 "$PID" 2>/dev/null; then echo "Ufolio is still open; not installing now"; rm -rf "$WORK"; exit 0; fi
        # A damaged copy (unpacked short, or changed since) is never put in place of a working one: only the very copy
        # Ufolio checked meets the requirement.
        if ! codesign --verify --deep --strict -R="$REQUIREMENT" "$NEW" 2>/dev/null; then echo "the new copy failed its signature check; not installing"; failed; exit 0; fi
        # Opened again while that check ran: the app it was about to move is in use (it was moved from under it).
        if running; then echo "Ufolio was opened again; not installing now"; rm -rf "$WORK"; exit 0; fi
        if [ ! -e "$TARGET" ]; then
          # Installing fresh (from the kept previous version, into Applications): nothing to replace.
          mv "$NEW" "$TARGET" || { echo "couldn't put $NEW at $TARGET"; rm -rf "$TARGET"; failed; exit 0; }
        elif mv "$TARGET" "$BACKUP" && mv "$NEW" "$TARGET"; then
          # The version it replaces is kept, so you can go back if the new one won't start.
          mkdir -p "$PREVDIR" && rm -rf "$PREV" && mv "$BACKUP" "$PREV" || rm -rf "$BACKUP"
        else
          # Whatever part of the new one got there goes first (a copy onto another disk that ran out of room): the old
          # version was only put back if nothing was there, which left a broken Ufolio in its place.
          if [ -d "$BACKUP" ]; then rm -rf "$TARGET"; mv "$BACKUP" "$TARGET"; fi
          echo "couldn't put $NEW in place of $TARGET"; failed; exit 0
        fi
        xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null
        rm -rf "$WORK"
        [ "$RELAUNCH" = "1" ] || exit 0
        # Reopened straight away: watch that the new version actually starts.
        started() {
          sleep 3
          # Compared as plain text: pgrep -f read the path as a pattern, so ( ) + [ in it broke this.
          for i in $(seq 1 17); do running || { quit && return 0; return 1; }; sleep 1; done
          return 0
        }
        # You quit it yourself in those seconds: Ufolio sets its count of failed starts to none as it quits properly. It
        # was opened again, and quit again, you were asked to go back. (Set to one first: closed before it counted
        # anything, the version before it had left none.)
        quit() { sleep 1; [ "$(defaults read "$BUNDLEID" launch.failures 2>/dev/null)" = "0" ]; }
        defaults write "$BUNDLEID" launch.failures -int 1
        open "$TARGET"
        started && exit 0
        echo "Ufolio $NEWVERSION closed as it opened; trying once more"
        open "$TARGET"
        started && exit 0
        [ -d "$PREV" ] || exit 0
        echo "Ufolio $NEWVERSION closed again"
        ANSWER=$(osascript -e 'display dialog "Ufolio '"$NEWVERSION"' closed by itself twice as it opened. Go back to Ufolio '"$OLDVERSION"', which worked? Ufolio will skip '"$NEWVERSION"' until a newer version comes out." with title "Ufolio Browser" buttons {"Try Again", "Go Back"} default button "Go Back" with icon caution' -e 'button returned of result' 2>/dev/null)
        if [ "$ANSWER" = "Go Back" ] && ! codesign --verify --deep --strict "$PREV" 2>/dev/null; then
          echo "the previous version failed its signature check; not going back"
        elif [ "$ANSWER" = "Go Back" ]; then
          BROKEN="$TARGET.broken-$(date +%s)"
          if mv "$TARGET" "$BROKEN" && mv "$PREV" "$TARGET"; then rm -rf "$BROKEN"; elif [ -d "$BROKEN" ]; then rm -rf "$TARGET"; mv "$BROKEN" "$TARGET"; fi
          xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null
          defaults write "$BUNDLEID" updates.skipVersion "$NEWVERSION"
          defaults write "$BUNDLEID" launch.failures -int 0
          echo "went back to $OLDVERSION"
        elif [ "$ANSWER" = "Try Again" ]; then
          # Its two failed starts no longer count: Ufolio asked to go back again the moment it opened.
          defaults write "$BUNDLEID" launch.failures -int 0
        fi
        open "$TARGET"
        """
        do {
            // Handed to bash as it is, not written to a file first: with the disk full, the script couldn't be written,
            // and Restart to Update quit Ufolio and never reopened it.
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", source, "install.sh", String(ProcessInfo.processInfo.processIdentifier),
                                 pending.newApp.path, target, backup, relaunch ? "1" : "0", pending.workDir.path,
                                 Rollback.folder.path, Bundle.main.bundleIdentifier ?? "com.danxharvard.hushbrowser",
                                 pending.version, currentVersion, currentBundle.path, pending.requirement]
            try process.run()
        } catch {
            NSLog("Ufolio: couldn't start the update: \(error)")
        }
    }

    // MARK: Helpers

    /// Deletes a download's folder in the background: a whole unpacked copy of Ufolio took long enough
    /// to delete that the window stalled.
    private static func discard(_ folder: URL) {
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    /// The code requirement only this copy of the app meets: for Ufolio's own (ad-hoc) signature, its code hashes, one
    /// for each kind of processor. Nil if it can't be read.
    private static func designatedRequirement(_ app: URL) -> String? {
        var code: SecStaticCode?, requirement: SecRequirement?, text: CFString?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }

    /// Runs a system tool without blocking the main thread.
    private static func run(_ tool: String, _ args: [String]) async throws {
        guard try await ProcessRunner.run(tool, args).succeeded else {
            throw UpdateError("The downloaded app couldn’t be verified, so it wasn’t installed.")
        }
    }
}

/// Downloads a file straight to disk, reporting progress as it goes.
private final class FileDownload: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let onProgress: (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    /// The last whole percent reported.
    private var step = -1

    private init(destination: URL, onProgress: @escaping (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    static func fetch(_ url: URL, to destination: URL, progress: @escaping (Double) -> Void) async throws {
        let delegate = FileDownload(destination: destination, onProgress: progress)
        // A download that drips in a byte at a time gives up after an hour: with no limit it went on for days, and every
        // check meanwhile ("already downloading") and the install waited on it.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            delegate.continuation = continuation
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        // Whole-percent steps only, decided here: every network tick went to the main thread to
        // be dropped there, thousands of times a download.
        // Size not known (-1) or zero: no percentage. Divided anyway, it gave NaN or infinity, and Int() of that crashed.
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = max(0, min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        guard Int(progress * 100) != step else { return }
        step = Int(progress * 100)
        onProgress(progress)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
            failure = UpdateError("The download failed.")
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            failure = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error ?? failure {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
