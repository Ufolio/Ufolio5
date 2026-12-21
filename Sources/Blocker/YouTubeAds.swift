import Foundation
import WebKit
import CryptoKit

/// Blocks YouTube's video ads. They come from YouTube's own servers, so blocking ad servers
/// can't catch them: a small script on youtube.com mutes and skips an ad the moment it starts,
/// and hides ad boxes and sponsored results. It runs in Ufolio's own script world: YouTube's
/// page can't see it or change it.
///
/// YouTube changes how ads arrive every few weeks, so the script updates itself without waiting
/// for an Ufolio release: a newer copy is fetched from Ufolio's GitHub repository every 2 hours (see UpdateCenter). It's
/// only used if it carries Ufolio's own signature (the same key that signs updates) and is newer
/// than the copy already in use. It runs on YouTube's pages only, nowhere else.
final class YouTubeAds {
    /// Skips an ad that gets through and hides ad boxes, in a script world of its own: in Ufolio's shared one, a script
    /// that updates itself could talk to AutoFill as if it were AutoFill's own.
    static let shared = YouTubeAds(name: "youtube-ads", world: .world(name: "ufolio-youtube"))
    /// The YouTube shield: stops ads being planned at all (inside YouTube's page, before its code;
    /// ported from uBlock Origin's YouTube filters, which Brave's blocker runs too).
    static let shield = YouTubeAds(name: "youtube-shield", world: .page)

    private let name: String
    private let world: WKContentWorld
    // From the rules-live branch, which only gets a script after it passes the YouTube test run.
    private var remote: URL { RemoteRules.url("\(name).js") }
    private var remoteSignature: URL { RemoteRules.url("\(name).js.sig") }
    /// Signed together with the script (and its name), so one script's signature can never pass as
    /// another's, or as an update's.
    private var signingPrefix: Data { Data("ufolio-\(name)\n".utf8) }

    private var savedFile: URL { AppPaths.support.appendingPathComponent("\(name).js") }
    private var savedSignature: URL { AppPaths.support.appendingPathComponent("\(name).js.sig") }

    private static let hosts: Set<String> = ["youtube.com", "m.youtube.com", "music.youtube.com"]

    /// True for YouTube's own pages (not other sites with a YouTube video on them).
    static func applies(to host: String?) -> Bool {
        guard let host else { return false }
        return hosts.contains(ContentBlocker.normalize(host))   // "youtube.com." too, typed with its final dot
    }

    private(set) var script: WKUserScript?
    private var version = 0

    private init(name: String, world: WKContentWorld) {
        self.name = name
        self.world = world
        let bundled = Bundle.main.url(forResource: name, withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        var best = bundled.map { (source: $0, version: Self.version(of: $0)) }
        // A downloaded copy is checked again every launch: a file changed on disk isn't trusted.
        if let data = try? Data(contentsOf: savedFile),
           let sig = try? String(contentsOf: savedSignature, encoding: .utf8),
           isSigned(data, signature: sig), let source = String(data: data, encoding: .utf8),
           Self.version(of: source) > (best?.version ?? 0) {
            best = (source, Self.version(of: source))
        }
        if let best { use(best.source, version: best.version) }
    }

    private func use(_ source: String, version: Int) {
        self.version = version
        script = WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
    }

    /// "// Ufolio: YouTube ad blocking. Version: 2026112701" → 2026112701.
    static func version(of source: String) -> Int {
        guard let line = source.split(separator: "\n", maxSplits: 3).first(where: { $0.contains("Version:") }),
              let number = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) else { return 0 }
        return Int(number) ?? 0
    }

    func isSigned(_ data: Data, signature: String) -> Bool {
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return Signing.isSigned(signingPrefix + data, signature: sig)
    }

    // MARK: Updating

    private var checking = false
    /// Why the last check didn't get through (nil when it did), for the Update Center.
    private(set) var lastProblem: String?

    /// Called by the Update Center (see UpdateCenter). `done`: whether a newer, signed script was taken.
    func checkForUpdate(done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard !checking, Prefs.bool(Prefs.adBlockEnabled) else { return DispatchQueue.main.async { MainActor.assumeIsolated { done(false) } } }
        checking = true
        Task { @MainActor in
            var changed = false
            defer { checking = false; done(changed) }
            lastProblem = nil
            var request = URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count < 200_000,
                  let source = String(data: data, encoding: .utf8) else { lastProblem = "no answer from GitHub"; return }
            let newVersion = Self.version(of: source)
            guard newVersion > version else { return }   // nothing newer (an older copy is never taken back)
            var sigRequest = URLRequest(url: remoteSignature, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            sigRequest.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
            guard let (sigData, sigResponse) = try? await URLSession.shared.data(for: sigRequest),
                  (sigResponse as? HTTPURLResponse)?.statusCode == 200,
                  let signature = String(data: sigData, encoding: .utf8),
                  isSigned(data, signature: signature) else {
                NSLog("Ufolio: an update to \(name).js wasn't signed by Ufolio, so it was ignored")
                // Said too: the Update Center showed "Checked" while the newer script was turned away.
                lastProblem = "the new script wasn’t signed by Ufolio, so it was ignored"
                return
            }
            try? data.write(to: savedFile, options: .atomic)
            try? sigData.write(to: savedSignature, options: .atomic)
            use(source, version: newVersion)
            changed = true
            ContentBlocker.shared.reconfigure(where: Self.applies(to:))   // open YouTube tabs get it on their next page
        }
    }
}
