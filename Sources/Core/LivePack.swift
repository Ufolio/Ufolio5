import Foundation

/// PushQuick: wording, on/off switches, per-site fixes, lists and tuning numbers that change
/// without a new version of Ufolio.
///
/// `live/live.json` on main is checked, signed with Ufolio's update key and published to the
/// `live-pack` branch by .github/workflows/live.yml. Ufolio fetches it a couple of minutes after
/// launch and every 4 hours: one plain download, no identifiers. An unsigned, altered or older
/// pack is ignored; with no pack at all everything built in is used, so nothing depends on being
/// online. Every key Ufolio reads is listed in live/README.md (a test keeps the two in step).
final class LivePack: @unchecked Sendable {
    static let shared = LivePack()

    struct Pack: Codable, Equatable {
        var version: Int
        var text: [String: String]?
        var switches: [String: Bool]?
        var sites: [String: SiteFix]?
        var lists: Lists?
        var tuning: [String: Double]?
        // (Ufolio2's announcements and targeted switches are left in the file and ignored.)
    }

    struct SiteFix: Codable, Equatable {
        /// Features turned off on this site (and its subdomains).
        var off: [String]?
    }

    struct Lists: Codable, Equatable {
        /// Extra tracking tags removed from links everywhere.
        var trackingTags: [String]?
        /// Search suggestion addresses by engine (`google`, `duckduckgo`…), with `{query}`.
        var suggestions: [String: String]?
    }

    /// The features a switch or a site fix can turn off.
    static let features: Set<String> = [
        "headStart", "autoPiP", "suggestions", "lookalike", "cleanLinks", "extensions", "sync", "forceField",
        "adWall", "appBanners", "feedAds",
    ]

    private let lock = NSLock()
    private var current = Pack(version: 0)
    var pack: Pack { lock.withLock { current } }
    static let signingPrefix = Data("ufolio-live\n".utf8)
    private static let floorKey = "livePackNewestVersion"
    private var checking = false
    /// A check that didn't get through (offline, GitHub slow, or a pack and signature from two different publishes)
    /// is tried once more soon, rather than 4 hours later: a kill switch can't wait that long.
    private var retryPending = false
    private var problem: String?
    /// Why the last check didn't get through, else nil: the Update Center shows it rather than "Checked".
    var lastProblem: String? { lock.withLock { problem } }
    private let folder: URL?

    private var savedFile: URL? { folder?.appendingPathComponent("live.json") }
    private var savedSignature: URL? { folder?.appendingPathComponent("live.json.sig") }

    static func url(_ file: String) -> URL {
        URL(string: "https://raw.githubusercontent.com/\(Signing.repo)/live-pack/\(file)")!
    }

    /// `folder` nil: nothing saved or read (tests).
    init(folder: URL? = AppPaths.support) {
        self.folder = folder
        // The saved copy is checked again every launch: a file changed on disk isn't trusted.
        if let savedFile, let savedSignature, let data = try? Data(contentsOf: savedFile),
           let sig = try? String(contentsOf: savedSignature, encoding: .utf8) {
            _ = accept(data, signature: sig)
        }
    }

    /// Takes a pack if it's signed by Ufolio, reads properly and is newer than the one in use.
    @discardableResult
    func accept(_ data: Data, signature: String) -> Bool {
        guard data.count < 200_000, Self.isSigned(data, signature: signature),
              let next = try? JSONDecoder().decode(Pack.self, from: data) else { return false }
        return lock.withLock {
            guard next.version > current.version else { return false }   // an older pack is never taken back
            // Nor one older than the newest this Mac has ever taken, if the saved copy has gone missing since.
            if folder != nil {
                guard next.version >= UserDefaults.standard.integer(forKey: Self.floorKey) else { return false }
                UserDefaults.standard.set(next.version, forKey: Self.floorKey)
            }
            current = next
            return true
        }
    }

    static func isSigned(_ data: Data, signature: String) -> Bool {
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return Signing.isSigned(signingPrefix + data, signature: sig)
    }

    // MARK: Reading

    /// The pack's wording for `key`, with `{name}`s filled in from `values`, else `fallback`.
    /// Wording that leaves out a name, or uses one Ufolio doesn't fill in, isn't used: a typo can
    /// never show "{site}" to anyone or drop the site's name.
    func text(_ key: String, _ fallback: String, _ values: [String: String] = [:]) -> String {
        guard let template = pack.text?[key], !template.trimmingCharacters(in: .whitespaces).isEmpty,
              template.count < 600, Set(Self.placeholders(in: template)) == Set(values.keys) else { return fallback }
        // Filled in one pass over the wording: name by name, a value that itself held "{site}" (an extension's name, a
        // page's) had it filled in too, and which got filled depended on the dictionary's order.
        var result = "", last = template.startIndex
        for match in Self.placeholder.matches(in: template, range: NSRange(template.startIndex..., in: template)) {
            guard let whole = Range(match.range, in: template), let name = Range(match.range(at: 1), in: template),
                  let value = values[String(template[name])] else { continue }
            result += String(template[last..<whole.lowerBound])
            result += value
            last = whole.upperBound
        }
        return result + String(template[last...])
    }

    /// Whether a feature is on: everywhere unless switched off, and on `host` unless a site fix
    /// turns it off there.
    func isOn(_ feature: String, host: String? = nil) -> Bool {
        let pack = self.pack
        guard pack.switches?[feature] ?? true else { return false }
        guard let host = host?.lowercased(), !host.isEmpty, let sites = pack.sites else { return true }
        var bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        while bare.hasSuffix(".") { bare.removeLast() }   // "example.com." is example.com: its site fixes apply
        for (site, fix) in sites where bare == site || bare.hasSuffix("." + site) {
            if fix.off?.contains(feature) == true { return false }
        }
        return true
    }

    /// A tuning number, kept within `range` (a mistyped number can't make Ufolio misbehave).
    func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
        guard let value = pack.tuning?[key], value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    var trackingTags: Set<String> {
        Set((pack.lists?.trackingTags ?? []).map { $0.lowercased() }.filter { !$0.isEmpty && $0.count < 60 })
    }

    /// A suggestion address for `engine` with the query filled in (https only), else nil.
    func suggestionURL(engine: String, query: String) -> URL? {
        guard let template = pack.lists?.suggestions?[engine], template.hasPrefix("https://"), template.contains("{query}"),
              let q = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: template.replacingOccurrences(of: "{query}", with: q))
    }

    private static let placeholder = try! NSRegularExpression(pattern: #"\{([A-Za-z]+)\}"#)   // made once

    static func placeholders(in text: String) -> [String] {
        placeholder.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    // MARK: Updating

    /// Called by the Update Center (see UpdateCenter). `done`: whether a newer pack was taken.
    func checkForUpdate(done: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }) {
        let start: Bool = lock.withLock {
            if checking { return false }
            checking = true
            return true
        }
        guard start else { return DispatchQueue.main.async { MainActor.assumeIsolated { done(false) } } }
        Task {
            var changed = false
            defer {
                lock.withLock { checking = false }
                let took = changed
                Task { @MainActor in done(took) }
            }
            lock.withLock { problem = nil }
            guard let data = await Self.fetch("live.json") else {
                lock.withLock { problem = "no answer from GitHub" }
                return retry(after: 15 * 60)
            }
            // Nor one under the newest this Mac has taken (its saved copy gone): accept turns it away, and every check
            // went on fetching its signature and retrying every 10 minutes for good.
            let floor = folder == nil ? 0 : UserDefaults.standard.integer(forKey: Self.floorKey)
            guard let next = try? JSONDecoder().decode(Pack.self, from: data), next.version > pack.version, next.version >= floor else { return }
            guard let sigData = await Self.fetch("live.json.sig"),
                  let signature = String(data: sigData, encoding: .utf8) else {
                lock.withLock { problem = "no answer from GitHub" }
                return retry(after: 15 * 60)
            }
            guard accept(data, signature: signature) else {
                // GitHub caches each file on its own for a few minutes: just after a publish the new pack can come
                // with the old signature. Tried again once the cache has caught up.
                NSLog("Ufolio: a PushQuick pack didn't match its signature; trying again shortly")
                lock.withLock { problem = "the newest pack’s signature didn’t match yet" }   // not shown as "Checked"
                return retry(after: 10 * 60)
            }
            changed = true
            if let savedFile, let savedSignature {
                try? data.write(to: savedFile, options: .atomic)
                try? sigData.write(to: savedSignature, options: .atomic)
            }
            await MainActor.run { NotificationCenter.default.post(name: LivePack.changed, object: nil) }
        }
    }

    /// One more check after `seconds`, at most one waiting at a time; the 4 hourly checks carry on as before.
    private func retry(after seconds: TimeInterval) {
        let start: Bool = lock.withLock {
            if retryPending { return false }
            retryPending = true
            return true
        }
        guard start else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.retryPending = false }
            self.checkForUpdate()
        }
    }

    /// Posted on the main thread when a newer pack has been taken.
    static let changed = Notification.Name("ufolioLivePackChanged")

    private static func fetch(_ file: String) async -> Data? {
        var request = URLRequest(url: url(file), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
        // A small file: read whole (byte by byte it was slow), and refused past 200 KB.
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 200_000 else { return nil }
        return data
    }
}

/// Short forms: `Live.text("key", "Built-in wording")`, `Live.isOn("feature")`.
enum Live {
    static func text(_ key: String, _ fallback: String, _ values: [String: String] = [:]) -> String {
        LivePack.shared.text(key, fallback, values)
    }
    static func isOn(_ feature: String, host: String? = nil) -> Bool { LivePack.shared.isOn(feature, host: host) }
    static func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
        LivePack.shared.number(key, fallback, range)
    }
}
