import Foundation
import Security

/// A site's rules for new passwords, so the strong password Ufolio offers on a sign-up form is one
/// the site accepts first time.
///
/// Rules come from the page's `passwordrules` attribute (Apple's format, which Safari reads too:
/// "required: upper; required: digit; allowed: [-_]; minlength: 8; maxlength: 16;"), the field's
/// `maxlength`, and a short list of well-known sites that set limits without saying so.
struct PasswordRules: Equatable {
    var required: [Set<Character>] = []
    var allowed: Set<Character> = []
    var minLength = 0
    var maxLength = Int.max
    /// The most times one character may appear in a row (nil: no limit).
    var maxConsecutive: Int?

    var isEmpty: Bool { required.isEmpty && allowed.isEmpty && minLength == 0 && maxLength == .max && maxConsecutive == nil }

    static let upper = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let lower = Set("abcdefghijklmnopqrstuvwxyz")
    static let digit = Set("0123456789")
    /// Apple's "special": the printable ASCII that isn't a letter or digit (and isn't a space).
    static let special = Set("-~!@#$%^&*_+=`|(){}[:;\"'<>,.?]/\\")
    static let printable = upper.union(lower).union(digit).union(special)

    /// Reads Apple's format. Anything it doesn't understand is skipped, never a reason to give up.
    static func parse(_ text: String) -> PasswordRules {
        var rules = PasswordRules()
        for rule in text.split(separator: ";") {
            let parts = rule.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch name {
            case "required":
                // "required: upper, lower" means one of either; separate lines mean one of each.
                let set = classes(value)
                // Each once, and no more than 16: a page repeating "required: upper;" thousands of times had every
                // one of 200 tries make a password that long, holding Ufolio up.
                if !set.isEmpty, !rules.required.contains(set), rules.required.count < 16 { rules.required.append(set) }
            case "allowed":
                rules.allowed.formUnion(classes(value))
            case "minlength":
                if let n = Int(value), n > 0 { rules.minLength = max(rules.minLength, n) }
            case "maxlength":
                // Never below 6 (a passcode site's own): a page saying 1 had a one-letter password offered as "Strong".
                if let n = Int(value), n > 0 { rules.maxLength = min(rules.maxLength, max(n, 6)) }
            case "max-consecutive":
                if let n = Int(value), n > 0 { rules.maxConsecutive = min(rules.maxConsecutive ?? .max, n) }
            default: continue
            }
        }
        return rules
    }

    /// "upper, digit, [-_!]" → the characters they name together.
    private static func classes(_ text: String) -> Set<Character> {
        var out = Set<Character>()
        var rest = Substring(text)
        while !rest.isEmpty {
            rest = rest.drop { $0 == " " || $0 == "," }
            if rest.hasPrefix("[") {
                // A custom set: everything up to the closing "]" (a "]" first in the set is part of it).
                var inner = rest.dropFirst()
                var chars: [Character] = []
                if inner.first == "]" { chars.append("]"); inner = inner.dropFirst() }
                while let c = inner.first, c != "]" { chars.append(c); inner = inner.dropFirst() }
                out.formUnion(chars.filter { printable.contains($0) || $0 == "]" })
                rest = inner.dropFirst()
                continue
            }
            let word = rest.prefix { $0 != "," && $0 != " " }
            rest = rest.dropFirst(word.count)
            switch word.lowercased() {
            case "upper": out.formUnion(upper)
            case "lower": out.formUnion(lower)
            case "digit": out.formUnion(digit)
            case "special": out.formUnion(special)
            case "ascii-printable", "unicode": out.formUnion(printable)
            default: break
            }
        }
        return out
    }

    /// Sites with limits they don't state on the page, by site ("signin.example.com" finds
    /// example.com). Empty for now: to be filled from Apple's open-source list
    /// (github.com/apple/password-manager-resources, quirks/password-rules.json), not guessed.
    nonisolated(unsafe) static var quirks: [String: String] = [:]

    /// Everything known about a field: the page's own rules first, then the site's known quirks,
    /// then the field's maxlength (a site that cuts a password short would save a different one).
    static func forField(host: String, attribute: String?, fieldMaxLength: Int?) -> PasswordRules {
        var rules = attribute.map(parse) ?? PasswordRules()
        if rules.isEmpty, let quirk = quirks[Domains.site(host)] { rules = parse(quirk) }
        if let n = fieldMaxLength, n > 0 { rules.maxLength = min(rules.maxLength, max(n, 6)) }
        return rules
    }
}

extension PasswordGenerator {
    /// A strong password the site's rules accept. Ufolio's usual kind ("abcdef-ghijk7-Lmnopq") when
    /// the site allows it, as it's easy to read out and type; otherwise random from what's allowed,
    /// with one of everything required, as long as the site permits (up to 24 characters).
    static func make(following rules: PasswordRules) -> String {
        if rules.isEmpty { return make() }
        let usual = make()
        if accepts(usual, rules) { return usual }

        let pool = rules.allowed.union(rules.required.reduce(into: Set<Character>()) { $0.formUnion($1) })
        // With no allowed set named, letters and digits (and a few safe symbols if a symbol's required).
        // Characters easily mistaken for each other are left out, unless the site allows few enough to need them.
        let lookalikes = Set<Character>("lIO0")
        let alphabet = Array(pool.isEmpty ? PasswordRules.upper.union(PasswordRules.lower).union(PasswordRules.digit) : pool)
            .filter { (!pool.isEmpty && pool.count < 20) || !lookalikes.contains($0) }
            .sorted()
        // Never more than 128: a page asking for "minlength: 999999999" froze Ufolio making it.
        let length = min(max(rules.minLength, min(rules.maxLength, 24), rules.required.count), 128)
        var candidate = ""
        for _ in 0..<200 {
            var chars: [Character] = rules.required.map { pick(Array($0).sorted()) }
            while chars.count < length { chars.append(pick(alphabet)) }
            shuffle(&chars)
            candidate = String(chars)
            if accepts(candidate, rules) { return candidate }
        }
        // Rules that can't all be met together (more required kinds than maxlength allows, say):
        // the last try, cut to the longest the site takes.
        return String(candidate.prefix(rules.maxLength))
    }

    /// Whether `password` meets every rule.
    static func accepts(_ password: String, _ rules: PasswordRules) -> Bool {
        let chars = Array(password)
        guard chars.count >= rules.minLength, chars.count <= rules.maxLength else { return false }
        for set in rules.required where !chars.contains(where: set.contains) { return false }
        if !rules.allowed.isEmpty || !rules.required.isEmpty {
            let pool = rules.allowed.union(rules.required.reduce(into: Set<Character>()) { $0.formUnion($1) })
            guard chars.allSatisfy(pool.contains) else { return false }
        }
        if let limit = rules.maxConsecutive {
            var run = 1
            for i in chars.indices.dropFirst() {
                run = chars[i] == chars[i - 1] ? run + 1 : 1
                if run > limit { return false }
            }
        }
        return true
    }

    private static func pick(_ from: [Character]) -> Character {
        from[secureRandom(from.count)]
    }

    private static func shuffle(_ chars: inout [Character]) {
        guard chars.count > 1 else { return }
        for i in stride(from: chars.count - 1, to: 0, by: -1) { chars.swapAt(i, secureRandom(i + 1)) }
    }

    /// A uniformly random number below `bound`, from the system's secure generator.
    static func secureRandom(_ bound: Int) -> Int {
        var generator = SystemRandomNumberGenerator()   // arc4random: cryptographically secure on macOS
        return Int.random(in: 0..<max(bound, 1), using: &generator)
    }
}
