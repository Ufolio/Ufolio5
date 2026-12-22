import AppKit
import SwiftUI

/// How an Orbit looks in the sidebar, toolbar and menus: its emoji, or its symbol in its colour.
@MainActor
enum OrbitLook {
    static func color(_ orbit: Orbit) -> NSColor { ProfileLook.color(orbit.colour) }

    static func image(_ orbit: Orbit, pointSize: CGFloat = 13) -> NSImage? {
        if orbit.iconIsEmoji {
            let font = NSFont.systemFont(ofSize: pointSize + 1)
            let text = NSAttributedString(string: orbit.icon, attributes: [.font: font])
            let size = NSSize(width: ceil(text.size().width), height: ceil(text.size().height))
            let image = NSImage(size: size, flipped: false) { rect in text.draw(in: rect); return true }
            image.accessibilityDescription = orbit.name
            return image
        }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            .applying(.init(paletteColors: [color(orbit)]))
        let image = NSImage(systemSymbolName: orbit.icon, accessibilityDescription: orbit.name)?.withSymbolConfiguration(config)
        image?.isTemplate = false   // keep its colour (toolbars and menus otherwise draw it grey)
        return image
    }

    /// Window › Orbits and the toolbar's Orbit menu: each Orbit (⌃1–⌃9), then next and previous,
    /// then New Orbit… and Edit Orbits….
    static func menuItems(_ store: OrbitStore, current: OrbitID?) -> [NSMenuItem] {
        var items = store.orbits.enumerated().map { i, orbit -> NSMenuItem in
            let item = NSMenuItem(title: orbit.name, action: #selector(BrowserWindowController.selectOrbit(_:)),
                                  keyEquivalent: i < 9 ? "\(i + 1)" : "")
            item.keyEquivalentModifierMask = .control
            item.representedObject = orbit.id.raw
            item.image = image(orbit)
            item.state = orbit.id == current ? .on : .off
            return item
        }
        items.append(.separator())
        func add(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            items.append(item)
        }
        add("Next Orbit", #selector(BrowserWindowController.nextOrbit(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.control, .command])
        add("Previous Orbit", #selector(BrowserWindowController.previousOrbit(_:)), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.control, .command])
        items.append(.separator())
        add("New Orbit…", #selector(BrowserWindowController.newOrbit(_:)), "n", [.control, .command])
        add("Edit Orbits…", #selector(BrowserWindowController.editOrbits(_:)), "", [])
        return items
    }

    /// Asks for a new Orbit's name (as a sheet on the window). nil: cancelled.
    /// `placeholder`: the name it gets if the field is left empty (it said "Study", and an empty field made "Orbit 3").
    static func askName(title: String, button: String, initial: String = "", placeholder: String,
                        symbol: String = "circle.grid.2x2.fill", detail: String = "An Orbit keeps its own set of tabs, like Work, Personal or Study.",
                        in window: NSWindow?, done: @escaping (String) -> Void) {
        let alert = UfolioAlert()
        alert.symbol = symbol
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: initial)
        field.placeholderString = placeholder
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 22)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let finish = { (answer: NSApplication.ModalResponse) in
            guard answer == .alertFirstButtonReturn else { return }
            done(field.stringValue)
        }
        if let window { alert.beginSheetModal(for: window) { answer in MainActor.assumeIsolated { finish(answer) } } }
        else { finish(alert.runModal()) }
    }
}

/// Window › Orbits: filled each time it opens, so it always lists today's Orbits.
@MainActor
final class OrbitMenuFiller: NSObject, NSMenuDelegate {
    static let shared = OrbitMenuFiller()
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        // The browser window in front, even when Settings or History is the main window.
        let front = (NSApp.mainWindow?.windowController as? BrowserWindowController) ?? AppDelegate.shared?.frontNormalWindow
        guard let front, !front.isPrivate else {
            let item = NSMenuItem(title: "New Orbit…", action: #selector(BrowserWindowController.newOrbit(_:)), keyEquivalent: "n")
            item.keyEquivalentModifierMask = [.control, .command]
            menu.addItem(item)
            return
        }
        for item in OrbitLook.menuItems(front.orbitStore, current: front.currentOrbit) {
            if item.action != nil { item.target = front }   // that window, not whatever is in front of it
            menu.addItem(item)
        }
    }
}

// MARK: The sidebar's pinned tiles and Orbit row

/// What the sidebar shows of the window's Orbits: the current Orbit's pinned tabs, and the row
/// of Orbits to switch between (shown only once there is more than one).
@MainActor
final class OrbitSidebarModel: ObservableObject {
    struct Tile: Identifiable, Equatable {
        var id: TabID
        var title: String
        var url: URL?
        var asleep: Bool
        /// Using the camera or microphone: a red mark on the tile, so a call is never hidden.
        var capture: TabCapture = .none
    }
    @Published var tiles: [Tile] = []
    @Published var selected: TabID?
    @Published var orbits: [Orbit] = []
    @Published var current: OrbitID?
    /// A favicon arrived: the tiles redraw.
    @Published var icons = 0
    /// False in a Private window: the tiles' icons aren't kept on disk.
    var keepsIcons = true

    var onSelectTab: (TabID) -> Void = { _ in }
    /// A pinned tile dragged onto another: it takes that tile's place.
    var onMovePinned: (TabID, Int) -> Void = { _, _ in }
    var menuForTab: (TabID) -> NSMenu? = { _ in nil }
    var onSelectOrbit: (OrbitID) -> Void = { _ in }
    var onNewOrbit: () -> Void = {}
    var menuForOrbit: (OrbitID) -> NSMenu? = { _ in nil }

    var showsOrbits: Bool { orbits.count > 1 }
}

/// Pinned tabs as a grid of tiles, four across, at the top of the sidebar.
struct PinnedTilesView: View {
    @ObservedObject var model: OrbitSidebarModel
    private let columns = Array(repeating: GridItem(.flexible(), spacing: Design.Space.s), count: 4)

    var body: some View {
        if !model.tiles.isEmpty {
            LazyVGrid(columns: columns, spacing: Design.Space.s) {
                ForEach(Array(model.tiles.enumerated()), id: \.element.id) { index, tile in
                    PinnedTile(tile: tile, selected: tile.id == model.selected, icons: model.icons) { model.onSelectTab(tile.id) }
                        // A pinned tab asleep since launch has no page icon yet: the site's own, fetched once.
                        .task(id: tile.url) { if let url = tile.url { TileIcons.shared.load(url, keep: model.keepsIcons) { model.icons += 1 } } }
                        .contextMenu { ContextMenuBridge { model.menuForTab(tile.id) } }
                        .draggable(tile.id.raw.uuidString)
                        .dropDestination(for: String.self) { items, _ in
                            guard let raw = items.first.flatMap(UUID.init(uuidString:)),
                                  let moved = model.tiles.first(where: { $0.id.raw == raw }), moved.id != tile.id else { return false }
                            withAnimation(Motion.spring) { model.onMovePinned(moved.id, index) }
                            return true
                        }
                }
            }
            .padding(.horizontal, TabRowView.inset + 2)
            .padding(.bottom, Design.Space.xs)
        }
    }
}

private struct PinnedTile: View {
    let tile: OrbitSidebarModel.Tile
    let selected: Bool
    let icons: Int
    let action: () -> Void
    @State private var hovering = false
    @State private var iconArrived = 0   // the icon read from disk off the main thread

    /// The page's title without the marks that turn text round or hide in it (as the sidebar's rows have it: a page
    /// could dress its tooltip, and what VoiceOver read, as another site's name), else its site.
    private var name: String { StartPageModel.named(tile.title, or: tile.url?.host ?? "Pinned Tab") }

    var body: some View {
        let _ = iconArrived
        Button(action: action) {
            Image(nsImage: Favicons.shared.icon(for: tile.url) ?? tile.url.flatMap { TileIcons.shared.icon(for: $0) { iconArrived += 1 } } ?? Favicons.placeholder)
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
                .clipShape(RoundedRectangle(cornerRadius: Design.Radius.favicon))
                .opacity(tile.asleep && !selected ? 0.75 : 1)
                .overlay(alignment: .topTrailing) {
                    if tile.capture.isLive, let symbol = tile.capture.symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.red)
                            .offset(x: 7, y: -5)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(TileMaterial(selected: selected, hovering: hovering))
                .contentShape(RoundedRectangle(cornerRadius: Design.Radius.item))
        }
        .buttonStyle(.pop)
        .onHover { on in withAnimation(Motion.hover) { hovering = on } }
        .help(name)
        .accessibilityLabel(name)
        .accessibilityValue(tile.capture.label ?? "")
        .animation(Motion.spring, value: tile.capture)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A pinned tile's surface: a soft fill and a hairline; selected, the chosen tab's bright pill with its touch of
/// Liquid Glass (TabPill). Only that one: a glass tile each was drawn afresh with every change to the frost under them.
/// Light or dark by the window it's in, not the app: a site's colour can turn one window light in a dark Ufolio.
private struct TileMaterial: View {
    let selected: Bool
    let hovering: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous)
        let k = contrast == .increased ? 1.6 : 1
        if selected {
            let fill = shape.fill(Color.white.opacity(scheme == .dark ? 0.1 : 0.7))
            if #available(macOS 26.0, *) { fill.glassEffect(.regular, in: shape) } else { fill.overlay(shape.strokeBorder(Color.primary.opacity(0.14 * k), lineWidth: 0.5)) }
        } else {
            shape.fill(Color.primary.opacity((hovering ? 0.10 : 0.05) * k))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.05 * k * k), lineWidth: 0.5))
        }
    }
}

/// The row of Orbits along the bottom of the sidebar: the current one filled in its colour.
struct OrbitBarView: View {
    @ObservedObject var model: OrbitSidebarModel

    var body: some View {
        if model.showsOrbits {
            HStack(spacing: Design.Space.xxs) {
                ForEach(model.orbits) { orbit in
                    OrbitDot(orbit: orbit, current: orbit.id == model.current) { model.onSelectOrbit(orbit.id) }
                        .contextMenu { ContextMenuBridge { model.menuForOrbit(orbit.id) } }
                }
                Button(action: model.onNewOrbit) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: Design.Size.pointerTarget, height: Design.Size.pointerTarget)
                        .contentShape(Circle())
                }
                .buttonStyle(.pop)
                .help("New Orbit")
                .accessibilityLabel("New Orbit")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Design.Space.xs)
            .transition(.opacity)
        }
    }
}

private struct OrbitDot: View {
    let orbit: Orbit
    let current: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if orbit.iconIsEmoji {
                    Text(orbit.icon).font(.system(size: 13))
                } else {
                    Image(systemName: orbit.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(current ? Color.white : Color(nsColor: OrbitLook.color(orbit)))
                }
            }
            .frame(width: Design.Size.pointerTarget, height: Design.Size.pointerTarget)
            .background(Circle().fill(current ? Color(nsColor: OrbitLook.color(orbit)).opacity(orbit.iconIsEmoji ? 0.3 : 1)
                                             : Color(nsColor: Design.fill(.hover)).opacity(hovering ? 1 : 0)))
            .contentShape(Circle())
        }
        .buttonStyle(.pop)
        .onHover { on in withAnimation(Motion.hover) { hovering = on } }
        .help(orbit.name)
        .accessibilityLabel(orbit.name)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

/// An AppKit menu's items shown as a SwiftUI context menu (the tab's menu is built in AppKit).
private struct ContextMenuBridge: View {
    /// Made when the menu's items are drawn, not when the view holding it is: SwiftUI builds a context menu's contents
    /// with every redraw of its view, so each pinned tile's whole tab menu (and each Orbit's) was made afresh for every
    /// favicon, title or selection change in the sidebar.
    let make: () -> NSMenu?
    /// Items enabled as the menu has them, and hidden ones left out: an item meant to be hidden showed, and a checked
    /// item lost its checkmark.
    private var items: [NSMenuItem] {
        let menu = make()
        // Enabled as built: the menus set each item's state by hand, and update() with autoenabling turned every one
        // back on (Delete Orbit… with one Orbit, Close Tabs to the Right on the last tab).
        menu?.autoenablesItems = false
        menu?.update()
        return (menu?.items ?? []).filter { !$0.isHidden }
    }

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if item.isSeparatorItem {
                Divider()
            } else if let submenu = item.submenu {
                // Greyed out as the item is: Add to Folder on a tab with no page was offered, and did nothing.
                Menu(item.title) { AnyView(ContextMenuBridge { submenu }) }
                    .disabled(!item.isEnabled)
            } else if item.state == .on {
                Toggle(item.title, isOn: Binding(get: { true }, set: { _ in Self.run(item) }))
                    .disabled(!item.isEnabled)
            } else {
                Button(item.title) { Self.run(item) }
                    .disabled(!item.isEnabled)
            }
        }
    }

    private static func run(_ item: NSMenuItem) {
        if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
    }
}
