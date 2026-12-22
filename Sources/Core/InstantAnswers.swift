import Foundation

/// Answers worked out on this Mac as you type in the address field: sums, units and the time somewhere. Nothing typed
/// leaves the Mac for them (currency would need today's rates from a service, so it isn't one).
struct InstantAnswer: Equatable {
    /// What's shown large: the answer.
    let answer: String
    /// Under it: what was worked out.
    let detail: String
    /// Copied by Return.
    let copy: String
    enum Kind: Equatable { case sum, unit, time }
    let kind: Kind
}

enum InstantAnswers {
    /// The answer for what's typed, if it's a sum, a conversion or a time somewhere.
    static func answer(_ raw: String, now: Date = Date(), locale: Locale = .current) -> InstantAnswer? {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.count <= 120 else { return nil }
        return time(q, now: now, locale: locale) ?? conversion(q) ?? sum(q)
    }

    // MARK: Sums

    /// "12*(3+4)", "2^10", "15% of 80", "100/7". Only a sum with an operator in it (a number alone, a date, a phone
    /// number written with dashes isn't one).
    static func sum(_ q: String) -> InstantAnswer? {
        // "1.000,50": thousands the other way round. No answer, rather than a wrong one.
        if q.contains(","), q.range(of: #"\.\d+,"#, options: .regularExpression) != nil { return nil }
        var text = pointed(q).lowercased().replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: "")
        if text.hasPrefix("=") { text.removeFirst() }
        if text.hasSuffix("=") { text.removeLast() }
        // "15% of 80"
        if let of = text.range(of: "% of ") {
            text = "(" + text[..<of.lowerBound] + "/100)*(" + text[of.upperBound...] + ")"
        }
        guard text.contains(where: \.isNumber), text.contains(where: { "+-*/^%".contains($0) }),
              text.allSatisfy({ "0123456789.+-*/^%() ".contains($0) }) else { return nil }
        // A date (2026-12-21) or a phone number (555-0172), or a number with a sign in front, isn't a sum.
        let compact = text.replacingOccurrences(of: " ", with: "")
        // Written with slashes too, either way round ("21/12/2026", "2026/12/21", "21-12-2026"): each was worked out as a sum.
        if compact.range(of: #"^\d{4}[-/]\d{1,2}[-/]\d{1,2}$"#, options: .regularExpression) != nil
            || compact.range(of: #"^\d{1,2}[-/]\d{1,2}[-/](\d{2}|\d{4})$"#, options: .regularExpression) != nil
            || compact.range(of: #"^\d{3,}-\d{3,}(-\d+)*$"#, options: .regularExpression) != nil
            || compact.range(of: #"^[+-]?\d+(\.\d+)?$"#, options: .regularExpression) != nil { return nil }
        var parser = SumParser(Array(compact))
        guard let value = parser.parse(), value.isFinite else { return nil }
        let shown = number(value)
        // Typed with its own "=" at the end: it said "2+2= =".
        var asked = q.trimmingCharacters(in: .whitespaces)
        while asked.hasSuffix("=") { asked.removeLast() }
        return InstantAnswer(answer: shown, detail: asked.trimmingCharacters(in: .whitespaces) + " =", copy: shown, kind: .sum)
    }

    /// A comma that can only be a decimal one made a point, as conversions read it: "1,5*2" was worked out as 15*2. Those
    /// between thousands are left.
    private static func pointed(_ q: String) -> String {
        guard q.contains(",") else { return q }
        return q.replacingOccurrences(of: #"(?<![\d,.])(0(?=,\d)|\d+(?=,(?:\d{1,2}|\d{4,})(?![\d,.]))),(\d+)(?![\d,.])"#,
                                      with: "$1.$2", options: .regularExpression)
    }

    /// Numbers, + - * / ^ (power) % (of a hundred) and brackets, the usual way round.
    private struct SumParser {
        let chars: [Character]
        var at = 0
        init(_ chars: [Character]) { self.chars = chars }

        mutating func parse() -> Double? {
            guard let value = expression(depth: 0), at == chars.count else { return nil }
            return value
        }
        private var next: Character? { at < chars.count ? chars[at] : nil }
        private mutating func expression(depth: Int) -> Double? {
            guard depth < 40, var value = term(depth: depth) else { return nil }
            while let c = next, c == "+" || c == "-" {
                at += 1
                guard let right = term(depth: depth) else { return nil }
                value = c == "+" ? value + right : value - right
            }
            return value
        }
        private mutating func term(depth: Int) -> Double? {
            guard var value = unary(depth: depth) else { return nil }
            while let c = next, c == "*" || c == "/" {
                at += 1
                guard let right = unary(depth: depth) else { return nil }
                if c == "/" { guard right != 0 else { return nil }; value /= right } else { value *= right }
            }
            return value
        }
        /// A sign goes on the power, not its base: -2^2 is -4, as on a calculator (it said 4).
        private mutating func unary(depth: Int) -> Double? {
            guard depth < 140 else { return nil }
            if next == "-" { at += 1; return unary(depth: depth + 1).map { -$0 } }
            if next == "+" { at += 1; return unary(depth: depth + 1) }
            return power(depth: depth)
        }
        private mutating func power(depth: Int) -> Double? {
            guard let base = percent(depth: depth) else { return nil }
            if next == "^" {
                at += 1
                guard let exponent = unary(depth: depth + 1) else { return nil }   // right to left: 2^3^2 is 2^9; 2^-1 is a half
                return pow(base, exponent)
            }
            return base
        }
        private mutating func percent(depth: Int) -> Double? {
            guard var value = atom(depth: depth) else { return nil }
            while next == "%" { at += 1; value /= 100 }
            return value
        }
        private mutating func atom(depth: Int) -> Double? {
            if next == "(" {
                at += 1
                guard let value = expression(depth: depth + 1), next == ")" else { return nil }
                at += 1
                return value
            }
            let start = at
            while let c = next, c.isNumber || c == "." { at += 1 }
            guard at > start else { return nil }
            return Double(String(chars[start..<at]))
        }
    }

    // MARK: Units

    private struct Unit {
        let kind: String
        /// How many of the kind's base unit one of these is (temperature is worked out on its own).
        let factor: Double
        let name: String
    }

    private static let units: [String: Unit] = {
        var all: [String: Unit] = [:]
        func add(_ kind: String, _ factor: Double, _ name: String, _ words: [String]) {
            for word in words { all[word] = Unit(kind: kind, factor: factor, name: name) }
        }
        add("length", 0.001, "millimetres", ["mm", "millimetre", "millimetres", "millimeter", "millimeters"])
        add("length", 0.01, "centimetres", ["cm", "centimetre", "centimetres", "centimeter", "centimeters"])
        add("length", 1, "metres", ["m", "metre", "metres", "meter", "meters"])
        add("length", 1000, "kilometres", ["km", "kms", "kilometre", "kilometres", "kilometer", "kilometers"])
        add("length", 0.0254, "inches", ["in", "inch", "inches", "\""])
        add("length", 0.3048, "feet", ["ft", "foot", "feet", "'"])
        add("length", 0.9144, "yards", ["yd", "yds", "yard", "yards"])
        add("length", 1609.344, "miles", ["mi", "mile", "miles"])
        add("mass", 0.001, "grams", ["g", "gram", "grams", "gramme", "grammes"])
        add("mass", 1, "kilograms", ["kg", "kgs", "kilo", "kilos", "kilogram", "kilograms"])
        add("mass", 0.45359237, "pounds", ["lb", "lbs", "pound", "pounds"])
        add("mass", 0.028349523125, "ounces", ["oz", "ounce", "ounces"])
        add("mass", 6.35029318, "stone", ["st", "stone", "stones"])
        add("volume", 0.001, "millilitres", ["ml", "millilitre", "millilitres", "milliliter", "milliliters"])
        add("volume", 1, "litres", ["l", "litre", "litres", "liter", "liters"])
        add("volume", 0.56826125, "pints", ["pt", "pint", "pints"])
        add("volume", 4.54609, "gallons", ["gal", "gallon", "gallons"])
        add("volume", 3.785411784, "US gallons", ["us gal", "us gallon", "us gallons"])
        add("volume", 0.24, "cups", ["cup", "cups"])
        add("speed", 1, "km/h", ["kph", "km/h", "kmh"])
        add("speed", 1.609344, "mph", ["mph"])
        add("speed", 3.6, "m/s", ["m/s", "mps"])
        add("speed", 1.852, "knots", ["knot", "knots", "kn"])
        add("data", 1, "bytes", ["b", "byte", "bytes"])
        add("data", 1e3, "kB", ["kb", "kilobyte", "kilobytes"])
        add("data", 1e6, "MB", ["mb", "megabyte", "megabytes"])
        add("data", 1e9, "GB", ["gb", "gigabyte", "gigabytes"])
        add("data", 1e12, "TB", ["tb", "terabyte", "terabytes"])
        add("time", 1, "seconds", ["s", "sec", "secs", "second", "seconds"])
        add("time", 60, "minutes", ["min", "mins", "minute", "minutes"])
        add("time", 3600, "hours", ["h", "hr", "hrs", "hour", "hours"])
        add("time", 86400, "days", ["d", "day", "days"])
        add("time", 604_800, "weeks", ["wk", "wks", "week", "weeks"])
        add("temperature", 1, "°C", ["c", "°c", "celsius", "centigrade"])
        add("temperature", 1, "°F", ["f", "°f", "fahrenheit"])
        add("temperature", 1, "K", ["k", "kelvin"])
        return all
    }()

    /// Made once: it was compiled afresh at every keystroke in the address field.
    private static let conversionPattern = try? NSRegularExpression(
        pattern: #"^\s*(-?(?:\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:[.,]\d+)?))\s*([a-z°/"' ]+?)\s+(?:in|to|into|as)\s+([a-z°/"' ]+?)\s*\??$"#,
        options: .caseInsensitive)

    /// "5 km in miles", "100f to c", "3.5 lb in kg".
    static func conversion(_ q: String) -> InstantAnswer? {
        guard let match = conversionPattern?.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)), match.numberOfRanges == 4,
              let a = Range(match.range(at: 1), in: q), let b = Range(match.range(at: 2), in: q), let c = Range(match.range(at: 3), in: q)
        else { return nil }
        // "1,000 km" is a thousand (it was read as 1.0); "1,5 kg" is still one and a half, and "0,500 kg" a half.
        let digits = String(q[a])
        let grouped = digits.range(of: #"^-?[1-9]\d{0,2}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil
        guard let value = Double(grouped ? digits.replacingOccurrences(of: ",", with: "") : digits.replacingOccurrences(of: ",", with: "."))
        else { return nil }
        let fromWord = q[b].lowercased().trimmingCharacters(in: .whitespaces)
        let toWord = q[c].lowercased().trimmingCharacters(in: .whitespaces)
        guard let from = units[fromWord], let to = units[toWord], from.kind == to.kind, fromWord != toWord else { return nil }
        let result: Double
        if from.kind == "temperature" {
            let celsius = switch from.name { case "°F": (value - 32) * 5 / 9; case "K": value - 273.15; default: value }
            result = switch to.name { case "°F": celsius * 9 / 5 + 32; case "K": celsius + 273.15; default: celsius }
        } else {
            result = value * from.factor / to.factor
        }
        guard result.isFinite else { return nil }
        // Six figures, but never fewer than the whole number has: a mile in millimetres said 1,609,340, not 1,609,344.
        let whole = abs(result) >= 1 ? Int(log10(abs(result)).rounded(.down)) + 1 : 0
        let shown = number(result, digits: min(15, max(6, whole)))
        let given = number(value)
        return InstantAnswer(answer: "\(shown) \(said(to, after: shown))", detail: "\(given) \(said(from, after: given))", copy: shown, kind: .unit)
    }

    /// A unit's name after its number: one of it is "1 mile", "1 inch" (it said "1 miles", "1 kilometres").
    private static func said(_ unit: Unit, after shown: String) -> String {
        guard shown == "1" || shown == "-1" else { return unit.name }
        switch unit.name {
        case "inches": return "inch"
        case "feet": return "foot"
        case "US gallons": return "US gallon"
        default:
            let plural = unit.name.hasSuffix("s") && !unit.name.contains("/") && unit.name.first?.isLowercase == true
            return plural ? String(unit.name.dropLast()) : unit.name
        }
    }

    // MARK: The time somewhere

    /// Places by name that aren't the last part of a time zone's name.
    private static let places: [String: String] = [
        "uk": "Europe/London", "britain": "Europe/London", "england": "Europe/London", "scotland": "Europe/London",
        "wales": "Europe/London", "ireland": "Europe/Dublin", "france": "Europe/Paris", "germany": "Europe/Berlin",
        "spain": "Europe/Madrid", "italy": "Europe/Rome", "netherlands": "Europe/Amsterdam", "japan": "Asia/Tokyo",
        "china": "Asia/Shanghai", "beijing": "Asia/Shanghai", "india": "Asia/Kolkata", "delhi": "Asia/Kolkata",
        "mumbai": "Asia/Kolkata", "australia": "Australia/Sydney", "new zealand": "Pacific/Auckland",
        "san francisco": "America/Los_Angeles", "la": "America/Los_Angeles", "seattle": "America/Los_Angeles",
        "nyc": "America/New_York", "boston": "America/New_York", "washington": "America/New_York",
        "miami": "America/New_York", "texas": "America/Chicago", "dallas": "America/Chicago", "austin": "America/Chicago",
        "california": "America/Los_Angeles", "canada": "America/Toronto", "brazil": "America/Sao_Paulo",
        "mexico": "America/Mexico_City", "dubai": "Asia/Dubai", "uae": "Asia/Dubai", "singapore": "Asia/Singapore",
        "korea": "Asia/Seoul", "south korea": "Asia/Seoul", "hong kong": "Asia/Hong_Kong", "russia": "Europe/Moscow",
        "south africa": "Africa/Johannesburg", "egypt": "Africa/Cairo", "turkey": "Europe/Istanbul",
        "gmt": "GMT", "utc": "UTC", "pst": "America/Los_Angeles", "pdt": "America/Los_Angeles",
        "est": "America/New_York", "edt": "America/New_York", "cst": "America/Chicago", "cet": "Europe/Paris",
        "bst": "Europe/London", "jst": "Asia/Tokyo", "ist": "Asia/Kolkata", "aest": "Australia/Sydney",
    ]

    private static func zone(named raw: String) -> (TimeZone, String)? {
        let name = raw.lowercased().trimmingCharacters(in: .whitespaces)
        guard name.count >= 2 else { return nil }
        if let id = places[name], let zone = TimeZone(identifier: id) { return (zone, name.count <= 4 ? name.uppercased() : name.capitalized) }
        let wanted = name.replacingOccurrences(of: " ", with: "_")
        guard let id = TimeZone.knownTimeZoneIdentifiers.first(where: { ($0.split(separator: "/").last ?? "").lowercased() == wanted }),
              let zone = TimeZone(identifier: id) else { return nil }
        return (zone, String(id.split(separator: "/").last ?? "").replacingOccurrences(of: "_", with: " "))
    }

    /// "time in tokyo", "tokyo time", "what time is it in new york".
    static func time(_ q: String, now: Date, locale: Locale = .current) -> InstantAnswer? {
        let lower = q.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ?"))
        var place: String?
        for lead in ["what time is it in ", "what's the time in ", "what’s the time in ", "time in ", "current time in "] where lower.hasPrefix(lead) {
            place = String(lower.dropFirst(lead.count))
        }
        // Not an everyday phrase that ends a zone's name ("christmas time" was Christmas Island's, and Return copied it
        // rather than searching).
        if place == nil, lower.hasSuffix(" time"), !["christmas", "easter", "wake", "midway", "troll"].contains(String(lower.dropLast(5))) {
            place = String(lower.dropLast(5))
        }
        guard let place, let (zone, name) = zone(named: place) else { return nil }
        let clock = DateFormatter()
        clock.locale = locale
        clock.timeZone = zone
        clock.setLocalizedDateFormatFromTemplate("jjmm")
        let day = DateFormatter()
        day.locale = locale
        day.timeZone = zone
        day.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        let shown = clock.string(from: now)
        let difference = zone.secondsFromGMT(for: now) - TimeZone.current.secondsFromGMT(for: now)
        let hours = Double(abs(difference)) / 3600
        let amount = hours == hours.rounded() ? "\(Int(hours)) hour\(hours == 1 ? "" : "s")" : "\(number(hours)) hours"
        let relative = difference == 0 ? "the same as here" : difference > 0 ? "\(amount) ahead" : "\(amount) behind"
        return InstantAnswer(answer: shown, detail: "\(name) · \(day.string(from: now)) · \(relative)", copy: shown, kind: .time)
    }

    // MARK: Numbers

    /// Up to 10 significant figures, without trailing noise (0.1 + 0.2 shows 0.3), grouped in thousands.
    static func number(_ value: Double, digits: Int = 10) -> String {
        if value == 0 { return "0" }
        if abs(value) >= 1e15 || abs(value) < 1e-6 {
            return String(format: "%.6g", value)
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_GB")
        formatter.usesSignificantDigits = true
        formatter.maximumSignificantDigits = digits
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}
