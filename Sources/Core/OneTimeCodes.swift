import CryptoKit
import Foundation

/// A two-factor secret kept in The Vault, so the six-digit code a site asks for after your password
/// is right there (and filled for you) instead of in a separate authenticator app.
///
/// The codes are the standard time-based kind (TOTP, RFC 6238) that Google Authenticator, Authy and
/// 1Password all make: the same secret gives the same code on every device at the same moment.
struct OneTimeCode: Codable, Identifiable, Hashable {
    enum Algorithm: String, Codable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    var id = UUID()
    /// The site it's for, and the account on it: matched to a saved password the same way.
    var host: String
    var account: String
    /// The name the site gave it ("GitHub"), shown in The Vault.
    var issuer: String
    var secret: Data
    var algorithm: Algorithm = .sha1
    var digits: Int = 6
    var period: Int = 30
    var added = Date()

    /// The code for `date`, as the site expects it (leading zeros kept).
    func code(at date: Date = Date()) -> String {
        OneTimeCodes.totp(secret: secret, time: date, algorithm: algorithm, digits: digits, period: period)
    }

    /// Seconds until the code changes, for the little countdown beside it.
    func secondsLeft(at date: Date = Date()) -> Int {
        let p = max(period, 1)
        return p - Int(date.timeIntervalSince1970) % p
    }

    /// The setup link, for moving it to another app (the same shape sites show as a QR code).
    var setupURL: String {
        var parts = URLComponents()
        parts.scheme = "otpauth"
        parts.host = "totp"
        let label = issuer.isEmpty ? account : "\(issuer):\(account)"
        parts.path = "/" + label
        // "&", "=", "+" and "#" encoded too: queryItems leaves them as they are, so an issuer like "AT&T" was read
        // back by other apps (and by `parse`) as "AT", with a stray "T" item.
        let safe = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))
        parts.percentEncodedQueryItems = [
            ("secret", OneTimeCodes.base32Encode(secret)), ("issuer", issuer), ("algorithm", algorithm.rawValue),
            ("digits", String(digits)), ("period", String(period)),
        ].map { URLQueryItem(name: $0.0, value: $0.1.addingPercentEncoding(withAllowedCharacters: safe)) }
        return parts.string ?? ""
    }
}

enum OneTimeCodes {
    /// `unsupported`: counter-based (HOTP), not time-based. `unusual`: time-based, but not 6 to 8 digits, or lasting
    /// over 5 minutes (it was called counter-based too, and you were told to ask the site for the kind it already was).
    enum Problem: Error, Equatable { case notASetupLink, noSecret, badSecret, unsupported, unusual }

    /// A secret from what you paste or scan: an `otpauth://totp/…` link (what a site's QR code holds),
    /// or the secret on its own ("JBSW Y3DP EHPK 3PXP"), for sites that show it as text.
    static func parse(_ text: String, host: String = "", account: String = "") throws -> OneTimeCode {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("otpauth://") {
            guard let parts = URLComponents(string: trimmed), let kind = parts.host?.lowercased() else { throw Problem.notASetupLink }
            // Counter-based codes (HOTP) go out of step with the site whenever one's made and not used:
            // turned down rather than kept and quietly wrong.
            guard kind == "totp" else { throw Problem.unsupported }
            let query = Dictionary((parts.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
            guard let secretText = query["secret"], !secretText.isEmpty else { throw Problem.noSecret }
            guard let secret = base32Decode(secretText) else { throw Problem.badSecret }
            // The label is "Issuer:account" or just "account".
            let label = String((parts.percentEncodedPath.removingPercentEncoding ?? parts.path).drop { $0 == "/" })
            var issuer = query["issuer"] ?? ""
            var name = label
            if let colon = label.firstIndex(of: ":") {
                if issuer.isEmpty { issuer = String(label[..<colon]) }
                name = String(label[label.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
            // One it doesn't know is refused, not taken as SHA1 (its codes would all have been wrong).
            guard let algorithm = OneTimeCode.Algorithm(rawValue: (query["algorithm"] ?? "SHA1").uppercased()) else { throw Problem.unusual }
            let digits = Int(query["digits"] ?? "") ?? 6
            let period = Int(query["period"] ?? "") ?? 30
            guard (6...8).contains(digits), (1...300).contains(period) else { throw Problem.unusual }
            return OneTimeCode(host: host, account: account.isEmpty ? name : account, issuer: issuer,
                               secret: secret, algorithm: algorithm, digits: digits, period: period)
        }
        guard let secret = base32Decode(trimmed) else { throw Problem.badSecret }
        return OneTimeCode(host: host, account: account, issuer: "", secret: secret)
    }

    /// RFC 6238: the HMAC of the number of periods since 1970, cut down to `digits` digits.
    static func totp(secret: Data, time: Date, algorithm: OneTimeCode.Algorithm = .sha1, digits: Int = 6, period: Int = 30) -> String {
        let counter = UInt64(max(0, time.timeIntervalSince1970) / Double(max(period, 1)))
        var big = counter.bigEndian
        let message = Data(bytes: &big, count: 8)
        let key = SymmetricKey(data: secret)
        let mac: [UInt8]
        switch algorithm {
        case .sha1: mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: mac = Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: mac = Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let value = (UInt32(mac[offset] & 0x7f) << 24) | (UInt32(mac[offset + 1]) << 16) | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])
        // Kept to 1…9 digits: 10 overflowed UInt32 and crashed Ufolio (only 6 to 8 are ever saved, but a code
        // decoded from a file or a sync isn't checked again).
        let digits = min(max(digits, 1), 9)
        var modulus: UInt32 = 1
        for _ in 0..<digits { modulus *= 10 }
        let code = String(value % modulus)
        return String(repeating: "0", count: max(0, digits - code.count)) + code
    }

    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    /// Base32 as sites write secrets: case, spaces, dashes and padding don't matter.
    static func base32Decode(_ text: String) -> Data? {
        // Any kind of space: copied from a page, the groups often have non-breaking ones between them, and a good secret
        // was turned down.
        let cleaned = text.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "=" }
        guard !cleaned.isEmpty else { return nil }
        var bits = 0, value = 0
        var out = Data()
        for ch in cleaned {
            guard let index = alphabet.firstIndex(of: ch) else { return nil }
            value = (value << 5) | index
            bits += 5
            if bits >= 8 {
                out.append(UInt8((value >> (bits - 8)) & 0xff))
                bits -= 8
            }
        }
        // A secret shorter than 80 bits is almost always a typo, and too short to be safe anyway.
        return out.count >= 10 ? out : nil
    }

    static func base32Encode(_ data: Data) -> String {
        var out = ""
        var bits = 0, value = 0
        for byte in data {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { out.append(alphabet[(value << (5 - bits)) & 31]) }
        return out
    }

    // MARK: Kept in The Vault (off the main thread, only while it's unlocked)

    static func all() -> [OneTimeCode] { Vault.read().oneTimeCodes ?? [] }

    /// The codes for a site you're signing in to (its whole site, so "login.example.com" finds example.com's).
    static func codes(for host: String) -> [OneTimeCode] {
        // Without a port (a server on this Mac keeps its own): Domains.site takes a name with a colon whole, so the code
        // for login.example.com:8443 never came up on example.com:8443.
        // Same name, or one inside the other (a.com and login.a.com), "www." aside; never a neighbour (another
        // customer's mycorp.okta.com beside yours, where the whole site matched and your code went to their page).
        func bare(_ name: String) -> String {
            let plain = (PasswordVault.withoutPort(name) ?? name).lowercased()
            return plain.hasPrefix("www.") ? String(plain.dropFirst(4)) : plain
        }
        // The port has to match, as for passwords: another server on a different port of the same name was offered
        // (and filled) your code.
        func port(_ name: String) -> String { PasswordVault.withoutPort(name) != nil ? name.lastIndex(of: ":").map { String(name[$0...]) } ?? "" : "" }
        let wanted = bare(host), wantedPort = port(host)
        return all().filter { code in
            guard port(code.host) == wantedPort else { return false }
            let saved = bare(code.host)
            // The site itself and a name on it (a.com and login.a.com), either way round.
            return saved == wanted || (wanted.hasSuffix("." + saved) && Domains.site(wanted) == saved)
                || (saved.hasSuffix("." + wanted) && Domains.site(saved) == wanted)
        }
    }

    @discardableResult
    static func save(_ code: OneTimeCode) -> Bool {
        Vault.update { contents in
            var list = contents.oneTimeCodes ?? []
            if let i = list.firstIndex(where: { $0.id == code.id }) { list[i] = code } else { list.append(code) }
            contents.oneTimeCodes = list
        }
    }

    @discardableResult
    static func delete(_ id: UUID) -> Bool {
        Vault.update { $0.oneTimeCodes?.removeAll { $0.id == id } }
    }
}
