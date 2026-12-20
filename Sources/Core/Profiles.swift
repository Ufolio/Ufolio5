import Foundation
import os

/// Profiles, as in Safari: Personal plus any you add (Work, School…), each with its own
/// history, Favourites, recently closed tabs, cookies and website data, and its own windows.
/// Off until switched on in Settings › Profiles. Personal is the browser as it always was:
/// its data stays where it is, so switching profiles on or off never moves anything.
struct Profile: Codable, Identifiable, Equatable, Hashable {
    enum Tint: String, Codable, CaseIterable, Identifiable {
        case blue, purple, pink, red, orange, yellow, green, teal, gray
        var id: String { rawValue }
        /// Its name as VoiceOver says it, in British spelling ("Grey", not "Gray").
        var spoken: String { self == .gray ? "Grey" : rawValue.capitalized }
        /// A colour this version doesn't know (one from a newer Ufolio) is blue: it used to fail the whole list,
        /// and every profile but Personal vanished, to be saved over at the next change.
        init(from decoder: Decoder) throws {
            self = Tint(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .blue
        }
    }
    var id: UUID
    var name: String
    /// An SF Symbol.
    var symbol: String
    var color: Tint
    var isPersonal: Bool { id == Profiles.personalID }
}

enum Profiles {
    static let personalID = UUID(uuidString: "00000000-0000-0000-0000-00000000F001")!
    static let personal = Profile(id: personalID, name: "Personal", symbol: "person.fill", color: .blue)
    static let key = "profiles.list"
    /// What VoiceOver says for each icon.
    static func symbolName(_ symbol: String) -> String {
        switch symbol {
        case "person.fill": "Person"
        case "briefcase.fill": "Briefcase"
        case "graduationcap.fill": "Graduation Cap"
        case "house.fill": "House"
        case "building.2.fill": "Office"
        case "laptopcomputer": "Laptop"
        case "gamecontroller.fill": "Game Controller"
        case "heart.fill": "Heart"
        case "star.fill": "Star"
        case "leaf.fill": "Leaf"
        case "airplane": "Aeroplane"
        case "paintbrush.fill": "Paintbrush"
        default: symbol.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " ").capitalized
        }
    }
    static let symbols = ["person.fill", "briefcase.fill", "graduationcap.fill", "house.fill", "building.2.fill",
                          "laptopcomputer", "gamecontroller.fill", "heart.fill", "star.fill", "leaf.fill",
                          "airplane", "paintbrush.fill"]

    /// Personal first, then the ones you added, in the order you added them.
    static func all(defaults: UserDefaults = .standard) -> [Profile] {
        // One by one: a damaged entry loses only itself.
        struct Lossy: Decodable { let profile: Profile?; init(from d: Decoder) throws { profile = try? Profile(from: d) } }
        // Decoded again only when the saved list changes: windows, the toolbar and Settings ask on every redraw, and
        // each was a JSON decode on the main thread.
        let data = defaults.data(forKey: key)
        let added: [Profile]
        if let kept = lastRead.withLock({ $0 }), kept.data == data {
            added = kept.list
        } else {
            added = data.flatMap { try? JSONDecoder().decode([Lossy].self, from: $0) }?.compactMap(\.profile) ?? []
            lastRead.withLock { $0 = (data, added) }
        }
        let saved = added.first { $0.isPersonal } ?? personal
        return [saved] + added.filter { !$0.isPersonal }
    }

    /// The saved list as last read, and what it held.
    private static let lastRead = OSAllocatedUnfairLock<(data: Data?, list: [Profile])?>(initialState: nil)

    static func profile(_ id: UUID, defaults: UserDefaults = .standard) -> Profile? {
        all(defaults: defaults).first { $0.id == id }
    }

    /// The profile, or Personal when it no longer exists.
    static func resolve(_ id: UUID?, defaults: UserDefaults = .standard) -> Profile {
        id.flatMap { profile($0, defaults: defaults) } ?? all(defaults: defaults)[0]
    }

    @discardableResult
    static func add(name: String, symbol: String, color: Profile.Tint, defaults: UserDefaults = .standard) -> Profile {
        var list = all(defaults: defaults)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // The next number not taken: with an earlier one deleted, the count gave two profiles the same name.
        var number = list.count + 1
        while list.contains(where: { $0.name == "Profile \(number)" }) { number += 1 }
        let profile = Profile(id: UUID(), name: trimmed.isEmpty ? "Profile \(number)" : String(trimmed.prefix(40)),
                              symbol: symbol, color: color)
        list.append(profile)
        save(list, defaults)
        return profile
    }

    /// Personal's name, icon and colour can change too; it just can't be removed.
    static func update(_ profile: Profile, defaults: UserDefaults = .standard) {
        var list = all(defaults: defaults)
        guard let i = list.firstIndex(where: { $0.id == profile.id }) else { return }
        var changed = profile
        let trimmed = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        changed.name = trimmed.isEmpty ? list[i].name : String(trimmed.prefix(40))
        list[i] = changed
        save(list, defaults)
    }

    static func remove(_ id: UUID, defaults: UserDefaults = .standard) {
        guard id != personalID else { return }
        save(all(defaults: defaults).filter { $0.id != id }, defaults)
    }

    private static func save(_ list: [Profile], _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
    }
}
