import Foundation

func registerMemoryLimitTests() {
    let gb = MemoryLimit.gigabyte
    test("the memory limit is your choice, or a quarter of the Mac's memory and at least 1 GB") {
        expect(MemoryLimit.bytes(chosenGB: 2, installed: 16 * gb) == 2 * gb, "chosen 2 GB")
        expect(MemoryLimit.bytes(chosenGB: 0, installed: 16 * gb) == 4 * gb, "automatic: a quarter of 16 GB")
        expect(MemoryLimit.bytes(chosenGB: 0, installed: 2 * gb) == gb, "automatic: never under 1 GB")
    }
    test("over the limit, the biggest longest-idle tabs sleep until Ufolio is back under") {
        let mb: UInt64 = 1_048_576
        let tabs: [(id: String, bytes: UInt64, idle: TimeInterval)] = [
            ("A", 1536 * mb, 60), ("B", 205 * mb, 3600), ("C", 819 * mb, 600),
        ]
        expect(MemoryLimit.toSleep(tabs, total: 5 * gb, limit: 4 * gb) == ["B", "C"], "B then C frees the 1 GB over")
        expect(MemoryLimit.toSleep(tabs, total: 3 * gb, limit: 4 * gb).isEmpty, "under the limit: nothing sleeps")
        expect(!MemoryLimit.isNear(total: 3 * gb, limit: 4 * gb) && MemoryLimit.isNear(total: 4 * gb - gb / 2, limit: 4 * gb), "near the limit from four fifths of it")
    }
    test("Light Sleep frees background tabs idle half an hour, once, never one sharing a busy page's process") {
        let tabs: [LightSleep.Tab<String>] = [
            .init(id: "idle", idle: 1900, pid: 10, busy: false, releasedThisSpell: false),
            .init(id: "recent", idle: 600, pid: 11, busy: false, releasedThisSpell: false),
            .init(id: "done", idle: 4000, pid: 12, busy: false, releasedThisSpell: true),
            .init(id: "playing", idle: 4000, pid: 13, busy: true, releasedThisSpell: false),
            .init(id: "sharing", idle: 4000, pid: 13, busy: false, releasedThisSpell: false),
        ]
        expect(LightSleep.due(tabs) == ["idle"], "only the idle tab with its own quiet process")
        expect(LightSleep.due(tabs, alsoBusy: [10]).isEmpty, "a process busy in another window is left alone too")
    }
}
