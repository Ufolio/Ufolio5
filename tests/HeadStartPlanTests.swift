import Foundation

func registerHeadStartPlanTests() {
    let u = { (s: String) in URL(string: s)! }
    test("Head Start warms the first six favourites in bar order, then most-visited sites") {
        let favs = (1...8).map { u("https://fav\($0).com/") }
        let frequent = [(u("https://news.example/"), 40.0), (u("https://mail.example/"), 25.0), (u("https://rare.example/"), 1.0)]
        let list = HeadStartPlan.warmList(favourites: favs, frequent: frequent)
        expect(list.map(\.host!) == ["fav1.com", "fav2.com", "fav3.com", "fav4.com", "fav5.com", "fav6.com", "news.example", "mail.example"],
               "six favourites, then sites visited often; rarely visited ones left out")
    }
    test("Head Start warms each site once, only over HTTPS, at most ten") {
        let favs = [u("https://a.com/"), u("https://www.a.com/x"), u("http://plain.com/"), u("https://b.com/")]
        let frequent = (1...20).map { (u("https://site\($0).org/"), Double(100 - $0)) }
        let list = HeadStartPlan.warmList(favourites: favs, frequent: frequent)
        expect(list.count == 10, "capped at ten")
        expect(list.prefix(2).map(\.host!) == ["a.com", "b.com"], "a.com once, plain HTTP skipped")
    }
}
