import Foundation

/// Comparing Ufolio's version numbers, for Software Update and the minimum-version check.
enum AppVersion {
    /// "0.10.0" > "0.9.2". A test build ("0.50.0-beta.2") comes after 0.49.x and before
    /// 0.50.0 itself; between test builds, beta.10 > beta.2.
    /// Whether a copy is offered beta updates: what you chose in Settings, else yes for a beta
    /// itself (a beta on the Stable channel was never offered the next beta).
    static func followsBeta(_ version: String, chosen: Bool?) -> Bool {
        chosen ?? version.contains("-beta")
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> (numbers: [Int], label: [Substring]?) {
            let halves = v.split(separator: "-", maxSplits: 1)
            let numbers = (halves.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
            return (numbers, halves.count > 1 ? halves[1].split(separator: ".") : nil)
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.numbers.count, y.numbers.count) {
            let l = i < x.numbers.count ? x.numbers[i] : 0, r = i < y.numbers.count ? y.numbers[i] : 0
            if l != r { return l > r }
        }
        switch (x.label, y.label) {
        case (nil, nil): return false
        case (nil, _): return true      // the finished version beats its test builds
        case (_, nil): return false
        case let (l?, r?):
            for i in 0..<max(l.count, r.count) {
                guard i < l.count else { return false }
                guard i < r.count else { return true }
                if let ln = Int(l[i]), let rn = Int(r[i]) {
                    if ln != rn { return ln > rn }
                } else if l[i] != r[i] {
                    return l[i] > r[i]
                }
            }
            return false
        }
    }
}
