import CryptoKit
import Foundation

/// Ufolio's own signature check (Ed25519), shared by updates, rules packs and PushQuick.
enum Signing {
    static let repo = "Ufolio/Ufolio2"
    static let publicKey = "rKZIICAfwdT9Vapk/9xCFRf4FU3wl43zV9h3TQ5qiiM="

    static func isSigned(_ data: Data, signature: Data) -> Bool {
        guard let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}
