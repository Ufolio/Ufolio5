import Foundation

/// Settings › Passwords › Keep The Vault unlocked: how long The Vault stays open once you've unlocked it.
/// By default only while you're at your Mac (15 minutes away, sleep or the screen locking locks it). The others keep it
/// open for a set time from unlocking, through sleep and the screen locking, so you unlock it once an hour, a day…:
/// handy, and not recommended, so Settings warns. Whatever's chosen, quitting Ufolio locks it (its key is only ever in memory).
enum VaultUnlockPeriod: String, CaseIterable, Identifiable {
    case away, hour, fourHours, eightHours, day
    var id: String { rawValue }

    var label: String {
        switch self {
        case .away: "Until you step away (recommended)"
        case .hour: "For 1 hour"
        case .fourHours: "For 4 hours"
        case .eightHours: "For 8 hours"
        case .day: "For a day"
        }
    }

    /// How long it stays open from unlocking; nil for "until you step away".
    var duration: TimeInterval? {
        switch self {
        case .away: nil
        case .hour: 3_600
        case .fourHours: 4 * 3_600
        case .eightHours: 8 * 3_600
        case .day: 24 * 3_600
        }
    }

    /// The shorter of what Ufolio's settings say and what's kept inside The Vault (nothing kept: until you step away).
    /// A longer time written into the settings alone, by anyone at the Mac, changes nothing.
    static var current: VaultUnlockPeriod {
        let set = VaultUnlockPeriod(rawValue: Prefs.string(Prefs.vaultUnlockPeriod)) ?? .away
        let sealed = Vault.sealedUnlockPeriod.flatMap(VaultUnlockPeriod.init(rawValue:)) ?? .away
        return (set.duration ?? 0) <= (sealed.duration ?? 0) ? set : sealed
    }

    /// Whether The Vault, unlocked at `unlockedAt`, should lock now. `idle`: seconds with no keyboard, mouse or trackpad.
    func shouldLock(unlockedAt: Date, now: Date, idle: TimeInterval, awayLimit: TimeInterval) -> Bool {
        guard let duration else { return idle >= awayLimit }
        return now.timeIntervalSince(unlockedAt) >= duration || now < unlockedAt   // a clock moved back doesn't keep it open
    }
    /// Sleep and the screen locking lock it only when it's kept for while you're at your Mac.
    var locksWithMac: Bool { duration == nil }
}
