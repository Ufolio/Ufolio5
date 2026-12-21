import Foundation
import CryptoKit

/// Ufolio Sync's encryption: every Mac's file in iCloud Drive is sealed (AES-256-GCM), so only
/// your own Macs can read your bookmarks, history and tabs, not anyone who can see iCloud Drive.
///
/// The key comes from a pairing code (`K7QD-3MXP-9WTA-HF2R`, 80 random bits) that the first Mac
/// makes. Each other Mac asks for it once. iCloud Drive holds only a random salt and a sealed
/// check value (`pairing.json`), which tell whether a typed code is right and give the code away
/// to no one. The code itself stays on each Mac, in Ufolio's support folder, readable only by
/// your Mac account (Ufolio isn't signed in a way that lets it use iCloud Keychain).
///
/// Plain (unsealed) files aren't read once this Mac has a key: anyone who can write to iCloud
/// Drive (icloud.com, another app) could otherwise plant one that turns off your protections.
enum SyncLock {
    /// Every sealed file starts with this.
    static let magic = Data("UFSYNC1\n".utf8)

    enum State {
        /// Paired: files are sealed and opened with this key.
        case ready(SymmetricKey)
        /// Your other Macs already sync with a code this Mac doesn't have yet.
        case needsCode
        /// iCloud is still bringing the pairing file down: try again shortly.
        case waiting
        /// Your other Macs' files are here but not their pairing, and this Mac has no code: it never makes a second
        /// pairing by itself, which would unpair them all.
        case waitingForMacs
    }

    private struct Pairing: Codable {
        var version = 1
        var salt: String    // base64
        var check: String   // base64: a known phrase sealed with the key
    }

    private static let checkPhrase = Data("ufolio-sync-check".utf8)
    /// Crockford's base32: no I, L, O or U, so the code can't be misread.
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static var codeFile: URL { AppPaths.support.appendingPathComponent("sync-pairing-code") }
    private static func pairingFile(in folder: URL) -> URL { folder.appendingPathComponent("pairing.json") }

    // MARK: The code

    /// This Mac's pairing code, once it has one (shown in Ufolio Sync to pair your other Macs).
    static var code: String? {
        (try? String(contentsOf: codeFile, encoding: .utf8)).flatMap { normalized($0) }
    }

    @discardableResult
    private static func save(_ code: String, to file: URL = codeFile) -> Bool {
        writePrivately(Data(code.utf8), to: file)
    }

    /// Written to a new file made 0600 in the same folder, then renamed over the old one (still atomic). Written
    /// atomically and only then set to 0600, the code could be read by other accounts on this Mac for a moment, and
    /// for good had setting the permissions failed.
    @discardableResult
    private static func writePrivately(_ data: Data, to file: URL) -> Bool {
        let temp = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent)-\(UUID().uuidString)")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let written = data.withUnsafeBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return true }   // nothing to write
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, base + offset, buffer.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
        let synced = written && fsync(fd) == 0
        Darwin.close(fd)
        guard synced, Darwin.rename(temp.path, file.path) == 0 else {
            unlink(temp.path)
            return false
        }
        return true
    }

    static func newCode() -> String {
        group(String(randomBytes(16).map { alphabet[Int($0) % 32] }))   // 256 is a multiple of 32: no bias
    }

    /// Secure random bytes. The system's answer was ignored: had it failed, every code was "0000-0000-0000-0000" and
    /// every salt zeros, a key anyone could work out.
    private static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            var system = SystemRandomNumberGenerator()   // arc4random: secure too
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &system) }
        }
        return bytes
    }

    /// A typed code, tidied: any case, spaces or dashes, O for 0 and I or L for 1.
    static func normalized(_ typed: String) -> String? {
        var chars: [Character] = []
        for c in typed.uppercased() {
            switch c {
            case "O": chars.append("0")
            case "I", "L": chars.append("1")
            case _ where alphabet.contains(c): chars.append(c)
            case " ", "-", "\n", "\t": continue
            default: return nil
            }
        }
        return chars.count == 16 ? group(String(chars)) : nil
    }

    private static func group(_ s: String) -> String {
        stride(from: 0, to: s.count, by: 4).map { i -> String in
            let start = s.index(s.startIndex, offsetBy: i)
            return String(s[start..<s.index(start, offsetBy: 4)])
        }.joined(separator: "-")
    }

    private static func key(code: String, salt: Data) -> SymmetricKey {
        // The code is already 80 random bits, so a quick derivation is enough (nothing to guess).
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(code.utf8)), salt: salt,
                               info: Data("Ufolio Sync v1".utf8), outputByteCount: 32)
    }

    /// Whether a pairing could be a real one (some code would open it), as against junk.
    private static func isWellFormed(_ pairing: Pairing) -> Bool {
        guard let salt = Data(base64Encoded: pairing.salt), !salt.isEmpty, let check = Data(base64Encoded: pairing.check) else { return false }
        return (try? AES.GCM.SealedBox(combined: check)) != nil
    }

    /// The last pairing this Mac's code opened, kept beside the code (never in iCloud Drive).
    private static func lastGoodFile(for codeFile: URL) -> URL { codeFile.appendingPathExtension("pairing") }

    private static func opens(_ pairing: Pairing, with code: String) -> SymmetricKey? {
        guard let salt = Data(base64Encoded: pairing.salt), let check = Data(base64Encoded: pairing.check),
              let box = try? AES.GCM.SealedBox(combined: check) else { return nil }
        let key = key(code: code, salt: salt)
        return (try? AES.GCM.open(box, using: key)) == checkPhrase ? key : nil
    }

    // MARK: Pairing

    /// How long a Mac with no code waits on an empty folder before making the first pairing.
    static let firstPairingWait: TimeInterval = 60
    /// How long a paired Mac waits for a new pairing after its own has gone, before putting it back.
    static let pairingGoneWait: TimeInterval = 600
    /// When each folder was first seen empty by a Mac with no code (or its pairing gone).
    private static var emptySince: [String: Date] = [:]

    /// Before each sync round. The first Mac to sync makes the code; the others need it typed.
    static func state(in folder: URL, codeFile: URL = codeFile, now: Date = Date()) -> State {
        let url = pairingFile(in: folder)
        let saved = (try? String(contentsOf: codeFile, encoding: .utf8)).flatMap { normalized($0) }
        let lastGood = lastGoodFile(for: codeFile)
        // A pairing is a few hundred bytes: a huge file put in its place is taken as a damaged one, not read in whole
        // every round.
        let huge = ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > 65_536
        // The wait for a missing pairing starts afresh each time it goes: a time left from an earlier gap made the next
        // one count as over at once, and this Mac wrote its old pairing over another Mac's Set Up New Sync.
        if FileManager.default.fileExists(atPath: url.path) { emptySince[folder.path] = nil }
        if let data = huge ? Data() : (try? Data(contentsOf: url)) {
            let pairing = try? JSONDecoder().decode(Pairing.self, from: data)
            if let pairing, let saved, let key = opens(pairing, with: saved) {
                if (try? Data(contentsOf: lastGood)) != data { try? data.write(to: lastGood, options: .atomic) }
                return .ready(key)
            }
            // A damaged or foreign file (not a pairing at all) would stop Sync on every Mac: this
            // one carries on with the last pairing that opened. A real new pairing (Set Up New
            // Sync on another Mac) still asks for its code.
            if pairing.map(isWellFormed) != true, let saved, let old = try? Data(contentsOf: lastGood),
               let before = try? JSONDecoder().decode(Pairing.self, from: old), let key = opens(before, with: saved) {
                NSLog("Ufolio: Sync's pairing.json couldn't be read as a pairing; carrying on with this Mac's last good one")
                return .ready(key)
            }
            return .needsCode
        }
        // There but not readable just now (iCloud mid-download, or locked): wait. It fell through to "no pairing
        // yet" and, in time, a new pairing was written over the real one, unpairing every other Mac.
        if FileManager.default.fileExists(atPath: url.path) { return .waiting }
        // Not downloaded yet ("…/.pairing.json.icloud"): ask for it, and wait.
        let placeholder = folder.appendingPathComponent(".pairing.json.icloud")
        if FileManager.default.fileExists(atPath: placeholder.path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            return .waiting
        }
        // A new Mac sees an empty folder: iCloud may not have listed your other Macs' files yet.
        // Wait a while before making a pairing, but not for ever (it may be the first Mac).
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // A Mac that was paired and finds the pairing gone: another Mac has most likely just run Set Up New Sync
        // (which clears the folder, then writes a new pairing). Writing one straight away with the old code would
        // undo that, so it waits for the new one; only if none comes does it put its own back.
        let vanished = saved != nil && FileManager.default.fileExists(atPath: lastGood.path)
        // Other Macs already sync here, but their pairing hasn't arrived: a new one written now would go over it and
        // unpair every one of them. Only you can start afresh (Set Up New Sync, in Settings › Sync).
        if saved == nil, names.contains(where: { $0.hasSuffix(".json") || $0.hasSuffix(".json.icloud") }) {
            emptySince[folder.path] = nil
            return .waitingForMacs
        }
        let empty = saved == nil
        if vanished || empty {
            // A clock set back since: counted from now, or the wait lasted until the clock caught up again (days, perhaps).
            let since = min(emptySince[folder.path] ?? now, now)
            emptySince[folder.path] = since
            if now.timeIntervalSince(since) < (vanished ? pairingGoneWait : firstPairingWait) { return .waiting }
        }
        emptySince[folder.path] = nil
        // Its own pairing just as it was. One made afresh from the same code has a new salt, so a new key: no Mac could
        // open the files already there until each was written again.
        if let saved, let old = try? Data(contentsOf: lastGood), let before = try? JSONDecoder().decode(Pairing.self, from: old),
           let key = opens(before, with: saved) {
            return (try? old.write(to: url, options: .atomic)) != nil ? .ready(key) : .waiting
        }
        // No pairing yet: this Mac starts it (keeping its code if it had one).
        let code = saved ?? newCode()
        let salt = randomBytes(16)
        let key = key(code: code, salt: Data(salt))
        guard let check = try? AES.GCM.seal(checkPhrase, using: key).combined,
              let data = try? JSONEncoder().encode(Pairing(salt: Data(salt).base64EncodedString(), check: check.base64EncodedString())) else { return .waiting }
        // The code is kept here first: stopped between the two, the pairing was in iCloud with no
        // code left on any Mac to join it.
        save(code, to: codeFile)
        // Not kept (a full disk, say): no pairing either, or no Mac would have the code to it.
        guard (try? String(contentsOf: codeFile, encoding: .utf8)).flatMap({ normalized($0) }) == normalized(code) else { return .waiting }
        guard (try? data.write(to: url, options: .atomic)) != nil else { return .waiting }
        try? data.write(to: lastGood, options: .atomic)
        return .ready(key)
    }

    /// A code typed on this Mac: kept if it opens your other Macs' pairing.
    static func pair(with typed: String, in folder: URL) -> Bool {
        // Not read whole when it's far bigger than a pairing can be, as in `state`.
        let file = pairingFile(in: folder)
        guard ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) <= 65_536 else { return false }
        guard let code = normalized(typed), let data = try? Data(contentsOf: file),
              let pairing = try? JSONDecoder().decode(Pairing.self, from: data), opens(pairing, with: code) != nil else { return false }
        // Not kept (a full disk, say): it said paired, and the next round asked for the code again.
        return save(code)
    }

    // MARK: Starting over

    /// When each of your other Macs last synced (newest first), from its file's date: its name is
    /// sealed, so it shows once this Mac is paired.
    static func macs(in folder: URL, except me: String) -> [Date] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.compactMap { url -> Date? in
            var name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(7)) }   // not downloaded yet
            // "x 2.json" is iCloud's conflict copy of a Mac's file, not another Mac.
            guard name.hasSuffix(".json"), !name.contains(" "), name != "pairing.json", name != me + ".json" else { return nil }
            return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
        .sorted(by: >)
    }

    /// Set Up New Sync: the old pairing and every Mac's sealed file go, and this Mac gets a new
    /// code (the next sync round seals with it). Your other Macs then ask for the new code.
    static func startOver(in folder: URL, codeFile: URL = codeFile) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.lastPathComponent.hasSuffix(".json") || url.lastPathComponent.hasSuffix(".json.icloud") {
            try? FileManager.default.removeItem(at: url)
        }
        // The old pairing goes from here too: this Mac is starting afresh, not waiting for its old pairing back.
        try? FileManager.default.removeItem(at: lastGoodFile(for: codeFile))
        // The new code not kept: the old one went on, sealed into the new pairing, and every Mac you meant to unpair
        // could still join. With none, the next round makes a new code (and keeps it) before any pairing.
        if !save(newCode(), to: codeFile) { try? FileManager.default.removeItem(at: codeFile) }
    }

    // MARK: Files

    static func seal(_ data: Data, with key: SymmetricKey) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key).combined else { throw CocoaError(.fileWriteUnknown) }
        return magic + combined
    }

    static func isSealed(_ data: Data) -> Bool { data.starts(with: magic) }

    /// A file's JSON: opened if sealed (nil if this key can't). A plain one is refused once there's
    /// a key: only your Macs can seal, and anyone with iCloud Drive access can write plain JSON.
    /// (Sync only reads other Macs' files once paired, so in practice plain files are never read.)
    static func open(_ data: Data, with key: SymmetricKey?) -> Data? {
        guard isSealed(data) else { return key == nil ? data : nil }
        guard let key, let box = try? AES.GCM.SealedBox(combined: data.dropFirst(magic.count)) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }
}
