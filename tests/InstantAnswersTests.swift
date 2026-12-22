import Foundation

func registerInstantAnswersTests() {
    test("Instant answers: sums, worked out on this Mac") {
        expect(InstantAnswers.answer("12*(3+4)")?.copy == "84", "brackets first")
        expect(InstantAnswers.answer("2^10")?.copy == "1,024", "powers, grouped in thousands")
        expect(InstantAnswers.answer("0.1+0.2")?.copy == "0.3", "no floating-point noise")
        expect(InstantAnswers.answer("15% of 80")?.copy == "12", "a percentage of something")
        expect(InstantAnswers.answer("10 ÷ 4")?.copy == "2.5", "the division sign")
        expect(InstantAnswers.answer("1/0") == nil, "nothing for dividing by nought")
        for notASum in ["2026-12-21", "555-0172", "42", "-7", "covid-19", "c++", "what is 2+2 really", "((((1"] {
            expect(InstantAnswers.answer(notASum) == nil, "not a sum: \(notASum)")
        }
        let deep = String(repeating: "(", count: 500) + "1" + String(repeating: ")", count: 500)
        expect(InstantAnswers.answer(deep) == nil, "too deep is no answer, not a crash")
        expect(InstantAnswers.answer("-2^2")?.copy == "-4", "a power before the minus sign")
        expect(InstantAnswers.answer("2^-1")?.copy == "0.5", "a negative power")
        expect(InstantAnswers.answer("1,5*2")?.copy == "3", "a decimal comma")
        expect(InstantAnswers.answer("1,000*2")?.copy == "2,000", "a comma between thousands")
        expect(InstantAnswers.answer("1,234,567+1")?.copy == "1,234,568", "two of them")
        expect(InstantAnswers.answer("1.000,50+1") == nil, "thousands with points: no answer, not a wrong one")
        for date in ["21/12/2026", "12-21-2026"] { expect(InstantAnswers.answer(date) == nil, "a date isn't a sum: \(date)") }
    }

    test("Instant answers: units") {
        expect(InstantAnswers.answer("5 km in miles")?.answer == "3.10686 miles", "kilometres to miles")
        expect(InstantAnswers.answer("100f to c")?.copy == "37.7778", "fahrenheit to celsius, no space")
        expect(InstantAnswers.answer("0 c in f")?.copy == "32", "celsius to fahrenheit")
        expect(InstantAnswers.answer("3.5 lb in kg")?.copy == "1.58757", "pounds to kilograms")
        expect(InstantAnswers.answer("2 pints in ml")?.copy == "1,136.52", "British pints")
        expect(InstantAnswers.answer("5 km in kg") == nil, "nothing between different kinds")
        expect(InstantAnswers.answer("1,000 km in miles")?.answer == "621.371 miles", "a number grouped in thousands")
        expect(InstantAnswers.answer("0,500 kg in g")?.copy == "500", "a half, not five hundred")
        expect(InstantAnswers.answer("1 mile in mm")?.copy == "1,609,344", "big answers kept exact")
        expect(InstantAnswers.answer("5 apples in pears") == nil, "nothing for unknown units")
    }

    test("Instant answers: the time somewhere") {
        let noon = Date(timeIntervalSince1970: 1_798_200_000)   // a fixed moment
        let tokyo = InstantAnswers.time("time in tokyo", now: noon, locale: Locale(identifier: "en_GB"))
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_GB"); clock.timeZone = TimeZone(identifier: "Asia/Tokyo"); clock.setLocalizedDateFormatFromTemplate("jjmm")
        expect(tokyo?.answer == clock.string(from: noon) && tokyo?.detail.hasPrefix("Tokyo") == true, "Tokyo's time")
        expect(InstantAnswers.time("new york time", now: noon)?.detail.hasPrefix("New York") == true, "a place with a space, the other way round")
        expect(InstantAnswers.time("what time is it in uk?", now: noon) != nil, "a country")
        expect(InstantAnswers.time("time in narnia", now: noon) == nil, "nowhere known")
        expect(InstantAnswers.answer("prime time") == nil, "not a place")
    }
}

func registerPagePeekTests() {
    test("Search preview: answers and results read from the page") {
        let json = #"{"answer":" 12,742 km ","summary":"","results":[{"title":"Earth - Wikipedia","url":"https://en.wikipedia.org/wiki/Earth","snippet":"Earth is the third planet"},{"title":"","url":"https://x.test","snippet":""},{"title":"Bad","url":"javascript:alert(1)","snippet":""},{"title":"NASA","url":"https://www.nasa.gov/earth","snippet":"Facts"}]}"#
        let peek = PagePeek.read(json)
        expect(peek.answer == "12,742 km", "the answer, trimmed")
        expect(peek.results.map(\.title) == ["Earth - Wikipedia", "NASA"], "no empty titles, only web addresses")
        expect(peek.results.last?.site == "nasa.gov", "the site without www")
        expect(PagePeek.read("not json") == PagePeek(), "nothing from nonsense")
    }
}
