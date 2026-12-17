import Foundation

func registerFeatureTests() {
    test("Extensions: an extension's own Chrome Web Store page offers to add it, nothing else does") {
        let id = "cjpalhdlnbpafiamejdnhcphjbkeiagm"
        expect(WebStoreLink.pageID(URL(string: "https://chromewebstore.google.com/detail/ublock-origin/\(id)")!) == id, "the store's page")
        expect(WebStoreLink.pageID(URL(string: "https://chromewebstore.google.com/detail/\(id)?hl=en")!) == id, "with a query")
        expect(WebStoreLink.pageID(URL(string: "https://chrome.google.com/webstore/detail/x/\(id)")!) == id, "the old store")
        expect(WebStoreLink.pageID(URL(string: "https://chromewebstore.google.com/category/extensions")!) == nil, "a list")
        expect(WebStoreLink.pageID(URL(string: "https://example.com/detail/\(id)")!) == nil, "another site")
        expect(WebStoreLink.pageID(URL(string: "http://chromewebstore.google.com/detail/\(id)")!) == nil, "not https")
    }

    test("suggestion addresses for each search engine") {
        expect(SearchEngine.google.suggestionURL("a+b c")?.absoluteString == "https://suggestqueries.google.com/complete/search?client=firefox&q=a%2Bb%20c", "google, + encoded")
        expect(SearchEngine.duckduckgo.suggestionURL("x")?.host == "duckduckgo.com", "ddg")
        expect(SearchEngine.allCases.allSatisfy { $0.suggestionURL("x") != nil }, "every engine")
    }
    test("search engine replies are read as a list") {
        let data = #"["swi",["swift","swiss"],[],{}]"#.data(using: .utf8)!
        expect(SearchEngine.parseSuggestions(data) == ["swift", "swiss"], "OpenSearch format")
        expect(SearchEngine.parseSuggestions(Data("nonsense".utf8)).isEmpty, "garbage → empty")
    }
    test("look-alike sites of well-known sites are caught") {
        UserDefaults.standard.set(true, forKey: Prefs.lookalikeWarning)
        expect(Lookalike.check(host: "paypa1.com")?.real == "paypal.com", "letter swap")
        expect(Lookalike.check(host: "www.paypal.com") == nil, "the real site")
        expect(Lookalike.check(host: "example.org") == nil, "unrelated")
        // The same name under another ending.
        for fake in ["paypal.net", "paypal.co", "apple.support", "amazon.xyz", "g00gle.com", "paypa1.github.io", "g00gle.github.io", "paypa1.co.uk"] {
            expect(Lookalike.check(host: fake) != nil, "\(fake) flagged")
        }
        expect(Lookalike.check(host: "paypal.co")?.real == "paypal.com", "paypal.co is paypal.com's")
        expect(Lookalike.check(host: "amazon.co")?.real == "amazon.com", "amazon.co is amazon.com's")
        for real in ["google.co.uk", "apple.com.au", "amazon.de", "ebay.de", "hsbc.com", "google.org", "facebook.net",
                     "weather.gov", "office.net", "x.ai", "paypal.me",
                     // The brands' own pages on free hosts, and their own other endings.
                     "google.github.io", "microsoft.github.io", "paypal.github.io", "apple.co", "github.blog",
                     "spotify.link", "amazon.science", "discord.gift", "discord.new"] {
            expect(Lookalike.check(host: real) == nil, "\(real) not flagged")
        }
        // A brand's name elsewhere in the address.
        for fake in ["paypal.com.secure-login.net", "www-paypal-com.example.net", "paypal-login.com", "apple-id-verify.net",
                     "signin.amazon.co.uk.account-check.info", "g00gle-security.com", "paypal-login.github.io"] {
            expect(Lookalike.check(host: fake) != nil, "\(fake) flagged")
        }
        expect(Lookalike.check(host: "paypal.com.secure-login.net")?.real == "paypal.com", "names the brand it copies")
        for real in ["accounts.google.com", "www.paypal.com", "google-analytics.com", "youtube-nocookie.com",
                     "chase-the-sun.com", "pineapple.com", "applesauce-recipes.com", "my-app.dev", "netflixfans.org"] {
            expect(Lookalike.check(host: real) == nil, "\(real) not flagged")
        }
        // Look-alike letters from other scripts.
        for fake in ["g\u{0585}\u{0585}gle.com", "yo\u{057D}tube.com", "\u{13AA}pple.com", "\u{AB7A}pple.com",
                     "\u{A4D1}aypal.com", "\u{13DA}potify.com"] {
            expect(Lookalike.check(host: fake) != nil, "\(fake) flagged")
        }
        UserDefaults.standard.set(false, forKey: Prefs.lookalikeWarning)
        expect(Lookalike.check(host: "paypa1.com") == nil, "off")
        UserDefaults.standard.removeObject(forKey: Prefs.lookalikeWarning)
    }
    test("look-alike answers are remembered per site, and worked out again when your sites change") {
        UserDefaults.standard.set(true, forKey: Prefs.lookalikeWarning)
        defer { UserDefaults.standard.removeObject(forKey: Prefs.lookalikeWarning); Lookalike.extraSites = { [] }; Lookalike.refreshKnown() }
        Lookalike.extraSites = { [] }
        Lookalike.refreshKnown()
        expect(Lookalike.check(host: "paypa1.com")?.real == "paypal.com", "flagged")
        expect(Lookalike.check(host: "paypa1.com")?.real == "paypal.com", "flagged again, from the remembered answer")
        expect(Lookalike.check(host: "rnybankexample.com") == nil, "not yet a site you use")
        Lookalike.extraSites = { ["mybankexample.com"] }
        Lookalike.refreshKnown()
        expect(Lookalike.check(host: "rnybankexample.com")?.real == "mybankexample.com",
               "your new site protects you at once: the remembered answer was dropped")
        expect(Lookalike.check(host: "mybankexample.com") == nil, "the real one isn't flagged")
    }
    test("settings keys match Ufolio2's") {
        expect(Prefs.javaScript == "javaScriptEnabled", "javaScript key")
        expect(Prefs.defaults[Prefs.preloadPages] as? Bool == true, "Head Start on by default")
        expect(Prefs.defaults[Prefs.autoPictureInPicture] as? Bool == true, "PiP on by default")
    }
}

func registerHeadStartTests() {
    test("Head Start treats the same page written differently as one") {
        expect(PageRules.same(URL(string: "https://www.apple.com/mac/")!, URL(string: "https://apple.com/mac#top")!), "www, slash, fragment")
        expect(!PageRules.same(URL(string: "https://x.com/wiki/Apple")!, URL(string: "https://x.com/wiki/APPLE")!), "path case matters")
    }
    test("Head Start never loads links that do something") {
        expect(PageRules.hasSideEffects(URL(string: "https://site.com/account/logout")!), "sign out")
        expect(!PageRules.hasSideEffects(URL(string: "https://www.google.com/search?q=swift")!), "a search")
    }
}

func registerAddressExtraTests() {
    let search: (String) -> URL = { _ in URL(string: "https://search.test/")! }
    test("address or search, told apart for suggestions") {
        expect(AddressInput.isAddress("apple.com"), "domain")
        expect(!AddressInput.isAddress("what is swift"), "words")
        expect(!AddressInput.isAddress("swift"), "one word")
    }
    test("local hosts, in any case, open over http") {
        expect(AddressInput.resolve("LOCALHOST:3000", search: search)?.scheme == "http", "upper case")
        expect(AddressInput.resolve("app.localhost:3000", search: search)?.scheme == "http", ".localhost")
        expect(AddressInput.isLocal("Printer.Local") && AddressInput.isLocal("192.168.1.1") && !AddressInput.isLocal("apple.com"), "isLocal")
    }
}
