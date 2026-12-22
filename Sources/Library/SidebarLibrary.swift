import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// History and Bookmarks in the card that slides out over the page (LibraryCard): scroll through
/// them, click to open, and the button at the bottom opens the full History & Bookmarks window.
struct SidebarLibraryView: View {
    @ObservedObject var model: LibraryModel
    let open: (URL, Bool) -> Void
    /// Several pages, in tabs behind the one in front.
    let openAll: ([URL]) -> Void
    /// Puts the card away.
    let close: () -> Void
    /// Save4Later takes links and photos dragged in (never in a private window).
    var canSave = true
    @FocusState private var searchFocused: Bool
    /// The trips showing their pages.
    @State private var opened: Set<String> = []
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
            // The heading (which is also the switch) and its emblem stamped in the corner, then the search.
            VStack(alignment: .leading, spacing: 12) {
                header
                LibrarySearchField(text: $model.search, prompt: showingLater ? "Search Save4Later"
                                   : model.place == .history ? "Search History" : "Search Bookmarks",
                                   focused: $searchFocused)
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 6)
            List {
                if showingLater { saved } else if model.place == .history { history } else { bookmarks }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .overlay {
                if dropTargeted && canSave {
                    RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous)
                        .fill(Brand.ink.opacity(0.08))
                        .strokeBorder(Brand.ink.opacity(0.75), lineWidth: 2)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            Divider().opacity(0.5)
            if showingLater {
                Button { withAnimation(Motion.contentSmooth) { later.clearRead() } } label: {
                    Label("Clear Read Pages", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(UfolioButtonStyle(size: .large))
                .disabled(!later.items.contains { $0.read })
                .padding(14)
            } else {
                Button {
                    close()
                    LibraryWindow.show(model.place == .history ? .history : .favourites, space: model.space)
                } label: {
                    Label(model.place == .history ? "Show All History" : "Show All Bookmarks",
                          systemImage: model.place == .history ? "clock" : "book")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(UfolioButtonStyle(size: .large))
                .padding(14)
            }
        }
        // A link or a photo dragged off a page onto the card is kept in Save4Later, which then shows.
        .onDrop(of: canSave ? Save4LaterDrop.types : [], isTargeted: $dropTargeted) { providers in
            guard Save4LaterDrop.take(providers) else { return false }
            place.wrappedValue = .save4Later
            return true
        }
        // No refresh as it appears: LibraryCard.open() has just done one, and a second sorted all of History again.
        // The switch is kept for every window: switched in another window's card, this card's list
        // followed only when it next appeared, and the switch and the list disagreed.
        .onChange(of: placeRaw, initial: true) { _, raw in
            let chosen = SidebarPlace(rawValue: raw) ?? .bookmarks
            guard chosen != .save4Later else { return }
            let wanted: LibraryModel.Place = chosen == .history ? .history : .favourites
            if model.place != wanted { model.place = wanted }
        }
    }

    // MARK: The heading

    /// "Bookmarks ⌄" is the switch: a menu of the three (as Force Field's "Just now ⌄"), with a line on what's
    /// in it underneath and the place's emblem stamped into the frost beside it.
    private var header: some View {
        let shown = place.wrappedValue
        return VStack(alignment: .leading, spacing: 4) {
            Menu {
                ForEach([SidebarPlace.bookmarks, .save4Later, .history], id: \.self) { choice in
                    Button { place.wrappedValue = choice } label: {
                        if choice == shown { Label(Self.title(choice), systemImage: "checkmark") } else { Text(Self.title(choice)) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(Self.title(shown)).font(.system(size: 19, weight: .bold)).tracking(-0.3).foregroundStyle(.primary)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Show")
            .accessibilityValue(Self.title(shown))
            Text(subtitle(shown)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .padding(.trailing, 110)   // the emblem's side
        .background(alignment: .topTrailing) {
            // Up a little and smaller than Force Field's saucer: this heading is shorter, and the search sits under it.
            // The card's page side and top fall at 242 of the stamp's 320 across and 74 of its 250 down (its offsets
            // below and in CornerStamp, less the card's 14 and 16 of margin): the glow fades out before both.
            CornerStamp(fadesBefore: (trailing: 242 / 320, top: 74 / 250)) {
                // Brushed silver, bright at the top: crisp on the glass, as Force Field's saucer.
                Image(systemName: Self.emblem(shown))
                    .font(.system(size: 60, weight: .medium))
                    .foregroundStyle(LinearGradient(colors: [Color(white: 0.96), Color(white: 0.68), Color(white: 0.52)],
                                                    startPoint: .top, endPoint: .bottom))
                    .frame(width: 178, height: 178)
            }
            .offset(x: -4, y: -38)
        }
    }

    private static func title(_ place: SidebarPlace) -> String {
        switch place {
        case .bookmarks: "Bookmarks"
        case .save4Later: "Save4Later"
        case .history: "History"
        }
    }

    private static func emblem(_ place: SidebarPlace) -> String {
        switch place {
        case .bookmarks: "star.fill"   // the bookmark star, as in the address field
        case .save4Later: "tray.and.arrow.down.fill"
        case .history: "clock.fill"
        }
    }

    private func subtitle(_ place: SidebarPlace) -> String {
        switch place {
        case .bookmarks:
            let n = model.bookmarkStore.items.count
            return n == 0 ? "Nothing bookmarked yet" : "\(n.formatted()) bookmark\(n == 1 ? "" : "s")"
        case .save4Later:
            let unread = later.items.filter { !$0.read }.count
            return later.items.isEmpty ? "Pages and photos kept for later" : unread == 0 ? "All read" : "\(unread.formatted()) unread"
        case .history:
            return model.days.isEmpty && model.searchIsEmpty && !model.sortingHistory ? "Nothing visited yet"
                : model.searchIsEmpty ? "Grouped by what you were doing" : "Most recent first"
        }
    }

    // MARK: The lists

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
            // Gathered by folder once: each folder went through every bookmark again, at every redraw.
            let byFolder = Dictionary(grouping: store.items, by: \.folder)
            ForEach(store.otherFolders, id: \.self) { folder in
                Section(folder) {
                    ForEach(byFolder[folder] ?? []) { row($0.title, $0.url) }
                }
            }
        }
    }

    /// Save4Later: unread first, then read, newest first in each.
    @ViewBuilder private var saved: some View {
        let q = model.search.trimmingCharacters(in: .whitespaces).lowercased()
        // The summary line each row shows, too (a word you could see didn't find its page).
        // The address as it reads, as History's search has it: "bücher.de" never found a page kept at xn--bcher-kva.de.
        let items = later.items.filter { q.isEmpty || $0.title.lowercased().contains(q) || HistoryStore.readable($0.url).contains(q)
            || ($0.summary?.lowercased().contains(q) ?? false) }
        if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
                Text(q.isEmpty ? "Nothing saved yet" : "No Results").font(.headline)
                if q.isEmpty {
                    Text(canSave ? "Drag a link or photo here, or choose Bookmarks › Add to Save4Later on any page, to keep it for later."
                                 : "Choose Bookmarks › Add to Save4Later on any page to keep it here for later.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .lineLimit(3)   // a sidebar list keeps rows to one line unless told: it was cut short
                        .fixedSize(horizontal: false, vertical: true)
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
        // A search shows every page it found: those older than the latest 14 days were left out without a word.
        if !model.searchIsEmpty {
            ForEach(model.days) { day in Section(day.title) { ForEach(day.entries) { row($0.title, $0.url) } } }
        } else {
            ForEach(Self.sections(model.days.prefix(LibraryModel.listedDays))) { part in
                Section(part.title) { ForEach(part.trips) { trip($0) } }
            }
        }
    }

    private struct Part: Identifiable {
        let title: String
        var trips: [HistoryTrip]
        var id: String { title }
    }
    /// Each day, with today in its parts: "This Evening", "This Afternoon", "This Morning".
    private static func sections(_ days: ArraySlice<LibraryModel.Day>) -> [Part] {
        var out: [Part] = []
        for day in days {
            // Just after a search is cleared, the days are still the search's, not grouped yet: its pages, not a blank list.
            let trips = day.trips.isEmpty ? day.entries.prefix(LibraryModel.listedPages).map(HistoryTrip.single) : day.trips
            guard let first = day.entries.first, Calendar.current.isDateInToday(first.lastVisit) else {
                out.append(Part(title: day.title, trips: trips))
                continue
            }
            for trip in trips {
                let hour = Calendar.current.component(.hour, from: trip.latest)
                let title = hour < 12 ? "This Morning" : hour < 18 ? "This Afternoon" : "This Evening"
                if out.last?.title == title { out[out.count - 1].trips.append(trip) } else { out.append(Part(title: title, trips: [trip])) }
            }
        }
        return out
    }

    /// What you were doing, opening to show its pages. A page by itself is just the page.
    @ViewBuilder private func trip(_ trip: HistoryTrip) -> some View {
        if trip.entries.count == 1 {
            row(trip.entries[0].title, trip.entries[0].url)
        } else {
            let isOpen = opened.contains(trip.id)
            TripRow(trip: trip, isOpen: isOpen) {
                withAnimation(Motion.contentSmooth) { if isOpen { opened.remove(trip.id) } else { opened.insert(trip.id) } }
            }
            .contextMenu { Button(Self.openAllTitle(trip)) { openAll(trip.openable) } }
            if isOpen {
                ForEach(trip.entries) { row($0.title, $0.url).padding(.leading, 26) }
                Button(Self.openAllTitle(trip)) { openAll(trip.openable) }
                    .buttonStyle(.link).font(.callout).padding(.leading, 26)
            }
        }
    }

    private static func openAllTitle(_ trip: HistoryTrip) -> String {
        trip.entries.count > HistoryTrip.mostOpened ? "Open the Latest \(HistoryTrip.mostOpened) in Tabs" : "Open All \(trip.entries.count) in Tabs"
    }

    private func row(_ title: String, _ url: URL) -> some View {
        SidebarLibraryRow(title: title, url: url, open: open)
    }
}

/// A trip: its site's icon, its name, how many pages and how long, and whether it's open.
private struct TripRow: View {
    let trip: HistoryTrip
    let isOpen: Bool
    let toggle: () -> Void
    @State private var arrived = 0

    var body: some View {
        let _ = arrived   // read here, or SwiftUI doesn't redraw the row when it changes
        let url = trip.entries[0].url
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(nsImage: Favicons.shared.icon(for: url) ?? TileIcons.shared.icon(for: url) { arrived += 1 } ?? Favicons.placeholder)
                    .resizable().interpolation(.high).frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: Design.Radius.favicon, style: .continuous))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(trip.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.primary).lineLimit(1)
                    Text(trip.summary).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(trip.name), \(trip.summary)")
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }
}

private struct SidebarLibraryRow: View {
    let title: String
    let url: URL
    let open: (URL, Bool) -> Void
    /// Bumped when a saved icon has been read from disk (off the main thread: each row read its PNG on the main
    /// thread as the list scrolled), so the row draws it.
    @State private var arrived = 0

    var body: some View {
        let _ = arrived   // read here, or SwiftUI doesn't redraw the row when it changes
        Button { open(url, NSEvent.modifierFlags.contains(.command)) } label: {
            HStack(spacing: 8) {
                Image(nsImage: Favicons.shared.icon(for: url) ?? TileIcons.shared.icon(for: url) { arrived += 1 } ?? Favicons.placeholder)
                    .resizable().interpolation(.high).frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: Design.Radius.favicon, style: .continuous))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)   // VoiceOver read "image" before every row
                // Without the www., as the window's rows name an untitled page.
                Text(title.isEmpty ? (url.host?.strippingWWW ?? url.absoluteString) : title).lineLimit(1)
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

/// Links and photos dragged off a page into Save4Later. A link keeps its text as its title; a photo keeps the
/// picture that came with the drag, so it isn't fetched again.
@MainActor
enum Save4LaterDrop {
    static let types: [UTType] = [.url, .image]

    /// Takes what was dropped, if it's a web link or a photo; false if there's nothing to keep.
    static func take(_ providers: [NSItemProvider]) -> Bool {
        // A web address only: a file from Finder or Photos was taken (the card switched to Save4Later) and then dropped.
        let wanted = providers.filter { !$0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) && $0.canLoadObject(ofClass: URL.self) }
        guard !wanted.isEmpty else { return false }
        for provider in wanted {
            Task { @MainActor in
                let url = await load(URL.self, from: provider)
                let isPhoto = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                // The page decides what a drag carries: a picture of at most 30 MB (as one fetched by its address is; a
                // bigger one is fetched that way, with the same limit), and a title no longer than a list row could show.
                let picture = isPhoto ? await data(UTType.image.identifier, from: provider).flatMap { $0.count <= 30_000_000 ? $0 : nil } : nil
                let name = await data("public.url-name", from: provider).map { String(decoding: $0.prefix(4_000), as: UTF8.self) }
                guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
                Save4Later.shared.add(url, title: String((name ?? "").prefix(500)), photo: isPhoto, picture: picture)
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
    /// Bumped when a saved icon has been read from disk (off the main thread), so the row draws it.
    @State private var arrived = 0

    var body: some View {
        let _ = arrived   // read here, or SwiftUI doesn't redraw the row when it changes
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
                    Image(nsImage: Favicons.shared.icon(for: item.url) ?? TileIcons.shared.icon(for: item.url) { arrived += 1 } ?? Favicons.placeholder)
                        .resizable().interpolation(.high).frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: Design.Radius.favicon, style: .continuous))
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).fontWeight(item.read ? .regular : .semibold).lineLimit(2)
                    Text(item.summary ?? (item.url.host ?? "").strippingWWW)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    // Ticks while the card is open ("1 minute ago" stayed as it was).
                    TimelineView(.periodic(from: .now, by: 30)) { _ in Text(item.added.formatted(.relative(presentation: .named))) }
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                if !item.read { Circle().fill(Brand.ink).frame(width: 7, height: 7).padding(.top, 6).accessibilityLabel("Unread") }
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
            Button("Remove") { withAnimation(Motion.contentSmooth) { Save4Later.shared.remove(item.id) } }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { withAnimation(Motion.contentSmooth) { Save4Later.shared.remove(item.id) } } label: { Label("Remove", systemImage: "trash") }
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
                .accessibilityHidden(true)   // read as "magnifying glass" before the field
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.tertiary)
                }
                .buttonStyle(.press)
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
