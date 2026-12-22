import Foundation

/// Converts ad-block filter lists into WebKit content-blocker rules.
///
/// Understands:
/// - Adblock Plus / uBlock Origin lists (EasyList, EasyPrivacy, AdGuard…):
///   network rules (`||ads.example.com^$third-party`), exceptions (`@@…`) and
///   element hiding (`##.ad-banner`, `example.com##.sponsor`).
/// - Hosts files (`0.0.0.0 ads.example.com`) and plain domain lists.
/// - Safari content-blocker JSON, used as-is.
///
/// Rules WebKit can't run (scriptlets, `:has-text`, regex rules, redirects…) are
/// skipped and counted, so the user can see how much of a list was used.
enum FilterConverter {
    /// Bumped whenever a conversion bug is fixed; lists converted by an older version are redone.
    /// 2: element-hiding rules were mistaken for hosts entries and blocked whole sites.
    /// 3: a rule with no resource types blocked whole pages, not only what they load.
    /// (Not bumped for international sites and "$important", whose rules were only left out or let through:
    /// a bump turns every list imported from a file off until it's imported again. They come in at each list's
    /// next update instead.)
    static let version = 3

    /// WebKit's limit for one compiled list.
    static let maxRules = 150_000
    /// At most this many parts per list (600,000 rules).
    static let maxParts = 4
    /// A list with more blocking rules than this doesn't have them doubled to cover frames too (see `withFrames`).
    static let framesUpTo = 60_000
    /// Element-hiding selectors are grouped so one bad selector can't hide a whole list's worth.
    static let selectorsPerRule = 50

    struct Output {
        var json: String
        /// Lists bigger than WebKit's limit for one compiled list are split; these are the
        /// parts after the first (each with the list's exceptions too).
        var extraParts: [String] = []
        var ruleCount: Int
        var skipped: Int
        var format: String
        var title: String?
        /// The list for most pages: without the rules that only work on named sites, or only matter in webmail.
        /// nil where there are too few of those to be worth a second copy (or the list is in parts).
        /// WebKit checks every request a page makes against every rule's address before it looks at which site the rule
        /// is for, so a rule for one site slows the pages of all the others (measured 20 December 2026: uBlock's lists
        /// cost about 170 µs a request, nearly all of it rules with a "*" in the middle).
        var leanJSON: String?
        /// The sites whose pages need the whole list ("example.com", its subdomains included), and `webmail`.
        var fullSites: [String] = []
    }

    /// In `fullSites`: the list has rules for trackers in emails, so webmail gets all of it.
    static let webmail = "@webmail"
    /// Fewer rules than this left out, and a second copy isn't worth its compiling and its space.
    static let leanWorthwhile = 20

    enum ConversionError: LocalizedError {
        case noUsableRules(skipped: Int)
        case badJSON

        var errorDescription: String? {
            switch self {
            case .noUsableRules(let skipped):
                return skipped > 1
                    ? "None of the \(skipped.formatted()) rules in this list can run in WebKit."
                    : skipped == 1 ? "The one rule in this list can’t run in WebKit."
                    : "This doesn’t look like a filter list — no rules were found."
            case .badJSON:
                return "This JSON file isn’t a valid Safari content-blocker list."
            }
        }
    }

    static func convert(_ text: String) throws -> Output {
        // A byte-order mark at the start (lists saved on Windows): a Safari list wasn't seen as JSON, and a
        // hosts file's or ad-block list's first line was thrown away.
        let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        // A web page or an XML error, not a list (a wifi login page, a list's address that now shows a page): no list
        // starts with "<". Its lines were read as rules, and a lone "*/" closing a comment blocked everything every
        // page loads, on every site.
        if trimmed.hasPrefix("<") { throw ConversionError.noUsableRules(skipped: 0) }
        // Safari JSON starts with "[{" — but Adblock lists start with a "[Adblock Plus 2.0]" header.
        if trimmed.hasPrefix("["),
           let next = trimmed.dropFirst().first(where: { !$0.isWhitespace }), next == "{" || next == "]" {
            return try passThroughJSON(trimmed)
        }

        var blocks: [[String: Any]] = []
        var exceptions: [[String: Any]] = []
        /// "$important" blocks: they win over the list's exceptions, so they go after them. Put with the other
        /// blocks, a "@@" exception for the same site let through what the list said must be blocked.
        var importantBlocks: [[String: Any]] = []
        var genericSelectors: [String] = []
        /// "example.com#@#.ad-banner": sites where an everywhere-hidden selector is to show after all (it was dropped,
        /// and the selector stayed hidden there, breaking what EasyList's exceptions exist to put right).
        var selectorExceptions: [String: [String]] = [:]
        var scopedSelectors: [String: [String]] = [:] // domain list text → selectors
        var skipped = 0
        var title: String?
        var hostLines = 0
        var abpLines = 0
        /// "#@#.ad" with no sites: shown everywhere after all (it was skipped, and the selector stayed hidden).
        var genericExceptions: Set<String> = []
        /// How many "site#@#selector" lines there were for each selector (counted as skipped where nothing
        /// generic hides the selector: they used to vanish without a word).
        var selectorExceptionLines: [String: Int] = [:]
        /// The addresses of rules that stop the pictures emails report back with (uBlock's "email tracking" section):
        /// hundreds of them, for mail you're reading, asked of every request of every page.
        var emailFilters: Set<String> = []
        var inEmailSection = false

        let lines = trimmed.split(whereSeparator: \.isNewline)
        // "$badfilter" turns off the rule it names: found first, so a rule listed before its badfilter is left out too
        // (only the badfilter line was dropped, and the rule it cancels kept blocking).
        var cancelled: Set<String> = []
        for raw in lines where raw.contains("badfilter") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let canonical = badfilterKey(line, removing: true) { cancelled.insert(canonical) }
        }

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            // Comments and headers.
            if line.hasPrefix("!") || line.hasPrefix("[") {
                if title == nil, line.lowercased().hasPrefix("! title:") {
                    title = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                }
                if line.lowercased() == "! email tracking" { inEmailSection = true }
                // AdGuard's "[$path=/x]example.com##.ad" is a rule, not a header: counted, as the rest WebKit can't do.
                if line.hasPrefix("[$") { skipped += 1 }
                continue
            }
            // "## Video", "#### Ads ####": a heading in a hosts file, as no list writes a selector. Read as element
            // hiding, "## Video" hid every <video> on every site.
            if line.hasPrefix("####") || line == "##" || line.hasPrefix("## ") || line.hasPrefix("##\t") { continue }
            // Not the rules for every site WebKit can't run ("#?#div:has(…)", "#$#…", "#@?#…"): taken for comments, they
            // were left out without being counted, and the list's summary said more of it was used than was.
            if line.hasPrefix("#"), !["##", "#@", "#?#", "#$#", "#%#", "#+js"].contains(where: line.hasPrefix) { continue }

            switch hostsEntry(line) {
            case .domains(let domains):
                blocks += domains.map(blockDomain)
                hostLines += 1
                continue
            case .ignore:
                continue
            case .notHosts:
                break
            }

            abpLines += 1

            if let range = line.range(of: "#@#"), !line.contains("#@#+js") {
                let selector = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                let sites = String(line[..<range.lowerBound])
                if sites.isEmpty, !selector.isEmpty, isSupportedSelector(selector) {
                    genericExceptions.insert(selector)
                    continue
                }
                if let scope = parseDomains(sites, separator: ","), !scope.include.isEmpty,
                   scope.exclude.isEmpty, isSupportedSelector(selector) {
                    selectorExceptions[selector, default: []] += scope.include
                    selectorExceptionLines[selector, default: 0] += 1
                    continue
                }
            }
            // Element hiding the WebKit engine can't do (exceptions, scriptlets, extended CSS).
            if ["#@#", "#?#", "#$#", "#%#", "#@$#", "#@?#", "$$", "#+js"].contains(where: line.contains) {
                skipped += 1
                continue
            }

            if let range = line.range(of: "##") {
                let selector = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                let domains = String(line[..<range.lowerBound])
                guard !selector.isEmpty, isSupportedSelector(selector) else { skipped += 1; continue }
                if domains.isEmpty || domains == "*" {   // "*##.ad": uBlock's way of writing everywhere
                    genericSelectors.append(selector)
                } else if parseDomains(domains, separator: ",") != nil {
                    scopedSelectors[domains.lowercased(), default: []].append(selector)
                } else {
                    skipped += 1
                }
                continue
            }

            if !cancelled.isEmpty, let key = badfilterKey(line, removing: false), cancelled.contains(key) {
                skipped += 1
                continue
            }
            if let (rules, isException, important) = networkRule(line) {
                if isException { exceptions += rules } else if important { importantBlocks += rules } else { blocks += rules }
                // Pictures only, and not tied to a company's own address ("||…"): those are quick to check, and stay.
                if inEmailSection, !isException, !important, !line.hasPrefix("|") {
                    for rule in rules {
                        guard let trigger = rule["trigger"] as? [String: Any], trigger["resource-type"] as? [String] == ["image"],
                              let filter = trigger["url-filter"] as? String else { continue }
                        emailFilters.insert(filter)
                    }
                }
            } else {
                skipped += 1
            }
        }

        var cosmetic: [[String: Any]] = []
        if !genericExceptions.isEmpty { genericSelectors.removeAll { genericExceptions.contains($0) } }
        // A selector with exceptions goes on its own, hidden everywhere but there. Looked up in a
        // set and taken out in one pass: searching the list for each one took minutes on EasyList.
        let generic = Set(genericSelectors)
        let excepted = Set(selectorExceptions.keys.filter { generic.contains($0) })
        // Exceptions to a selector only hidden on some sites can't be expressed (WebKit takes if-domain or
        // unless-domain, not both): counted, so the list's summary says they weren't used.
        skipped += selectorExceptionLines.filter { !excepted.contains($0.key) }.values.reduce(0, +)
        if !excepted.isEmpty { genericSelectors.removeAll { excepted.contains($0) } }
        for (selector, sites) in selectorExceptions.sorted(by: { $0.key < $1.key }) where excepted.contains(selector) {
            cosmetic.append([
                "trigger": ["url-filter": ".*", "unless-domain": Array(Set(sites)).sorted()],
                "action": ["type": "css-display-none", "selector": selector],
            ])
        }
        for chunk in stride(from: 0, to: genericSelectors.count, by: selectorsPerRule) {
            let selectors = genericSelectors[chunk..<min(chunk + selectorsPerRule, genericSelectors.count)]
            cosmetic.append([
                "trigger": ["url-filter": ".*"],
                "action": ["type": "css-display-none", "selector": selectors.joined(separator: ", ")],
            ])
        }
        // Hidden on some sites only: one rule per site, its address in the rule's url-filter, its selectors together.
        // Written as "every address (.*), on these sites (if-domain)", each of uBlock's 2,600 such rules matched every
        // request every page made, hundreds a page, and WebKit only then sorted them by site: uBlock's filters cost a
        // page's first paint about 110 ms. Anchored to the site, a request elsewhere never reaches them (about 65 ms
        // of it won back, 19 December 2026). first-party: a page elsewhere that loads something from the site doesn't
        // take on the site's hiding. Lists take this at their next daily update (no version bump: a bump turns lists
        // imported from a file off until they're imported again).
        var bySite: [String: [String]] = [:]
        for (domains, selectors) in scopedSelectors.sorted(by: { $0.key < $1.key }) {
            guard let scope = parseDomains(domains, separator: ",") else { continue }
            if !scope.include.isEmpty {
                for site in scope.include { bySite[String(site.dropFirst()), default: []] += selectors }   // "*a.com" → a.com
                continue
            }
            for chunk in stride(from: 0, to: selectors.count, by: selectorsPerRule) {
                let group = selectors[chunk..<min(chunk + selectorsPerRule, selectors.count)]
                cosmetic.append([
                    "trigger": ["url-filter": ".*", "unless-domain": scope.exclude],
                    "action": ["type": "css-display-none", "selector": group.joined(separator: ", ")],
                ])
            }
        }
        for (site, all) in bySite.sorted(by: { $0.key < $1.key }) {
            var seen = Set<String>()
            let selectors = all.filter { seen.insert($0).inserted }
            for chunk in stride(from: 0, to: selectors.count, by: selectorsPerRule) {
                let group = selectors[chunk..<min(chunk + selectorsPerRule, selectors.count)]
                cosmetic.append([
                    "trigger": ["url-filter": domainFilter(site), "load-type": ["first-party"]],
                    "action": ["type": "css-display-none", "selector": group.joined(separator: ", ")],
                ])
            }
        }

        // Exceptions must come last: they cancel the rules before them. Big lists (like Hushlist's
        // 240,000 domains) are split into parts of up to WebKit's limit, each ending with the
        // exceptions, rather than cut off.
        // Rules that name no type cover the frames a page loads too, as in other blockers, and so do their exceptions.
        // Measured 20 December 2026: uBlock's lists go from 8,400 rules to 11,600, with no cost to a page's first paint.
        let plain = blocks.count + exceptions.count + importantBlocks.count
        // Only when the doubled exceptions still fit their share (maxRules / 10): doubled past it, the cut below kept
        // half as many of the list's real exceptions, and sites the list lets through were blocked.
        if plain <= framesUpTo {
            let framedExceptions = withFrames(exceptions), framedImportant = withFrames(importantBlocks)
            if framedExceptions.count <= maxRules / 10 && framedImportant.count <= maxRules / 10 {
                blocks = withFrames(blocks); exceptions = framedExceptions; importantBlocks = framedImportant
            }
        }
        // Not counted: they're the same lines of the list.
        let frameRules = blocks.count + exceptions.count + importantBlocks.count - plain
        let rules = blocks + cosmetic
        let kept = Array(exceptions.prefix(maxRules / 10))
        skipped += exceptions.count - kept.count   // counted, not dropped without a word
        let keptImportant = Array(importantBlocks.prefix(maxRules / 10))
        skipped += importantBlocks.count - keptImportant.count
        let tail = kept + keptImportant   // in every part, after its other rules
        let room = maxRules - tail.count
        var parts: [[[String: Any]]] = []
        var next = 0
        while next < rules.count && parts.count < maxParts {
            parts.append(Array(rules[next..<min(next + room, rules.count)]) + tail)
            next += room
        }
        skipped += max(0, rules.count - next)
        if parts.isEmpty && !tail.isEmpty { parts = [tail] }

        guard !parts.isEmpty else { throw ConversionError.noUsableRules(skipped: skipped) }
        let json = try parts.map { String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self) }
        let format = hostLines > abpLines ? "Hosts file" : "Ad-block filter list"
        var output = Output(json: json[0], extraParts: Array(json.dropFirst()), ruleCount: min(next, rules.count) + tail.count - frameRules,
                            skipped: skipped, format: format, title: title)
        if parts.count == 1, let lean = Self.lean(parts[0], emailFilters: emailFilters) {
            output.leanJSON = String(decoding: try JSONSerialization.data(withJSONObject: lean.rules, options: [.sortedKeys]), as: UTF8.self)
            output.fullSites = lean.fullSites
        }
        return output
    }

    /// Each rule for everything a page loads, followed by one for the frames in it. A rule of its own: "document" beside
    /// the other types would block the page itself. (Third-party rules have it already: the page never is.)
    private static func withFrames(_ rules: [[String: Any]]) -> [[String: Any]] {
        rules.flatMap { rule -> [[String: Any]] in
            guard var trigger = rule["trigger"] as? [String: Any], trigger["resource-type"] as? [String] == loadedTypes else { return [rule] }
            trigger["resource-type"] = ["document"]
            trigger["load-context"] = ["child-frame"]
            var frame = rule
            frame["trigger"] = trigger
            return [rule, frame]
        }
    }

    // MARK: The lean copy

    /// `rules` without those that can't do anything on most pages, in the same order (exceptions still follow what
    /// they undo), and the sites that need them all. Element hiding stays whichever site it's for: it costs next to nothing.
    static func lean(_ rules: [[String: Any]], emailFilters: Set<String> = []) -> (rules: [[String: Any]], fullSites: [String])? {
        var sites: Set<String> = [], kept: [[String: Any]] = [], hasEmail = false
        kept.reserveCapacity(rules.count)
        for rule in rules {
            let trigger = rule["trigger"] as? [String: Any] ?? [:]
            let isHiding = (rule["action"] as? [String: Any])?["type"] as? String == "css-display-none"
            if !isHiding, let only = trigger["if-domain"] as? [String] {
                for site in only { sites.insert(site.hasPrefix("*") ? String(site.dropFirst()) : site) }
            } else if !isHiding, trigger["resource-type"] as? [String] == ["image"],
                      let filter = trigger["url-filter"] as? String, emailFilters.contains(filter) {
                hasEmail = true
            } else {
                kept.append(rule)
            }
        }
        guard !kept.isEmpty, rules.count - kept.count >= leanWorthwhile else { return nil }
        return (kept, sites.sorted() + (hasEmail ? [webmail] : []))
    }

    /// Whether a page on `host` needs the whole list. No host (a new tab, a file) needs only the lean copy.
    static func needsFull(_ host: String?, sites: Set<String>) -> Bool {
        guard var rest = host?.lowercased()[...], !rest.isEmpty else { return false }
        while rest.hasSuffix(".") { rest.removeLast() }
        if sites.contains(webmail), isWebmail(String(rest)) { return true }
        while true {
            if sites.contains(String(rest)) { return true }
            guard let dot = rest.firstIndex(of: ".") else { return false }
            rest = rest[rest.index(after: dot)...]
        }
    }

    private static let webmailSites: Set<String> = [
        "outlook.live.com", "outlook.office.com", "outlook.office365.com", "outlook.cloud.microsoft", "icloud.com", "fastmail.com",
        "proton.me", "protonmail.com", "tuta.com", "tutanota.com", "hey.com", "gmx.com", "gmx.net", "gmx.co.uk", "web.de", "mail.ru",
        "mail.com", "mailbox.org", "posteo.de", "missiveapp.com", "superhuman.com", "shortwave.com", "roundcube.net",
    ]
    /// Where you read email: the well-known ones, and any site's own "mail.", "webmail." or "email." address.
    static func isWebmail(_ host: String) -> Bool {
        if let first = host.split(separator: ".").first, host.filter({ $0 == "." }).count >= 2,
           ["mail", "webmail", "email", "roundcube"].contains(first) { return true }
        return webmailSites.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    // MARK: Safari JSON

    private static func passThroughJSON(_ text: String) throws -> Output {
        guard let data = text.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ConversionError.badJSON
        }
        // Only actions that hide or block: a list can't, say, strip a site's security headers.
        var rules = array.filter { rule in
            guard rule["trigger"] is [String: Any], let action = rule["action"] as? [String: Any],
                  let type = action["type"] as? String else { return false }
            return passThroughActions.contains(type)
        }
        let skipped = array.count - rules.count + max(0, rules.count - maxRules)
        if rules.count > maxRules {
            // Too many: the last blocking rules go, never the exceptions, which come at the end and undo blocks before
            // them (cut from the end, they went first, and sites the list lets through were blocked).
            func isException(_ rule: [String: Any]) -> Bool { (rule["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules" }
            var blocksLeft = max(0, maxRules - rules.filter(isException).count)
            rules = rules.filter { rule in
                if isException(rule) { return true }
                guard blocksLeft > 0 else { return false }
                blocksLeft -= 1
                return true
            }
            rules = Array(rules.prefix(maxRules))
        }
        guard !rules.isEmpty else { throw ConversionError.badJSON }
        let out = try JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
        return Output(json: String(decoding: out, as: UTF8.self), ruleCount: rules.count,
                      skipped: skipped, format: "Safari content blocker", title: nil)
    }

    /// The action types a Safari list may use.
    private static let passThroughActions: Set<String> = ["block", "block-cookies", "css-display-none", "ignore-previous-rules", "make-https"]

    // MARK: Hosts files

    private enum HostsLine { case domains([String]), ignore, notHosts }

    private static let localNames: Set<String> = [
        "localhost", "localhost.localdomain", "local", "broadcasthost", "ip6-localhost", "ip6-loopback",
        "0.0.0.0", "ip6-localnet", "ip6-mcastprefix", "ip6-allnodes", "ip6-allrouters", "ip6-allhosts",
    ]

    private static func hostsEntry(_ line: String) -> HostsLine {
        let addresses = ["0.0.0.0", "127.0.0.1", "::", "::1", "0"]
        // An address, then a name: a hosts line whatever its comment holds ("0.0.0.0 ads.example ## ads" was read as
        // element hiding, and the site wasn't blocked).
        let isHosts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" }).first.map { $0.count < line.count && addresses.contains(String($0)) } ?? false
        // Adblock element-hiding rules use "#" too ("example.com##.ad"). Those must never be read
        // as hosts lines, or the whole site gets blocked (the 0.3.1 bug).
        if !isHosts, ["##", "#@#", "#?#", "#$#", "#%#"].contains(where: line.contains) { return .notHosts }
        // In hosts files a comment is a "#" at the start or after whitespace.
        var withoutComment = Substring(line)
        if let r = line.range(of: " #") ?? line.range(of: "\t#") { withoutComment = line[..<r.lowerBound] }
        if withoutComment.contains("#") { return .notHosts }
        let parts = withoutComment.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if parts.count >= 2, addresses.contains(String(parts[0])) {
            // Every name on the line ("0.0.0.0 ads.example.com tracker.example.com"): only the first was blocked.
            // A name written in full with its final dot ("ads.example.com."), as some hosts files do, is the same
            // site: it failed the domain check, and the line was dropped without being counted as skipped.
            let domains = parts.dropFirst().map { part -> String in
                var name = part.lowercased()
                if name.hasSuffix("."), name.count > 1 { name.removeLast() }
                return asciiHost(name)
            }.filter { isValidDomain($0) && !localNames.contains($0) }
            return domains.isEmpty ? .ignore : .domains(domains)
        }
        if parts.count == 1 && !line.hasPrefix("#") {
            let candidate = asciiHost(parts[0].lowercased())
            // Not a file name from an ad-block list ("-ad-loader.js"): no real host starts or ends a label with - or _.
            let labelsOK = candidate.split(separator: ".").allSatisfy { !$0.hasPrefix("-") && !$0.hasSuffix("-") && !$0.hasPrefix("_") }
            // Nor a file ("adframe.js", "banner.gif"): read as a site that doesn't exist, it never blocked the file.
            let isFile = candidate.split(separator: ".").last.map { fileEndings.contains(String($0)) } ?? false
            if isValidDomain(candidate) && candidate.contains(".") && labelsOK && !isFile && !localNames.contains(candidate) {
                return .domains([candidate])
            }
        }
        return .notHosts
    }

    /// File endings no real site's address ends in.
    private static let fileEndings: Set<String> = ["js", "css", "gif", "jpg", "jpeg", "png", "webp", "svg", "swf", "php", "html", "htm", "aspx", "asp", "cgi", "json", "mp4"]

    private static let domainCharacters = Set("abcdefghijklmnopqrstuvwxyz0123456789.-_")

    /// An international site name in the ASCII form WebKit matches against ("bücher.de" →
    /// "xn--bcher-kva.de"). Such names used to fail the domain check, so their rules were skipped.
    static func asciiHost(_ s: String) -> String {
        Punycode.encodeHost(s) ?? s
    }

    static func isValidDomain(_ s: String) -> Bool {
        !s.isEmpty && s.count < 254 && !s.hasPrefix(".") && !s.hasSuffix(".") && s.allSatisfy(domainCharacters.contains)
    }

    /// url-filter matching a domain and all its subdomains.
    static func domainFilter(_ domain: String) -> String {
        // Every character with a meaning in a pattern is escaped, not only the dots: a host with "(", "+" or "*" in it
        // (Let In for one) made the site's whole list fail to compile.
        let special = Set("\\^$.|?*+()[]{}")
        let escaped = domain.map { special.contains($0) ? "\\\($0)" : String($0) }.joined()
        return "^[^:]+://+([^:/]+\\.)?" + escaped + "[/:]"
    }

    private static func blockDomain(_ domain: String) -> [String: Any] {
        ["trigger": ["url-filter": domainFilter(domain)], "action": ["type": "block"]]
    }

    // MARK: Adblock Plus network rules

    private static let resourceTypes: [String: String] = [
        "script": "script", "image": "image", "stylesheet": "style-sheet", "css": "style-sheet",
        "font": "font", "media": "media", "xmlhttprequest": "raw", "xhr": "raw", "websocket": "websocket",
        "ping": "ping", "popup": "popup", "other": "other", "object": "other",
    ]

    /// Every resource type a page loads (all but "document", and pop-ups, which need $popup).
    private static let loadedTypes = ["font", "image", "media", "raw", "script", "style-sheet", "svg-document"]

    /// Options that don't change what's blocked in WebKit, so they can be ignored.
    /// (Not ~image, ~font or ~media: "everything but images" isn't harmless, and kept as nothing it blocked the images too.)
    private static let harmlessOptions: Set<String> = ["all"]

    /// The rules for one line, whether it's an exception, and whether it's "$important".
    private static func networkRule(_ line: String) -> ([[String: Any]], Bool, Bool)? {
        var text = Substring(line)
        let isException = text.hasPrefix("@@")
        if isException { text = text.dropFirst(2) }

        // Regex rules (/…/) need full regular expressions, which WebKit doesn't support.
        if text.hasPrefix("/") && text.count > 2 && (text.hasSuffix("/") || text.contains("/$")) { return nil }

        var pattern = String(text)
        var options: [String] = []
        if let dollar = pattern.lastIndex(of: "$") {
            let optionText = pattern[pattern.index(after: dollar)...]
            if !optionText.isEmpty, !optionText.contains("/") {
                options = optionText.split(separator: ",").map { $0.lowercased() }
                pattern = String(pattern[..<dollar])
            } else if optionText.contains("="),
                      let name = optionText.split(separator: "=").first, name.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "~" || $0 == "," }) {
                // Options holding a "/" ("$removeparam=/^utm_/", "$domain=/re/"): WebKit can't do them. Kept as part
                // of the address, the rule matched nothing and was counted as working.
                return nil
            }
        }

        var trigger: [String: Any] = [:]
        var types: Set<String> = []
        var hasDomainScope = false
        /// $subdocument: frames, which need a rule of their own (a frame-only rule kept scripts and images named
        /// beside it, "$script,subdocument", from being blocked in the page itself).
        var frames = false
        var important = false
        /// "@@…$elemhide": the page itself, so the element hiding before it is undone there (the rule was dropped, and
        /// pages the list means to leave whole had parts hidden).
        var pageOnly = false

        for option in options {
            switch option {
            case "important":
                important = true
            case "third-party", "3p":
                trigger["load-type"] = ["third-party"]
            case "~third-party", "first-party", "1p":
                trigger["load-type"] = ["first-party"]
            case "match-case":
                trigger["url-filter-is-case-sensitive"] = true
            case "subdocument", "frame":
                frames = true
            case "elemhide", "ehide":
                guard isException else { return nil }
                pageOnly = true
            default:
                if let type = resourceTypes[option] {
                    types.insert(type)
                } else if option.hasPrefix("domain=") || option.hasPrefix("from=") {   // "from=": uBlock's newer name for it
                    guard let scope = parseDomains(String(option.drop { $0 != "=" }.dropFirst()), separator: "|") else { return nil }
                    if !scope.include.isEmpty { trigger["if-domain"] = scope.include } else { trigger["unless-domain"] = scope.exclude }
                    hasDomainScope = true
                } else if !harmlessOptions.contains(option) {
                    return nil // $redirect, $csp, $removeparam, $document, negated types…
                }
            }
        }

        // Options still in the address ("…$script,1p,replace=/…$/": a "$" or "/" inside them hid where they start): it
        // matched nothing, was counted as working, and was checked on every request.
        if hasLeftoverOptions(pattern) { return nil }
        guard let filter = urlFilter(pattern, allowMatchAll: hasDomainScope || !types.isEmpty || frames) else { return nil }
        trigger["url-filter"] = filter
        let action = ["type": isException ? "ignore-previous-rules" : "block"]
        if pageOnly {
            guard types.isEmpty, !frames else { return nil }
            trigger["resource-type"] = ["document"]
            return ([["trigger": trigger, "action": action]], isException, important)
        }
        var rules: [[String: Any]] = []
        if frames {
            var frameTrigger = trigger
            frameTrigger["resource-type"] = ["document"]
            frameTrigger["load-context"] = ["child-frame"]
            rules.append(["trigger": frameTrigger, "action": action])
            if types.isEmpty { return (rules, isException, important) }
        }
        if !types.isEmpty { trigger["resource-type"] = types.sorted() }
        // No types named: everything a page loads, but not the page itself, as other blockers do.
        // (Left open, a rule meant for an ad's script blocked any page whose address matched; and an exception
        // matched the page itself, where ignore-previous-rules undid every element-hiding rule before it.)
        // A third-party rule takes frames too, at no cost: the page itself is never third-party. (An ad's frame from a
        // blocked company loaded, with whatever was written in it.)
        else { trigger["resource-type"] = trigger["load-type"] as? [String] == ["third-party"] ? ["document"] + loadedTypes : loadedTypes }
        rules.append(["trigger": trigger, "action": action])
        return (rules, isException, important)
    }

    /// Options only uBlock and AdGuard have, for telling where a rule's options start.
    private static let otherOptions: Set<String> = [
        "1p", "3p", "first-party", "third-party", "strict1p", "strict3p", "doc", "document", "domain", "from", "to", "header", "method",
        "replace", "redirect", "redirect-rule", "removeparam", "uritransform", "urlskip", "ipaddress", "csp", "permissions", "denyallow",
        "important", "match-case", "badfilter", "all", "subdocument", "frame", "popunder", "inline-script", "inline-font", "reason",
    ]
    static func hasLeftoverOptions(_ pattern: String) -> Bool {
        pattern.split(separator: "$", omittingEmptySubsequences: false).dropFirst().contains { rest in
            let name = rest.prefix { $0 != "," && $0 != "=" }
            // "$name," or "$name=": a "$" that's part of an address is followed by something else.
            guard name.endIndex < rest.endIndex else { return false }
            let bare = name.lowercased().drop { $0 == "~" }
            return otherOptions.contains(String(bare)) || resourceTypes[String(bare)] != nil
        }
    }

    /// Turns an Adblock Plus address pattern into the limited regex WebKit accepts.
    static func urlFilter(_ pattern: String, allowMatchAll: Bool) -> String? {
        var body = Substring(pattern)
        var out = ""
        if body.hasPrefix("||") {
            out = "^[^:]+://+([^:/]+\\.)?"
            body = body.dropFirst(2)
        } else if body.hasPrefix("|") {
            out = "^"
            body = body.dropFirst()
        }
        // An international site name ("||bücher.de^", "|https://bücher.de/"): WebKit sees its punycode,
        // so that's what the rule must name. Any non-ASCII used to skip the whole rule.
        if !body.allSatisfy(\.isASCII) {
            var start = body.startIndex
            if out.hasPrefix("^"), let scheme = body.range(of: "://") { start = scheme.upperBound }
            if out.hasPrefix("^[^:]") || start != body.startIndex {
                let end = body[start...].firstIndex { "/^*:|?$".contains($0) } ?? body.endIndex
                let host = String(body[start..<end])
                if let ascii = Punycode.encodeHost(host) { body = body[..<start] + Substring(ascii) + body[end...] }
            }
        }
        // "://a.*/click/" and ".click/*?s=" name the site's address without saying so. With a "*" further on, WebKit
        // looked for them all the way through every address (a fifth of a microsecond each, on every request); told
        // where they start, it gives up at the end of the site's name.
        if out.isEmpty, let star = body.firstIndex(of: "*"), body.index(after: star) < body.endIndex {
            if body.hasPrefix("://") { out = "^[^:]+" } else if startsWithSiteEnding(body) { out = "^[^:]+://+[^/]+" }
        }
        var anchoredEnd = false
        if body.hasSuffix("|") {
            anchoredEnd = true
            body = body.dropLast()
        }
        // A closing ^ after a path ("||example.com/ad.js^") also matches the address's end, as it does in ABP; as
        // "one more separator" it never matched the file itself. (After a bare domain it stays: there it keeps
        // "example.com" from matching "example.com.evil".)
        if !anchoredEnd, body.hasSuffix("^"), body.dropLast().contains("/") {
            body = body.dropLast()
            while body.hasSuffix("^") { body = body.dropLast() }
        }
        // Nothing but anchors and wildcards ("||", "|", "|*", "@@||$third-party"): every address. Only "*" alone was
        // caught; "||" became "^[^:]+://+([^:/]+\.)?" and blocked everything every page loads, on every site.
        if body.allSatisfy({ $0 == "*" }) {
            return allowMatchAll ? ".*" : nil
        }
        // Nor only what every address has in it ("/*" and "*/" from a style sheet's or script's comments, "^", or
        // "|https://" where a download was cut short): each blocked everything every page loads.
        if !allowMatchAll {
            let named = body.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/:.^*|"))
            if ["", "http", "https"].contains(named) { return nil }
        }
        for ch in body {
            guard ch.isASCII, !ch.isWhitespace else { return nil }
            switch ch {
            case "*":
                if !out.hasSuffix(".*") { out += ".*" }
            case "^":
                out += "[/:?=&]"
            case ".", "+", "?", "{", "}", "(", ")", "[", "]", "\\", "$", "|":
                out += "\\" + String(ch)
            default:
                out.append(ch)
            }
        }
        if anchoredEnd { out += "$" }
        if out == ".*" || out.isEmpty { return allowMatchAll ? ".*" : nil }
        return out
    }

    /// ".click/…" or ".sendpul.example/…": the end of a site's name, then its path. Not ".php/…" or ".js/…", a file's.
    private static func startsWithSiteEnding(_ body: Substring) -> Bool {
        guard body.hasPrefix("."), let slash = body.firstIndex(of: "/") else { return false }
        let labels = body[body.index(after: body.startIndex)..<slash].split(separator: ".", omittingEmptySubsequences: false)
        guard let last = labels.last, last.count >= 2, last.allSatisfy({ $0.isASCII && $0.isLetter }),
              labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return false }
        return !["php", "js", "html", "htm", "asp", "aspx", "jsp", "cgi", "css", "gif", "jpg", "png", "svg", "xml", "json", "ashx", "do",
                 "go", "min", "mp4", "m3u8", "action", "axd", "cfm", "pl", "dll", "exe", "swf", "bundle", "ts"].contains(last.lowercased())
    }

    /// A network rule as "$badfilter" names it: its address and its options in any order, badfilter aside.
    /// nil for lines that aren't network rules. `removing`: the badfilter line itself (nil if it has none).
    private static func badfilterKey(_ line: String, removing: Bool) -> String? {
        if line.contains("##") || line.contains("#@#") { return nil }
        var pattern = Substring(line), options: [String] = []
        if let dollar = line.lastIndex(of: "$") {
            pattern = line[..<dollar]
            options = line[line.index(after: dollar)...].split(separator: ",").map { $0.lowercased() }
        }
        if removing {
            guard options.contains("badfilter") else { return nil }
            options.removeAll { $0 == "badfilter" }
        }
        return pattern + (options.isEmpty ? "" : "$" + options.sorted().joined(separator: ","))
    }

    private static func parseDomains(_ text: String, separator: Character) -> (include: [String], exclude: [String])? {
        var include: [String] = []
        var exclude: [String] = []
        var leftOut = false
        for part in text.split(separator: separator) {
            var domain = part.lowercased().trimmingCharacters(in: .whitespaces)
            let negated = domain.hasPrefix("~")
            if negated { domain.removeFirst() }
            domain = asciiHost(domain)
            // Entries like "example.*" (any TLD) have no WebKit equivalent. The sites named beside one still get the
            // rule ("google.*,news.example##.ad" was dropped whole); a site it's *not* for can't be left out, though.
            guard isValidDomain(domain) else {
                if negated { return nil }
                leftOut = true
                continue
            }
            if negated { exclude.append("*" + domain) } else { include.append("*" + domain) }
        }
        // None of its sites left: never "everywhere else".
        if include.isEmpty && (exclude.isEmpty || leftOut) { return nil }
        // "a.com,~b.a.com": WebKit takes if-domain or unless-domain, never both, and dropping
        // either half would hide or block on pages the rule leaves alone. Skipped and counted.
        if !include.isEmpty && !exclude.isEmpty { return nil }
        return (include, exclude)
    }

    private static let unsupportedSelectorMarkers = [
        ":-abp-", ":has-text", ":contains(", ":xpath", ":matches-css", ":upward", ":remove", ":style",
        ":watch-attr", ":min-text-length", ":matches-path", ":matches-attr", ":others", ":nth-ancestor",
        ":if(", ":if-not", ":properties", ":-ext-", "+js(", ":matches-media(", ":matches-prop(", ":spath(",
    ]

    private static func isSupportedSelector(_ selector: String) -> Bool {
        // "{": Adblock Plus's ".ad {remove: true;}". WebKit drops a whole rule, the 49 selectors beside it included, for
        // one it can't read.
        if selector.hasPrefix("^") || selector.hasPrefix("+js") || selector.contains("{") { return false }
        let lower = selector.lowercased()
        return !unsupportedSelectorMarkers.contains(where: lower.contains)
    }
}
