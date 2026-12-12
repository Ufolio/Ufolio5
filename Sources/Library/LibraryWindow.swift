import AppKit
import Combine
import SwiftUI

/// History & Bookmarks (⌥⌘B, ⌘Y): one window, frosted like Settings, with your bookmark folders
/// and History down the side, and search, editing and Clear History on the right.
@MainActor
enum LibraryWindow {
    private static var controller: NSWindowController?
    static let model = LibraryModel()

    static func show(_ place: LibraryModel.Place? = nil) {
        if let place { model.place = place }
        if controller == nil {
            let hosting = NSHostingController(rootView: LibraryRoot(model: model).brandTint())
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbarStyle = .unified
            window.title = "History & Bookmarks"
            window.isRestorable = false
            window.minSize = NSSize(width: 640, height: 420)
            window.setContentSize(NSSize(width: 860, height: 580))
            window.setFrameAutosaveName("Library")
            controller = SettingsWindowController(window: window)   // ⌘W closes it
            window.center()
        }
        model.refresh()
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
    }

    /// Opens a page in the front browser window (a new one if there's none).
    static func open(_ url: URL, newTab: Bool) {
        if AppDelegate.shared?.frontNormalWindow == nil { AppDelegate.shared?.newWindow(nil) }   // none, or only private ones
        guard let browser = AppDelegate.shared?.frontNormalWindow else { return }
        if newTab { browser.openTab(url, select: true) } else { browser.go(to: url.absoluteString) }
        browser.window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class LibraryModel: ObservableObject {
    enum Place: Hashable {
        case favourites, folder(String), history
        var title: String {
            switch self {
            case .favourites: "Favourites"
            case .folder(let name): name
            case .history: "History"
            }
        }
    }

    struct Day: Identifiable {
        var id: String { title }
        var title: String
        var entries: [HistoryEntry]
    }

    /// History's Clear sheet (also opened by History › Clear History…).
    @Published var clearingHistory = false
    @Published var place: Place = .favourites { didSet { if place != oldValue { selection = []; historySelection = []; refresh() } } }
    @Published var search = "" { didSet { if search != oldValue { refreshSoon() } } }
    @Published var selection: Set<UUID> = []
    @Published var historySelection: Set<String> = []
    @Published private(set) var bookmarks: [Bookmark] = []
    @Published private(set) var days: [Day] = []
    @Published private(set) var folders: [String] = []
    private var watch: Set<AnyCancellable> = []
    private var pending: DispatchWorkItem?

    /// The profile's stores this library shows (the History & Bookmarks window: Personal's).
    let bookmarkStore: BookmarkStore
    let historyStore: HistoryStore
    let closedStore: RecentlyClosed

    init(space given: ProfileSpace? = nil) {
        let space = given ?? .personal
        bookmarkStore = space.bookmarks
        historyStore = space.history
        closedStore = space.recentlyClosed
        bookmarkStore.objectWillChange.sink { [weak self] _ in self?.refreshSoon(0.05) }.store(in: &watch)
        historyStore.$entries.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { if self?.place == .history { self?.refreshSoon(0.5) } }
        }.store(in: &watch)
    }

    private func refreshSoon(_ delay: Double = 0.15) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func refresh() {
        let store = bookmarkStore
        folders = store.folders
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ title: String, _ url: URL) -> Bool {
            q.isEmpty || title.lowercased().contains(q) || url.absoluteString.lowercased().contains(q)
        }
        switch place {
        case .favourites, .folder:
            let folder: String? = if case .folder(let name) = place { name } else { nil }
            // A search looks through every folder, as Safari's does.
            bookmarks = q.isEmpty ? store.items.filter { $0.folder == folder } : store.items.filter { matches($0.title, $0.url) }
            days = []
        case .history:
            bookmarks = []
            let list = historyStore.entries.values.filter { matches($0.title, $0.url) }.sorted { $0.lastVisit > $1.lastVisit }
            let calendar = Calendar.current
            var grouped: [(Date, [HistoryEntry])] = []
            for entry in list.prefix(5_000) {
                let day = calendar.startOfDay(for: entry.lastVisit)
                if grouped.last?.0 == day { grouped[grouped.count - 1].1.append(entry) } else { grouped.append((day, [entry])) }
            }
            days = grouped.map { Day(title: Self.dayTitle($0.0), entries: $0.1) }
        }
    }

    private static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }

    var canReorder: Bool { search.isEmpty && place != .history }
    var currentFolder: String? { if case .folder(let name) = place { name } else { nil } }
}

// MARK: Views

struct LibraryRoot: View {
    @ObservedObject var model: LibraryModel
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var renaming: String?
    @State private var deleting: String?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                SidebarSearchField(text: $model.search)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                List(selection: Binding(get: { model.place }, set: { if let p = $0 { model.place = p } })) {
                    Section("Bookmarks") {
                        Label("Favourites", systemImage: "star").tag(LibraryModel.Place.favourites)
                        ForEach(model.folders, id: \.self) { folder in
                            Label(folder, systemImage: "folder").tag(LibraryModel.Place.folder(folder))
                                .contextMenu {
                                    Button("Rename…") { folderName = folder; renaming = folder }
                                    Button("Delete Folder…", role: .destructive) { deleting = folder }
                                }
                                .dropDestination(for: String.self) { ids, _ in
                                    model.bookmarkStore.move(Set(ids.compactMap(UUID.init(uuidString:))), toFolder: folder); return true
                                }
                        }
                    }
                    Section {
                        Label("History", systemImage: "clock").tag(LibraryModel.Place.history)
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                Button { folderName = ""; newFolder = true } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .frame(width: 220)
            Group {
                if model.place == .history { HistoryList(model: model) } else { BookmarkList(model: model) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { Frost(material: .sidebar).ignoresSafeArea() }
        .alert("New Folder", isPresented: $newFolder) {
            TextField("Name", text: $folderName)
            Button("Create") { model.bookmarkStore.addFolder(folderName.trimmingCharacters(in: .whitespaces)) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Folder", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $folderName)
            Button("Rename") {
                if let old = renaming {
                    let new = folderName.trimmingCharacters(in: .whitespaces)
                    model.bookmarkStore.renameFolder(old, to: new)
                    if model.place == .folder(old) { model.place = .folder(new) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(deleting ?? "")” and the bookmarks in it?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Folder", role: .destructive) {
                if let name = deleting { model.bookmarkStore.deleteFolder(name); if model.place == .folder(name) { model.place = .favourites } }
            }
        } message: { Text("This can’t be undone.") }
    }
}

/// A page's row: its icon, title and address.
private struct PageRow: View {
    let title: String
    let url: URL
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            // The small icon from this session, else the start page's saved one, else a globe.
            Image(nsImage: Favicons.shared.icon(for: url) ?? TileIcons.shared.icon(for: url) ?? Favicons.placeholder)
                .resizable().interpolation(.high).frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title.isEmpty ? (url.host ?? url.absoluteString) : title).lineLimit(1)
                Text(url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let trailing { Text(trailing).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.vertical, 2)
        .help(url.absoluteString)
    }
}

private struct BookmarkList: View {
    @ObservedObject var model: LibraryModel
    @State private var editing: Bookmark?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.search.isEmpty ? model.place.title : "Search Results")
                .font(.title2.weight(.bold)).padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
            if model.bookmarks.isEmpty {
                ContentUnavailableView(model.search.isEmpty ? "No Bookmarks" : "No Results", systemImage: "star",
                                       description: Text(model.search.isEmpty ? "Bookmark a page with ⌘D, or drag bookmarks here." : ""))
            } else {
                List(selection: $model.selection) {
                    ForEach(model.bookmarks) { mark in
                        PageRow(title: mark.title, url: mark.url).tag(mark.id)
                            .draggable(mark.id.uuidString)
                    }
                    .onMove(perform: model.canReorder ? { source, destination in
                        model.bookmarkStore.reorder(in: model.currentFolder, from: source, to: destination)
                    } : nil)
                }
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    menu(for: ids)
                } primaryAction: { ids in
                    for mark in marks(ids) { LibraryWindow.open(mark.url, newTab: ids.count > 1) }
                }
                .onDeleteCommand { model.bookmarkStore.remove(ids: model.selection) }
            }
        }
        .sheet(item: $editing) { mark in EditBookmark(bookmark: mark, store: model.bookmarkStore) }
    }

    private func marks(_ ids: Set<UUID>) -> [Bookmark] { model.bookmarks.filter { ids.contains($0.id) } }

    @ViewBuilder private func menu(for ids: Set<UUID>) -> some View {
        if !ids.isEmpty {
            Button("Open") { marks(ids).forEach { LibraryWindow.open($0.url, newTab: ids.count > 1) } }
            Button(ids.count > 1 ? "Open in New Tabs" : "Open in New Tab") { marks(ids).forEach { LibraryWindow.open($0.url, newTab: true) } }
            Divider()
            if ids.count == 1, let mark = marks(ids).first { Button("Edit…") { editing = mark } }
            Menu("Move To") {
                Button("Favourites") { model.bookmarkStore.move(ids, toFolder: nil) }
                ForEach(model.folders, id: \.self) { folder in
                    Button(folder) { model.bookmarkStore.move(ids, toFolder: folder) }
                }
            }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(marks(ids).map(\.url.absoluteString).joined(separator: "\n"), forType: .string)
            }
            Divider()
            Button("Delete", role: .destructive) { model.bookmarkStore.remove(ids: ids) }
        }
    }
}

private struct EditBookmark: View {
    let bookmark: Bookmark
    let store: BookmarkStore
    @State private var title: String
    @State private var address: String
    @Environment(\.dismiss) private var dismiss

    init(bookmark: Bookmark, store: BookmarkStore) {
        self.bookmark = bookmark
        self.store = store
        _title = State(initialValue: bookmark.title)
        _address = State(initialValue: bookmark.url.absoluteString)
    }

    private var url: URL? { AddressInput.isAddress(address) ? AddressInput.resolve(address, search: Prefs.searchURL(for:)) : nil }

    var body: some View {
        Form {
            TextField("Name", text: $title)
            TextField("Address", text: $address)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let url { store.update(bookmark.id, title: title, url: url) }
                    dismiss()
                }
                .disabled(url == nil || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

/// History since then, and the tabs closed since then (the start page would still show them).
@MainActor private func clearHistory(since start: Date, in model: LibraryModel) {
    model.historyStore.clear(since: start)
    model.closedStore.clear(since: start)
}

private struct HistoryList: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(model.search.isEmpty ? "History" : "Search Results").font(.title2.weight(.bold))
                Spacer()
                Button("Clear History…") { model.clearingHistory = true }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
            if model.days.isEmpty {
                ContentUnavailableView(model.search.isEmpty ? "No History" : "No Results", systemImage: "clock")
            } else {
                List(selection: $model.historySelection) {
                    ForEach(model.days) { day in
                        Section(day.title) {
                            ForEach(day.entries) { entry in
                                PageRow(title: entry.title, url: entry.url,
                                        trailing: entry.lastVisit.formatted(date: .omitted, time: .shortened)).tag(entry.id)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    if !ids.isEmpty {
                        Button("Open") { urls(ids).forEach { LibraryWindow.open($0, newTab: ids.count > 1) } }
                        Button(ids.count > 1 ? "Open in New Tabs" : "Open in New Tab") { urls(ids).forEach { LibraryWindow.open($0, newTab: true) } }
                        Divider()
                        Button("Add to Favourites") {
                            for id in ids { if let e = model.historyStore.entries[id] { model.bookmarkStore.add(url: e.url, title: e.title) } }
                        }
                        Button("Copy Address") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(urls(ids).map(\.absoluteString).joined(separator: "\n"), forType: .string)
                        }
                        Divider()
                        Button("Delete", role: .destructive) { model.historyStore.remove(ids: ids) }
                    }
                } primaryAction: { ids in
                    urls(ids).forEach { LibraryWindow.open($0, newTab: ids.count > 1) }
                }
                .onDeleteCommand { model.historyStore.remove(ids: model.historySelection) }
            }
        }
        .confirmationDialog("Clear History", isPresented: $model.clearingHistory) {
            Button("The Last Hour") { clearHistory(since: Date(timeIntervalSinceNow: -3600), in: model) }
            Button("Today") { clearHistory(since: Calendar.current.startOfDay(for: Date()), in: model) }
            Button("Today and Yesterday") {
                clearHistory(since: Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: Date()))!, in: model)
            }
            Button("All History", role: .destructive) {
                model.historyStore.clear(); model.closedStore.clear()
                if model.historyStore === HistoryStore.shared { PrivacyLog.shared.clear() }   // the Privacy Report is Personal's
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pages you visited are removed from History, and from your other Macs if Sync is on. Cookies and website data stay.")
        }
    }

    private func urls(_ ids: Set<String>) -> [URL] { ids.compactMap { model.historyStore.entries[$0]?.url } }
}
