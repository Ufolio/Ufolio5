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
    }

    static func look(at page: Page, now: Date = Date(), calendar: Calendar = RecordDate.gregorian, dayFirst: Bool = RecordDate.dayComesFirst) -> Finding? {
        let text = String(page.text.prefix(30_000)).replacingOccurrences(of: "\u{a0}", with: " ").replacingOccurrences(of: "’", with: "'")
        // A trial first: its page may well thank you for your order too, and the charge to come is what matters.
        if first(trialStarted, in: text) != nil {
            let ends = trialEnd(text, now: now, calendar: calendar, dayFirst: dayFirst)
            if ends.map({ $0 >= calendar.startOfDay(for: now) }) ?? true {
                return .trial(Trial(name: name(page), ends: ends, price: priceAfter(text),
                                    cancel: page.cancelLinks.first { sameSite($0, page.url) }))
            }
        }
        if first(orderPlaced, in: text) != nil {
            let total = total(text), order = orderNumber(text)
            guard total != nil || order != nil else { return nil }   // thanks alone isn't a receipt
            let (by, days) = returns(text, now: now, calendar: calendar, dayFirst: dayFirst)
            return .receipt(Receipt(shop: name(page), total: total, order: order, returnBy: by, returnDays: days))
        }
        return nil
    }

    // MARK: What the page says

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: .caseInsensitive) }

    private static let trialStarted = regex([
        "your (?:[\\w-]+ ){0,4}trial (?:has (?:now )?(?:started|begun)|is (?:now )?active|(?:will )?ends?|expires|runs until|lasts until)\\b",
        "(?:you're|you are) (?:now )?on (?:a|your) (?:[\\w-]+ ){0,4}trial",
        "you(?:'ve| have) started (?:a|your) (?:[\\w-]+ ){0,4}trial",
        "welcome to your (?:[\\w-]+ ){0,4}trial",
        "enjoy your (?:[\\w-]+ ){0,3}free trial",
        "free trial (?:has (?:started|begun)|started|activated|confirmed)",
    ].joined(separator: "|"))
    private static let orderPlaced = regex([
        "(?:thank you|thanks)[^.!\\n]{0,25} for (?:your|placing your|this) (?:[\\w-]+ ){0,2}(?:order|purchase)",
        "(?:thank you|thanks) for (?:shopping|buying|ordering)",
        "your order (?:is|has been|was) (?:now )?(?:confirmed|placed|received|complete)",
        "(?:we've|we have) (?:received|got) your order",
        "order (?:confirmed|placed|complete)\\b",
        "payment (?:successful|received|complete)\\b",
    ].joined(separator: "|"))

    private static let dateLead = regex("(?:trial (?:period )?(?:will )?(?:ends?|expires?|runs until|lasts until)|(?:won't|will not|not) be (?:charged|billed) until|(?:first|next) (?:payment|charge|bill(?:ing)?)(?: date| is| will be)?|(?:charged|billed)(?: [^.\\n]{0,30})? on|free until|cancel (?:any ?time )?before)")
    private static let length = regex("\\b(\\d{1,3}|one|two|three|six|seven|fourteen|thirty)[- ](day|week|month)s?(?:[- ](?:long))? (?:(?:free|risk-free) )?trial|\\bfree for (?:the first )?(\\d{1,3}|one|two|three|six|seven|fourteen|thirty) (day|week|month)s?|\\b(\\d{1,3}|one|two|three|six|seven|fourteen|thirty)[- ](day|week|month)s? (?:for )?free\\b")
    private static let numbers = ["one": 1, "two": 2, "three": 3, "six": 6, "seven": 7, "fourteen": 14, "thirty": 30]

    static func trialEnd(_ text: String, now: Date, calendar: Calendar, dayFirst: Bool) -> Date? {
        for match in matches(dateLead, in: text) {
            // The same sentence, near enough: a date further on is about something else.
            if let date = RecordDate.read(after(match, in: text, 60), now: now, dayFirst: dayFirst, calendar: calendar),
               date >= calendar.startOfDay(for: now) { return date }
        }
        guard let match = first(length, in: text) else { return nil }
        for i in [1, 3, 5] {
            guard let word = group(match, i, in: text)?.lowercased(), let unit = group(match, i + 1, in: text)?.lowercased(),
                  let count = Int(word) ?? numbers[word], count > 0 else { continue }
            let step: Calendar.Component = unit == "month" ? .month : .day
            return calendar.date(byAdding: step, value: unit == "week" ? count * 7 : count, to: calendar.startOfDay(for: now))
        }
        return nil
    }

    private static let money = "(?:(?:US|CA|AU|NZ)?[£$€]|\\b(?:GBP|USD|EUR|CAD|AUD)) ?\\d{1,3}(?:[,.]?\\d{3})*(?:[.,]\\d{2})?(?!\\d)|\\b\\d{1,3}(?:[,.]?\\d{3})*[.,]\\d{2} ?€"
    private static let recurring = regex("(\(money)) ?(?:/|per|a|an|every|each) ?(month|mo|year|yr|week|annum)\\b")
    static func priceAfter(_ text: String) -> String? {
        for match in matches(recurring, in: text) {
            guard let price = group(match, 1, in: text), let unit = group(match, 2, in: text)?.lowercased(),
                  price.contains(where: { ("1"..."9").contains($0) }) else { continue }   // "£0.00 a month" is the trial itself
            let every = ["mo": "month", "yr": "year", "annum": "year"][unit] ?? unit
            return "\(price) a \(every)"
        }
        return nil
    }

    /// The words that go before what you paid, the surest first. "Total" alone also matches "Subtotal" and "Total savings".
    private static let totals = ["(?:order|grand) total", "(?:total|amount) (?:paid|charged)", "you paid", "(?<!sub)(?<!sub-)(?<!sub )\\btotal(?! sav| items| discount)"]
        .map { regex($0 + "[^\\d£$€\\n]{0,30}\\n?[^\\d£$€\\n]{0,10}(\(money))") }
    static func total(_ text: String) -> String? {
        for shape in totals { if let match = first(shape, in: text), let found = group(match, 1, in: text) { return found } }
        return nil
    }

    private static let orderShape = regex("order\\s*(?:number|no\\.?|num\\.?|ref(?:erence)?|id|#)?\\s*(?:is)?\\s*[:#]?\\s*#?\\s*([A-Z0-9][A-Z0-9-]{3,29})\\b")
    static func orderNumber(_ text: String) -> String? {
        for match in matches(orderShape, in: text) {
            guard let found = group(match, 1, in: text), found.filter(\.isNumber).count >= 3 else { continue }   // not "order confirmed"
            if found.count == 4, let year = Int(found), (2000...2100).contains(year) { continue }
            if found.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil { continue }   // a date
            return found
        }
        return nil
    }

    private static let returnLead = regex("(?:returns? (?:it |them |items? |this order )?(?:by|until|before)|return (?:window|period) (?:ends|closes)(?: on)?|returnable (?:until|by)|eligible for return (?:until|through|by))")
    private static let returnLength = regex("(\\d{1,3})[- ]days?[- ](?:(?:free|easy|money[- ]back|no[- ]quibble) )?(?:returns?|refunds?|money[- ]back)|(?:returns?|refunds?)[^.\\n]{0,40} within (\\d{1,3}) days|within (\\d{1,3}) days[^.\\n]{0,40} (?:returns?|refunds?)")
    /// A number of days is counted from today, not from when it arrives, so it's never later than the shop's own last day.
    static func returns(_ text: String, now: Date, calendar: Calendar, dayFirst: Bool) -> (Date?, Int?) {
        for match in matches(returnLead, in: text) {
            if let date = RecordDate.read(after(match, in: text, 40), now: now, dayFirst: dayFirst, calendar: calendar),
               date >= calendar.startOfDay(for: now) { return (date, nil) }
        }
        guard let match = first(returnLength, in: text),
              let days = [1, 2, 3].lazy.compactMap({ group(match, $0, in: text).flatMap(Int.init) }).first, (1...366).contains(days) else { return (nil, nil) }
        return (calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)), days)
    }

    // MARK: Bits

    /// The site's own name for itself, if it's a sensible one; otherwise its address.
    private static func name(_ page: Page) -> String {
        let given = page.siteName.split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
        return String(text[range.upperBound...].prefix(count))
    }
}
