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
    static let publicKey = "I3yEyRvDeqKYFl1rl5LNZNTU5GOsJPi2JaOa3YKfM1g="

    static func isSigned(_ data: Data, signature: Data) -> Bool {
        guard let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}
