import AppKit
import SwiftUI

/// How a profile looks in the toolbar, menus and Settings: its icon in its colour.
@MainActor
enum ProfileLook {
    static func color(_ tint: Profile.Tint) -> NSColor {
        switch tint {
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .pink: .systemPink
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .teal: .systemTeal
        case .gray: .systemGray
        }
    }

    static func image(_ profile: Profile, pointSize: CGFloat = 13) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            .applying(.init(paletteColors: [color(profile.color)]))
        let image = NSImage(systemSymbolName: profile.symbol, accessibilityDescription: profile.name)?.withSymbolConfiguration(config)
        image?.isTemplate = false   // keep its colour (toolbars and menus otherwise draw it grey)
        return image
    }

    /// "New Personal Window", "New Work Window"…, then Manage Profiles….
    static func newWindowItems() -> [NSMenuItem] {
        var items = Profiles.all().map { profile -> NSMenuItem in
            let item = NSMenuItem(title: "New \(profile.name) Window", action: #selector(AppDelegate.newProfileWindow(_:)), keyEquivalent: "")
            item.representedObject = profile.id
            item.image = image(profile)
            item.target = AppDelegate.shared
            return item
        }
        items.append(.separator())
        let manage = NSMenuItem(title: "Manage Profiles…", action: #selector(AppDelegate.manageProfiles(_:)), keyEquivalent: "")
        manage.target = AppDelegate.shared
        items.append(manage)
        return items
    }
}

/// File › New Window in Profile: filled each time it opens, so it always lists today's profiles.
@MainActor
final class ProfileMenuFiller: NSObject, NSMenuDelegate {
    static let shared = ProfileMenuFiller()

    /// No shortcuts in here. Without saying so, AppKit filled it, icons and all, before every shortcut you typed.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        ProfileLook.newWindowItems().forEach(menu.addItem)
    }
}
