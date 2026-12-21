import Foundation
import WebKit

/// Force Field's rules pack: changes pushed from GitHub that reach every copy of Ufolio within a few
/// hours, without a new version of the app.
///
/// `rules/forcefield.json` (signed like updates; Ufolio refuses an unsigned or older copy) holds:
/// - `switches`: parts of Force Field that can be turned off remotely if one misbehaves
///   (`youtubeShield`, `youtubeAds`, `videoCodecs`, `youtubeNotice`). A missing switch means on.
/// - `blockDomains`: extra ad and tracker domains, blocked when loaded by another site.
/// - `hideSelectors`: extra page elements hidden on every site.
/// - `siteHide`: elements hidden on particular sites (`{"example.com": "selector, selector"}`).
///
/// Everything is read from the `rules-live` branch, which GitHub only updates after the YouTube
/// test run passes (see .github/workflows/rules.yml), so a change that stops videos playing can't
/// reach anyone. The YouTube scripts come from there too.
final class RemoteRules {
    static let shared = RemoteRules()

    /// Where published rules live: the branch the YouTube test run publishes to.
    static func url(_ file: String) -> URL {
        URL(string: "https://raw.githubusercontent.com/\(Signing.repo)/rules-live/rules/\(file)")!
    }

    struct Pack: Codable {
        var version: Int
        var switches: [String: Bool]?
        var blockDomains: [String]?
        var hideSelectors: [String]?
        var siteHide: [String: String]?
    }

    private(set) var pack = Pack(version: 0)
    /// The compiled rule list for the pack's domains and hiding rules (nil when it has none).
    private(set) var ruleListID: String?
    private let signingPrefix = Data("ufolio-forcefield\n".utf8)
    private var savedFile: URL { AppPaths.support.appendingPathComponent("forcefield.json") }
    private var savedSignature: URL { AppPaths.support.appendingPathComponent("forcefield.json.sig") }
    private var checking = false
    private var retryPending = false
    /// Why the last check didn't get through (nil when it did), for the Update Center: a check that couldn't reach
    /// GitHub was shown as "Checked just now".
    private(set) var lastProblem: String?

    /// A check that didn't get through is tried once more soon, rather than 4 hours later.
    private func retry(after seconds: TimeInterval) {
        guard !retryPending else { return }
        retryPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.retryPending = false
            self?.checkForUpdate()
        }
    }

    /// The newest pack this Mac has ever taken: one older is refused, even once the saved copy has gone (set aside
    /// after it wouldn't compile, or the folder cleared). Without it an old, validly signed pack (a stale cache, a
    /// reverted branch) could come back, with its switches.
    private static let floorKey = "forceFieldRulesNewestVersion"
    private static var floor: Int { UserDefaults.standard.integer(forKey: floorKey) }

    private init() {
        var best = Self.builtIn()
        // A downloaded copy is checked again every launch: a file changed on disk isn't trusted.
        if let data = try? Data(contentsOf: savedFile),
           let sig = try? String(contentsOf: savedSignature, encoding: .utf8),
           isSigned(data, signature: sig),
           let saved = try? JSONDecoder().decode(Pack.self, from: data),
           // Never below the newest taken (see floor): an older signed copy put in its place came back at launch.
           saved.version > (best?.version ?? 0), saved.version >= Self.floor {
            best = saved
            // Recorded now too: a pack taken before the floor existed left it at 0, so an older signed copy could still replace it.
            if saved.version > Self.floor { UserDefaults.standard.set(saved.version, forKey: Self.floorKey) }
        }
        if let best { pack = best }
    }

    /// The pack built into Ufolio.
    private static func builtIn() -> Pack? {
        Bundle.main.url(forResource: "forcefield", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Pack.self, from: $0) }
    }

    /// Whether a part of Force Field is switched on (everything is, unless the pack says otherwise).
    func isOn(_ name: String) -> Bool { pack.switches?[name] ?? true }

    /// The pack's own rules, as a WebKit rule list (third-party blocking and element hiding).
    var ruleJSON: String? { Self.ruleJSON(for: pack) }

    static func ruleJSON(for pack: Pack) -> String? {
        var rules: [[String: Any]] = []
        for domain in pack.blockDomains ?? [] where isDomain(domain) {
            rules.append(BuiltInRules.blockThirdParty(domain))
        }
        let selectors = (pack.hideSelectors ?? []).filter { !$0.isEmpty }
        if !selectors.isEmpty {
            rules.append(["trigger": ["url-filter": ".*"], "action": ["type": "css-display-none", "selector": selectors.joined(separator: ", ")]])
        }
        for (site, selector) in pack.siteHide ?? [:] where isDomain(site) && !selector.isEmpty {
            rules.append(["trigger": ["url-filter": ".*", "if-domain": ["*" + site.lowercased()]] as [String: Any],
                          "action": ["type": "css-display-none", "selector": selector]])
        }
        guard !rules.isEmpty, let data = try? JSONSerialization.data(withJSONObject: rules) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func isDomain(_ text: String) -> Bool {
        text.count < 254 && text.range(of: #"\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+\z"#,
                                       options: [.regularExpression, .caseInsensitive]) != nil
    }

    func isSigned(_ data: Data, signature: String) -> Bool {
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return Signing.isSigned(signingPrefix + data, signature: sig)
    }

    /// Applies the pack: its rule list is compiled (named by version, so a new pack compiles afresh)
    /// and every tab is set up again, so switches take effect on each tab's next page.
    /// At launch (`changed: false`) tabs are only set up again if the pack has rules to add: an
    /// empty pack used to rebuild every restored tab's rules and scripts for nothing.
    func apply(changed: Bool = true) {
        // In turn with any other install: the launch pack's compile could finish after a newer pack's, and
        // WebKit's store then kept the older one (the newer was removed as "old") with its switches in use.
        serially { [weak self] finished in
            guard let self else { return finished() }
            guard let json = self.ruleJSON else {
                let had = self.ruleListID != nil
                self.ruleListID = nil
                ContentBlocker.shared.removeRemoteRules()   // an earlier pack's, from this run or one before
                if changed || had { ContentBlocker.shared.refresh() }
                return finished()
            }
            let version = self.pack.version
            let id = "ufolio-remote-\(version)"
            ContentBlocker.shared.installRemoteRules(json: json, identifier: id) { [weak self] ok in
                defer { finished() }
                guard let self else { return }
                // A late answer (after serially gave up on it) for a pack since replaced: it set aside the newer saved
                // pack's files and went back to the built-in one.
                guard self.pack.version == version else { return }
                if ok { self.ruleListID = id; return }
                // The saved pack won't compile here (a newer WebKit can refuse a rule an older one took): it's set aside,
                // so the next launch starts from the pack built into Ufolio instead of failing the same way every time.
                NSLog("Ufolio: the saved Force Field rules pack didn't compile, so it was set aside")
                // Said in Force Field's settings too, not only in the log.
                ContentBlocker.shared.status = "Force Field’s latest rules couldn’t be set up. The ones built into Ufolio are used until the next update."
                ContentBlocker.shared.statusIsError = true
                try? FileManager.default.removeItem(at: self.savedFile)
                try? FileManager.default.removeItem(at: self.savedSignature)
                // The built-in pack from now, as the message says: the set-aside pack's switches and rules stayed in
                // use until Ufolio quit.
                if let built = Self.builtIn(), built.version < self.pack.version {
                    self.pack = built
                    self.apply()   // queued: runs once this install has finished
                }
            }
        }
    }

    /// Rule installs run one at a time, in the order asked for, each reading the pack when its turn comes.
    /// `finished` counts once only, and WebKit not answering within 5 minutes counts as finished (`gaveUp` runs first):
    /// one lost answer held every later install, and every rules pack check, until Ufolio quit.
    private var installing = false
    private var queuedInstalls: [() -> Void] = []
    private func serially(gaveUp: (() -> Void)? = nil, _ work: @escaping (_ finished: @escaping () -> Void) -> Void) {
        let run: () -> Void = { [weak self] in
            guard let self else { return }
            self.installing = true
            var over = false
            let finished: () -> Void = { [weak self] in
                guard !over else { return }
                over = true
                guard let self else { return }
                self.installing = false
                if !self.queuedInstalls.isEmpty { self.queuedInstalls.removeFirst()() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
                guard !over else { return }
                NSLog("Ufolio: WebKit didn't answer a Force Field rules install, so the next one goes ahead")
                gaveUp?()
                finished()
            }
            work(finished)
        }
        if installing { queuedInstalls.append(run) } else { run() }
    }

    // MARK: Updating

    /// The pack as saved, in force from launch. (The Update Center checks for newer ones: see UpdateCenter.)
    func startUpdates() {
        apply(changed: false)
    }

    /// `done`: whether a newer pack was found and taken.
    func checkForUpdate(done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard !checking else { return DispatchQueue.main.async { MainActor.assumeIsolated { done(false) } } }
        checking = true
        Task { @MainActor in
            // Handed on to the pack's compile below: it said "changed" (and let another check start) before WebKit had
            // compiled it, even when it then refused it.
            var handedOn = false
            defer { if !handedOn { checking = false; done(false) } }
            func fetch(_ file: String) async -> Data? {
                var request = URLRequest(url: Self.url(file), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200, data.count < 500_000 else { return nil }
                return data
            }
            lastProblem = nil
            guard let data = await fetch("forcefield.json") else { lastProblem = "no answer from GitHub"; return retry(after: 15 * 60) }
            guard let next = try? JSONDecoder().decode(Pack.self, from: data),
                  next.version > pack.version, next.version >= Self.floor else { return }   // nothing newer (an older copy is never taken back)
            guard let sigData = await fetch("forcefield.json.sig"),
                  let signature = String(data: sigData, encoding: .utf8) else { lastProblem = "no answer from GitHub"; return retry(after: 15 * 60) }
            guard isSigned(data, signature: signature) else {
                // GitHub caches each file on its own for a few minutes: just after a publish the new pack can come
                // with the old signature. Tried again once the cache has caught up.
                NSLog("Ufolio: a Force Field rules update didn't match its signature; trying again shortly")
                // Said too: the Update Center showed "Checked" while the newer pack was turned away.
                lastProblem = "the new rules didn’t match their signature yet, so they’ll be tried again shortly"
                return retry(after: 10 * 60)
            }
            // Taken (and saved) only once its rules have compiled: a pack WebKit refuses leaves the working one in
            // place, rather than replacing it with nothing on this launch and every one after.
            let take = { [self] in
                try? data.write(to: savedFile, options: .atomic)
                try? sigData.write(to: savedSignature, options: .atomic)
                pack = next
                UserDefaults.standard.set(max(next.version, Self.floor), forKey: Self.floorKey)
            }
            handedOn = true
            // Answered once: by WebKit, or by serially giving up on it (a late answer then mustn't resume the Update
            // Center's wait a second time).
            var answered = false
            let answer: (Bool) -> Void = { [weak self] ok in
                guard !answered else { return }
                answered = true
                self?.checking = false
                MainActor.assumeIsolated { done(ok) }
            }
            // In turn with the launch pack's install (see apply): one finishing last won over this one.
            // Said in the Update Center too: a give-up showed as "Checked".
            serially(gaveUp: { [weak self] in self?.lastProblem = "the new rules took too long to set up, so they’ll be tried again"; answer(false) }) { [weak self] finished in
                guard let self else { answer(false); return finished() }
                guard let json = Self.ruleJSON(for: next) else {
                    take()
                    answer(true)
                    finished()
                    return self.apply()
                }
                let id = "ufolio-remote-\(next.version)"
                ContentBlocker.shared.installRemoteRules(json: json, identifier: id) { [weak self] ok in
                    defer { answer(ok); finished() }
                    guard let self else { return }
                    guard ok else {
                        self.lastProblem = "the new rules didn’t compile, so the current ones were kept"
                        return NSLog("Ufolio: a Force Field rules update didn't compile, so the current rules were kept")
                    }
                    // A late answer (after a give-up) while a newer pack was taken meanwhile: it put the older one back.
                    guard next.version > self.pack.version else { return }
                    take()
                    self.ruleListID = id
                }
            }
        }
    }
}
