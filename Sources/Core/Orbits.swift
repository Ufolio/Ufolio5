import Combine
import Foundation

struct OrbitID: Hashable, Codable {
    let raw: UUID
    init(_ raw: UUID = UUID()) { self.raw = raw }
    init(from decoder: Decoder) throws { raw = try decoder.singleValueContainer().decode(UUID.self) }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

/// A pinned tab's home page: it belongs to its Orbit, so every window showing that Orbit has it.
struct PinnedPage: Codable, Equatable, Identifiable {
    var id = UUID()
    var url: URL
    var title: String
}

/// A named set of tabs (Work, Personal, Study…), as Arc's Spaces. A window shows one at a time.
struct Orbit: Codable, Equatable, Identifiable {
    var id: OrbitID
    var name: String
    /// An SF Symbol name, or a single emoji.
    var icon: String
    var colour: Profile.Tint
    var pinned: [PinnedPage] = []

    /// An emoji is drawn as text; anything else is a symbol's name.
    var iconIsEmoji: Bool { Orbit.isEmoji(icon) }
    static func isEmoji(_ s: String) -> Bool {
        s.count == 1 && s.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0xFF }
    }

    static let symbols = ["house.fill", "briefcase.fill", "graduationcap.fill", "book.fill", "hammer.fill",
                          "paintbrush.fill", "gamecontroller.fill", "music.note", "cart.fill", "airplane",
                          "heart.fill", "star.fill", "leaf.fill", "flame.fill", "sparkles", "globe"]
}

/// One profile's Orbits, saved in `Orbits.json` in its folder. There is always at least one
/// ("Personal", with a house), and at most 12.
final class OrbitStore: ObservableObject {
    static let limit = 12
    static let pinnedLimit = 24
    /// The first Orbit's fixed id, so tabs from before Orbits (and older session files) belong to it.
    static let firstID = OrbitID(UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!)
    static let first = Orbit(id: firstID, name: "Personal", icon: "house.fill", colour: .blue)

    @Published private(set) var orbits: [Orbit]
    private let file: URL?
    /// The file is there but couldn't be opened: it's never saved over, or every Orbit and
    /// pinned page in it would go.
    private(set) var unreadable = false

    /// nil: kept in memory only (tests, private windows).
    init(file: URL?) {
        self.file = file
        var saved: [Orbit] = []
        if let file {
            switch AppPaths.read([Orbit].self, from: file) {
            case .found(let read): saved = read
            case .none, .damaged: break   // a damaged file is kept as a copy
            case .unreadable: unreadable = true
            }
        }
        orbits = saved.isEmpty ? [Self.first] : saved
    }

    /// More than one Orbit: only then does anything about Orbits show.
    var inUse: Bool { orbits.count > 1 }

    func orbit(_ id: OrbitID) -> Orbit? { orbits.first { $0.id == id } }

    /// The Orbit, or the first one when it's gone (deleted in another window, say).
    func resolve(_ id: OrbitID?) -> Orbit { id.flatMap(orbit) ?? orbits[0] }

    func index(of id: OrbitID) -> Int? { orbits.firstIndex { $0.id == id } }

    /// The next (or previous) Orbit, going round.
    func neighbour(of id: OrbitID, offset: Int) -> OrbitID {
        let n = orbits.count
        guard let i = index(of: id) else { return orbits[0].id }
        return orbits[((i + offset) % n + n) % n].id
    }

    /// nil when there are 12 already.
    @discardableResult
    func add(name: String, icon: String? = nil, colour: Profile.Tint? = nil) -> Orbit? {
        guard orbits.count < Self.limit else { return nil }
        let palette = Profile.Tint.allCases.filter { $0 != .gray }
        let orbit = Orbit(id: OrbitID(), name: Self.clean(name) ?? "Orbit \(orbits.count + 1)",
                          icon: icon ?? Orbit.symbols[orbits.count % Orbit.symbols.count],
                          colour: colour ?? palette[orbits.count % palette.count])
        orbits.append(orbit)
        save()
        return orbit
    }

    func rename(_ id: OrbitID, to name: String) {
        guard let clean = Self.clean(name) else { return }
        change(id) { $0.name = clean }
    }

    func setIcon(_ id: OrbitID, _ icon: String) {
        guard !icon.isEmpty else { return }
        change(id) { $0.icon = icon }
    }

    func setColour(_ id: OrbitID, _ colour: Profile.Tint) { change(id) { $0.colour = colour } }

    /// Name, icon and colour in one change (Settings › Edit Orbit saved, and told every window, three times over).
    func edit(_ id: OrbitID, name: String, icon: String, colour: Profile.Tint) {
        change(id) { orbit in
            if let clean = Self.clean(name) { orbit.name = clean }
            if !icon.isEmpty { orbit.icon = icon }
            orbit.colour = colour
        }
    }

    /// The Orbit that takes a deleted one's open tabs: the next, or the one before if it's last.
    func heir(of id: OrbitID) -> OrbitID? {
        guard orbits.count > 1, let i = index(of: id) else { return nil }
        return orbits[i < orbits.count - 1 ? i + 1 : i - 1].id
    }

    /// Removes an Orbit and returns the one its open tabs move to (nil if it's the last one).
    @discardableResult
    func delete(_ id: OrbitID) -> OrbitID? {
        guard orbits.count > 1, let i = index(of: id) else { return nil }
        orbits.remove(at: i)
        save()
        return orbits[min(i, orbits.count - 1)].id
    }

    func move(_ id: OrbitID, to index: Int) {
        guard let from = self.index(of: id) else { return }
        var list = orbits
        let orbit = list.remove(at: from)
        list.insert(orbit, at: max(0, min(index, list.count)))
        // Moved past either end, it stays where it was: nothing to save or redraw (every window was told it had moved,
        // and the remove and insert told them twice).
        guard list != orbits else { return }
        orbits = list
        save()
    }

    // MARK: Pinned pages

    /// Pins a page to an Orbit (at the end). nil when that Orbit already has 24.
    @discardableResult
    func pin(_ url: URL, title: String, to id: OrbitID) -> PinnedPage? {
        guard let orbit = orbit(id), orbit.pinned.count < Self.pinnedLimit else { return nil }
        let page = PinnedPage(url: url, title: HistoryStore.keptTitle(title))   // a page's own title: kept in bounds
        change(id) { $0.pinned.append(page) }
        return page
    }

    func unpin(_ page: UUID) {
        guard let id = orbits.first(where: { $0.pinned.contains { $0.id == page } })?.id else { return }
        change(id) { $0.pinned.removeAll { $0.id == page } }
    }

    func pinnedPage(_ id: UUID) -> PinnedPage? {
        for orbit in orbits { if let page = orbit.pinned.first(where: { $0.id == id }) { return page } }
        return nil
    }

    func movePinned(_ page: UUID, to index: Int) {
        guard let id = orbits.first(where: { $0.pinned.contains { $0.id == page } })?.id else { return }
        change(id) { orbit in
            guard let from = orbit.pinned.firstIndex(where: { $0.id == page }) else { return }
            let moved = orbit.pinned.remove(at: from)
            orbit.pinned.insert(moved, at: max(0, min(index, orbit.pinned.count)))
        }
    }

    // MARK: Undo and import

    var snapshot: [Orbit] { orbits }

    func restore(_ snapshot: [Orbit]) {
        orbits = snapshot.isEmpty ? [Self.first] : snapshot
        save()
    }

    /// Adds an Orbit by name, or merges pinned pages into the one that has that name already
    /// (pages it pins already are skipped). Pages past the 24-pin limit are returned, unpinned.
    @discardableResult
    func merge(name: String, icon: String?, colour: Profile.Tint?, pinned: [PinnedPage]) -> (orbit: OrbitID?, overflow: [PinnedPage]) {
        // Names are stored cleaned (trimmed, at most 40), so compare them that way, or importing
        // twice would make a second Orbit of the same name.
        let wanted = Self.clean(name) ?? name
        let target = orbits.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }?.id
            ?? add(name: name, icon: icon, colour: colour)?.id
        guard let target, let orbit = orbit(target) else { return (nil, pinned) }
        var known = Set(orbit.pinned.map { BookmarkStore.key($0.url) })
        var adding: [PinnedPage] = [], overflow: [PinnedPage] = []
        for page in pinned where known.insert(BookmarkStore.key(page.url)).inserted {
            if orbit.pinned.count + adding.count < Self.pinnedLimit { adding.append(page) } else { overflow.append(page) }
        }
        change(target) { $0.pinned += adding }
        return (target, overflow)
    }

    // MARK: Saving

    private func change(_ id: OrbitID, _ edit: (inout Orbit) -> Void) {
        guard let i = index(of: id) else { return }
        var orbit = orbits[i]
        edit(&orbit)
        guard orbit != orbits[i] else { return }
        orbits[i] = orbit
        save()
    }

    static func clean(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(40))
    }

    private func save() {
        guard let file, !unreadable, let data = try? JSONEncoder().encode(orbits) else { return }
        do { try data.write(to: file, options: .atomic) }
        catch { NSLog("Ufolio: Orbits couldn't be saved: \(error.localizedDescription)") }
    }
}
