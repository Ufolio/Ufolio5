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
        guard let record = item.record else { return nil }
        let day = item.date(for: record == .trial ? VaultItem.Key.trialEnds : VaultItem.Key.returnBy)
        guard let day, let remind = Self.time(for: day, now: now, calendar: calendar) else { forget(item.id); return nil }
        let old = items.first { $0.id == item.id }
        var new = Item(id: item.id, kind: record == .trial ? .trial : .returns, name: item.title.isEmpty ? record.title : item.title,
                       day: day, link: item.link, remind: remind)
        if let old, old.day == day { new.remind = old.remind; new.done = old.done }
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

    /// Those whose day is past go.
    func tidy(now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let kept = items.filter { $0.day >= today }
        if kept.count != items.count { items = kept; save() }
    }

    func forgetAll() { items = []; unreadable = false; save() }

    private func change(_ id: UUID, _ edit: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[i]
        edit(&item)
        if item != items[i] { items[i] = item; save() }
    }

    /// What a reminder says.
    nonisolated static func words(_ item: Item, now: Date = Date(), calendar: Calendar = .current) -> (title: String, detail: String) {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: item.day)).day ?? 0
        let when = days <= 0 ? "today" : days == 1 ? "tomorrow" : "on " + item.day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        switch item.kind {
        case .trial: return ("\(item.name): your free trial ends \(when)", "Cancel before then if you don’t want to be charged.")
        case .returns: return ("\(item.name): last day to return it is \(days <= 0 || days == 1 ? when : String(when.dropFirst(3)))", "Send it back by then if you’re not keeping it.")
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
}
