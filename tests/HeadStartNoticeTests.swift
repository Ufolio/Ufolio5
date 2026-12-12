import Foundation

func registerHeadStartNoticeTests() {
    test("Head Start notice shows on every sixth instant open of a site") {
        let store = UserDefaults(suiteName: "test.headStartNotices.\(UUID())")!
        let shown = (1...13).map { _ in HeadStartNotices.recordOpen("google.com", store: store) }
        expect(shown == [false, false, false, false, false, true, false, false, false, false, false, true, false], "shown on opens 6 and 12")
    }
    test("Head Start notice counts each site on its own") {
        let store = UserDefaults(suiteName: "test.headStartNotices.\(UUID())")!
        for _ in 1...5 { _ = HeadStartNotices.recordOpen("google.com", store: store) }
        expect(!HeadStartNotices.recordOpen("bbc.co.uk", store: store), "another site starts its own count")
        expect(HeadStartNotices.recordOpen("google.com", store: store), "google.com reaches six")
    }
}
