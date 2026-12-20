import Combine
import Foundation

/// Boomerang: a tab thrown away until you need it ("Monday at 9:00"), which comes back by itself. What's away is kept
/// in one small file of your own (Boomerang.json), written whole and atomically each time; never from a private window.
@MainActor
final class Boomerang: ObservableObject {
    struct Item: Codable, Identifiable, Equatable {
        var id = UUID()
        var url: URL
        var title: String
        /// The profile and Orbit it was thrown from: it comes back there.
        var profile: UUID
        var orbit: UUID?
        /// How far down the page you were.
        var scrollY: Double = 0
        var thrown: Date
        var due: Date
    }

    static let shared = Boomerang(file: AppPaths.support.appendingPathComponent("Boomerang.json"))

    /// Next back first.
    @Published private(set) var items: [Item] = []
    private let file: URL
    /// The file is there but couldn't be opened: never saved over.
    private(set) var unreadable = false

    init(file: URL) {
        self.file = file
        switch AppPaths.read([Item].self, from: file, decoder: .keptDates) {
        case .found(let saved): items = saved.sorted { $0.due < $1.due }
        case .none, .damaged: break
        case .unreadable: unreadable = true
        }
    }

    /// Nil when it can't be kept (not a web page, or the file can't be written): the tab then stays where it is.
    @discardableResult
    func add(_ url: URL, title: String, profile: UUID, orbit: UUID?, scrollY: Double = 0, due: Date, now: Date = Date()) -> Item? {
        guard !unreadable, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let name = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        let item = Item(url: url, title: name.isEmpty ? (url.host ?? url.absoluteString) : name, profile: profile, orbit: orbit,
                        scrollY: scrollY.isFinite ? max(0, scrollY) : 0, thrown: now, due: due)
        items.append(item)
        items.sort { $0.due < $1.due }
        // Waited for, and only yes if it's on disk: a write that failed (a full disk) was never noticed, the tab closed,
        // and it was gone for good once Ufolio quit.
        let kept = items, file = self.file
        guard saveQueue.sync(execute: { Self.write(kept, to: file) }) else {
            items.removeAll { $0.id == item.id }
            return nil
        }
        return item
    }

    func remove(_ id: Item.ID) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        save()
    }

    /// A profile deleted: its pages go with it.
    func forget(profile: UUID) {
        guard items.contains(where: { $0.profile == profile }) else { return }
        items.removeAll { $0.profile == profile }
        save()
    }

    func due(by now: Date) -> [Item] { items.filter { $0.due <= now } }

    private let saveQueue = DispatchQueue(label: "Ufolio.boomerang.save", qos: .utility)
    /// Quitting, resetting, or closing the tab that was just thrown: waits for the last write to land.
    func flush() { saveQueue.sync {} }

    private func save() {
        guard !unreadable else { return }
        let items = self.items, file = self.file
        saveQueue.async { _ = Self.write(items, to: file) }
    }
    nonisolated private static func write(_ items: [Item], to file: URL) -> Bool {
        guard let data = try? JSONEncoder.keptDates.encode(items) else { return false }
        do { try data.write(to: file, options: .atomic); return true } catch { return false }
    }
}

/// The times offered for a Boomerang, worked out from now. Only ones that make sense: no "This Evening" at 10 at night,
/// and never the same moment twice under two names.
enum BoomerangTimes {
    struct Choice: Equatable { var title: String; var date: Date }

    static func choices(now: Date, calendar: Calendar = .current) -> [Choice] {
        var found: [Choice] = []
        func add(_ title: String, _ date: Date?, timed: Bool = true) {
            guard let date, date > now, !found.contains(where: { $0.date == date }) else { return }
            let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone))
            found.append(Choice(title: timed ? "\(title) at \(time)" : title, date: date))
        }
        func day(_ ahead: Int, at hour: Int) -> Date? {
            calendar.date(byAdding: .day, value: ahead, to: calendar.startOfDay(for: now))
                .flatMap { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: $0) }
        }
        add("In an Hour", calendar.date(byAdding: .hour, value: 1, to: now), timed: false)
        // At least two hours off, or it's "In an Hour" by another name.
        if let evening = day(0, at: 18), evening.timeIntervalSince(now) >= 7200 { add("This Evening", evening) }
        add("Tomorrow", day(1, at: 9))
        let weekday = calendar.component(.weekday, from: now)   // 1 is Sunday, 7 Saturday
        if (2...6).contains(weekday) { add("Saturday", day(7 - weekday, at: 9)) }
        add("Monday", day(weekday == 1 ? 1 : weekday == 2 ? 7 : 9 - weekday, at: 9))
        add("In a Month", calendar.date(byAdding: .month, value: 1, to: calendar.startOfDay(for: now))
            .flatMap { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }, timed: false)
        return found
    }

    /// "today at 18:00", "tomorrow at 9:00", "Monday at 9:00", or the date: how a time is said in a notice or the menu.
    static func said(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "today at \(time)"
        case 1: return "tomorrow at \(time)"
        case -1: return "yesterday at \(time)"
        case 2...6: return "\(date.formatted(.dateTime.weekday(.wide))) at \(time)"
        // With its year once the day alone could be taken for this year's.
        case 300...: return "\(date.formatted(.dateTime.day().month(.wide).year())) at \(time)"
        default: return "\(date.formatted(.dateTime.day().month(.wide))) at \(time)"
        }
    }
}

extension JSONDecoder {
    static var keptDates: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
extension JSONEncoder {
    static var keptDates: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted]; return e }
}
