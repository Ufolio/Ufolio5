import Foundation

/// A stretch of browsing in one part of a day, for the timeline in History & Bookmarks: a card with its time beside it.
struct HistorySitting: Identifiable {
    let title: String
    /// Newest first.
    let entries: [HistoryEntry]
    let sites: Int

    /// By its oldest page, so it stays the same card as more pages join it (a page is listed once in all of History).
    var id: String { "\u{0}sitting " + (entries.last?.id ?? "") }
    var latest: Date { entries.first?.lastVisit ?? .distantPast }

    /// One day's pages (newest first) as sittings, newest first. A new one starts after a break (`HistoryTrip.gap`), or
    /// as the morning turns to afternoon and so on, so that its name is true of everything in it.
    static func sittings(in entries: [HistoryEntry], today: Bool, calendar: Calendar = .current) -> [HistorySitting] {
        var groups: [(part: Part, entries: [HistoryEntry])] = []
        for entry in entries {
            let part = Part(hour: calendar.component(.hour, from: entry.lastVisit))
            if let last = groups.last, last.part == part, let page = last.entries.last,
               page.lastVisit.timeIntervalSince(entry.lastVisit) <= HistoryTrip.gap {
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append((part, [entry]))
            }
        }
        var named: Set<Part> = []
        return groups.map { group in
            // The second of a morning is "Earlier": its time is beside it.
            let title = named.insert(group.part).inserted ? group.part.title(today: today) : "Earlier"
            return HistorySitting(title: title, entries: group.entries,
                                  sites: Set(group.entries.map { Domains.site($0.url.host ?? $0.url.absoluteString) }).count)
        }
    }

    enum Part {
        case early, morning, afternoon, evening, night

        init(hour: Int) {
            switch hour {
            case ..<5: self = .early
            case ..<12: self = .morning
            case ..<17: self = .afternoon
            case ..<22: self = .evening
            default: self = .night
            }
        }

        func title(today: Bool) -> String {
            switch self {
            case .early: "Early hours"
            case .morning: today ? "This morning" : "Morning"
            case .afternoon: today ? "This afternoon" : "Afternoon"
            case .evening: today ? "This evening" : "Evening"
            case .night: today ? "Tonight" : "Night"
            }
        }
    }
}

/// The timeline as the rows a list draws, one view each, so that a long History is only laid out where you're looking.
enum HistoryRow: Identifiable {
    case day(String, pages: Int)
    /// `last`: the day's last card, which the line down the side stops at.
    case sitting(HistorySitting, last: Bool)
    case page(HistoryEntry, end: Bool, last: Bool)
    case gap(String, last: Bool)

    var id: String {
        switch self {
        case .day(let title, _): "\u{0}day " + title
        case .sitting(let sitting, _): sitting.id
        case .page(let entry, _, _): entry.id
        case .gap(let id, _): "\u{0}gap " + id
        }
    }

    /// A day's cards, without its heading.
    static func rows(of sittings: [HistorySitting]) -> [HistoryRow] {
        var rows: [HistoryRow] = []
        for (i, sitting) in sittings.enumerated() {
            let last = i == sittings.count - 1
            rows.append(.sitting(sitting, last: last))
            for (j, entry) in sitting.entries.enumerated() { rows.append(.page(entry, end: j == sitting.entries.count - 1, last: last)) }
            rows.append(.gap(sitting.id, last: last))
        }
        return rows
    }
}
