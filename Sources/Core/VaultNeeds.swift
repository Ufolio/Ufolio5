import Foundation

/// What in The Vault wants something from you, soonest and most serious first: a trial about to charge, the last days to
/// return something, and passwords that are breached, reused or easy to guess.
enum VaultNeed: Identifiable, Equatable {
    case trial(VaultItem, days: Int)
    case returns(VaultItem, days: Int)
    /// Every password with this as its worst trouble, by site.
    case passwords(PasswordHealth.Issue, hosts: [String])

    var id: String {
        switch self {
        case .trial(let item, _), .returns(let item, _): item.id.uuidString
        case .passwords(let issue, _): issue.rawValue
        }
    }

    /// Dates are shown from a week before.
    static let ahead = 7

    /// `done`: those whose reminder you've said Done to.
    static func all(items: [VaultItem], reports: [PasswordHealth.Report], done: Set<UUID> = [], now: Date = Date(), calendar: Calendar = .current) -> [VaultNeed] {
        let today = calendar.startOfDay(for: now)
        var dated: [(days: Int, need: VaultNeed)] = []
        for item in items where !done.contains(item.id) {
            guard let record = item.record, let day = item.date(for: record == .trial ? VaultItem.Key.trialEnds : VaultItem.Key.returnBy),
                  let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: day)).day, (0...ahead).contains(days) else { continue }
            dated.append((days, record == .trial ? .trial(item, days: days) : .returns(item, days: days)))
        }
        let passwords = [PasswordHealth.Issue.breached, .reused, .weak].compactMap { issue -> VaultNeed? in
            let hosts = reports.filter { $0.issues.first == issue }.map(\.host)
            return hosts.isEmpty ? nil : .passwords(issue, hosts: hosts)
        }
        return dated.sorted { $0.days != $1.days ? $0.days < $1.days : $0.need.id < $1.need.id }.map(\.need) + passwords
    }

    private static func when(_ days: Int) -> String { days == 0 ? "today" : days == 1 ? "tomorrow" : "in \(days) days" }

    var title: String {
        switch self {
        case .trial(let item, let days): let name = item.title.isEmpty ? "A free trial" : item.title.lowercased().contains("trial") ? item.title : item.title + " trial"
            return "\(name) ends \(Self.when(days))"
        case .returns(let item, let days):
            let name = item.title.isEmpty ? "an order" : item.title
            return days == 0 ? "Today is the last day to return \(name)" : days == 1 ? "1 day left to return \(name)" : "\(days) days left to return \(name)"
        case .passwords(let issue, let hosts):
            let one = hosts.count == 1, count = one ? "1 password" : "\(hosts.count.formatted()) passwords"
            switch issue {
            case .breached: return count + (one ? " has" : " have") + " been in a data breach"
            case .reused: return one ? "1 login shares its password with another site" : "\(hosts.count.formatted()) logins share a password with another site"
            default: return count + (one ? " is" : " are") + " easy to guess"
            }
        }
    }

    var detail: String {
        switch self {
        case .trial(let item, _):
            let price = item.value(for: VaultItem.Key.trialPrice) ?? ""
            return price.isEmpty ? "Cancel before then if you don’t want to be charged." : "Then \(price)"
        case .returns(let item, _): return [item.value(for: VaultItem.Key.total), item.value(for: VaultItem.Key.returnBy).map { "Return by " + $0 }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .passwords(_, let all):
            let hosts = all.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }   // two accounts on a site, named once
            return hosts.prefix(3).joined(separator: ", ") + (hosts.count > 3 ? " and \((hosts.count - 3).formatted()) more" : "")
        }
    }

    var symbol: String {
        switch self {
        case .trial: "bell.fill"
        case .returns: "bag.fill"
        case .passwords(let issue, _): issue.symbol
        }
    }
}

/// The Vault's last few things picked or copied, for Today's "Used lately". Kept as fingerprints made with a key that only
/// an open Vault has, so what's on disk names nothing.
enum VaultLately {
    private static let key = "vault.lately", keep = 8
    static func adding(_ print: String, to list: [String]) -> [String] { Array(([print] + list.filter { $0 != print }).prefix(keep)) }

    /// Off the main thread, as everything that reads The Vault.
    /// One at a time: two used at once both read the list, and the second's write lost the first.
    static func note(_ id: String) {
        guard let lock = Vault.derivedKey(for: "used lately") else { return }
        let print = BreachCheck.fingerprint(id, key: lock)
        writing.withLock {
            let d = UserDefaults.standard
            d.set(adding(print, to: d.stringArray(forKey: key) ?? []), forKey: key)
        }
    }
    private static let writing = NSLock()
    /// Those of `ids` used lately, latest first.
    static func recent(among ids: [String]) -> [String] {
        let kept = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !kept.isEmpty, let lock = Vault.derivedKey(for: "used lately") else { return [] }
        let known = Dictionary(ids.map { (BreachCheck.fingerprint($0, key: lock), $0) }, uniquingKeysWith: { a, _ in a })
        return kept.compactMap { known[$0] }
    }
}
