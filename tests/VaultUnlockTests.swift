import Foundation

func registerVaultUnlockTests() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    test("The Vault, kept until you step away, locks after 15 minutes idle whatever the time") {
        let p = VaultUnlockPeriod.away
        expect(!p.shouldLock(unlockedAt: t0, now: t0 + 86_400 * 3, idle: 60, awayLimit: 900), "in use for days: open")
        expect(p.shouldLock(unlockedAt: t0, now: t0 + 1_000, idle: 900, awayLimit: 900), "15 minutes away: locks")
        expect(p.locksWithMac, "sleep and the screen locking lock it")
    }
    test("The Vault kept for a set time locks when that time's up, idle or not") {
        expect(!VaultUnlockPeriod.hour.shouldLock(unlockedAt: t0, now: t0 + 3_599, idle: 3_000, awayLimit: 900), "away but within the hour")
        expect(VaultUnlockPeriod.hour.shouldLock(unlockedAt: t0, now: t0 + 3_600, idle: 0, awayLimit: 900), "the hour's up")
        expect(!VaultUnlockPeriod.day.shouldLock(unlockedAt: t0, now: t0 + 86_399, idle: 50_000, awayLimit: 900), "within the day")
        expect(VaultUnlockPeriod.day.shouldLock(unlockedAt: t0, now: t0 + 86_400, idle: 0, awayLimit: 900), "a day on")
        expect(VaultUnlockPeriod.fourHours.shouldLock(unlockedAt: t0, now: t0 - 60, idle: 0, awayLimit: 900), "a clock moved back locks it")
        expect(VaultUnlockPeriod.allCases.filter { !$0.locksWithMac }.count == 4, "every set time outlasts sleep")
        expect(VaultUnlockPeriod(rawValue: "nonsense") == nil, "an unknown value isn't a period (current falls back to away)")
    }
}
