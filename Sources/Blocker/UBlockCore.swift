import Foundation
import JavaScriptCore

// uBlock Origin's scriptlets and filter syntax, worked out without the rest of Ufolio (so it can be tested alone).
// uBlock Origin is by Raymond Hill and contributors, GPLv3 (https://github.com/gorhill/uBlock), as Ufolio is.

/// One of uBlock's scriptlets (or a helper one depends on): its code, as uBlock injects it.
struct UBlockScriptlet: Codable, Equatable {
    /// "json-prune.js", or "safe-self.fn" for a helper.
    let name: String
    /// The JavaScript function's own name, to call it by ("jsonPrune").
    let fnName: String
    let code: String
    let dependencies: [String]
    /// "MAIN" (inside the page, before its own code) or "ISOLATED" (beside it, unseen by it).
    let world: String
    /// Only from lists uBlock trusts (its own): they can rewrite what a page fetches.
    let trusted: Bool
    let aliases: [String]
}

enum UBlockCore {
    // MARK: List preprocessing

    /// What Ufolio counts as true in a list's "!#if" lines: uBlock's own lists, in a WebKit browser that has
    /// user style sheets but no HTML filtering.
    static let truths: Set<String> = ["ext_ublock", "env_safari", "cap_user_stylesheet"]

    /// The list with each "!#if … !#else … !#endif" block resolved, and its "!#include" lines (the active ones)
    /// handed back to be fetched.
    static func preprocess(_ text: String) -> (text: String, includes: [String]) {
        var out: [Substring] = []
        var includes: [String] = []
        // Each open block: whether its lines are in, whether its outer block's are, and its condition.
        var stack: [(on: Bool, outer: Bool, condition: Bool)] = []
        out.reserveCapacity(text.utf8.count / 40)   // utf8: counting a list's characters walked all its megabytes first
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.hasPrefix("!#") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("!#if") {
                    let outer = stack.last?.on ?? true
                    let condition = evaluate(String(trimmed.dropFirst(4)))
                    stack.append((outer && condition, outer, condition))
                    continue
                }
                if trimmed.hasPrefix("!#else"), let top = stack.popLast() {
                    stack.append((top.outer && !top.condition, top.outer, !top.condition))
                    continue
                }
                if trimmed.hasPrefix("!#endif") { _ = stack.popLast(); continue }
                if trimmed.hasPrefix("!#include") {
                    if stack.last?.on ?? true {
                        let name = trimmed.dropFirst(9).trimmingCharacters(in: .whitespaces)
                        // A file beside the list, no further: never another folder or site.
                        if name.hasSuffix(".txt"), !name.contains("/"), !name.contains(".."), !name.isEmpty { includes.append(name) }
                    }
                    continue
                }
            }
            if stack.last?.on ?? true { out.append(line) }
        }
        return (out.joined(separator: "\n"), includes)
    }

    /// "!env_mobile && (env_safari || cap_user_stylesheet)".
    static func evaluate(_ expression: String) -> Bool {
        var tokens: [String] = []
        var word = ""
        for c in expression {
            if c.isLetter || c.isNumber || c == "_" { word.append(c); continue }
            if !word.isEmpty { tokens.append(word); word = "" }
            if c == "!" || c == "(" || c == ")" { tokens.append(String(c)) }
            else if c == "&" || c == "|" {
                if let last = tokens.last, last == String(c) { tokens[tokens.count - 1] = String(repeating: c, count: 2) }
                else { tokens.append(String(c)) }
            }
        }
        if !word.isEmpty { tokens.append(word) }
        var i = 0
        // Nesting capped: a list line of thousands of "!" or "(" ran the parser out of stack and Ufolio crashed (any
        // list you add goes through here). Past the cap the condition is false and the rest of the line is dropped.
        var depth = 0, tooDeep = false
        func or() -> Bool {
            var value = and()
            while i < tokens.count, tokens[i] == "||" { i += 1; let right = and(); value = value || right }
            return value
        }
        func and() -> Bool {
            var value = not()
            while i < tokens.count, tokens[i] == "&&" { i += 1; let right = not(); value = value && right }
            return value
        }
        func not() -> Bool {
            depth += 1
            defer { depth -= 1 }
            guard depth < 64 else { i = tokens.count; tooDeep = true; return false }
            if i < tokens.count, tokens[i] == "!" { i += 1; return !not() }
            if i < tokens.count, tokens[i] == "(" {
                i += 1
                let value = or()
                if i < tokens.count, tokens[i] == ")" { i += 1 }
                return value
            }
            guard i < tokens.count else { return false }
            defer { i += 1 }
            return truths.contains(tokens[i])
        }
        // False as a whole, as said above: the "!"s around the cut-off one turned its false into true.
        guard !tokens.isEmpty else { return false }
        let value = or()
        return tooDeep ? false : value
    }

    // MARK: Scriptlet modules

    /// The modules a module imports, as paths from uBlock's src/js folder ("resources/base.js", "urlskip.js").
    static func imports(of source: String, at path: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: #"(?:from|import)\s*['"](\.{1,2}/[\w./-]+\.js)['"]"#)
        let range = NSRange(source.startIndex..., in: source)
        return pattern.matches(in: source, range: range).compactMap {
            Range($0.range(at: 1), in: source).flatMap { resolve(String(source[$0]), from: path) }
        }
    }

    /// "./base.js" from "resources/json-prune.js" → "resources/base.js"; "../urlskip.js" → "urlskip.js". Nil for
    /// anything outside src/js.
    static func resolve(_ relative: String, from path: String) -> String? {
        var parts = path.split(separator: "/").dropLast().map(String.init)
        for piece in relative.split(separator: "/") {
            switch piece {
            case ".": continue
            case "..": guard !parts.isEmpty else { return nil }; parts.removeLast()
            default: parts.append(String(piece))
            }
        }
        let resolved = parts.joined(separator: "/")
        return resolved.hasSuffix(".js") && !resolved.isEmpty ? resolved : nil
    }

    /// An ES module turned into a function that returns its exports, its imports read from the others.
    static func wrap(_ source: String, at path: String) -> String {
        var text = source
        var exports: [String: String] = [:]   // exported name: local name
        func replace(_ pattern: String, _ make: ([String]) -> String) {
            let regex = try! NSRegularExpression(pattern: pattern)
            var result = ""
            var last = text.startIndex
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let whole = Range(match.range, in: text) else { continue }
                let groups = (0..<match.numberOfRanges).map { i in Range(match.range(at: i), in: text).map { String(text[$0]) } ?? "" }
                result += text[last..<whole.lowerBound] + make(groups)
                last = whole.upperBound
            }
            text = result + text[last...]
        }
        func module(_ relative: String) -> String { "__req(\(quoted(resolve(relative, from: path) ?? relative)))" }
        // Imports.
        replace(#"import\s*\{([^}]*)\}\s*from\s*['"]([^'"]+)['"]\s*;?"#) { g in
            let names = g[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .map { $0.replacingOccurrences(of: #"\s+as\s+"#, with: ": ", options: .regularExpression) }
            return "const { \(names.joined(separator: ", ")) } = \(module(g[2]));"
        }
        replace(#"import\s*\*\s*as\s+(\w+)\s+from\s*['"]([^'"]+)['"]\s*;?"#) { g in "const \(g[1]) = \(module(g[2]));" }
        replace(#"import\s+(\w+)\s+from\s*['"]([^'"]+)['"]\s*;?"#) { g in "const \(g[1]) = \(module(g[2])).default;" }
        replace(#"import\s*['"]([^'"]+)['"]\s*;?"#) { g in "\(module(g[1]));" }
        // Exports.
        replace(#"export\s*\{([^}]*)\}\s*;?"#) { g in
            for piece in g[1].split(separator: ",") {
                let words = piece.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: " as ").map { $0.trimmingCharacters(in: .whitespaces) }
                guard let local = words.first, !local.isEmpty else { continue }
                exports[words.count > 1 ? words[1] : local] = local
            }
            return ""
        }
        replace(#"export\s+default\s+"#) { _ in exports["default"] = "__default"; return "const __default = " }
        replace(#"export\s+((?:async\s+)?function\s*\*?|const|let|var|class)\s+(\w+)"#) { g in
            exports[g[2]] = g[2]
            return "\(g[1]) \(g[2])"
        }
        let returned = exports.sorted { $0.key < $1.key }.map { "\(quoted($0.key)): \($0.value)" }.joined(separator: ", ")
        return "__mods[\(quoted(path))] = function() {\n\(text)\nreturn { \(returned) };\n};\n"
    }

    /// uBlock's scriptlets, read out of its modules (keyed by path from src/js): each one's code, the helpers it needs,
    /// and the world it runs in. Throws if the modules can't be run or hold no scriptlets.
    static func catalog(from modules: [String: String]) throws -> [UBlockScriptlet] {
        guard modules["resources/scriptlets.js"] != nil else { throw UBlockError("uBlock’s scriptlets weren’t downloaded.") }
        var bundle = "var __mods = {}, __cache = {};\nfunction __req(p) { if (!(p in __cache)) { __cache[p] = {}; __cache[p] = __mods[p](); } return __cache[p]; }\n"
        for (path, source) in modules.sorted(by: { $0.key < $1.key }) { bundle += wrap(source, at: path) }
        bundle += """
        var __list = __req("resources/scriptlets.js").builtinScriptlets;
        var __out = JSON.stringify(__list.map(function (d) {
            return {
                name: d.name, fnName: d.fn.name, code: d.fn.toString(),
                dependencies: (d.dependencies || []).map(function (x) { return typeof x === 'function' ? x.details.name : x; }),
                world: d.world || 'MAIN', trusted: !!d.requiresTrust, aliases: d.aliases || []
            };
        }));
        """
        guard let context = JSContext() else { throw UBlockError("JavaScript isn’t available.") }
        var failure: String?
        context.exceptionHandler = { _, error in failure = error?.toString() }
        context.evaluateScript(bundle)
        if let failure { throw UBlockError("uBlock’s scriptlets couldn’t be read: \(failure)") }
        guard let json = context.objectForKeyedSubscript("__out")?.toString(), let data = json.data(using: .utf8) else {
            throw UBlockError("uBlock’s scriptlets couldn’t be read.")
        }
        let list = try JSONDecoder().decode([UBlockScriptlet].self, from: data)
        guard list.count > 20, list.contains(where: { $0.name == "json-prune.js" }) else { throw UBlockError("uBlock’s scriptlets came out incomplete.") }
        return list
    }

    // MARK: Filters

    /// "a, 'b, c', \\,d" → ["a", "b, c", ",d"]: the arguments inside "+js(…)", as uBlock reads them.
    static func arguments(_ body: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        var atStart = true
        let characters = Array(body)
        // A quote only counts as one if it's closed right before the next comma or the end, as in uBlock: in
        // `"isPro":false, "isPro":true` the quotes are part of what's looked for, and were taken off.
        func closes(_ quote: Character, from start: Int) -> Bool {
            var i = start + 1
            while i < characters.count, characters[i] != quote { i += characters[i] == "\\" ? 2 : 1 }
            guard i < characters.count else { return false }
            i += 1
            while i < characters.count, characters[i] == " " || characters[i] == "\t" { i += 1 }
            return i == characters.count || characters[i] == ","
        }
        for (i, c) in characters.enumerated() {
            if escaped {
                escaped = false
                if let q = quote, c == q { current.append(c) }        // \' inside '…': a quote
                else if quote == nil, c == "," { current.append(c) }   // \, : a comma, not the next argument
                else { current.append("\\"); current.append(c) }      // anything else is the scriptlet's (its patterns)
                continue
            }
            if c == "\\" { escaped = true; continue }
            if let q = quote {
                if c == q { quote = nil; continue }
                current.append(c)
                continue
            }
            if atStart, c == " " || c == "\t" { continue }
            if atStart, c == "'" || c == "\"" || c == "`", closes(c, from: i) { quote = c; atStart = false; continue }
            if c == "," {
                out.append(current.trimmingCharacters(in: .whitespaces))
                current = ""; atStart = true
                continue
            }
            atStart = false
            current.append(c)
        }
        if escaped { current.append("\\") }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !out.isEmpty || !last.isEmpty { out.append(last) }
        return out
    }

    /// The scriptlet filters of some lists: for each site (or "site.*", for any of its top-level domains), the
    /// scriptlets it gets ("+args") and the ones it's excepted from ("-args"). "args" is the JSON of the arguments,
    /// the scriptlet's name made whole ("json-prune.js"). "" holds exceptions for everywhere.
    struct Index {
        var bySite: [String: [String]] = [:]
        /// Filters that name sites they're not for too ("~music.youtube.com,youtube.com"): kept with those sites, so
        /// the "~" holds for its own filter only. It was an exception for the site, and took away the same scriptlet
        /// that another filter gave it (or one for all of example.com, from sub.example.com).
        var scoped: [String: [(key: String, unless: Set<String>)]] = [:]
        var count = 0

        init() {}

        init(lists: [String], aliases: [String: String]) {
            let encoder = JSONEncoder()   // made once: a new one was made for every scriptlet line
            for text in lists {
                for raw in text.split(whereSeparator: \.isNewline) where raw.contains("+js(") {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    guard !line.hasPrefix("!"), line.hasSuffix(")") else { continue }
                    let exception: Bool
                    let split: Range<String.Index>
                    if let r = line.range(of: "#@#+js(") { exception = true; split = r }
                    else if let r = line.range(of: "##+js(") { exception = false; split = r }
                    else { continue }
                    let body = String(line[split.upperBound..<line.index(before: line.endIndex)])
                    var args = UBlockCore.arguments(body)
                    if var name = args.first {
                        if !name.hasSuffix(".js") { name += ".js" }
                        args[0] = aliases[name] ?? name
                    }
                    guard let key = (try? encoder.encode(args)).flatMap({ String(data: $0, encoding: .utf8) }) else { continue }
                    let sites = line[..<split.lowerBound].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    // Only exceptions may apply everywhere (as uBlock).
                    if sites.isEmpty {
                        if exception { bySite["", default: []].append("-" + key); count += 1 }
                        continue
                    }
                    var positive: [String] = [], negative: Set<String> = []
                    for var site in sites where !site.isEmpty {
                        let negated = site.hasPrefix("~")
                        if negated { site.removeFirst() }
                        // Regex, path and "in a frame of" forms: not supported here.
                        if site.contains("/") || site.contains(">>") || site.isEmpty { continue }
                        // As WebKit names it: written "пример.рф" in a list, an international site never got its scriptlets.
                        site = FilterConverter.asciiHost(site)
                        if negated { negative.insert(site) } else { positive.append(site) }
                    }
                    // Never a whole ending ("com", "co.uk", "github.io"): one line in a list ran a scriptlet on every site
                    // under it, every sign-in page included.
                    if !exception { positive.removeAll { !$0.contains(".") || Domains.twoPartSuffixes.contains($0) || Domains.threePartSuffixes.contains($0) } }
                    for site in positive {
                        // No exception to an exception: an exception's "~" sites are left out.
                        if exception { bySite[site, default: []].append("-" + key) }
                        else if negative.isEmpty { bySite[site, default: []].append("+" + key) }
                        else { scoped[site, default: []].append((key, negative)) }
                        count += 1
                    }
                }
            }
        }

        /// The scriptlets for a page on `host`, as argument lists, in a fixed order.
        func scriptlets(for host: String) -> [[String]] {
            let host = host.lowercased()
            var keys: [String] = []
            var names = [host]
            var rest = Substring(host)
            while let dot = rest.firstIndex(of: ".") { rest = rest[rest.index(after: dot)...]; if !rest.isEmpty { names.append(String(rest)) } }
            // "google.*": the site at any top-level domain, so only the public suffix ("co.uk", "com") stands for the
            // ".*". Every shorter name was tried as well, so google.example.com and youtube.blogspot.com got
            // google.com's and YouTube's scriptlets.
            let site = Domains.site(host)
            let isAddress = site.contains(":") || site.allSatisfy { $0.isNumber || $0 == "." }
            let suffix = isAddress ? nil : site.firstIndex(of: ".").map { String(site[site.index(after: $0)...]) }
            for name in names {
                keys.append(name)
                if let suffix, name.count > suffix.count + 1, name.hasSuffix("." + suffix) {
                    keys.append(String(name.dropLast(suffix.count + 1)) + ".*")
                }
            }
            let matched = Set(keys)
            var all = Set<String>()
            for key in keys + [""] {
                if let found = bySite[key] { all.formUnion(found) }
                for entry in scoped[key] ?? [] where entry.unless.isDisjoint(with: matched) { all.insert("+" + entry.key) }
            }
            if all.isEmpty || all.contains("-[]") { return [] }
            let decoder = JSONDecoder()
            return all.filter { $0.hasPrefix("+") && !all.contains("-" + $0.dropFirst()) }
                .sorted()
                .compactMap { (try? decoder.decode([String].self, from: Data($0.dropFirst().utf8))) }
        }
    }

    // MARK: The code a page gets

    /// The code for a page's scriptlets, one script for each world: helpers first, then each scriptlet called with
    /// its arguments (one that fails doesn't stop the rest). Nil for a world with none.
    static func code(for calls: [[String]], catalog: [String: UBlockScriptlet], trusted: Bool) -> (main: String?, isolated: String?) {
        var worlds: [String: (functions: [String: String], calls: [String])] = [:]
        for call in calls {
            guard let name = call.first, let scriptlet = catalog[name], trusted || !scriptlet.trusted,
                  // Its name goes into the page's code as it is: one that isn't a plain name (an unnamed function's "")
                  // made the whole script fail to parse, and every other scriptlet on the page with it.
                  scriptlet.fnName.range(of: #"^[A-Za-z_$][A-Za-z0-9_$]*$"#, options: .regularExpression) != nil else { continue }
            var entry = worlds[scriptlet.world] ?? ([:], [])
            var pending = [scriptlet.name]
            while let next = pending.popLast() {
                guard entry.functions[next] == nil, let found = catalog[next] else { continue }
                entry.functions[next] = found.code
                pending.append(contentsOf: found.dependencies)
            }
            let args = call.dropFirst().map(quoted).joined(separator: ", ")
            entry.calls.append("try { \(scriptlet.fnName)(\(args)); } catch { }")
            worlds[scriptlet.world] = entry
        }
        func assemble(_ world: String) -> String? {
            guard let entry = worlds[world], !entry.calls.isEmpty else { return nil }
            return "(function ufolioScriptlets() {\nconst scriptletGlobals = {};\n"
                + entry.functions.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n")
                + "\n" + entry.calls.joined(separator: "\n") + "\n})();"
        }
        return (assemble("MAIN"), assemble("ISOLATED"))
    }

    /// A JavaScript string literal.
    static func quoted(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.fragmentsAllowed])) ?? Data("[\"\"]".utf8)
        let array = String(data: data, encoding: .utf8) ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }
}

struct UBlockError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
