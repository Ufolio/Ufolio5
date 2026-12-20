import Foundation

/// Free trials and receipts in The Vault. Each is an ordinary "Other" item, told apart by what its fields are for
/// ("trial-ends", "receipt-shop"), so what's on disk is the same as ever: an older Ufolio shows one as a plain item
/// with the same details (a new kind would have stopped it opening The Vault at all).
extension VaultItem {
    enum Record: String, CaseIterable, Identifiable {
        case trial, receipt
        var id: String { rawValue }
        var title: String { self == .trial ? "Free Trial" : "Receipt" }
        var plural: String { self == .trial ? "Free Trials" : "Receipts" }
        var symbol: String { self == .trial ? "bell.fill" : "bag.fill" }

        var template: [Field] {
            switch self {
            case .trial: [
                Field(label: "Ends", key: Key.trialEnds),
                Field(label: "Then Costs", key: Key.trialPrice),
                Field(label: "Cancel Page", key: Key.trialCancel),
            ]
            case .receipt: [
                Field(label: "Shop", key: Key.shop),
                Field(label: "Total", key: Key.total),
                Field(label: "Order Number", key: Key.order),
                Field(label: "Bought", key: Key.bought),
                Field(label: "Return By", key: Key.returnBy),
                Field(label: "Page", key: Key.page),
            ]
            }
        }
    }

    enum Key {
        static let trialEnds = "trial-ends", trialPrice = "trial-price", trialCancel = "trial-cancel"
        static let shop = "receipt-shop", total = "receipt-total", order = "receipt-order"
        static let bought = "receipt-bought", returnBy = "receipt-return", page = "receipt-page"
        static let dates: Set<String> = [trialEnds, bought, returnBy]
    }

    init(record: Record, title: String = "") {
        self.init(kind: .other, title: title)
        fields = record.template
    }

    var record: Record? {
        guard kind == .other else { return nil }
        for field in fields {
            if field.key?.hasPrefix("trial-") == true { return .trial }
            if field.key?.hasPrefix("receipt-") == true { return .receipt }
        }
        return nil
    }

    /// What it's called in The Vault: a trial and a receipt by their own names.
    var kindTitle: String { record?.title ?? kind.title }
    var kindSymbol: String { record?.symbol ?? kind.symbol }

    mutating func set(_ key: String, _ value: String?) {
        guard let value, let i = fields.firstIndex(where: { $0.key == key }) else { return }
        fields[i].value = value
    }
    mutating func set(_ key: String, date: Date?) { set(key, date.map(RecordDate.text)) }
    func date(for key: String) -> Date? { value(for: key).flatMap { RecordDate.read($0) } }

    /// Its web page: where a trial is cancelled, or the order's own page. Only ever a web address.
    var link: URL? {
        guard let text = value(for: record == .trial ? Key.trialCancel : Key.page) else { return nil }
        let typed = text.trimmingCharacters(in: .whitespaces)
        let url = URL(string: typed.contains("://") ? typed : "https://" + typed)
        return url.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host?.isEmpty == false ? $0 : nil }
    }

    var recordSummary: String {
        switch record {
        case .trial:
            return [value(for: Key.trialEnds).map { "Ends " + $0 }, value(for: Key.trialPrice)].compactMap { $0 }.joined(separator: " · ")
        case .receipt:
            return [value(for: Key.total), value(for: Key.returnBy).map { "Return by " + $0 } ?? value(for: Key.bought)]
                .compactMap { $0 }.joined(separator: " · ")
        case nil: return ""
        }
    }
}

extension VaultItem.Field {
    var isDate: Bool { key.map(VaultItem.Key.dates.contains) ?? false }
}

/// Dates as kept in a record and as read off pages: "12 January 2027".
enum RecordDate {
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    static func text(_ date: Date) -> String { text(date, calendar: gregorian) }
    static func text(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.day ?? 1) \(months[(c.month ?? 1) - 1].capitalized) \(c.year ?? 2000)"
    }

    /// Written the same whatever calendar the Mac uses.
    static var gregorian: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }

    private static let monthWord = "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\\.?"
    private static let shapes: [(NSRegularExpression, (year: Int, month: Int, day: Int))] = [
        ("\\b(\\d{4})-(\\d{2})-(\\d{2})\\b", (1, 2, 3)),
        ("\\b(\\d{1,2})(?:st|nd|rd|th)?[\\s-]+(?:of\\s+)?\(monthWord)(?:,?[\\s-]+(\\d{4}))?\\b", (3, 2, 1)),
        ("\\b\(monthWord)\\s+(\\d{1,2})(?:st|nd|rd|th)?(?:,?\\s+(\\d{4}))?\\b", (3, 1, 2)),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: .caseInsensitive), $0.1) }
    private static let slashes = try! NSRegularExpression(pattern: "\\b(\\d{1,2})[/.](\\d{1,2})[/.](\\d{4}|\\d{2})\\b")

    /// The first date in `text`. One with no year is the next time that day comes round. 03/04/2027 is read the way the
    /// Mac's region writes dates (`dayFirst`), unless only one way makes sense.
    static func read(_ text: String, now: Date = Date(), dayFirst: Bool = dayComesFirst, calendar: Calendar = gregorian) -> Date? {
        let whole = NSRange(text.startIndex..., in: text)
        func part(_ match: NSTextCheckingResult, _ i: Int) -> String? { Range(match.range(at: i), in: text).map { String(text[$0]) } }
        var best: (at: Int, date: Date)?
        func offer(_ at: Int, _ date: Date?) { if let date, at < (best?.at ?? .max) { best = (at, date) } }
        for (shape, order) in shapes {
            for match in shape.matches(in: text, range: whole).prefix(4) {
                guard let d = part(match, order.day).flatMap(Int.init), let m = part(match, order.month) else { continue }
                let month = Int(m) ?? months.firstIndex { $0.hasPrefix(m.lowercased().prefix(3)) }.map { $0 + 1 }
                guard let month else { continue }
                offer(match.range.location, date(part(match, order.year).flatMap(Int.init), month, d, now: now, calendar: calendar))
            }
        }
        for match in slashes.matches(in: text, range: whole).prefix(4) {
            guard let a = part(match, 1).flatMap(Int.init), let b = part(match, 2).flatMap(Int.init), var y = part(match, 3).flatMap(Int.init) else { continue }
            if y < 100 { y += 2000 }
            let dayIsFirst = a > 12 ? true : b > 12 ? false : dayFirst
            offer(match.range.location, date(y, dayIsFirst ? b : a, dayIsFirst ? a : b, now: now, calendar: calendar))
        }
        return best?.date
    }

    static var dayComesFirst: Bool {
        let order = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: .current) ?? "d M"
        guard let d = order.firstIndex(of: "d"), let m = order.firstIndex(of: "M") else { return true }
        return d < m
    }

    private static func date(_ year: Int?, _ month: Int, _ day: Int, now: Date, calendar: Calendar) -> Date? {
        func make(_ y: Int) -> Date? {
            guard (1...12).contains(month), (1...31).contains(day), (2000...2100).contains(y),
                  let date = calendar.date(from: DateComponents(year: y, month: month, day: day)),
                  calendar.component(.day, from: date) == day else { return nil }   // 31 February isn't 3 March
            return date
        }
        if let year { return make(year) }
        let this = calendar.component(.year, from: now)
        guard let soon = make(this) else { return make(this + 1) }
        return soon < calendar.startOfDay(for: now) ? make(this + 1) : soon
    }
}
