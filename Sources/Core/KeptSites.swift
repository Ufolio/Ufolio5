import Foundation

/// Sites you keep: Shred Site Data and auto-shred never clear them, so you stay signed in
/// (shredding one on its own, from the Force Field popup, still does).
enum KeptSites {
    static let key = "shred.kept"

    static func all(_ defaults: UserDefaults = .standard) -> Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }

    static func contains(_ site: String, _ defaults: UserDefaults = .standard) -> Bool { all(defaults).contains(site) }

    static func set(_ site: String, kept: Bool, _ defaults: UserDefaults = .standard) {
        guard !site.isEmpty else { return }
        var list = all(defaults)
        if kept { list.insert(site) } else { list.remove(site) }
        defaults.set(list.sorted(), forKey: key)
    }
}
