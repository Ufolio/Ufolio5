import Foundation

func registerNoticeTests() {
    test("an update is announced only once it's downloaded, and not after it's dismissed") { MainActor.assumeIsolated {
        let board = NoticeBoard()
        expect(board.readyUpdate == nil, "nothing to install")
        board.update = .init(version: "5.1", progress: 0.4)
        expect(board.readyUpdate == nil, "still downloading: quiet")
        board.update = .init(version: "5.1", progress: 1)
        expect(board.readyUpdate?.version == "5.1", "ready: announced")
        board.dismissUpdate()
        expect(board.readyUpdate == nil, "dismissed until the next launch")
    } }
    test("the update notice names the version and has its own id") {
        let notice = Notice.update(version: "5.1")
        expect(notice.title == "Ufolio 5.1 is ready to install", "title")
        expect(notice.id == "update:5.1", "one notice per version")
        expect(notice.kind == .update(version: "5.1"), "kind")
    }
}
