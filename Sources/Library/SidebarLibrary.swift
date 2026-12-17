import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// History and Bookmarks in the card that slides out over the page (LibraryCard): scroll through
/// them, click to open, and the button at the bottom opens the full History & Bookmarks window.
struct SidebarLibraryView: View {
    @ObservedObject var model: LibraryModel
    let open: (URL, Bool) -> Void
    /// Puts the card away.
    let close: () -> Void
    /// Save4Later takes links and photos dragged in (never in a private window).
    var canSave = true
    @FocusState private var searchFocused: Bool
    @State private var dropTargeted = false
    @ObservedObject private var later = Save4Later.shared
    /// Bookmarks, Save4Later or History (kept, so Bookmarks › Show Save4Later can open the card there).
    @AppStorage(SidebarPlace.key) private var placeRaw = SidebarPlace.bookmarks.rawValue

    private var place: Binding<SidebarPlace> {
        Binding(get: { SidebarPlace(rawValue: placeRaw) ?? .bookmarks },
                set: { placeRaw = $0.rawValue; model.place = $0 == .history ? .history : .favourites })
    }
    private var showingLater: Bool { place.wrappedValue == .save4Later }

    var body: some View {
        VStack(spacing: 0) {
            // The switch on its own at the top, the search under it: one quiet column of controls.
            VStack(spacing: 10) {
                LibrarySwitch(place: place, canSave: canSave)
                LibrarySearchField(text: $model.search, prompt: showingLater ? "Search Save4Later"
                                   : model.place == .history ? "Search History" : "Search Bookmarks",
                                   focused: $searchFocused)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 6)
            List {
                if showingLater { saved } else if model.place == .history { history } else { bookmarks }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            // Save4Later: a link or a photo dragged off a page is kept here.
            .onDrop(of: Save4LaterDrop.types, isTargeted: $dropTargeted) { providers in
                guard showingLater, canSave else { return false }
                return Save4LaterDrop.take(providers)
            }
            .overlay {
                if dropTargeted && showingLater && canSave {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.08))
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            Divider().opacity(0.5)
            if showingLater {
                Button { withAnimation(Motion.smooth) { later.clearRead() } } label: {
                    Label("Clear Read Pages", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.bordered)
                .disabled(!later.items.contains { $0.read })
                .padding(12)
            } else {
                Button {
                    close()
                    LibraryWindow.show(model.place == .history ? .history : .favourites)
                } label: {
                    Label(model.place == .history ? "Show All History" : "Show All Bookmarks",
                          systemImage: model.place == .history ? "clock" : "book")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.bordered)
                .padding(12)
            }
        }
        .onAppear { model.refresh() }
        // The switch is kept for every window: switched in another window's card, this card's list
        // followed only when it next appeared, and the switch and the list disagreed.
        .onChange(of: placeRaw, initial: true) { _, raw in
            let chosen = SidebarPlace(rawValue: raw) ?? .bookmarks
            guard chosen != .save4Later else { return }
            let wanted: LibraryModel.Place = chosen == .history ? .history : .favourites
            if model.place != wanted { model.place = wanted }
        }
    }

    @ViewBuilder private var bookmarks: some View {
        let store = model.bookmarkStore
        let q = model.search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            // A search that found nothing said so (as History's does), rather than a blank card.
            if model.bookmarks.isEmpty { Text("No Results").foregroundStyle(.secondary) }
            ForEach(model.bookmarks) { row($0.title, $0.url) }
        } else if store.items.isEmpty {
            Text("No Bookmarks").foregroundStyle(.secondary)
        } else {
            // Only with something in it: with every bookmark in folders, an empty "Favourites" heading sat on top.
            let favourites = store.favourites
            if !favourites.isEmpty {
                Section("Favourites") {
                    ForEach(favourites) { row($0.title, $0.url) }
                }
            }
            ForEach(store.otherFolders, id: \.self) { folder in
                Section(folder) {
                    ForEach(store.items.filter { $0.folder == folder }) { row($0.title, $0.url) }
                }
            }
        }
    }

    /// Save4Later: unread first, then read, newest first in each.
    @ViewBuilder private var saved: some View {
        let q = model.search.trimmingCharacters(in: .whitespaces).lowercased()
        let items = later.items.filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.url.absoluteString.lowercased().contains(q) }
        if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
                Text(q.isEmpty ? "Nothing saved yet" : "No Results").font(.headline)
                if q.isEmpty {
                    Text(canSave ? "Press ⇧⌘D on any page, or drag a link or photo here, to keep it for later."
                                 : "Press ⇧⌘D on any page to keep it here for later.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
            .listRowSeparator(.hidden)
        } else {
            let unread = items.filter { !$0.read }, read = items.filter(\.read)
            if !unread.isEmpty { Section("Unread") { ForEach(unread) { Save4LaterRow(item: $0, open: open) } } }
            if !read.isEmpty { Section("Read") { ForEach(read) { Save4LaterRow(item: $0, open: open) } } }
        }
    }

    @ViewBuilder private var history: some View {
        // Spaces alone aren't a search (the list ignores them): an empty History said "No Results".
        if model.days.isEmpty && !model.sortingHistory { Text(model.searchIsEmpty ? "No History" : "No Results").foregroundStyle(.secondary) }
        ForEach(model.days.prefix(14)) { day in
            Section(day.title) {
                ForEach(day.entries.prefix(300)) { row($0.title, $0.url) }
            }
        }
    }

    private func row(_ title: String, _ url: URL) -> some View {
        SidebarLibraryRow(title: title, url: url, open: open)
    }
}

private struct SidebarLibraryRow: View {
    let title: String
    let url: URL
    let open: (URL, Bool) -> Void

    var body: some View {
        Button { open(url, NSEvent.modifierFlags.contains(.command)) } label: {
            HStack(spacing: 8) {
                Image(nsImage: Favicons.shared.icon(for: url) ?? TileIcons.shared.icon(for: url) ?? Favicons.placeholder)
                    .resizable().interpolation(.high).frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)   // VoiceOver read "image" before every row
                Text(title.isEmpty ? (url.host ?? url.absoluteString) : title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(url.absoluteString)
        .contextMenu {
            Button("Open in New Tab") { open(url, true) }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
    }
}

/// Bookmarks or History: two icons in a capsule of Liquid Glass, like a toolbar group (the owner's
/// choice for this control; flat frosted glass before macOS 26). The one showing sits on a soft
/// highlight that glides across.
private struct LibrarySwitch: View {
    @Binding var place: SidebarPlace
    var canSave = true
    @Namespace private var highlight
    @State private var laterTargeted = false

    var body: some View {
        HStack(spacing: 2) {
            choice(.bookmarks, "Bookmarks", symbol: "book")
            choice(.save4Later, "Save4Later", symbol: "tray.and.arrow.down")
            choice(.history, "History", symbol: "clock")
        }
        .padding(3)
        .modifier(SwitchGlass())
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
    }

    private func choice(_ value: SidebarPlace, _ title: String, symbol: String) -> some View {
        let showing = place == value
        return Button {
            withAnimation(Motion.spring) { place = value }
        } label: {
            Image(systemName: symbol)
                .symbolVariant(showing ? .fill : .none)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(showing ? .primary : .secondary)
                .frame(width: 44, height: 28)
                .background {
                    if showing {
                        Capsule().fill(Color.primary.opacity(0.12)).matchedGeometryEffect(id: "highlight", in: highlight)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.pop)
        // A link or photo dropped on Save4Later's button is kept there, and Save4Later shows.
        .onDrop(of: value == .save4Later && canSave ? Save4LaterDrop.types : [], isTargeted: value == .save4Later ? $laterTargeted : .constant(false)) { providers in
            guard Save4LaterDrop.take(providers) else { return false }
            place = .save4Later
            return true
        }
        .overlay { if value == .save4Later && laterTargeted { Capsule().strokeBorder(Color.accentColor, lineWidth: 2) } }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(showing ? .isSelected : [])
    }
}

/// Links and photos dragged off a page into Save4Later. A link keeps its text as its title; a photo keeps the
/// picture that came with the drag, so it isn't fetched again.
@MainActor
enum Save4LaterDrop {
    static let types: [UTType] = [.url, .image]

    /// Takes what was dropped, if it's a web link or a photo; false if there's nothing to keep.
    static func take(_ providers: [NSItemProvider]) -> Bool {
        let wanted = providers.filter { $0.canLoadObject(ofClass: URL.self) || $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        guard !wanted.isEmpty else { return false }
        for provider in wanted {
            Task { @MainActor in
                let url = await load(URL.self, from: provider)
                let isPhoto = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                let picture = isPhoto ? await data(UTType.image.identifier, from: provider) : nil
                let name = await data("public.url-name", from: provider).flatMap { String(data: $0, encoding: .utf8) }
                guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
                Save4Later.shared.add(url, title: name ?? "", photo: isPhoto, picture: picture)
            }
        }
        return true
    }

    private static func load<T: _ObjectiveCBridgeable>(_: T.Type, from provider: NSItemProvider) async -> T?
    where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: T.self) { value, _ in done.resume(returning: value) }
        }
    }

    private static func data(_ type: String, from provider: NSItemProvider) async -> Data? {
        guard provider.hasItemConformingToTypeIdentifier(type) else { return nil }
        return await withCheckedContinuation { done in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in done.resume(returning: data) }
        }
    }
}

/// Where the sidebar card is.
enum SidebarPlace: Int {
    case bookmarks, save4Later, history
    static let key = "sidebarLibraryPlace"
}

/// A page in Save4Later: its title (bold until read), its site and what it's about, and when you saved it.
private struct Save4LaterRow: View {
    let item: Save4Later.Item
    let open: (URL, Bool) -> Void

    var body: some View {
        Button { go(newTab: NSEvent.modifierFlags.contains(.command)) } label: {
            HStack(alignment: .top, spacing: 9) {
                if item.isPhoto {
                    // The photo itself, small; a placeholder until its copy has arrived.
                    Group {
                        if let picture = Save4LaterPhotos.image(item.id) {
                            Image(nsImage: picture).resizable().interpolation(.high).scaledToFill()
                        } else {
                            Image(systemName: "photo").font(.system(size: 15)).foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.primary.opacity(0.06))
                        }
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                } else {
                    Image(nsImage: Favicons.shared.icon(for: item.url) ?? TileIcons.shared.icon(for: item.url) ?? Favicons.placeholder)
                        .resizable().interpolation(.high).frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).fontWeight(item.read ? .regular : .semibold).lineLimit(2)
                    Text(item.summary ?? (item.url.host ?? "").replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    // Ticks while the card is open ("1 minute ago" stayed as it was).
                    TimelineView(.periodic(from: .now, by: 30)) { _ in Text(item.added.formatted(.relative(presentation: .named))) }
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                if !item.read { Circle().fill(Color.accentColor).frame(width: 7, height: 7).padding(.top, 6).accessibilityLabel("Unread") }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.url.absoluteString)
        .accessibilityLabel(item.isPhoto ? "Photo: \(item.title)" : item.title)
        .accessibilityValue(item.read ? "Read" : "Unread")
        .contextMenu {
            Button("Open in New Tab") { go(newTab: true) }
            Button(item.read ? "Mark as Unread" : "Mark as Read") { Save4Later.shared.setRead(item.id, !item.read) }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.absoluteString, forType: .string)
            }
            Divider()
            Button("Remove") { withAnimation(Motion.smooth) { Save4Later.shared.remove(item.id) } }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { withAnimation(Motion.smooth) { Save4Later.shared.remove(item.id) } } label: { Label("Remove", systemImage: "trash") }
            Button { Save4Later.shared.setRead(item.id, !item.read) } label: {
                Label(item.read ? "Unread" : "Read", systemImage: item.read ? "circle.fill" : "checkmark")
            }
            .tint(.blue)
        }
    }

    private func go(newTab: Bool) {
        Save4Later.shared.setRead(item.id)
        open(item.url, newTab)
    }
}

/// The switch's capsule: Liquid Glass on macOS 26, flat frosted glass before it.
private struct SwitchGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        }
    }
}

/// Search for bookmarks and history: frosted like the address field, with a clear button (the sidebar's and the History & Bookmarks window's).
struct LibrarySearchField: View {
    @Binding var text: String
    let prompt: String
    var focused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.tertiary)
                }
                .buttonStyle(.pop)
                .help("Clear")
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .modifier(AddressMaterial())
        .contentShape(ControlShape(height: 32))
        .onTapGesture { focused.wrappedValue = true }
    }
}

/// The address field's glass: Liquid Glass on macOS 26, a soft fill before it (AddressCapsule).
private struct AddressMaterial: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: ControlShape(height: 32))
        } else {
            content.background(ControlShape(height: 32).fill(Color(nsColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.12))))
        }
    }
}
