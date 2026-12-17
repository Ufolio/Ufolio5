import Foundation

func registerUfolioExtrasTests() {
    test("A milestone shows once, when the total first passes it") {
        let store = UserDefaults(suiteName: "test.milestones.\(UUID())")!
        expect(AbductionMilestones.check(total: 40, store: store) == nil, "nothing yet")
        expect(AbductionMilestones.check(total: 1_003, store: store) == 1_000, "the first thousand")
        expect(AbductionMilestones.check(total: 1_500, store: store) == nil, "only once")
        expect(AbductionMilestones.check(total: 10_020, store: store) == 10_000, "the next one")
    }
    test("Someone who already blocked a lot isn't shown old milestones") {
        let store = UserDefaults(suiteName: "test.milestones.\(UUID())")!
        expect(AbductionMilestones.check(total: 54_000, store: store) == nil, "the first check only remembers where you are")
        expect(AbductionMilestones.check(total: 100_001, store: store) == 100_000, "then the next one shows")
    }
    test("After the blocked count is reset, the milestones come round again") {
        let store = UserDefaults(suiteName: "test.milestones.\(UUID())")!
        _ = AbductionMilestones.check(total: 12_000, store: store)
        expect(AbductionMilestones.check(total: 0, store: store) == nil, "the reset itself is quiet")
        expect(AbductionMilestones.check(total: 1_004, store: store) == 1_000, "the first thousand again")
    }
    test("World UFO Day is 2 July, wherever you are") {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let day = calendar.date(from: DateComponents(year: 2027, month: 7, day: 2, hour: 9))!
        let before = calendar.date(from: DateComponents(year: 2027, month: 7, day: 1, hour: 23))!
        expect(UFODay.isToday(day, calendar: calendar), "2 July")
        expect(!UFODay.isToday(before, calendar: calendar), "1 July")
    }
}
