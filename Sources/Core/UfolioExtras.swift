import Foundation

/// The one-time notices when Force Field passes 1,000, 10,000, 100,000 and a million ads and
/// trackers blocked ("abducted").
enum AbductionMilestones {
    static let all = [1_000, 10_000, 100_000, 1_000_000]
    private static let key = "abductionMilestone"

    /// The milestone just passed, if one is due (each shows once). The very first check only
    /// remembers where you are, so years of blocking don't arrive as a burst of old news.
    static func check(total: Int, store: UserDefaults = .standard) -> Int? {
        let reached = all.last { total >= $0 } ?? 0
        guard let shown = store.object(forKey: key) as? Int else { store.set(reached, forKey: key); return nil }
        guard reached > shown else { return nil }
        store.set(reached, forKey: key)
        return reached
    }

    static func message(_ milestone: Int) -> (title: String, detail: String) {
        let n = milestone.formatted()
        let detail: String = switch milestone {
        case ..<10_000: "Ufolio’s beam has cleared \(n) ads and trackers from your pages. It’s only getting started."
        case ..<100_000: "That’s \(n) ads and trackers beamed off your pages. The mothership has noticed."
        case ..<1_000_000: "\(n) ads and trackers abducted. The mothership is proud."
        default: "\(n) ads and trackers abducted. You’re an honorary alien now."
        }
        return ("\(n) ads abducted", detail)
    }
}

/// World UFO Day, 2 July: the start page's saucer takes a flight across the sky.
enum UFODay {
    static func isToday(_ date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.month, .day], from: date)
        return c.month == 7 && c.day == 2
    }
}
