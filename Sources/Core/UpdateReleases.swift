import Foundation

/// Which release Software Update offers, from GitHub's answer. Kept apart from the updater (which downloads, checks
/// and installs) so it can be tested: a wrong choice here strands copies on an old version without a word.
enum UpdateReleases {
    /// The newest release worth installing, however it was found.
    struct Found: Equatable {
        let version: String
        let asset: URL?
        let signature: URL?
        let digest: String?
        let notes: String?
        let page: URL?
    }

    /// The channel you chose in Settings, if you ever did: true for Beta, false for Stable, nil for no choice yet.
    /// Read from your saved settings alone. `CFPreferencesCopyAppValue` (and `UserDefaults`) also answer with the
    /// registered default, `betaUpdates: false`, as if you'd chosen Stable: Betas 11 to 13 were never offered
    /// another beta because of it. One key read on its own: copying the whole settings domain, History's big
    /// dictionaries included, ran three times per Software Update redraw.
    static func savedChoice(_ key: String) -> Bool? {
        CFPreferencesCopyValue(key as CFString, kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool
    }

    /// An experimental build ("0.53.0-exp.1"), from when there was an Experimental channel: never offered.
    static func isExperimental(_ version: String) -> Bool { version.contains("-exp") }

    /// "0.51.4" or "0.52.0-beta.4", and nothing else.
    static func isVersion(_ text: String) -> Bool {
        text.count <= 32 && text.range(of: #"\A[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?\z"#, options: .regularExpression) != nil
    }

    /// From the API's answer (a list, or the one latest release): the newest release, with its files' addresses and
    /// fingerprint. `skipping`: versions that failed their checks, passed over.
    static func fromAPI(_ data: Data, beta: Bool, skipping: Set<String> = []) throws -> Found? {
        let decoded = try JSONSerialization.jsonObject(with: data)
        // Only a plain version number goes into the download address (as from the website).
        func versionOf(_ release: [String: Any]) -> String? {
            guard let tag = (release["tag_name"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "vV")),
                  isVersion(tag) else { return nil }
            return tag
        }
        let all: [[String: Any]] = (decoded as? [[String: Any]]) ?? (decoded as? [String: Any]).map { [$0] } ?? []
        let candidates = all.filter { release in
            guard let version = versionOf(release), !isExperimental(version), !skipping.contains(version),
                  (release["draft"] as? Bool) != true else { return false }
            // Stable never takes a pre-release from the list (/releases/latest never gives one), nor a test build not
            // marked as one ("-rc.1"): the updater lets those go on Stable once downloaded, so it was fetched every check.
            return beta || ((release["prerelease"] as? Bool) != true && !version.contains("-"))
        }
        guard let json = candidates.max(by: { a, b in AppVersion.isNewer(versionOf(b) ?? "", than: versionOf(a) ?? "") }),
              let version = versionOf(json) else { return nil }
        let assets = json["assets"] as? [[String: Any]] ?? []
        func link(_ name: String) -> (URL?, String?) {
            let asset = assets.first { ($0["name"] as? String) == name }
            return ((asset?["browser_download_url"] as? String).flatMap(URL.init(string:)), asset?["digest"] as? String)
        }
        // Ufolio's own name first. Releases also carry the same file under its old name
        // (HushBrowser-…) for copies from before the rename, and older releases only that one.
        var (zip, digest) = link("UfolioBrowser-\(version).zip")
        var (sig, _) = link("UfolioBrowser-\(version).zip.sig")
        if zip == nil || sig == nil {
            (zip, digest) = link("HushBrowser-\(version).zip")
            (sig, _) = link("HushBrowser-\(version).zip.sig")
        }
        return Found(version: version, asset: zip, signature: sig, digest: digest,
                     notes: (json["body"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                     page: (json["html_url"] as? String).flatMap(URL.init(string:)).flatMap { Signing.isOwnPage($0) ? $0 : nil })
    }
}
