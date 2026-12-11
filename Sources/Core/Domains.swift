import Foundation

/// A host's site ("news.bbc.co.uk" → "bbc.co.uk"), as Ufolio2 groups them.
enum Domains {
    private static let twoPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "ltd.uk", "plc.uk", "net.uk", "sch.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "co.nz", "org.nz", "co.jp", "ne.jp", "or.jp",
        "co.in", "co.za", "com.br", "com.mx", "com.ar", "com.tr", "com.cn", "com.hk", "com.sg", "com.tw",
        "co.kr", "co.id", "com.my", "com.ph", "co.il", "com.ua", "com.pl", "co.at", "com.es", "com.co",
    ]

    static func site(_ host: String) -> String {
        // IP addresses are whole sites, so local devices ending in .1.1 aren't lumped together.
        let lower = host.lowercased()
        if lower.contains(":") || (!lower.isEmpty && lower.allSatisfy { $0.isNumber || $0 == "." }) { return lower }
        let parts = lower.strippingWWW.split(separator: ".").map(String.init)
        guard parts.count > 2 else { return parts.joined(separator: ".") }
        let lastTwo = parts.suffix(2).joined(separator: ".")
        if twoPartSuffixes.contains(lastTwo) { return parts.suffix(3).joined(separator: ".") }
        return lastTwo
    }
}

extension String {
    var strippingWWW: String { hasPrefix("www.") ? String(dropFirst(4)) : self }
}
