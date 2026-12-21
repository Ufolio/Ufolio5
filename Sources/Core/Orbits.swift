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
    /// The folder it's in; nil: a tile of its own. (Optional, so files from before folders still load.)
    var folder: UUID?
}

/// A named group of pinned tabs, opened and closed in the sidebar (along the top, a button with a menu).
struct TabFolder: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var isOpen = true
}

/// A named set of tabs (Work, Personal, Study…), as Arc's Spaces. A window shows one at a time.
struct Orbit: Codable, Equatable, Identifiable {
    var id: OrbitID
    var name: String
    /// An SF Symbol name, or a single emoji.
    var icon: String
    var colour: Profile.Tint
    /// Every pinned page, the folders' included (each names its folder).
    var pinned: [PinnedPage] = []
    var folders: [TabFolder] = []

    /// The pinned pages in no folder: the tiles. (One naming a folder that's gone counts as one, so it's never lost.)
    var tiles: [PinnedPage] {
        guard !folders.isEmpty else { return pinned }
        let known = Set(folders.map(\.id))
        return pinned.filter { $0.folder.map(known.contains) != true }
    }
    func pages(in folder: UUID) -> [PinnedPage] { pinned.filter { $0.folder == folder } }
    /// Every pinned page in the order shown: the tiles, then folder by folder.
    var arranged: [PinnedPage] { folders.isEmpty ? pinned : tiles + folders.flatMap { pages(in: $0.id) } }

    /// An emoji is drawn as text; anything else is a symbol's name.
    var iconIsEmoji: Bool { Orbit.isEmoji(icon) }
    static func isEmoji(_ s: String) -> Bool {
        // (The last two: 1️⃣ and the like, a plain character made an emoji by what follows it, were turned away.)
        s.count == 1 && s.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0xFF
            || $0.value == 0x20E3 || $0.value == 0xFE0F }
    }

    static let symbols = ["house.fill", "briefcase.fill", "graduationcap.fill", "book.fill", "hammer.fill",
                          "paintbrush.fill", "gamecontroller.fill", "music.note", "cart.fill", "airplane",
                          "heart.fill", "star.fill", "leaf.fill", "flame.fill", "sparkles", "globe"]
}

extension Orbit {
    /// By hand only for `folders`: Orbits saved before there were any have none, and the whole file would have been
    /// refused (every Orbit and pinned tab with it).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(OrbitID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decode(String.self, forKey: .icon)
        colour = try c.decode(Profile.Tint.self, forKey: .colour)
        pinned = try c.decodeIfPresent([PinnedPage].self, forKey: .pinned) ?? []
        folders = try c.decodeIfPresent([TabFolder].self, forKey: .folders) ?? []
    }
}

/// One profile's Orbits, saved in `Orbits.json` in its folder. There is always at least one
/// ("Personal", with a house), and at most 12.
final class OrbitStore: ObservableObject {
    static let limit = 12
    /// Tiles (pinned tabs in no folder); a folder holds up to `folderPagesLimit` of its own.
    static let pinnedLimit = 24
    static let folderLimit = 20
    static let folderPagesLimit = 100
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
        // The next number not taken: with an earlier one deleted, the count gave two Orbits the same name.
        var number = orbits.count + 1
        while orbits.contains(where: { $0.name == "Orbit \(number)" }) { number += 1 }
        let orbit = Orbit(id: OrbitID(), name: Self.clean(name) ?? "Orbit \(number)",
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

    /// Pins a page to an Orbit (at the end), or into one of its folders. nil when there's no room left there.
    @discardableResult
    func pin(_ url: URL, title: String, to id: OrbitID, folder: UUID? = nil) -> PinnedPage? {
        guard let orbit = orbit(id), hasRoom(orbit, folder: folder) else { return nil }
        let page = PinnedPage(url: url, title: HistoryStore.keptTitle(title), folder: folder)   // a page's own title: kept in bounds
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

    /// Room for one more tile, or one more page in a folder that's there.
    private func hasRoom(_ orbit: Orbit, folder: UUID?) -> Bool {
        guard let folder else { return orbit.tiles.count < Self.pinnedLimit }
        return orbit.folders.contains { $0.id == folder } && orbit.pages(in: folder).count < Self.folderPagesLimit
    }

    /// A tile to another place among the tiles.
    func movePinned(_ page: UUID, to index: Int) { placePinned(page, in: nil, at: index) }

    /// Puts a pinned page at `index` in a folder (nil: among the tiles), from wherever it was in its Orbit. False when
    /// there's no room there.
    @discardableResult
    func placePinned(_ page: UUID, in folder: UUID?, at index: Int) -> Bool {
        guard let orbit = orbits.first(where: { $0.pinned.contains { $0.id == page } }),
              let from = orbit.pinned.firstIndex(where: { $0.id == page }) else { return false }
        let here = orbit.tiles.contains { $0.id == page } ? nil : orbit.pinned[from].folder
        guard here == folder || hasRoom(orbit, folder: folder) else { return false }
        change(orbit.id) { orbit in
            var moved = orbit.pinned.remove(at: from)
            moved.folder = folder
            let group = folder.map(orbit.pages(in:)) ?? orbit.tiles
            let before = group.indices.contains(index) ? group[max(0, index)].id : nil
            let at = before.flatMap { id in orbit.pinned.firstIndex { $0.id == id } } ?? orbit.pinned.count
            orbit.pinned.insert(moved, at: at)
        }
        return true
    }

    /// The pinned tab's page becomes this one (Use This Page).
    func setPinned(_ page: UUID, url: URL, title: String) {
        guard let id = orbits.first(where: { $0.pinned.contains { $0.id == page } })?.id else { return }
        change(id) { orbit in
            guard let i = orbit.pinned.firstIndex(where: { $0.id == page }) else { return }
            orbit.pinned[i].url = url
            orbit.pinned[i].title = HistoryStore.keptTitle(title)
        }
    }

    // MARK: Folders

    func folder(_ id: UUID) -> TabFolder? { orbits.lazy.flatMap(\.folders).first { $0.id == id } }

    /// A new folder, after the Orbit's others. nil when it has 20.
    @discardableResult
    func addFolder(name: String, to id: OrbitID) -> TabFolder? {
        guard let orbit = orbit(id), orbit.folders.count < Self.folderLimit else { return nil }
        let folder = TabFolder(name: Self.clean(name) ?? "Folder")
        change(id) { $0.folders.append(folder) }
        return folder
    }

    func renameFolder(_ id: UUID, to name: String) {
        guard let clean = Self.clean(name) else { return }
        changeFolder(id) { $0.name = clean }
    }

    func setFolder(_ id: UUID, open: Bool) { changeFolder(id) { $0.isOpen = open } }

    func moveFolder(_ id: UUID, to index: Int) {
        guard let orbit = orbits.first(where: { $0.folders.contains { $0.id == id } }) else { return }
        change(orbit.id) { orbit in
            guard let from = orbit.folders.firstIndex(where: { $0.id == id }) else { return }
            let moved = orbit.folders.remove(at: from)
            orbit.folders.insert(moved, at: max(0, min(index, orbit.folders.count)))
        }
    }

    /// Takes a folder away with its pages (tabs of theirs that are open stay, as ordinary tabs: see `ensurePinned`).
    func removeFolder(_ id: UUID) {
        guard let orbit = orbits.first(where: { $0.folders.contains { $0.id == id } }) else { return }
        change(orbit.id) { orbit in
            orbit.folders.removeAll { $0.id == id }
            orbit.pinned.removeAll { $0.folder == id }
        }
    }

    private func changeFolder(_ id: UUID, _ edit: (inout TabFolder) -> Void) {
        guard let orbit = orbits.first(where: { $0.folders.contains { $0.id == id } }) else { return }
        change(orbit.id) { orbit in
            if let i = orbit.folders.firstIndex(where: { $0.id == id }) { edit(&orbit.folders[i]) }
        }
    }

    /// An imported folder: a new one, or joined to the one of that name; pages the Orbit has pinned already are
    /// skipped. Returns how many were added, and the pages there was no room for.
    func mergeFolder(name: String, pages: [PinnedPage], into id: OrbitID) -> (added: Int, overflow: [PinnedPage]) {
        guard let orbit = orbit(id) else { return (0, pages) }
        var known = Set(orbit.pinned.map { BookmarkStore.key($0.url) })
        let fresh = pages.filter { known.insert(BookmarkStore.key($0.url)).inserted }
        guard !fresh.isEmpty else { return (0, []) }
        let wanted = Self.clean(name) ?? "Folder"
        let existing = orbit.folders.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
        guard let folder = existing ?? addFolder(name: wanted, to: id) else { return (0, fresh) }
        let room = max(0, Self.folderPagesLimit - orbit.pages(in: folder.id).count)
        change(id) { orbit in
            // An imported title is kept in bounds, as `pin` keeps a page's own (a file's could be megabytes, saved and drawn).
            orbit.pinned += fresh.prefix(room).map { PinnedPage(url: $0.url, title: HistoryStore.keptTitle($0.title), folder: folder.id) }
            // Closed to begin with: an import of a dozen folders would bury the tabs you have open.
            if existing == nil, let i = orbit.folders.firstIndex(where: { $0.id == folder.id }) { orbit.folders[i].isOpen = false }
        }
        return (min(room, fresh.count), Array(fresh.dropFirst(room)))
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
            if orbit.tiles.count + adding.count < Self.pinnedLimit { adding.append(page) } else { overflow.append(page) }
        }
        // Imported titles kept in bounds, as `pin` keeps a page's own.
        change(target) { $0.pinned += adding.map { page in var page = page; page.title = HistoryStore.keptTitle(page.title); return page } }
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
