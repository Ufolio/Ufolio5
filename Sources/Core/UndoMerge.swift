import Foundation

/// Undo of one step in a list that has changed since: only what the step itself did is taken back. Putting the whole list
/// back as it was before lost everything added since (and brought back what had been deleted).
enum UndoMerge {
    /// `before` and `after`: the list on either side of the step. `now`: the list as it is.
    /// What you've changed since stays as you changed it; `edit` works out an item in all three (nil: yours if you've
    /// changed it since the step, else the one from before it).
    static func list<T: Equatable, Key: Hashable>(before: [T], after: [T], now: [T], key: (T) -> Key,
                                                  edit: ((_ before: T, _ after: T, _ now: T) -> T)? = nil) -> [T] {
        let afterByKey = Dictionary(after.map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        let nowByKey = Dictionary(now.map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        let beforeKeys = Set(before.map(key))
        let kept: [T] = before.compactMap { old in
            guard let made = afterByKey[key(old)] else { return old }       // the step took it out: back it comes
            guard let current = nowByKey[key(old)] else { return nil }      // you've deleted it since: it stays deleted
            return edit?(old, made, current) ?? (current == made ? old : current)
        }
        return kept + now.filter { !beforeKeys.contains(key($0)) && afterByKey[key($0)] == nil }
    }

    static func bookmarks(before: BookmarkStore.Snapshot, after: BookmarkStore.Snapshot, now: BookmarkStore.Snapshot) -> BookmarkStore.Snapshot {
        var items = list(before: before.items, after: after.items, now: now.items, key: \.id)
        // One the step deleted that's back already, bookmarked again or changed on another Mac (a new bookmark here): not
        // brought back beside it, twice in one folder.
        func page(_ mark: Bookmark) -> String { BookmarkStore.key(mark.url) + "\n" + (mark.folder ?? "") }
        let old = Set(before.items.map(\.id)), here = Set(now.items.map(\.id))
        let since = Set(items.filter { !old.contains($0.id) }.map(page))
        if !since.isEmpty { items.removeAll { !here.contains($0.id) && since.contains(page($0)) } }
        let filled = Set(items.compactMap(\.folder))
        let folders = list(before: before.emptyFolders, after: after.emptyFolders, now: now.emptyFolders, key: { $0 })
        return BookmarkStore.Snapshot(items: items, emptyFolders: folders.filter { !filled.contains($0) })
    }

    static func orbits(before: [Orbit], after: [Orbit], now: [Orbit]) -> [Orbit] {
        var result = list(before: before, after: after, now: now, key: \.id) { old, made, current in
            var orbit = current
            if current.name == made.name { orbit.name = old.name }
            if current.icon == made.icon { orbit.icon = old.icon }
            if current.colour == made.colour { orbit.colour = old.colour }
            orbit.pinned = list(before: old.pinned, after: made.pinned, now: current.pinned, key: \.id)
            orbit.folders = list(before: old.folders, after: made.folders, now: current.folders, key: \.id)
            return orbit
        }
        // An Orbit the step made goes, unless you've pinned something of your own in it since.
        let beforeIDs = Set(before.map(\.id))
        for made in after where !beforeIDs.contains(made.id) {
            guard var mine = now.first(where: { $0.id == made.id }) else { continue }
            mine.pinned = list(before: [], after: made.pinned, now: mine.pinned, key: \.id)
            guard !mine.pinned.isEmpty else { continue }
            let used = Set(mine.pinned.compactMap(\.folder))
            mine.folders = mine.folders.filter { used.contains($0.id) }
            result.append(mine)
        }
        return result
    }
}
