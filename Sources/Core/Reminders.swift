import Combine
import Foundation

/// When to speak up about a free trial that's about to charge, or a last day to return something. The details are in The
/// Vault; The Vault is locked most of the time, so what a reminder has to say (its name, its date and its page) is kept
/// here as well, in a small file of its own (Reminders.json), and nothing else.
@MainActor
final class Reminders: ObservableObject {
    enum Kind: String, Codable { case trial, returns }
    struct Item: Codable, Identifiable, Equatable {
        /// The Vault item's own id.
        var id: UUID
        var kind: Kind
        var name: String
        /// The day it ends (its first moment: a trial can charge from midnight).
        var day: Date
        /// The same day as a date ("4 January 2027"), whatever the time zone: `day` is put right from it when you travel.
        var date: String?
        var link: URL?
        /// When to say so next.
        var remind: Date
        /// You've seen to it: not said again.
        var done = false
    }

    static let shared = Reminders(file: AppPaths.support.appendingPathComponent("Reminders.json"))

    @Published private(set) var items: [Item] = []
    private let file: URL
    private var unreadable = false

    init(file: URL) {
        self.file = file
        switch AppPaths.read([Item].self, from: file, decoder: .keptDates) {
        case .found(let saved): items = saved
        case .none, .damaged: break
        case .unreadable: unreadable = true
        }
    }

    /// Two days before at 10:00; closer than that, the day before; closer still, straight away. Nil once it's over.
    nonisolated static func time(for day: Date, now: Date, calendar: Calendar = .current) -> Date? {
        guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)), now < end else { return nil }
        for ahead in [2, 1] {
            if let date = calendar.date(byAdding: .day, value: -ahead, to: calendar.startOfDay(for: day)),
               let at = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: date), at > now { return at }
        }
        return now
    }

    /// The reminder for a trial or receipt in The Vault: made, moved with its date, or taken away when it has none.
    /// One you've already seen to stays quiet unless its date changes. Returns it if there's one still to come.
    @discardableResult
    func follow(_ item: VaultItem, now: Date = Date(), calendar: Calendar = .current) -> Item? {
        // (The link without its query: kept outside The Vault, an order page's ?token= opened the order for anyone.)
        // Its own fields all taken out in The Vault: an ordinary item now, and its reminder still came.
        guard let record = item.record else { forget(item.id); return nil }
        let day = item.date(for: record == .trial ? VaultItem.Key.trialEnds : VaultItem.Key.returnBy)
        guard let day, let remind = Self.time(for: day, now: now, calendar: calendar) else { forget(item.id); return nil }
        let old = items.first { $0.id == item.id }
        var new = Item(id: item.id, kind: record == .trial ? .trial : .returns, name: item.title.isEmpty ? record.title : item.title,
                       day: day, date: RecordDate.text(day), link: Self.plainLink(item.link), remind: remind)
        // The same date in another time zone is the same day: one you'd seen to was said again once you'd travelled.
        if let old, old.day == day || (old.date != nil && old.date == new.date) { new.remind = old.remind; new.done = old.done }
        if new != old {
            items.removeAll { $0.id == item.id }
            items.append(new)
            save()
        }
        return new.done ? nil : new
    }

    func forget(_ id: UUID) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        save()
    }

    func due(by now: Date) -> [Item] { items.filter { !$0.done && $0.remind <= now }.sorted { $0.day < $1.day } }
    var next: Date? { items.lazy.filter { !$0.done }.map(\.remind).min() }

    func finish(_ id: UUID) { change(id) { $0.done = true } }

    /// Said: again tomorrow at 10:00 unless you've seen to it, as a notice can come and go with nobody looking.
    func said(_ id: UUID, now: Date = Date(), calendar: Calendar = .current) {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
            .flatMap { calendar.date(bySettingHour: 10, minute: 0, second: 0, of: $0) }
        change(id) { $0.remind = tomorrow ?? now.addingTimeInterval(86_400) }
    }

    /// Not seen after all (its notice was replaced by another at once): said again as soon as there's room.
    func sayAgain(_ id: UUID, now: Date = Date()) { change(id) { if !$0.done { $0.remind = now } } }

    /// Those whose day is past go. Days are put to this time zone first: kept as a moment, 4 January set in London was
    /// 3 January in New York, said a day early and dropped on the day itself.
    func tidy(now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let kept = items.map { item -> Item in
            guard let date = item.date, let day = RecordDate.read(date), day != item.day else { return item }
            var moved = item
            if item.remind > now { moved.remind = item.remind.addingTimeInterval(day.timeIntervalSince(item.day)) }
            moved.day = day
            return moved
        }.filter { $0.day >= today }
        if kept != items { items = kept; save() }
    }

    /// Whether it's worth a macOS notification: still to come, and by the last day. Said on that day, its next time is the
    /// day after, and "Cancel before then" was sent once it had already charged.
    nonisolated static func sends(_ item: Item, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        !item.done && item.remind > now && calendar.startOfDay(for: item.remind) <= item.day
    }

    /// Whether it's really on disk: with a full disk, or a file that couldn't be opened, it goes when Ufolio quits.
    func landed(_ id: UUID) -> Bool {
        flush()
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder.keptDates.decode([Item].self, from: data) else { return false }
        return saved.contains { $0.id == id }
    }

    func forgetAll() {
        items = []
        unreadable = false
        save()
        // And the copies kept of it when it was once damaged: they name every trial and order in it.
        let folder = file.deletingLastPathComponent()
        let present = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in ResetPlan.damagedCopies(of: [file.lastPathComponent], among: present) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func change(_ id: UUID, _ edit: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[i]
        edit(&item)
        if item != items[i] { items[i] = item; save() }
    }

    /// What a reminder says. `dated`: always the date, for a notification that may be seen a day after it was sent.
    nonisolated static func words(_ item: Item, now: Date = Date(), dated: Bool = false, calendar: Calendar = .current) -> (title: String, detail: String) {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: item.day)).day ?? 0
        let near = !dated && days <= 1
        let when = near ? (days <= 0 ? "today" : "tomorrow") : "on " + item.day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        switch item.kind {
        case .trial: return ("\(item.name): your free trial ends \(when)", "Cancel before then if you don’t want to be charged.")
        case .returns: return ("\(item.name): last day to return it is \(near ? when : String(when.dropFirst(3)))", "Send it back by then if you’re not keeping it.")
        }
    }

    private let saveQueue = DispatchQueue(label: "Ufolio.reminders.save", qos: .utility)
    func flush() { saveQueue.sync {} }
    private func save() {
        guard !unreadable else { return }
        let items = self.items, file = self.file
        saveQueue.async {
            if items.isEmpty { try? FileManager.default.removeItem(at: file); return }
            if let data = try? JSONEncoder.keptDates.encode(items) { try? data.write(to: file, options: .atomic) }
        }
    }

    /// A link with its query and fragment taken off (where tokens go).
    static func plainLink(_ url: URL?) -> URL? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.url
    }
}
