import Security
import CryptoKit
import Foundation

/// A passkey made by Ufolio: a private key kept in The Vault that signs you in to a site instead of
/// a password. The site only ever gets the matching public key, so a breach of the site leaks
/// nothing you could be signed in with, and a look-alike site can't use it (it's tied to the real one).
struct Passkey: Codable, Identifiable, Hashable {
    var id = UUID()
    /// The site it signs in to (the "relying party"), e.g. "github.com".
    var rpID: String
    var rpName: String
    /// The site's own name for your account, and its id for it (opaque bytes the site chose).
    var userName: String
    var userDisplayName: String
    var userHandle: Data
    /// What the site calls this passkey: random, chosen when it was made.
    var credentialID: Data
    /// The P-256 private key (raw representation), only ever inside The Vault.
    var privateKey: Data
    var created = Date()
    var lastUsed: Date?
}

/// Makes and uses passkeys the way the Web Authentication standard (WebAuthn Level 2) expects of an
/// authenticator, so sites accept them like Safari's or Chrome's own. Ufolio answers
/// `navigator.credentials.create` and `.get` itself, from The Vault.
///
/// Everything a site could lie about is worked out here, not taken from the page: the page's real
/// origin comes from WebKit, and the client data that's signed is built here from it.
enum PasskeyAuthenticator {
    enum Problem: Error, Equatable {
        /// The page isn't https (or a local address), or the site asked for a passkey for another site.
        case notAllowedHere
        /// The site only takes key types Ufolio doesn't make.
        case unsupportedAlgorithm
        /// A passkey for this account is already saved (the site listed it as one not to repeat).
        case alreadySaved
        case failed
    }

    /// Ufolio's authenticator id (AAGUID): all zero, which the standard uses for "not saying",
    /// so sites can't single Ufolio's users out by it.
    static let aaguid = Data(repeating: 0, count: 16)
    /// COSE's name for ECDSA with P-256 and SHA-256, the one kind every site accepts.
    static let es256 = -7

    /// Whether a page at `origin` may use passkeys for `rpID`: the page must be https (localhost is
    /// allowed for developers), and `rpID` its own host or a parent of it that's a real site
    /// ("login.example.com" may use "example.com", never "com" or "co.uk").
    static func mayUse(rpID: String, origin: URL) -> Bool {
        guard let host = origin.host?.lowercased(), !rpID.isEmpty else { return false }
        let rp = rpID.lowercased()
        let local = host == "localhost" || host.hasSuffix(".localhost")
        guard origin.scheme == "https" || (origin.scheme == "http" && local) else { return false }
        guard host == rp || host.hasSuffix("." + rp) else { return false }
        // Never a bare suffix everyone shares: example.com's site is example.com, and the rp must be at least that.
        let site = Domains.site(host)
        return rp == site || rp.hasSuffix("." + site) || local
    }

    /// What `navigator.credentials.create()` hands back to the site.
    struct Registration: Equatable {
        var credentialID: Data
        var clientDataJSON: Data
        var attestationObject: Data
        var authenticatorData: Data
        var publicKeyDER: Data
    }

    /// What `navigator.credentials.get()` hands back.
    struct Assertion: Equatable {
        var credentialID: Data
        var clientDataJSON: Data
        var authenticatorData: Data
        var signature: Data
        var userHandle: Data
    }

    /// Makes a new passkey for the site (not yet saved: the caller saves it once you've agreed).
    static func register(origin: URL, rpID: String, rpName: String, userName: String, userDisplayName: String,
                         userHandle: Data, challenge: Data, algorithms: [Int], excluding: [Data],
                         existing: [Passkey], verified: Bool) throws -> (Passkey, Registration) {
        guard mayUse(rpID: rpID, origin: origin) else { throw Problem.notAllowedHere }
        // An empty list means "anything you like": the standard's default is ES256 and RS256.
        guard algorithms.isEmpty || algorithms.contains(es256) else { throw Problem.unsupportedAlgorithm }
        if existing.contains(where: { $0.rpID == rpID && excluding.contains($0.credentialID) }) { throw Problem.alreadySaved }

        let key = P256.Signing.PrivateKey()
        var idBytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, idBytes.count, &idBytes) == errSecSuccess else { throw Problem.failed }
        let credentialID = Data(idBytes)

        let clientData = clientDataJSON(type: "webauthn.create", challenge: challenge, origin: origin)
        var attested = aaguid
        attested.append(UInt8(credentialID.count >> 8))
        attested.append(UInt8(credentialID.count & 0xff))
        attested.append(credentialID)
        attested.append(coseKey(key.publicKey))
        let authData = authenticatorData(rpID: rpID, attested: attested, verified: verified)
        let attestation = CBOR.map([
            (.text("fmt"), .text("none")),
            (.text("attStmt"), .map([])),
            (.text("authData"), .bytes(authData)),
        ]).encoded

        let passkey = Passkey(rpID: rpID, rpName: rpName, userName: userName, userDisplayName: userDisplayName,
                              userHandle: userHandle, credentialID: credentialID, privateKey: key.rawRepresentation)
        return (passkey, Registration(credentialID: credentialID, clientDataJSON: clientData, attestationObject: attestation,
                                      authenticatorData: authData, publicKeyDER: key.publicKey.derRepresentation))
    }

    /// The passkeys a sign-in may use: the site's own, narrowed to the ones it named if it named any.
    static func candidates(rpID: String, origin: URL, allowed: [Data], in saved: [Passkey]) -> [Passkey] {
        guard mayUse(rpID: rpID, origin: origin) else { return [] }
        let forSite = saved.filter { $0.rpID == rpID }
        return allowed.isEmpty ? forSite : forSite.filter { allowed.contains($0.credentialID) }
    }

    /// Signs the site's challenge with a passkey you picked.
    static func assert(with passkey: Passkey, origin: URL, rpID: String, challenge: Data, verified: Bool) throws -> Assertion {
        guard passkey.rpID == rpID, mayUse(rpID: rpID, origin: origin) else { throw Problem.notAllowedHere }
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: passkey.privateKey) else { throw Problem.failed }
        let clientData = clientDataJSON(type: "webauthn.get", challenge: challenge, origin: origin)
        let authData = authenticatorData(rpID: rpID, attested: nil, verified: verified)
        var signed = authData
        signed.append(Data(SHA256.hash(data: clientData)))
        guard let signature = try? key.signature(for: signed) else { throw Problem.failed }
        return Assertion(credentialID: passkey.credentialID, clientDataJSON: clientData, authenticatorData: authData,
                         signature: signature.derRepresentation, userHandle: passkey.userHandle)
    }

    /// The client data the browser vouches for: built from WebKit's origin, never the page's say-so.
    static func clientDataJSON(type: String, challenge: Data, origin: URL) -> Data {
        // Written by hand, in the standard's order, so it's exactly what sites expect to parse.
        // An IPv6 address is written in brackets, as browsers write the origin ("https://[::1]:8443").
        let host = origin.host.map { $0.contains(":") && !$0.hasPrefix("[") ? "[\($0)]" : $0 } ?? ""
        // As browsers serialise an origin: lower case, and no port when it's the scheme's own (an address written with
        // ":443" gave "https://example.com:443", which sites turn down as another origin).
        let originText = origin.scheme.map { $0.lowercased() }.map { scheme in
            let usual = (scheme == "https" && origin.port == 443) || (scheme == "http" && origin.port == 80)
            return "\(scheme)://\(host.lowercased())" + (usual ? "" : origin.port.map { ":\($0)" } ?? "")
        } ?? ""
        let json = "{\"type\":\"\(type)\",\"challenge\":\"\(base64url(challenge))\",\"origin\":\"\(originText)\",\"crossOrigin\":false}"
        return Data(json.utf8)
    }

    /// rpIdHash · flags · signCount · (the new key, when one's made).
    /// `verified`: you proved it's you for this very request (unlocked The Vault for it, or Touch ID or your Mac's
    /// password just now), not merely that The Vault was open.
    static func authenticatorData(rpID: String, attested: Data?, verified: Bool) -> Data {
        var data = Data(SHA256.hash(data: Data(rpID.utf8)))
        // User present; user verified only when it was checked for this request; never "backed up" or eligible for
        // it, as The Vault stays on this Mac (a site may drop your password once it thinks a passkey can't be lost);
        // and "attested data included" when registering.
        var flags: UInt8 = 0x01
        if verified { flags |= 0x04 }
        if attested != nil { flags |= 0x40 }
        data.append(flags)
        // Always zero: a passkey that syncs can't keep a count that every copy agrees on, and the
        // standard says zero means "no count", so sites don't mistake a copy for a clone.
        data.append(contentsOf: [0, 0, 0, 0])
        if let attested { data.append(attested) }
        return data
    }

    /// The public key in COSE form (what goes in the attestation): EC2, ES256, P-256, x and y.
    static func coseKey(_ key: P256.Signing.PublicKey) -> Data {
        let raw = key.rawRepresentation   // x ‖ y, 32 bytes each
        return CBOR.map([
            (.int(1), .int(2)),
            (.int(3), .int(es256)),
            (.int(-1), .int(1)),
            (.int(-2), .bytes(raw.prefix(32))),
            (.int(-3), .bytes(raw.suffix(32))),
        ]).encoded
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func fromBase64url(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }

    // MARK: Kept in The Vault (off the main thread, only while it's unlocked)

    static func all() -> [Passkey] { Vault.read().passkeys ?? [] }

    @discardableResult
    static func save(_ passkey: Passkey) -> Bool {
        Vault.update { contents in
            var list = contents.passkeys ?? []
            if let i = list.firstIndex(where: { $0.id == passkey.id }) { list[i] = passkey } else { list.append(passkey) }
            contents.passkeys = list
        }
    }

    /// Notes that a passkey was just used. Only one still kept: saved whole, one deleted while its sign-in box was up
    /// came back.
    @discardableResult
    static func markUsed(_ id: UUID) -> Bool {
        Vault.update { contents in
            if let i = contents.passkeys?.firstIndex(where: { $0.id == id }) { contents.passkeys?[i].lastUsed = Date() }
        }
    }

    @discardableResult
    static func delete(_ id: UUID) -> Bool {
        Vault.update { $0.passkeys?.removeAll { $0.id == id } }
    }
}

/// Just enough CBOR (RFC 8949) for WebAuthn: whole numbers, bytes, text and maps, encoded the
/// canonical way sites check for.
indirect enum CBOR {
    case int(Int)
    case bytes(Data)
    case text(String)
    case map([(CBOR, CBOR)])

    var encoded: Data {
        switch self {
        case .int(let n):
            return n >= 0 ? CBOR.head(0, UInt64(n)) : CBOR.head(1, UInt64(-1 - n))
        case .bytes(let d):
            return CBOR.head(2, UInt64(d.count)) + d
        case .text(let s):
            let d = Data(s.utf8)
            return CBOR.head(3, UInt64(d.count)) + d
        case .map(let pairs):
            var out = CBOR.head(5, UInt64(pairs.count))
            for (k, v) in pairs { out += k.encoded; out += v.encoded }
            return out
        }
    }

    private static func head(_ major: UInt8, _ value: UInt64) -> Data {
        let m = major << 5
        switch value {
        case 0..<24: return Data([m | UInt8(value)])
        case 24..<0x100: return Data([m | 24, UInt8(value)])
        case 0x100..<0x10000: return Data([m | 25, UInt8(value >> 8), UInt8(value & 0xff)])
        case 0x10000..<0x1_0000_0000: return Data([m | 26] + (0..<4).reversed().map { UInt8((value >> ($0 * 8)) & 0xff) })
        default: return Data([m | 27] + (0..<8).reversed().map { UInt8((value >> ($0 * 8)) & 0xff) })
        }
    }
}
