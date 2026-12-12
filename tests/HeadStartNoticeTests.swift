import Foundation

func registerHeadStartNoticeTests() {
    test("Head Start notice shows on every second instant open of a site") {
        let store = UserDefaults(suiteName: "test.headStartNotices.\(UUID())")!
        let shown = (1...5).map { _ in HeadStartNotices.recordOpen("google.com", store: store) }
        expect(shown == [false, true, false, true, false], "shown on opens 2 and 4")
    }
    test("Head Start notice counts each site on its own") {
        let store = UserDefaults(suiteName: "test.headStartNotices.\(UUID())")!
        _ = HeadStartNotices.recordOpen("google.com", store: store)
        expect(!HeadStartNotices.recordOpen("bbc.co.uk", store: store), "another site starts its own count")
        expect(HeadStartNotices.recordOpen("google.com", store: store), "google.com reaches two")
    }
    test("a muted site never shows the Head Start notice again") {
        let store = UserDefaults(suiteName: "test.headStartNotices.\(UUID())")!
        HeadStartNotices.mute("google.com", store: store)
        let shown = (1...4).map { _ in HeadStartNotices.recordOpen("google.com", store: store) }
        expect(!shown.contains(true), "muted: never shown")
        _ = HeadStartNotices.recordOpen("bbc.co.uk", store: store)
        expect(HeadStartNotices.recordOpen("bbc.co.uk", store: store), "other sites still show it")
    }
}
