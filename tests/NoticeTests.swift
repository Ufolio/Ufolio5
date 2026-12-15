import Combine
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
        let notice = Notice.update(version: "5.1", installsOn: nil)
        expect(notice.title == "Ufolio 5.1 is ready to install", "title")
        expect(notice.id == "update:5.1", "one notice per version")
        expect(notice.kind == .update(version: "5.1"), "kind")
    }
}

func registerMilestoneNoticeTests() {
    test("milestone notices are allowed until muted, then quiet for a day") {
        let store = UserDefaults(suiteName: "test.milestones.\(UUID())")!
        let now = Date(timeIntervalSince1970: 1_000_000)
        expect(AbductionMilestones.noticesAllowed(now: now, store: store), "allowed by default")
        AbductionMilestones.mute(now: now, store: store)
        expect(!AbductionMilestones.noticesAllowed(now: now.addingTimeInterval(3_600), store: store), "quiet an hour later")
        expect(!AbductionMilestones.noticesAllowed(now: now.addingTimeInterval(86_399), store: store), "quiet just before a day")
        expect(AbductionMilestones.noticesAllowed(now: now.addingTimeInterval(86_400), store: store), "back after a day")
    }
    test("Turn Off stops milestone notices until switched back on") {
        let store = UserDefaults(suiteName: "test.milestones.\(UUID())")!
        AbductionMilestones.turnOff(store: store)
        expect(!AbductionMilestones.noticesAllowed(now: Date().addingTimeInterval(86_400 * 30), store: store), "still off a month later")
        store.set(true, forKey: Prefs.milestoneNotices)
        expect(AbductionMilestones.noticesAllowed(store: store), "on again from Settings")
    }
}

func registerUpdateNoticeWatchTests() {
    test("a window watching the board hears the moment an update is ready") { MainActor.assumeIsolated {
        let board = NoticeBoard()
        var heard: [String?] = []
        let watch = board.$update.combineLatest(board.$updateDismissed)
            .map { update, dismissed in NoticeBoard.ready(update, dismissed: dismissed)?.version }
            .removeDuplicates()
            .sink { heard.append($0) }
        board.update = .init(version: "5.1", progress: 0.99)
        board.update = .init(version: "5.1", progress: 1)
        expect(heard.last == "5.1", "ready is heard at once, not one change late (heard \(heard))")
        board.dismissUpdate()
        expect(heard.last == .some(nil), "dismissing it is heard at once")
        watch.cancel()
    } }
}
