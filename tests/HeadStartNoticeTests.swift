import Foundation

func registerHeadStartNoticeTests() {
    test("Head Start notice shows on a site's first instant open, then every third") {
        let store = UserDefaults(suiteName: "test.headStartNotices.\(UUID())")!
        let shown = (1...7).map { _ in HeadStartNotices.recordOpen("google.com", store: store) }
        expect(shown == [true, false, false, true, false, false, true], "shown on opens 1, 4 and 7")
    }
    test("Head Start notice counts each site on its own") {
        let store = UserDefaults(suiteName: "test.headStartNotices.\(UUID())")!
        _ = HeadStartNotices.recordOpen("google.com", store: store)
        expect(HeadStartNotices.recordOpen("bbc.co.uk", store: store), "another site starts its own count")
        expect(!HeadStartNotices.recordOpen("google.com", store: store), "google.com's second open is quiet")
    }
    test("a muted site never shows the Head Start notice again") {
        let store = UserDefaults(suiteName: "test.headStartNotices.\(UUID())")!
        HeadStartNotices.mute("google.com", store: store)
        let shown = (1...4).map { _ in HeadStartNotices.recordOpen("google.com", store: store) }
        expect(!shown.contains(true), "muted: never shown")
        expect(HeadStartNotices.recordOpen("bbc.co.uk", store: store), "other sites still show it")
    }
    test("Head Start counts a site as visited often from its history, wherever it was opened") {
        expect(HeadStartPlan.visitedOften(scores: [3.2]), "one page visited a lot")
        expect(HeadStartPlan.visitedOften(scores: [1.5, 1.0, 0.6]), "several pages add up")
        expect(!HeadStartPlan.visitedOften(scores: [1.0, 0.5]), "not yet often")
        expect(!HeadStartPlan.visitedOften(scores: []), "never visited")
    }
}
