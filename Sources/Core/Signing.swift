import CryptoKit
import Foundation

/// Ufolio's own signature check (Ed25519), shared by updates, rules packs and PushQuick.
enum Signing {
    static let repo = "Ufolio/Ufolio2"
    static let publicKey = "FKLwuCcTXRyR9HdUM16PNY49xl0lftz0B4qAoWgHkVY="

    static func isSigned(_ data: Data, signature: Data) -> Bool {
        guard let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}
