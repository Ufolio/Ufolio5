import Foundation

/// The one-time notices when Force Field passes 1,000, 10,000, 100,000 and a million ads and
/// trackers blocked ("abducted").
enum AbductionMilestones {
    static let all = [1_000, 10_000, 100_000, 1_000_000]
    private static let key = "abductionMilestone"
    private static let quietKey = "abductionMilestoneQuietUntil"

    /// Whether a milestone may be announced now: milestone notices are on (Settings › Force Field,
    /// or the notice's Turn Off) and haven't been muted in the last day. A milestone passed while
    /// they're quiet is still counted, just not announced.
    static func noticesAllowed(now: Date = Date(), store: UserDefaults = .standard) -> Bool {
        guard store.object(forKey: Prefs.milestoneNotices) as? Bool ?? true else { return false }
        guard let quietUntil = store.object(forKey: quietKey) as? Date else { return true }
        // Muted while the clock was set ahead: once it's put right, a day's quiet would otherwise last until that date.
        return now >= quietUntil || quietUntil.timeIntervalSince(now) > 86_400
    }

    /// The notice's Mute button: no milestone notices for 24 hours.
    static func mute(now: Date = Date(), store: UserDefaults = .standard) {
        store.set(now.addingTimeInterval(86_400), forKey: quietKey)
    }

    /// The notice's Turn Off button: none until switched back on in Settings › Force Field.
    static func turnOff(store: UserDefaults = .standard) { store.set(false, forKey: Prefs.milestoneNotices) }

    /// The milestone just passed, if one is due (each shows once). The very first check only
    /// remembers where you are, so years of blocking don't arrive as a burst of old news.
    static func check(total: Int, store: UserDefaults = .standard) -> Int? {
        let reached = all.last { total >= $0 } ?? 0
        guard let shown = store.object(forKey: key) as? Int else { store.set(reached, forKey: key); return nil }
        // After the blocked count is reset, the record drops back with it. It used to stay at the
        // old high mark, so the milestones never came round again on the fresh count.
        if reached < shown { store.set(reached, forKey: key); return nil }
        guard reached > shown else { return nil }
        store.set(reached, forKey: key)
        return reached
    }

    static func message(_ milestone: Int) -> (title: String, detail: String) {
        let n = milestone.formatted()
        let values = ["count": n]
        let detail: String = switch milestone {
        case ..<10_000: Live.text("notice.milestone.first", "Ufolio’s beam has cleared \(n) ads and trackers from your pages. It’s only getting started.", values)
        case ..<100_000: Live.text("notice.milestone.second", "That’s \(n) ads and trackers beamed off your pages. The mothership has noticed.", values)
        case ..<1_000_000: Live.text("notice.milestone.third", "\(n) ads and trackers abducted. The mothership is proud.", values)
        default: Live.text("notice.milestone.fourth", "\(n) ads and trackers abducted. You’re an honorary alien now.", values)
        }
        return (Live.text("notice.milestone.title", "\(n) ads abducted", values), detail)
    }
}

/// World UFO Day, 2 July: the start page's saucer takes a flight across the sky.
enum UFODay {
    static func isToday(_ date: Date = Date(), calendar: Calendar = .current) -> Bool {
        // By July as everyone means it: on a Mac set to the Hebrew, Islamic or Persian calendar it was some other day.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let c = gregorian.dateComponents([.month, .day], from: date)
        return c.month == 7 && c.day == 2
    }
}
