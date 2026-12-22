import CryptoKit
import Foundation

/// Ufolio's own signature check (Ed25519), shared by updates, rules packs and PushQuick.
enum Signing {
    static let repo = "Ufolio/Ufolio5"

    /// A link into Ufolio's own repository on GitHub (https), and nowhere else: release notes and the release page come
    /// from GitHub unsigned, and "github.com" alone let in anyone's repository or an app asking for your account.
    static func isOwnPage(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com", url.user == nil, url.port == nil,
              // No step back up ("/Ufolio/Ufolio5/../../someone/else", or "%2e%2e"): the path read as Ufolio's own, and the page
              // that opened was anyone's.
              !url.pathComponents.contains(where: { $0 == ".." || $0 == "." }) else { return false }
        let path = url.path.lowercased()
        return path.hasPrefix("/" + repo.lowercased() + "/") || path == "/" + repo.lowercased()
    }
    /// Every question about updates, the minimum version, the rules pack and PushQuick goes through this: no cookies and
    /// no cache. Through URLSession.shared, github.com's cookies were kept in a jar of Ufolio's own and sent with every
    /// check (an ID for each copy), and a signature re-uploaded under the same version could come from the cache, still failing.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Each request's 20 or 30 seconds is between bytes: an answer that dripped in held the check (and every check
        // after it, one at a time) for days. Two minutes for the whole of any answer.
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }()

    static let publicKey = "I3yEyRvDeqKYFl1rl5LNZNTU5GOsJPi2JaOa3YKfM1g="

    static func isSigned(_ data: Data, signature: Data) -> Bool {
        guard let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}
