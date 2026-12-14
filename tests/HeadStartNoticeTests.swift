import Foundation

func registerHeadStartNoticeTests() {
    test("a muted site never shows the Head Start notice again, and other sites still do") {
        let store = UserDefaults(suiteName: "test.headStartNotices.\(UUID())")!
        expect(!HeadStartNotices.isMuted("google.com", store: store), "nothing muted at first")
        HeadStartNotices.mute("google.com", store: store)
        HeadStartNotices.mute("google.com", store: store)
        expect(HeadStartNotices.isMuted("google.com", store: store), "muted")
        expect(!HeadStartNotices.isMuted("bbc.co.uk", store: store), "other sites aren't")
        expect(store.stringArray(forKey: "headStartNoticeMuted") == ["google.com"], "muted once, not twice")
    }
    test("Head Start counts a site as visited often from its history, wherever it was opened") {
        expect(HeadStartPlan.visitedOften(scores: [3.2]), "one page visited a lot")
        expect(HeadStartPlan.visitedOften(scores: [1.5, 1.0, 0.6]), "several pages add up")
        expect(!HeadStartPlan.visitedOften(scores: [1.0, 0.5]), "not yet often")
        expect(!HeadStartPlan.visitedOften(scores: []), "never visited")
    }
}

func registerNoticeTimingTests() {
    test("every notice stays 10 seconds") {
        let short = Notice(id: "a", kind: .milestone(1_000), title: "1,000 ads abducted", detail: "Nice.")
        let long = Notice(id: "c", kind: .milestone(1_000), title: "Title", detail: String(repeating: "word ", count: 200))
        expect(short.readingTime(buttons: 0) == 10 && long.readingTime(buttons: 2) == 10, "10 seconds, short or long")
    }
}

func registerArrivalSoundTests() {
    test("the arrival sound is the same every time, never clips, and ends on silence") {
        let first = ArrivalSound.samples(), second = ArrivalSound.samples()
        expect(first.left == second.left && first.right == second.right, "the same every time")
        expect(first.left.count == Int(ArrivalSound.rate * ArrivalSound.duration), "two and a half seconds or so")
        let peak = max(first.left.map(abs).max() ?? 0, first.right.map(abs).max() ?? 0)
        expect(peak > 0.2 && peak < 0.9, "heard, and never clipped (\(peak))")
        expect(abs(first.left.last ?? 1) < 0.001 && abs(first.right.last ?? 1) < 0.001, "ends on silence")
    }
}
