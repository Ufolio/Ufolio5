import Foundation

func registerForceFieldStatsTests() {
    let cal = Calendar(identifier: .gregorian)
    func day(_ d: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: 12))! }

    test("force field: today and this week from day counts") {
        var daily: [String: Int] = [:]
        daily = BlockStats.adding(5, to: daily, on: day(1))    // 10 days before: pruned
        daily = BlockStats.adding(3, to: daily, on: day(6))
        daily = BlockStats.adding(4, to: daily, on: day(11))
        daily = BlockStats.adding(2, to: daily, on: day(11))
        expect(BlockStats.today(daily, now: day(11)) == 6, "today (\(BlockStats.today(daily, now: day(11))))")
        expect(BlockStats.week(daily, now: day(11)) == 9, "week (\(BlockStats.week(daily, now: day(11))))")
        expect(daily.count == 2, "old days pruned (\(daily))")
    }
    test("force field: the All Time tile names the year when counting began in another one") {
        let earlier = cal.date(from: DateComponents(year: 2025, month: 3, day: 3, hour: 12))!
        expect(ForceFieldPanel.since(earlier, now: day(11), calendar: cal).contains("2025"), "last year's date has its year")
        expect(!ForceFieldPanel.since(day(1), now: day(11), calendar: cal).contains("2026"), "this year's doesn't")
    }
}
