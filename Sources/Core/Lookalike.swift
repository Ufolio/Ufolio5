import Foundation

/// Spots fake look-alike sites: addresses made to resemble a site you really use, by
/// swapping a letter (paypa1.com) or using foreign letters that look English (аpple.com,
/// whose "а" is Cyrillic). Only sites you actually use are protected: your bookmarks,
/// saved passwords and frequently visited sites. Nothing leaves your Mac.
enum Lookalike {
    struct Match {
        let visited: String   // the suspicious site, e.g. "paypa1.com"
        let real: String      // the site you use, e.g. "paypal.com"
    }

    /// A site you use, with its look-alike "skeleton" worked out once rather than per page.
    private struct Known { let site: String; let skeleton: String; let label: String; let ending: String; let popular: Bool }
    private static var known: [Known] = []
    private static var knownSet: Set<String> = []
    private static var builtAt = Date.distantPast

    /// Sites people are most often tricked into copying. Bookmarks, history and saved passwords
    /// join them once v5 has those (`extraSites`).
    static let wellKnown = ["paypal.com", "apple.com", "icloud.com", "google.com", "gmail.com", "youtube.com",
        "amazon.com", "amazon.co.uk", "microsoft.com", "outlook.com", "live.com", "office.com", "facebook.com",
        "instagram.com", "whatsapp.com", "netflix.com", "spotify.com", "ebay.com", "ebay.co.uk", "linkedin.com",
        "x.com", "twitter.com", "github.com", "dropbox.com", "coinbase.com", "binance.com", "chase.com",
        "bankofamerica.com", "wellsfargo.com", "citi.com", "hsbc.co.uk", "barclays.co.uk", "lloydsbank.com",
        "natwest.com", "santander.co.uk", "monzo.com", "revolut.com", "royalmail.com", "gov.uk", "hmrc.gov.uk",
        "dhl.com", "fedex.com", "ups.com", "usps.com", "steampowered.com", "roblox.com", "discord.com"]
    /// More sites you use (bookmarks, frequent history, saved passwords), once v5 keeps them.
    nonisolated(unsafe) static var extraSites: () -> [String] = { [] }

    /// Rebuilds the list of sites you use, here and now (the very first check, if it comes before
    /// `prepare()` has finished, and tests).
    static func refreshKnown() {
        install(index(of: wellKnown + extraSites()))
    }

    /// Builds the list away from the main thread: at launch, and when a check finds it over a
    /// minute old. The names are gathered here (the vault's hosts, already in memory); working out
    /// every one's look-alike skeleton happens in the background.
    static func prepare() {
        guard !building else { return }
        building = true
        let names = wellKnown + extraSites()
        DispatchQueue.global(qos: .utility).async {
            let built = index(of: names)
            DispatchQueue.main.async {
                building = false
                install(built)
            }
        }
    }
    private static var building = false

    private typealias Index = (known: [Known], sites: Set<String>)

    private static func index(of names: [String]) -> Index {
        // Without a port: a login saved for "example.com:8443" is example.com (it used to be kept as written, so
        // copies of example.com went unflagged).
        var sites = Set(names.map { Domains.site(PasswordVault.withoutPort($0) ?? $0) }.filter { !$0.contains(":") })
        sites.remove("")
        let popular = Set(wellKnown)
        let known = sites.map { site in
            // As its letters read ("müller.de"), not as its address is written ("xn--mller-kva.de"): copies of a site of
            // yours with an accent or another script in its name were never warned about.
            let skeleton = skeleton(Punycode.decodeHost(site))
            return Known(site: site, skeleton: skeleton, label: label(of: skeleton), ending: ending(of: site), popular: popular.contains(site))
        }
        return (known, sites)
    }

    private static func install(_ index: Index) {
        known = index.known
        knownSet = index.sites
        builtAt = Date()
        verdicts.removeAll()   // worked out against the old list
    }

    /// Each site's answer against the current list, so a site is compared with every one you use
    /// only once (Head Start asks at every pause in typing, and again as the page opens).
    private static var verdicts: [String: Match?] = [:]

    /// A Stealth window's "visit anyway" counts only in Stealth windows: it turned the warning off in your normal ones too.
    static func allowedAnyway(_ site: String, isPrivate: Bool = false) -> Bool {
        (isPrivate && sessionAllowed.contains(site)) || (UserDefaults.standard.stringArray(forKey: "lookalikeAllowed") ?? []).contains(site)
    }

    /// Allowed from Stealth windows: until Ufolio quits only, never written down.
    private static var sessionAllowed: Set<String> = []
    /// The last Stealth window closed: its "visit anyway" answers go with it.
    static func stealthEnded() { sessionAllowed = [] }

    static func allow(_ site: String, remember: Bool = true) {
        guard remember else { sessionAllowed.insert(site); return }
        let list = UserDefaults.standard.stringArray(forKey: "lookalikeAllowed") ?? []
        UserDefaults.standard.set(Array(Set(list + [site])), forKey: "lookalikeAllowed")
    }

    /// Checks a host before its page loads.
    static func check(host: String, isPrivate: Bool = false) -> Match? {
        guard Prefs.bool(Prefs.lookalikeWarning), Live.isOn("lookalike") else { return nil }
        // Rebuilt in the background, never during a check: it used to hold up the page you were
        // opening, once a minute. A check before the launch's list is ready builds it here rather
        // than going unchecked: a warning is never skipped for speed.
        if builtAt == .distantPast {
            refreshKnown()
        } else if abs(Date().timeIntervalSince(builtAt)) > 60 {   // a clock put back too: it stopped rebuilding till it caught up
            builtAt = Date()   // once, even if several pages open before it's done
            prepare()
        }
        let site = Domains.site(host)
        guard !site.isEmpty, !knownSet.contains(site), !allowedAnyway(site, isPrivate: isPrivate) else { return nil }
        let verdict: Match?
        if let cached = verdicts[site] { verdict = cached } else {
            verdict = compare(site)
            if verdicts.count >= 2_000 { verdicts.removeAll() }   // a long session's worth, at most
            verdicts[site] = verdict
        }
        return verdict ?? brandElsewhere(in: host, site: site)
    }

    /// A big brand's name somewhere other than its own site's name: in front of another site
    /// (paypal.com.secure-login.net, www-paypal-com.evil.net) or joined to a word by a hyphen
    /// (paypal-login.com, apple-id-verify.net). Only the popular brands, whole words only, and never
    /// on the brand's own sites. The brand's name alone on a free host (paypal.github.io) isn't
    /// flagged here, as the brands keep real pages there.
    private static func brandElsewhere(in host: String, site: String) -> Match? {
        guard !brandsOwn.contains(site), !topicHosts.contains(site) else { return nil }
        // Without its final dot ("paypal.com.evil.net."): with it the host never ended in ".evil.net", so a brand's
        // name in front of the real site went unwarned, though the page opens just the same.
        var bare = host.lowercased()
        while bare.hasSuffix(".") { bare.removeLast() }
        let decodedHost = Punycode.decodeHost(bare)
        let decodedSite = Punycode.decodeHost(site)
        // The labels in front of the site, then the site's own name when it's hyphenated.
        var labels = decodedHost.hasSuffix("." + decodedSite)
            ? decodedHost.dropLast(decodedSite.count + 1).split(separator: ".").map(String.init) : []
        let siteName = String(decodedSite.split(separator: ".").first ?? "")
        // A company's OneDrive is always its name and "-my" (microsoft-my.sharepoint.com): the name alone, as on any free
        // host, and the people who work there were warned off their own files.
        let isOneDrive = decodedSite.hasSuffix("-my.sharepoint.com") && siteName.filter({ $0 == "-" }).count == 1
        if siteName.contains("-"), !isOneDrive { labels.append(siteName) }
        let words = Set(labels.flatMap { $0.split(separator: "-").map { skeleton(String($0)) } }.filter { $0.count >= 5 })
        guard !words.isEmpty else { return nil }
        for real in known where real.popular && real.label.count >= 5 && words.contains(real.label) {
            let name = label(of: real.site)
            guard !ordinaryWords.contains(name), !everydayBrandWords.contains(name) else { continue }
            return Match(visited: decodedHost.hasPrefix("www.") ? String(decodedHost.dropFirst(4)) : decodedHost, real: real.site)
        }
        return nil
    }

    /// `site` against every site you use.
    private static func compare(_ site: String) -> Match? {
        let decoded = Punycode.decodeHost(site)
        let visitedSkeleton = skeleton(decoded)
        let visitedLabel = label(of: visitedSkeleton)
        for real in known {
            // Foreign or swapped letters that read the same (аpple.com, g00gle.com, rnicrosoft.com).
            if visitedSkeleton == real.skeleton {
                return Match(visited: decoded, real: real.site)
            }
            // One letter added, removed, changed or swapped (paypa1.com, amazom.co.uk, gooogle.com).
            let realLabel = real.label
            // Only the kinds of slip typo-squatters use: a neighbouring key, a look-alike letter, a
            // doubled or dropped repeat, or two letters swapped. Any one-letter difference used
            // to count, so real sites were stopped as fakes: games.com for names.co.uk,
            // switch.com for uswitch.com, monza.com for monzo.com.
            if realLabel.count >= 5, visitedLabel.count >= 5, abs(realLabel.count - visitedLabel.count) <= 1,
               // The slip check first: it's quick and rarely passes, while the full edit distance (a table for each)
               // was worked out against every site you use, on the main thread, for each new site opened.
               isTypoSlip(visitedLabel, of: realLabel), distance(visitedLabel, realLabel) == 1 {
                return Match(visited: decoded, real: real.site)
            }
            // The same name under another ending (paypal.net, apple.support, paypal.co), or spelt
            // with look-alike letters under any ending (g00gle.github.io, paypa1.co.uk): the brand
            // never spells its own name that way.
            if real.popular, visitedLabel == realLabel, realLabel.count >= 4, !ordinaryWords.contains(label(of: real.site)),
               !brandsOwn.contains(site),
               label(of: decoded.lowercased()) != label(of: real.site) || isSuspicious(ending: ending(of: decoded), for: real.ending) {
                return Match(visited: decoded, real: real.site)
            }
        }
        return nil
    }

    /// The name before the ending: "paypal" for paypal.com, "bbc" for bbc.co.uk.
    private static func label(of site: String) -> String {
        String(site.split(separator: ".").first ?? "")
    }

    /// The ending after the name: "com" for paypal.com, "co.uk" for bbc.co.uk.
    private static func ending(of site: String) -> String {
        site.split(separator: ".").dropFirst().joined(separator: ".")
    }

    /// Whether a popular site's name under another ending looks like a fake. Only the popular
    /// sites are checked: your own sites include everyday words (a bookmarked weather.com isn't
    /// weather.gov). Country sites aren't flagged: big brands run their own (google.co.uk,
    /// amazon.de, apple.com.au), so warning there would mostly stop the real thing. So are .com
    /// (a brand's main site, hsbc.com for hsbc.co.uk) and endings only governments and
    /// universities can have. Nor are free hosts anyone can sign up to: the brands keep real pages
    /// there too (google.github.io, microsoft.github.io), so the name alone says nothing; a
    /// misspelt name there is still caught by the letter checks. Flagged: other generic endings
    /// (.net, .support, .xyz) and the country endings that are one slip from .com (paypal.co,
    /// paypal.cm, paypal.om).
    private static func isSuspicious(ending: String, for realEnding: String) -> Bool {
        guard !ending.isEmpty, ending != realEnding else { return false }
        if sharedHosts.contains(ending) { return false }
        if ending == "com" || restricted.contains(ending) { return false }
        let last = ending.split(separator: ".").last.map(String.init) ?? ending
        if last.count == 2 { return realEnding == "com" && ["co", "cm", "om"].contains(ending) }
        return !restricted.contains(last)
    }

    /// Hosts where anyone gets a name of their own (as in Domains).
    private static var sharedHosts: Set<String> { Domains.sharedHosts }
    /// Endings only governments, universities and the like can have.
    private static let restricted: Set<String> = ["gov", "edu", "mil", "int"]
    /// Popular sites' names that are everyday words, used by many unrelated sites.
    private static let ordinaryWords: Set<String> = ["live", "office"]
    /// Brand names that are also ordinary words in other addresses (chase-the-sun.com): not looked for there.
    private static let everydayBrandWords: Set<String> = ["chase"]
    /// The brands' own sites under other endings.
    private static let brandsOwn: Set<String> = ["google.org", "google.dev", "github.dev", "facebook.net", "whatsapp.net",
                                                  "netflix.net", "apple.news", "amazon.jobs", "dropbox.tech",
                                                  // Their short links, blogs and the like.
                                                  "apple.co", "github.blog", "spotify.link", "amazon.science",
                                                  "discord.gift", "discord.new",
                                                  // Theirs, with the name and a word.
                                                  "google-analytics.com", "youtube-nocookie.com", "paypal-objects.com",
                                                  "paypal-community.com", "amazon-adsystem.com",
                                                  // Their shop and design sites.
                                                  "netflix.shop", "spotify.design"]
    /// Sites whose subdomains are topics, named after anything (apple.stackexchange.com, roblox.fandom.com): a brand's
    /// name in front of them is the topic, not a disguise.
    private static let topicHosts: Set<String> = ["stackexchange.com", "fandom.com", "wikia.org", "js.org", "slashdot.org"]

    /// Characters that look alike, mapped to the letter they imitate.
    private static let confusables: [Character: String] = [
        // Cyrillic
        "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "у": "y", "х": "x", "і": "i", "ј": "j", "ѕ": "s",
        "һ": "h", "ԁ": "d", "ԛ": "q", "ԝ": "w", "ӏ": "l", "ʏ": "y", "в": "b", "к": "k", "м": "m", "н": "h", "т": "t",
        // Greek
        "α": "a", "ο": "o", "ρ": "p", "ε": "e", "ι": "i", "κ": "k", "ν": "v", "τ": "t", "υ": "u", "χ": "x",
        // Latin look-alikes and accents
        "ı": "i", "ɑ": "a", "ɡ": "g", "ⅼ": "l", "à": "a", "á": "a", "â": "a", "ä": "a", "å": "a", "è": "e", "é": "e",
        "ê": "e", "ë": "e", "ì": "i", "í": "i", "î": "i", "ï": "i", "ò": "o", "ó": "o", "ô": "o", "ö": "o", "ù": "u",
        "ú": "u", "û": "u", "ü": "u", "ñ": "n", "ç": "c", "ɩ": "i",
        // More Cyrillic and Greek
        "ү": "y", "ϲ": "c", "ϳ": "j",
        // Armenian
        "\u{0585}": "o", "\u{057D}": "u", "\u{0570}": "h", "\u{0578}": "n", "\u{0581}": "g", "\u{0566}": "q",
        // Lisu (capitals only, so no lower case to add)
        "\u{A4EE}": "a", "\u{A4D0}": "b", "\u{A4DA}": "c", "\u{A4D3}": "d", "\u{A4F0}": "e", "\u{A4DD}": "f",
        "\u{A4D6}": "g", "\u{A4E7}": "h", "\u{A4F2}": "i", "\u{A4D9}": "j", "\u{A4D7}": "k", "\u{A4E1}": "l",
        "\u{A4DF}": "m", "\u{A4E0}": "n", "\u{A4F3}": "o", "\u{A4D1}": "p", "\u{A4E3}": "r", "\u{A4E2}": "s",
        "\u{A4D4}": "t", "\u{A4F4}": "u", "\u{A4E6}": "v", "\u{A4EA}": "w", "\u{A4EB}": "x", "\u{A4EC}": "y", "\u{A4DC}": "z",
        // Digits used as letters
        "0": "o", "1": "l", "3": "e", "5": "s", "|": "l",
    ].merging(cherokee) { a, _ in a }

    /// Letters with a stroke rather than an accent, which folding leaves as they are.
    private static let strokes: [Character: String] = ["ł": "l", "đ": "d", "ø": "o", "ħ": "h", "ŧ": "t", "ƀ": "b", "ɨ": "i", "ß": "ss"]

    /// A Latin letter without its accents ("ā" → "a"); anything else as it is.
    private static func plain(_ ch: Character) -> String {
        let text = String(ch)
        guard ch.unicodeScalars.first.map({ $0.properties.isAlphabetic && $0.value >= 0xC0 && $0.value < 0x250 }) == true else { return text }
        let folded = text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        return folded.unicodeScalars.allSatisfy({ $0.isASCII }) ? folded : text
    }

    /// Cherokee capitals that read as Latin ones, in both cases: an address is lower-cased before
    /// it's compared, and Cherokee has small letters of its own (Ꭺ becomes ꭺ).
    private static let cherokee: [Character: String] = {
        let capitals: [(Unicode.Scalar, String)] = [
            ("\u{13AA}", "a"), ("\u{13F4}", "b"), ("\u{13DF}", "c"), ("\u{13A0}", "d"), ("\u{13AC}", "e"), ("\u{13C0}", "g"),
            ("\u{13BB}", "h"), ("\u{13AB}", "j"), ("\u{13E6}", "k"), ("\u{13DE}", "l"), ("\u{13B7}", "m"), ("\u{13E2}", "p"),
            ("\u{13A1}", "r"), ("\u{13DA}", "s"), ("\u{13A2}", "t"), ("\u{13D9}", "v"), ("\u{13B3}", "w"), ("\u{13A9}", "y"), ("\u{13C3}", "z"),
        ]
        var map: [Character: String] = [:]
        for (scalar, latin) in capitals {
            let capital = Character(scalar)
            map[capital] = latin
            for small in String(capital).lowercased() { map[small] = latin }
        }
        return map
    }()

    static func skeleton(_ s: String) -> String {
        var out = ""
        // Any other accented Latin letter is read as its plain one (pāypal, amazoń and applė went unwarned: only a
        // hand-picked few accents were listed).
        for ch in s.lowercased() { out += confusables[ch] ?? strokes[ch] ?? Self.plain(ch) }
        // Letter pairs that read as one letter.
        return out.replacingOccurrences(of: "rn", with: "m").replacingOccurrences(of: "vv", with: "w")
            .replacingOccurrences(of: "i", with: "l") // i/l/1 all look alike in many fonts
            .replacingOccurrences(of: "-", with: "")
    }

    /// Keys next to each other on a keyboard, and letters easily read as each other.
    private static let neighbours: [Character: String] = [
        "q": "wa", "w": "qeas", "e": "wrsd", "r": "etdf", "t": "ryfg", "y": "tugh", "u": "yihj", "i": "uojkl", "o": "ipkl0",
        "p": "ol", "a": "qwsz", "s": "awedxz", "d": "serfcx", "f": "drtgvc", "g": "ftyhbv", "h": "gyujnb", "j": "huikmn",
        "k": "jiolm", "l": "kopi1", "z": "asx", "x": "zsdc", "c": "xdfv", "v": "cfgb", "b": "vghn", "n": "bhjmr", "m": "njk",
    ]

    /// Whether `visited` is `real` with one typo-squatter's slip (the two already differ by one).
    static func isTypoSlip(_ visited: String, of real: String) -> Bool {
        let v = Array(visited), r = Array(real)
        if v.count == r.count {
            let diffs = v.indices.filter { v[$0] != r[$0] }
            if diffs.count == 2, diffs[1] == diffs[0] + 1, v[diffs[0]] == r[diffs[1]], v[diffs[1]] == r[diffs[0]] { return true }   // swapped
            guard diffs.count == 1 else { return false }
            let a = v[diffs[0]], b = r[diffs[0]]
            return (neighbours[b]?.contains(a) ?? false) || (neighbours[a]?.contains(b) ?? false) || confusables[a].map { $0 == String(b) } ?? false
        }
        // One letter more or fewer: only a doubled or dropped repeat (gooogle, gogle).
        let (long, short) = v.count > r.count ? (v, r) : (r, v)
        guard let i = long.indices.first(where: { $0 >= short.count || long[$0] != short[$0] }) else { return false }
        guard Array(long[..<i] + long[(i + 1)...]) == short else { return false }
        return (i > 0 && long[i - 1] == long[i]) || (i + 1 < long.count && long[i + 1] == long[i])
    }

    /// Edit distance (insert, delete, substitute, swap neighbours).
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[a.count][b.count]
    }
}

/// Decodes internationalised domain names ("xn--pple-43d.com" → "аpple.com"), RFC 3492.
enum Punycode {
    static func decodeHost(_ host: String) -> String {
        // Most hosts have nothing to decode: asked for every bookmark, tab and history page as you type, each was
        // split up and joined again for nothing.
        guard host.range(of: "xn--", options: .caseInsensitive) != nil else { return host }
        return host.split(separator: ".").map { part -> String in
            let p = String(part)
            guard p.lowercased().hasPrefix("xn--") else { return p }
            return decode(String(p.dropFirst(4))) ?? p
        }.joined(separator: ".")
    }

    /// The ASCII form of an international host ("bücher.de" → "xn--bcher-kva.de"), as WebKit
    /// sees it in a page's address. Hosts that are already ASCII come back unchanged; a label
    /// that can't be encoded leaves the result nil.
    static func encodeHost(_ host: String) -> String? {
        if host.allSatisfy(\.isASCII) { return host }
        var labels: [String] = []
        for part in host.lowercased().split(separator: ".", omittingEmptySubsequences: false) {
            if part.allSatisfy(\.isASCII) { labels.append(String(part)); continue }
            // No real name has a label over 63 characters; a huge one in a list would take ages to encode.
            guard part.unicodeScalars.count <= 63, let encoded = encode(String(part)) else { return nil }
            labels.append("xn--" + encoded)
        }
        return labels.joined(separator: ".")
    }

    /// RFC 3492 encoding of one label, without the "xn--" prefix.
    static func encode(_ input: String) -> String? {
        let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700
        let scalars = input.unicodeScalars.map { Int($0.value) }
        var output = String(String.UnicodeScalarView(input.unicodeScalars.filter(\.isASCII)))
        let basicCount = output.unicodeScalars.count
        var handled = basicCount
        if basicCount > 0 { output += "-" }
        func digit(_ d: Int) -> Character { Character(Unicode.Scalar(UInt8(d < 26 ? d + 97 : d + 22))) }
        func adapt(_ delta: Int, _ numPoints: Int, _ first: Bool) -> Int {
            var delta = first ? delta / damp : delta / 2
            delta += delta / numPoints
            var k = 0
            while delta > ((base - tMin) * tMax) / 2 { delta /= base - tMin; k += base }
            return k + (base - tMin + 1) * delta / (delta + skew)
        }
        var n = 128, delta = 0, bias = 72
        while handled < scalars.count {
            guard let m = scalars.filter({ $0 >= n }).min() else { return nil }
            delta += (m - n) * (handled + 1)
            n = m
            for c in scalars {
                if c < n { delta += 1 }
                if c == n {
                    var q = delta, k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        output.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(digit(q))
                    bias = adapt(delta, handled + 1, handled == basicCount)
                    delta = 0
                    handled += 1
                }
            }
            delta += 1
            n += 1
        }
        return output
    }

    static func decode(_ input: String) -> String? {
        let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700
        var n = 128, i = 0, bias = 72
        var output: [Unicode.Scalar] = []
        var rest = Substring(input)
        if let dash = input.lastIndex(of: "-") {
            output = input[..<dash].unicodeScalars.map { $0 }
            rest = input[input.index(after: dash)...]
        }
        let digits = Array(rest.lowercased())
        var pos = 0
        func digit(_ c: Character) -> Int? {
            if let v = c.asciiValue {
                if v >= 97 && v <= 122 { return Int(v) - 97 }
                if v >= 48 && v <= 57 { return Int(v) - 22 }
            }
            return nil
        }
        func adapt(_ delta: Int, _ numPoints: Int, _ first: Bool) -> Int {
            var delta = first ? delta / damp : delta / 2
            delta += delta / numPoints
            var k = 0
            while delta > ((base - tMin) * tMax) / 2 { delta /= base - tMin; k += base }
            return k + (base - tMin + 1) * delta / (delta + skew)
        }
        while pos < digits.count {
            let oldI = i
            var w = 1, k = base
            while true {
                guard pos < digits.count, let d = digit(digits[pos]) else { return nil }
                pos += 1
                i += d * w
                let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                if d < t { break }
                w *= base - t
                k += base
                if i > 0x10FFFF * 4 { return nil }
            }
            bias = adapt(i - oldI, output.count + 1, oldI == 0)
            n += i / (output.count + 1)
            i %= output.count + 1
            guard let scalar = Unicode.Scalar(n) else { return nil }
            output.insert(scalar, at: i)
            i += 1
        }
        return String(String.UnicodeScalarView(output))
    }
}
