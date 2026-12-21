import Foundation

func registerPerformanceModeTests() {
    test("Cruise is the default, and Low Power Mode always glides") {
        expect(PerformanceMode.effective(chosen: "", lowPower: false) == .cruise, "nothing chosen: Cruise")
        expect(PerformanceMode.effective(chosen: "warp", lowPower: false) == .warp, "Warp as chosen")
        expect(PerformanceMode.effective(chosen: "warp", lowPower: true) == .glide, "Low Power Mode: Glide")
        expect(PerformanceMode.effective(chosen: "nonsense", lowPower: false) == .cruise, "unknown: Cruise")
    }
    test("Warp keeps the most awake and Glide the least") {
        expect(PerformanceMode.warp.keepAwake > PerformanceMode.cruise.keepAwake, "Warp keeps more tabs awake")
        expect(PerformanceMode.cruise.keepAwake > PerformanceMode.glide.keepAwake, "Glide keeps fewer")
        expect(PerformanceMode.warp.lightSleepAfter > PerformanceMode.glide.lightSleepAfter, "Glide frees memory sooner")
        expect(PerformanceMode.warp.memoryShare < PerformanceMode.glide.memoryShare, "Warp may use a bigger share")
        expect(PerformanceMode.warp.headStart && !PerformanceMode.glide.headStart, "no preloading in Glide")
        expect(PerformanceMode.warp.keptInWindow > PerformanceMode.glide.keptInWindow, "Warp keeps more pages ready in the window")
        for mode in PerformanceMode.allCases {
            expect(mode.keptInWindow >= 3 && mode.keptInWindow <= mode.keepAwake, "\(mode): no fewer than before, and only awake tabs")
        }
        expect(PerformanceMode.glide.pausesBackgroundMedia && !PerformanceMode.warp.pausesBackgroundMedia, "Glide pauses background media")
    }
    test("Glide puts background tabs to sleep within 15 minutes, but Never stays never") {
        expect(PerformanceMode.glide.sleepAfter(minutes: 60) == 15, "an hour becomes 15 minutes")
        expect(PerformanceMode.glide.sleepAfter(minutes: 5) == 5, "sooner choices stay")
        expect(PerformanceMode.glide.sleepAfter(minutes: 0) == 0, "Never is respected")
        expect(PerformanceMode.warp.sleepAfter(minutes: 60) == 60, "Warp keeps your choice")
    }
    test("the automatic memory limit follows the mode's share") {
        let gb = MemoryLimit.gigabyte
        expect(MemoryLimit.bytes(chosenGB: 0, installed: 24 * gb, share: PerformanceMode.warp.memoryShare) == 8 * gb, "Warp: a third")
        expect(MemoryLimit.bytes(chosenGB: 3, installed: 24 * gb, share: PerformanceMode.glide.memoryShare) == 3 * gb, "your own limit wins")
    }
}
