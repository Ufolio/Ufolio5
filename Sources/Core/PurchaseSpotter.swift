import Foundation

/// Spots a free trial that has just started, or an order that has just gone through, from a page's own words. All on
/// this Mac: the words are looked at once and forgotten. It reads English pages, and only offers when a page plainly
/// says it's happened (never on "Start your free trial"): what it finds is put in front of you to check, never saved
/// by itself.
enum PurchaseSpotter {
    struct Page {
        var url: URL
        var title = ""
        var siteName = ""
        var text: String
        /// Links that look like where a subscription is cancelled or managed, best first.
        var cancelLinks: [URL] = []
    }
    struct Trial: Equatable { var name: String; var ends: Date?; var price: String?; var cancel: URL? }
    struct Receipt: Equatable { var shop: String; var total: String?; var order: String?; var returnBy: Date?; var returnDays: Int? }
    enum Finding: Equatable { case trial(Trial), receipt(Receipt) }

    // MARK: Worth a look?

    /// From the address and title alone, before a word of the page is read: nearly every page stops here, at no cost.
    static func worthReading(_ url: URL, title: String) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !isMail(host) else { return false }
        let words = (url.path + " " + (url.query ?? "") + " " + title).lowercased()
        return hints.contains { words.contains($0) }
    }
    private static let hints = ["trial", "order", "checkout", "confirm", "thank", "receipt", "purchase", "success", "complete", "welcome",
                                "subscri", "membership", "billing", "basket", "cart", "payment"]
    /// An order's email, read on the web: the shop would be put down as your mail.
    private static func isMail(_ host: String) -> Bool {
        ["mail.", "outlook.", "webmail.", "inbox."].contains { host.hasPrefix($0) || host.contains("." + $0) }
            || ["fastmail.com", "hey.com", "icloud.com", "tuta.com", "gmx.com", "gmx.co.uk"].contains(Domains.site(host))
    }

    /// `trials`, `receipts`: what's wanted. With trial offers off, an order's page that also mentions a trial is still a receipt.
    static func look(at page: Page, trials: Bool = true, receipts: Bool = true, now: Date = Date(), calendar: Calendar = RecordDate.gregorian, dayFirst: Bool = RecordDate.dayComesFirst) -> Finding? {
        let plain = String(page.text.prefix(30_000)).replacingOccurrences(of: "\u{a0}", with: " ").replacingOccurrences(of: "\u{202f}", with: " ")
            .replacingOccurrences(of: "\u{2011}", with: "-").replacingOccurrences(of: "’", with: "'")
        // Long runs of spaces or empty lines cut short: "order" with thousands after it (a page can keep them) took the
        // searches below minutes, and by hand they run while the window waits.
        let text = plain.replacingOccurrences(of: "[^\\S\\n]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\n(?: ?\n){2,}", with: "\n\n", options: .regularExpression)
        // A trial first: its page may well thank you for your order too, and the charge to come is what matters.
        if trials, first(trialStarted, in: text) != nil {
            let ends = trialEnd(text, now: now, calendar: calendar, dayFirst: dayFirst)
            if ends.map({ $0 >= calendar.startOfDay(for: now) }) ?? true {
                return .trial(Trial(name: name(page), ends: ends, price: priceAfter(text),
                                    cancel: page.cancelLinks.first { sameSite($0, page.url) }))
            }
        }
        // Just now, not a list of old orders ("Order placed 3 November 2026"), which was offered at every visit.
        let placed = receipts && matches(orderPlaced, in: text).contains { match in
            guard let date = RecordDate.read(after(match, in: text, 40), now: now, dayFirst: dayFirst, calendar: calendar) else { return true }
            let days = date.timeIntervalSince(now) / 86_400
            return days > -2 && days < 180   // a past date with no year is read as next year's
        }
        if placed || (receipts && first(thanked, in: text) != nil) {
            let total = total(text), order = orderNumber(text)
            // Thanks alone isn't a receipt, and "Thanks for shopping with us" is at the foot of a basket too.
            guard order != nil || (placed && total != nil) else { return nil }
            let (by, days) = returns(text, now: now, calendar: calendar, dayFirst: dayFirst)
            return .receipt(Receipt(shop: name(page), total: total, order: order, returnBy: by, returnDays: days))
        }
        return nil
    }

    // MARK: What the page says

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: .caseInsensitive) }

    /// One word of a name: "Disney+", "AT&T", "14-day".
    private static let word = "[\\w+&'-]+"
    /// Not before these: "before your trial ends", "once your order is confirmed" and "if you're on a free trial" are help
    /// pages, adverts and baskets saying what will happen, not that it has.
    private static let happened = "(?<!\\b(?:if|as|when|once|after|before|until|till|while|whether) )"
    private static let trialOf = "trial (?:period )?(?:(?:of|to|for|with) (?:\(word) ){1,4})?"
    private static let aDay = "\\s*(?:on\\b|in\\b|at\\b|by\\b|:|today|tomorrow|tonight|\\d|(?:mon|tue|wed|thu|fri|sat|sun|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\b)"
    private static let trialStarted = regex([
        "\(happened)your (?:\(word) ){0,4}\(trialOf)(?:(?:has (?:now |successfully )?(?:been )?|is (?:now )?)?(?:started|begun|activated|confirmed|active)\\b|(?:runs|lasts) until\\b|(?:will )?(?:ends?|expires?)(?=\(aDay)))",
        "\(happened)(?:you're|you are) (?:now )?on (?:a|your) (?:\(word) ){0,4}trial\\b",
        "\(happened)you(?:'ve| have) (?:now |just |successfully )?started (?:a|your) (?:\(word) ){0,4}trial\\b",
        "welcome to your (?:\(word) ){0,4}trial\\b",
        "enjoy your (?:\(word) ){0,3}free trial\\b",
        "(?:thanks|thank you) for (?:starting|trying|joining|signing up (?:for|to))[^.!\\n]{0,30} trial\\b",
        "(?<!your |day |week |month )free trial (?:has (?:started|begun)|started|activated|confirmed)\\b",
    ].joined(separator: "|"))
    private static let orderPlaced = regex([
        "(?:thank you|thanks)[^.!\\n]{0,25} for (?:your|placing your|this) (?:[\\w-]+ ){0,2}(?:order|purchase)\\b",
        "(?:thank you|thanks) for ordering\\b",
        "\(happened)your order(?:'s| is| has been| was) (?:now |successfully )?(?:confirmed|placed|received|complete)\\b",
        "\(happened)(?:we've|we have) (?:received|got) your order\\b",
        "\\border (?:confirmed|placed|complete)\\b",
        "\(happened)(?:your )?purchase (?:is |was )?(?:confirmed|complete|successful)\\b",
        "payment (?:successful|received|complete)\\b",
    ].joined(separator: "|"))
    private static let thanked = regex("(?:thank you|thanks) for (?:shopping|buying)\\b")

    /// The words before the day it ends, then those before the day you pay (looked for second: "You were charged £0 on"
    /// today came first, and the trial ended today).
    private static let endLead = regex("(?:\(trialOf)(?:will )?(?:ends?|expires?|runs until|lasts until)|(?:won't|will not|not) be (?:charged|billed)(?: anything)? until|free until|cancel (?:any ?time )?before)\\b")
    private static let payLead = regex("(?:(?:first|next) (?:payment|charge|bill(?:ing)?)(?: date| is| will be)?|(?:charged|billed)(?: (?:[^.\\n]|\\.\\d){0,30})? (?:on|from|starting)|renews?|(?:month|mo|year|yr|week)(?: starting| beginning| from| after))\\b")
    private static let amount = "(\\d{1,3}|one|two|three|six|seven|fourteen|thirty)"
    private static let soon = regex("^[^.\\n\\d]{0,12}\\b(?:in \(amount) (day|week|month)s?|(today|tonight|tomorrow))\\b")
    private static let left = regex("\\b\(amount) (day|week|month)s? (?:left|remaining) (?:in|on|of) (?:your|the) [^.\\n]{0,20}trial")
    private static let length = regex("\\b\(amount)[- ](day|week|month)s?(?:[- ]long)? (?:\(word) ){0,3}trial|\\bfree for (?:the first )?\(amount) (day|week|month)s?|\\b\(amount)[- ](day|week|month)s? (?:for )?free\\b")
    private static let numbers = ["one": 1, "two": 2, "three": 3, "six": 6, "seven": 7, "fourteen": 14, "thirty": 30]

    static func trialEnd(_ text: String, now: Date, calendar: Calendar, dayFirst: Bool) -> Date? {
        let today = calendar.startOfDay(for: now)
        func later(_ match: NSTextCheckingResult, _ i: Int, in words: String) -> Date? {
            guard let word = group(match, i, in: words)?.lowercased(), let unit = group(match, i + 1, in: words)?.lowercased(),
                  let count = Int(word) ?? numbers[word], count > 0 else { return nil }
            return calendar.date(byAdding: unit == "month" ? .month : .day, value: unit == "week" ? count * 7 : count, to: today)
        }
        for (lead, earliest) in [(endLead, today), (payLead, now)] {
            for match in matches(lead, in: text) {
                // The same sentence, near enough: a date further on is about something else.
                let rest = after(match, in: text, 60)
                // "Your trial ends in 14 days", "ends tomorrow".
                if lead === endLead, let near = first(soon, in: rest) {
                    if let word = group(near, 3, in: rest)?.lowercased() { return word == "tomorrow" ? calendar.date(byAdding: .day, value: 1, to: today) : today }
                    if let date = later(near, 1, in: rest) { return date }
                }
                if let date = RecordDate.read(rest, now: now, dayFirst: dayFirst, calendar: calendar), date >= earliest { return date }
            }
        }
        if let match = first(left, in: text), let date = later(match, 1, in: text) { return date }
        guard let match = first(length, in: text) else { return nil }
        return [1, 3, 5].lazy.compactMap { later(match, $0, in: text) }.first
    }

    private static let money = "(?:(?:US|CA|AU|NZ)?[£$€]|\\b(?:GBP|USD|EUR|CAD|AUD)) ?\\d{1,3}(?:[,.]?\\d{3})*(?:[.,]\\d{2})?(?!\\d)|\\b\\d{1,3}(?:[,.]?\\d{3})*[.,]\\d{2} ?€"
    private static let recurring = regex("(\(money)) ?(?:(?:GBP|USD|EUR|CAD|AUD) ?)?(?:(?:/|per|a|an|every|each) ?(month|mo|year|yr|week|annum)|(monthly|weekly|yearly|annually|p/?m|p/?a))\\b")
    static func priceAfter(_ text: String) -> String? {
        for match in matches(recurring, in: text) {
            guard let price = group(match, 1, in: text), let unit = (group(match, 2, in: text) ?? group(match, 3, in: text))?.lowercased(),
                  price.contains(where: { ("1"..."9").contains($0) }) else { continue }   // "£0.00 a month" is the trial itself
            let every = ["mo": "month", "monthly": "month", "pm": "month", "p/m": "month", "weekly": "week",
                         "yr": "year", "annum": "year", "yearly": "year", "annually": "year", "pa": "year", "p/a": "year"][unit] ?? unit
            return "\(price) a \(every)"
        }
        return nil
    }

    /// The words that go before what you paid, the surest first. "Total" alone also matches "Subtotal", "Total savings" and
    /// "Total VAT". Between them and the sum, "(3 items)" or "(incl. 20% VAT)" may come, and an empty line.
    private static let totals = ["(?:order|grand) total", "(?:total|amount) (?:paid|charged)", "you paid",
                                 "(?<!sub)(?<!sub-)(?<!sub )(?<!saved a )\\btotal(?! (?:sav|items?\\b|discount|tax|vat|before|ex|delivery|shipping|postage|quantity|weight|points|reward|fees))"]
        .map { regex($0 + "[^\\d£$€\\n]{0,30}(?:\\d{1,3}(?:\\.\\d)?(?:%| items?\\b)[^\\d£$€\\n]{0,20})?\\s{0,4}[^\\d£$€\\n]{0,10}(\(money))") }
    static func total(_ text: String) -> String? {
        for shape in totals { if let match = first(shape, in: text), let found = group(match, 1, in: text) { return found } }
        return nil
    }

    private static let orderShape = regex("\\border\\s*(?:confirmation\\s*)?(number|no\\b\\.?|num\\b\\.?|ref(?:erence)?|id\\b|code|#)?\\s*(?:is\\b)?\\s*[:#]?\\s*#?\\s*(?=(?:[A-Z-]*\\d){3})([A-Z0-9][A-Z0-9-]{3,29})\\b")
    static func orderNumber(_ text: String) -> String? {
        for match in matches(orderShape, in: text) {
            guard let found = group(match, 2, in: text) else { continue }
            // "Order 2027" is a year; "Order #2027" is a small shop's number.
            let said = group(match, 1, in: text) != nil || group(match, 0, in: text)?.contains("#") == true
            if !said, found.count == 4, let year = Int(found), (2000...2100).contains(year) { continue }
            if found.range(of: "^(\\d{4}-\\d{2}-\\d{2}|\\d{1,2}-\\d{1,2}-\\d{2,4})$", options: .regularExpression) != nil { continue }   // a date
            return found
        }
        return nil
    }

    private static let returnLead = regex("(?:\\b(?:returns?|returned) (?:it |them |items? |this order |accepted |extended )?(?:by|until|before)|return (?:window|period) (?:ends|closes)(?: on)?|returnable (?:until|by)|eligible (?:for returns? )?(?:until|through|by))\\b")
    /// How long you have: not how long the shop takes ("Refunds are processed within 14 days", "within 14 days of getting your return").
    private static let returnLength = regex([
        "(\\d{1,3})[- ]days?[- ](?:(?:free|easy|money[- ]back|no[- ]quibble) )?(?:returns?|refunds?|money[- ]back)",
        "(\\d{1,3}) days (?:from [^.\\n]{0,20} )?to return\\b",
        "(?:\\b(?:returns?|returned)|full refund)\\b(?:(?!process|issu|refunded|credit|receiv|arriv|appear)[^.\\n]){0,40} within (\\d{1,3}) days",
        "within (\\d{1,3}) days[^.\\n]{0,40} (?<!your )(?<!the )(?:returns?|refunds?)\\b",
    ].joined(separator: "|"))
    /// A number of days is counted from today, not from when it arrives, so it's never later than the shop's own last day.
    static func returns(_ text: String, now: Date, calendar: Calendar, dayFirst: Bool) -> (Date?, Int?) {
        for match in matches(returnLead, in: text) {
            if let date = RecordDate.read(after(match, in: text, 40), now: now, dayFirst: dayFirst, calendar: calendar),
               date >= calendar.startOfDay(for: now) { return (date, nil) }
        }
        guard let match = first(returnLength, in: text),
              let days = [1, 2, 3, 4].lazy.compactMap({ group(match, $0, in: text).flatMap(Int.init) }).first, (1...366).contains(days) else { return (nil, nil) }
        return (calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)), days)
    }

    // MARK: Bits

    /// The site's own name for itself, if it's a sensible one; otherwise its address.
    private static func name(_ page: Page) -> String {
        // Without the marks that turn text round or hide (shown in Ufolio's own notice, then kept as a reminder's name).
        let given = PasswordVault.shownName(page.siteName)
        if !given.isEmpty, given.count <= 40 { return given }
        return page.url.host?.lowercased().strippingWWW ?? ""
    }
    /// A cancel link only counts on the site you're on: a page can't send you somewhere else in two weeks' time.
    static func sameSite(_ a: URL, _ b: URL) -> Bool {
        guard a.scheme?.lowercased() == "https", let x = a.host, let y = b.host else { return false }
        return Domains.site(x) == Domains.site(y)
    }
    private static func first(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }
    private static func matches(_ regex: NSRegularExpression, in text: String) -> ArraySlice<NSTextCheckingResult> {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).prefix(12)
    }
    private static func group(_ match: NSTextCheckingResult, _ i: Int, in text: String) -> String? {
        Range(match.range(at: i), in: text).map { String(text[$0]) }
    }
    private static func after(_ match: NSTextCheckingResult, in text: String, _ count: Int) -> String {
        guard let range = Range(match.range, in: text) else { return "" }
        let rest = String(text[range.upperBound...].prefix(count))
        // To the end of the sentence: "Return by post. Order placed 21 December" isn't a day to return it by.
        guard let end = sentenceEnd.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let cut = Range(end.range, in: rest) else { return rest }
        return String(rest[..<cut.lowerBound])
    }
    /// A full stop and a capital, but not "Mon. Jan. 4".
    private static let sentenceEnd = try! NSRegularExpression(pattern: "(?<!\\b(?:Mon|Tue|Tues|Wed|Thu|Thur|Thurs|Fri|Sat|Sun))[.!?]\\s+\\p{Lu}")
}
