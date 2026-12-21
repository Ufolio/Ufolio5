import Foundation
import CryptoKit
import CommonCrypto
import Security

/// The Vault's encryption.
///
/// Everything in The Vault is sealed twice, with two unrelated ciphers, each with its own key:
/// ChaCha20-Poly1305 inside, AES-256-GCM outside. Either one alone is what banks and governments
/// use; both together means a flaw found in one some day still leaves your things sealed by the
/// other. Both keys come from one random 256-bit key (HKDF-SHA512), which is never written down
/// as it is: on disk it's only kept locked twice over,
/// - with your 4-digit code and your password, through PBKDF2-HMAC-SHA512 with a million rounds
///   (about a second's work on a Mac, for each and every guess), and a random 256-bit salt;
/// - with your recovery key (160 random bits), for if you forget them.
/// Nothing stored can check a guess any faster: the only test of a code is opening the key.
enum VaultCrypto {
    /// What the door says in its corner.
    static let summary = "AES-256-GCM + ChaCha20-Poly1305 · PBKDF2-HMAC-SHA512 ×1,000,000 · 256-bit keys"

    /// PBKDF2 rounds for a new lock: a million, or more if this Mac does them in under a second.
    static let minimumRounds: UInt32 = 1_000_000
    /// Far past what a lock is ever made with (4 million at most): a lock asking for more was changed on disk.
    static let mostRounds: UInt32 = 40_000_000

    // MARK: The lock file

    /// What's kept on disk beside the sealed contents: the key, locked by your codes and by your
    /// recovery key. Nothing in it can be checked without the slow work above.
    struct Lock: Codable, Equatable {
        /// 2: the recovery key's half is sealed to a public key made from it (see `recoveryPublic`).
        var version = 1
        var rounds: UInt32
        var salt: Data
        /// The vault's key, sealed with the key made from your 4-digit code and password.
        var byCodes: Data
        /// The vault's key, sealed with the key made from your recovery key.
        var byRecovery: Data
        var recoverySalt: Data
        var created: Date
        var changed: Date
        /// The public half of a key pair made from your recovery key (nil in locks from before): the vault's key can be
        /// sealed for the recovery key without it. So The Vault gets a new key whenever your codes change and your
        /// recovery key goes on working, while an old copy of this file and your old codes open nothing new.
        var recoveryPublic: Data? = nil
        /// `recoveryPublic` signed with the vault's key: a public half swapped in on disk (someone else's) would have had
        /// the next new key sealed for them. Without a good one, a new key comes with a new recovery key.
        var recoveryCheck: Data? = nil
    }

    /// What `recoveryCheck` must be for this key and public half.
    static func recoveryCheck(_ publicKey: Data, key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("Ufolio The Vault recovery public".utf8) + publicKey, using: key))
    }

    enum Failure: Error, Equatable { case random, derive, seal, open, damaged }

    // MARK: Your codes

    /// Exactly four digits, 0–9.
    static func isValidPIN(_ pin: String) -> Bool {
        pin.count == 4 && pin.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// What a password still needs (empty: it's good): at least 14 characters, with a capital
    /// letter, a number and a symbol.
    static func passwordNeeds(_ password: String) -> [String] {
        var needs: [String] = []
        if password.count < 14 { needs.append("at least 14 characters") }
        if !password.contains(where: { $0.isUppercase }) { needs.append("a capital letter") }
        if !password.contains(where: { $0.isNumber }) { needs.append("a number") }
        if !password.contains(where: { !$0.isLetter && !$0.isNumber && !$0.isWhitespace }) { needs.append("a symbol, like ! or #") }
        return needs
    }

    /// The 4-digit code and the password as one secret, the same however the password's accents
    /// were typed (é as one character or as e and an accent).
    private static func secret(pin: String, password: String) -> Data {
        Data((pin + "\u{0}" + password).precomposedStringWithCanonicalMapping.utf8)
    }

    // MARK: Keys

    static func random(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw Failure.random }
        return Data(bytes)
    }

    /// How many rounds make about a second on this Mac (never fewer than a million).
    static func calibratedRounds() -> UInt32 {
        let measured = CCCalibratePBKDF(CCPBKDFAlgorithm(kCCPBKDF2), 20, 32, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), 32, 1000)
        return max(minimumRounds, min(measured, 4_000_000))
    }

    /// The key made from your codes: slow on purpose. Call it off the main thread.
    static func codesKey(pin: String, password: String, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        var secret = secret(pin: pin, password: password)
        defer { secret.resetBytes(in: 0..<secret.count) }
        var out = [UInt8](repeating: 0, count: 32)
        let status = secret.withUnsafeBytes { s in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     s.baseAddress?.assumingMemoryBound(to: Int8.self), s.count,
                                     saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), saltBytes.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), rounds, &out, out.count)
            }
        }
        guard status == kCCSuccess else { throw Failure.derive }
        defer { for i in out.indices { out[i] = 0 } }
        return SymmetricKey(data: out)
    }

    /// The key made from a recovery key (which is already random enough not to need slowing down).
    static func recoveryKey(_ recovery: Data, salt: Data) -> SymmetricKey {
        HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: recovery), salt: salt,
                               info: Data("Ufolio The Vault recovery".utf8), outputByteCount: 32)
    }

    private static let keyLabel = Data("Ufolio The Vault key v1".utf8)

    // MARK: The recovery key's key pair

    private static let recoveryPairLabel = Data("Ufolio The Vault recovery key pair".utf8)
    private static let recoverySealLabel = Data("Ufolio The Vault recovery v2".utf8)

    /// The key pair a recovery key stands for (the same every time from the same recovery key and salt).
    static func recoveryPair(_ recovery: Data, salt: Data) -> Curve25519.KeyAgreement.PrivateKey? {
        let seed = HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: recovery), salt: salt, info: recoveryPairLabel, outputByteCount: 32)
        return seed.withUnsafeBytes { try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data($0)) }
    }

    /// The vault's key sealed for whoever holds the recovery key: a one-off key pair, agreed with the recovery key's
    /// public half. Its one-off public key, then the sealed key.
    static func sealForRecovery(_ key: SymmetricKey, to publicKey: Data, salt: Data) throws -> Data {
        guard let them = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey) else { throw Failure.seal }
        let once = Curve25519.KeyAgreement.PrivateKey()
        guard let shared = try? once.sharedSecretFromKeyAgreement(with: them) else { throw Failure.seal }
        let lock = shared.hkdfDerivedSymmetricKey(using: SHA512.self, salt: salt,
                                                  sharedInfo: recoverySealLabel + once.publicKey.rawRepresentation + publicKey, outputByteCount: 32)
        return once.publicKey.rawRepresentation + (try wrap(key, with: lock))
    }

    private static func openForRecovery(_ sealed: Data, pair: Curve25519.KeyAgreement.PrivateKey, salt: Data) -> SymmetricKey? {
        guard sealed.count > 32, let once = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: sealed.prefix(32)),
              let shared = try? pair.sharedSecretFromKeyAgreement(with: once) else { return nil }
        let lock = shared.hkdfDerivedSymmetricKey(using: SHA512.self, salt: salt,
                                                  sharedInfo: recoverySealLabel + once.rawRepresentation + pair.publicKey.rawRepresentation, outputByteCount: 32)
        return unwrap(Data(sealed.dropFirst(32)), with: lock)
    }

    /// The vault's key, sealed with another key.
    static func wrap(_ key: SymmetricKey, with lock: SymmetricKey) throws -> Data {
        var raw = key.withUnsafeBytes { Data($0) }
        defer { raw.resetBytes(in: 0..<raw.count) }   // the key's bytes aren't left behind in freed memory, as unwrap's aren't
        guard let sealed = try? AES.GCM.seal(raw, using: lock, authenticating: keyLabel).combined else { throw Failure.seal }
        return sealed
    }

    /// The vault's key, if `lock` is the one it was sealed with (nil for wrong codes).
    static func unwrap(_ sealed: Data, with lock: SymmetricKey) -> SymmetricKey? {
        guard let box = try? AES.GCM.SealedBox(combined: sealed),
              var raw = try? AES.GCM.open(box, using: lock, authenticating: keyLabel), raw.count == 32 else { return nil }
        defer { raw.resetBytes(in: 0..<raw.count) }
        return SymmetricKey(data: raw)
    }

    // MARK: Sealing what's inside

    /// Starts every sealed file, so it's never mistaken for anything else.
    private static let magic = Data("UFVAULT2".utf8)

    private static func layers(_ key: SymmetricKey) -> (outer: SymmetricKey, inner: SymmetricKey) {
        let outer = HKDF<SHA512>.deriveKey(inputKeyMaterial: key, info: Data("Ufolio The Vault AES-256-GCM".utf8), outputByteCount: 32)
        let inner = HKDF<SHA512>.deriveKey(inputKeyMaterial: key, info: Data("Ufolio The Vault ChaCha20-Poly1305".utf8), outputByteCount: 32)
        return (outer, inner)
    }

    /// ChaCha20-Poly1305 inside, AES-256-GCM outside, each with its own key and a fresh nonce.
    static func seal(_ plain: Data, with key: SymmetricKey) throws -> Data {
        let keys = layers(key)
        guard let inner = try? ChaChaPoly.seal(plain, using: keys.inner, authenticating: magic).combined,
              let outer = try? AES.GCM.seal(inner, using: keys.outer, authenticating: magic).combined else { throw Failure.seal }
        return magic + outer
    }

    static func open(_ sealed: Data, with key: SymmetricKey) throws -> Data {
        guard sealed.count > magic.count, sealed.prefix(magic.count) == magic else { throw Failure.damaged }
        let keys = layers(key)
        guard let outerBox = try? AES.GCM.SealedBox(combined: sealed.dropFirst(magic.count)),
              let inner = try? AES.GCM.open(outerBox, using: keys.outer, authenticating: magic),
              let innerBox = try? ChaChaPoly.SealedBox(combined: inner),
              let plain = try? ChaChaPoly.open(innerBox, using: keys.inner, authenticating: magic) else { throw Failure.open }
        return plain
    }

    // MARK: Recovery keys

    /// Crockford's base 32: no I, L, O or U, so it can't be misread when copied out by hand.
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// 160 random bits as 32 characters in eight groups of four: "7KQ2-…".
    static func makeRecoveryKey() throws -> (text: String, bytes: Data) {
        let bytes = try random(20)
        return (format(bytes), bytes)
    }

    static func format(_ bytes: Data) -> String {
        var bits = 0, value = 0
        var chars: [Character] = []
        for byte in bytes {
            value = (value << 8) | Int(byte); bits += 8
            while bits >= 5 { bits -= 5; chars.append(alphabet[(value >> bits) & 31]) }
            value &= (1 << bits) - 1
        }
        if bits > 0 { chars.append(alphabet[(value << (5 - bits)) & 31]) }
        return stride(from: 0, to: chars.count, by: 4).map { String(chars[$0..<min($0 + 4, chars.count)]) }.joined(separator: "-")
    }

    /// A recovery key as typed: any case, with or without dashes and spaces, and O, I, L read as
    /// 0, 1, 1. Nil unless it's a whole one.
    static func parseRecoveryKey(_ text: String) -> Data? {
        var bits = 0, value = 0
        var out = Data()
        var count = 0
        for ch in text.uppercased() {
            if ch == "-" || ch == " " || ch == "\n" || ch == "\t" { continue }
            let c: Character = ch == "O" ? "0" : (ch == "I" || ch == "L") ? "1" : ch
            guard let index = alphabet.firstIndex(of: c) else { return nil }
            value = (value << 5) | index; bits += 5; count += 1
            if bits >= 8 { bits -= 8; out.append(UInt8((value >> bits) & 0xFF)); value &= (1 << bits) - 1 }
        }
        return count == 32 && out.count == 20 ? out : nil
    }

    // MARK: Making and opening a lock

    /// A new lock for `key`, with your codes and a recovery key. Slow: off the main thread.
    static func makeLock(for key: SymmetricKey, pin: String, password: String, recovery: Data, rounds: UInt32? = nil) throws -> Lock {
        let rounds = rounds ?? calibratedRounds()
        let salt = try random(32), recoverySalt = try random(32)
        let byCodes = try wrap(key, with: try codesKey(pin: pin, password: password, salt: salt, rounds: rounds))
        guard let pair = recoveryPair(recovery, salt: recoverySalt) else { throw Failure.derive }
        let publicKey = pair.publicKey.rawRepresentation
        let byRecovery = try sealForRecovery(key, to: publicKey, salt: recoverySalt)
        return Lock(version: 2, rounds: rounds, salt: salt, byCodes: byCodes, byRecovery: byRecovery,
                    recoverySalt: recoverySalt, created: Date(), changed: Date(), recoveryPublic: publicKey,
                    recoveryCheck: recoveryCheck(publicKey, key: key))
    }

    /// The same lock for a brand-new vault key: your (new) codes, and the recovery key sealed to its public half, or a
    /// new recovery key (`recovery`) when there's none yet, or it's being replaced. Slow: off the main thread.
    static func rekeyed(_ lock: Lock, currentKey: SymmetricKey, newKey: SymmetricKey, pin: String, password: String, newRecovery recovery: Data?) throws -> Lock {
        var new = lock
        new.version = 2
        new.rounds = max(min(lock.rounds, mostRounds), calibratedRounds())
        new.salt = try random(32)
        new.byCodes = try wrap(newKey, with: try codesKey(pin: pin, password: password, salt: new.salt, rounds: new.rounds))
        if let recovery {
            new.recoverySalt = try random(32)
            guard let pair = recoveryPair(recovery, salt: new.recoverySalt) else { throw Failure.derive }
            new.recoveryPublic = pair.publicKey.rawRepresentation
        }
        // An older lock, or a public half this vault's key didn't sign: a new recovery key is needed.
        guard let publicKey = new.recoveryPublic,
              recovery != nil || lock.recoveryCheck == recoveryCheck(publicKey, key: currentKey) else { throw Failure.seal }
        new.byRecovery = try sealForRecovery(newKey, to: publicKey, salt: new.recoverySalt)
        new.recoveryCheck = recoveryCheck(publicKey, key: newKey)
        new.changed = Date()
        return new
    }

    /// A lock from before, given the recovery key that opened it: its public half, so later new keys can be sealed to it.
    static func withRecoveryPublic(_ lock: Lock, recovery: Data, key: SymmetricKey) -> Lock {
        guard let pair = recoveryPair(recovery, salt: lock.recoverySalt) else { return lock }
        var new = lock
        new.recoveryPublic = pair.publicKey.rawRepresentation
        new.recoveryCheck = recoveryCheck(pair.publicKey.rawRepresentation, key: key)
        return new
    }

    /// The vault's key from your codes, or nil if they're not right. Slow: off the main thread.
    static func open(_ lock: Lock, pin: String, password: String) -> SymmetricKey? {
        // One changed on disk to ask for four billion rounds took over an hour a try, the door's wheel turning all the
        // while and no other try allowed. (Recovery gives it new codes with no more than `mostRounds`.)
        // Only a real 4-digit code, and no nul in the password: PBKDF2's HMAC pads its key with nuls, so a code box given
        // "4821\0" + the password, and an empty password box, made the very same key as the right codes.
        guard lock.rounds <= mostRounds, isValidPIN(pin), !password.contains("\u{0}"),
              let codes = try? codesKey(pin: pin, password: password, salt: lock.salt, rounds: lock.rounds) else { return nil }
        return unwrap(lock.byCodes, with: codes)
    }

    /// The vault's key from a recovery key, or nil if it isn't this vault's.
    static func open(_ lock: Lock, recovery: Data) -> SymmetricKey? {
        guard let publicKey = lock.recoveryPublic else { return unwrap(lock.byRecovery, with: recoveryKey(recovery, salt: lock.recoverySalt)) }
        // The pair must be this recovery key's: a lock given someone else's public half opens for no one's key but theirs.
        guard let pair = recoveryPair(recovery, salt: lock.recoverySalt), pair.publicKey.rawRepresentation == publicKey else { return nil }
        return openForRecovery(lock.byRecovery, pair: pair, salt: lock.recoverySalt)
    }
}
