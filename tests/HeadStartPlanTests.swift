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
    test("links are fetched early only on sites whose pages may be kept") {
        for (cache, vary) in [("max-age=300, must-revalidate", nil), ("public, max-age=29, s-maxage=30", "Accept-Encoding, Cookie"), ("private, max-age=10", nil)] as [(String, String?)] {
            expect(LinkAhead.isReusable(cacheControl: cache, vary: vary), "kept: \(cache)")
        }
        for (cache, vary) in [(nil, nil), ("private; max-age=0", nil), ("no-cache, max-age=60", nil), ("max-age=60, no-store", nil), ("s-maxage=900", nil),
                              ("stale-while-revalidate=60", nil), ("max-age=5", nil), ("max-age=300, public", "Accept"), ("max-age=300", "*")] as [(String?, String?)] {
            expect(!LinkAhead.isReusable(cacheControl: cache, vary: vary), "asked for twice: \(cache ?? "nothing said") \(vary ?? "")")
        }
    }
    test("links that do something, or lead to a file, are never fetched early") {
        for page in ["https://a.com/news/story-1", "https://a.com/", "https://a.com/story.html?page=2"] { expect(LinkAhead.mayFetch(u(page)), page) }
        for other in ["http://a.com/news", "https://a.com/log-out", "https://a.com/shop?add-to-cart=12", "https://a.com/basket", "https://a.com/item?vote=up",
                      "https://a.com/app.dmg", "https://a.com/paper.pdf", "https://a.com/account/delete", "https://me@a.com/news"] {
            expect(!LinkAhead.mayFetch(u(other)), other)
        }
    }
}
