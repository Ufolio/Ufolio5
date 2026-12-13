import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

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
        case favourites, folder(String), history, recentlyClosed
        var title: String {
            switch self {
            case .favourites: "Favourites"
            case .folder(let name): name
            case .history: "History"
            case .recentlyClosed: "Recently Closed"
            }
        }
        var isBookmarks: Bool { if case .favourites = self { true } else if case .folder = self { true } else { false } }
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
        case .recentlyClosed:
            bookmarks = []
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

    var canReorder: Bool { search.isEmpty && place.isBookmarks }
    var currentFolder: String? { if case .folder(let name) = place { name } else { nil } }

    // MARK: Changes you can undo (⌘Z, and Edit › Redo)

    /// Makes a change to bookmarks that Undo puts back exactly as it was.
    func changeBookmarks(_ name: String, undo: UndoManager?, _ change: () -> Void) {
        let before = bookmarkStore.snapshot
        change()
        registerBookmarks(before, name: name, undo: undo)
    }

    private func registerBookmarks(_ state: BookmarkStore.Snapshot, name: String, undo: UndoManager?) {
        undo?.registerUndo(withTarget: self) { model in
            let current = model.bookmarkStore.snapshot
            model.bookmarkStore.restore(state)
            model.registerBookmarks(current, name: name, undo: undo)   // Redo
        }
        undo?.setActionName(name)
    }

    /// Removes pages from History; Undo puts them back.
    func removeHistory(_ ids: Set<String>, name: String, undo: UndoManager?) {
        let removed = ids.compactMap { historyStore.entries[$0] }
        guard !removed.isEmpty else { return }
        historyStore.remove(ids: Set(removed.map(\.id)))
        undo?.registerUndo(withTarget: self) { model in
            model.historyStore.restore(removed)
            undo?.registerUndo(withTarget: model) { $0.removeHistory(Set(removed.map(\.id)), name: name, undo: undo) }   // Redo
            undo?.setActionName(name)
        }
        undo?.setActionName(name)
    }

    /// Every visit to a site, its subdomains included.
    func forgetSite(_ host: String, undo: UndoManager?) {
        removeHistory(historyStore.ids(forSite: host), name: "Forget \(Domains.site(host))", undo: undo)
    }

    /// History for a time span, and the tabs closed in it (the start page would still show them).
    func clearHistory(since start: Date, undo: UndoManager?) {
        removeHistory(Set(historyStore.entries.values.filter { $0.lastVisit >= start }.map(\.id)), name: "Clear History", undo: undo)
        closedStore.clear(since: start)
    }
}


// MARK: The window

struct LibraryRoot: View {
    @ObservedObject var model: LibraryModel
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var renaming: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.undoManager) private var undo

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 224)
            Group {
                switch model.place {
                case .history: HistoryList(model: model)
                case .recentlyClosed: RecentlyClosedList(model: model, closed: model.closedStore)
                case .favourites, .folder: BookmarkList(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { Frost(material: .sidebar).ignoresSafeArea() }
        .onAppear { DispatchQueue.main.async { searchFocused = false } }   // not lit up on opening; ⌘F or a click
        .background {
            // ⌘F: to the search field, as in Safari's and Finder's windows.
            Button("Search") { searchFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
        .alert("New Folder", isPresented: $newFolder) {
            TextField("Name", text: $folderName)
            Button("Create") { model.changeBookmarks("New Folder", undo: undo) { model.bookmarkStore.addFolder(folderName) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Folder", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $folderName)
            Button("Rename") {
                guard let old = renaming else { return }
                let new = folderName.trimmingCharacters(in: .whitespaces)
                model.changeBookmarks("Rename Folder", undo: undo) { model.bookmarkStore.renameFolder(old, to: new) }
                if model.place == .folder(old), !new.isEmpty { model.place = .folder(new) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var sidebar: some View {
        VStack(spacing: 6) {
            LibrarySearchField(text: $model.search, prompt: model.place.isBookmarks ? "Search Bookmarks" : model.place == .recentlyClosed ? "Search Closed Tabs" : "Search History",
                               focused: $searchFocused)
                .padding(.horizontal, 10)
                .padding(.top, 6)
            List(selection: Binding(get: { model.place }, set: { if let p = $0 { model.place = p } })) {
                Section {
                    Label("Favourites", systemImage: "star").tag(LibraryModel.Place.favourites)
                    ForEach(model.folders.filter { !BookmarkStore.isFavouritesFolder($0) }, id: \.self) { folder in
                        Label(folder, systemImage: "folder").tag(LibraryModel.Place.folder(folder))
                            .contextMenu {
                                Button("Rename…") { folderName = folder; renaming = folder }
                                Button("Delete Folder", role: .destructive) {
                                    model.changeBookmarks("Delete Folder", undo: undo) { model.bookmarkStore.deleteFolder(folder) }
                                    if model.place == .folder(folder) { model.place = .favourites }
                                }
                            }
                            .dropDestination(for: String.self) { ids, _ in
                                model.changeBookmarks("Move Bookmarks", undo: undo) {
                                    model.bookmarkStore.move(Set(ids.compactMap(UUID.init(uuidString:))), toFolder: folder)
                                }
                                return true
                            }
                    }
                } header: {
                    HStack {
                        Text("Bookmarks")
                        Spacer()
                        Button { folderName = ""; newFolder = true } label: {
                            Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("New Folder")
                        .accessibilityLabel("New Folder")
                    }
                }
                Section("Browsing") {
                    Label("History", systemImage: "clock").tag(LibraryModel.Place.history)
                    Label("Recently Closed", systemImage: "arrow.uturn.backward").tag(LibraryModel.Place.recentlyClosed)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
    }
}

/// The top of each list: its name, how many there are, and its buttons.
private struct LibraryHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.title2.weight(.bold)).lineLimit(1)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).contentTransition(.numericText())
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 16)   // the list's own inset, so the title lines up with the icons below
        .padding(.top, 16)
        .padding(.bottom, 10)
    }
}

/// A page's row: its icon, its title, and its address without the https://www.
private struct PageRow: View {
    let title: String
    let url: URL
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            SiteIcon(url: url)
            VStack(alignment: .leading, spacing: 1) {
                Text(title.isEmpty ? (url.host?.strippingWWW ?? url.absoluteString) : title).lineLimit(1)
                Text(Self.shortAddress(url)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let trailing { Text(trailing).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.vertical, 3)
        .help(url.absoluteString)
    }

    static func shortAddress(_ url: URL) -> String {
        guard let host = url.host else { return url.absoluteString }
        var rest = url.absoluteString
        if let range = rest.range(of: host) { rest = String(rest[range.upperBound...]) }
        if rest == "/" { rest = "" }
        return host.strippingWWW + rest
    }
}

/// The small icon from this session, else the start page's saved one, else a globe.
private struct SiteIcon: View {
    let url: URL
    var body: some View {
        Image(nsImage: Favicons.shared.icon(for: url) ?? TileIcons.shared.icon(for: url) ?? Favicons.placeholder)
            .resizable().interpolation(.high).frame(width: 16, height: 16)
            .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

private func copyAddresses(_ urls: [URL]) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(urls.map(\.absoluteString).joined(separator: "\n"), forType: .string)
}

private func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

// MARK: Bookmarks

private struct BookmarkList: View {
    @ObservedObject var model: LibraryModel
    @State private var editing: Bookmark?
    @State private var preview: URL?
    @State private var tidying = false
    @State private var message: String?
    @Environment(\.undoManager) private var undo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LibraryHeader(title: model.search.isEmpty ? model.place.title : "Search Results",
                          subtitle: count(model.bookmarks.count, "bookmark", "bookmarks")) { moreMenu }
            if model.bookmarks.isEmpty {
                ContentUnavailableView(model.search.isEmpty ? "No Bookmarks" : "No Results", systemImage: "star",
                                       description: Text(model.search.isEmpty ? "Bookmark a page with ⌘D, or drag bookmarks here." : "Try another word."))
            } else {
                List(selection: $model.selection) {
                    ForEach(model.bookmarks) { mark in
                        PageRow(title: mark.title, url: mark.url).tag(mark.id)
                            .draggable(mark.id.uuidString)
                    }
                    .onMove(perform: model.canReorder ? { source, destination in
                        model.changeBookmarks("Move Bookmark", undo: undo) {
                            model.bookmarkStore.reorder(in: model.currentFolder, from: source, to: destination)
                        }
                    } : nil)
                }
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    menu(for: ids)
                } primaryAction: { ids in
                    for mark in marks(ids) { LibraryWindow.open(mark.url, newTab: ids.count > 1) }
                }
                .onDeleteCommand { delete(model.selection) }
                .onKeyPress(.space) { preview = marks(model.selection).first?.url; return preview == nil ? .ignored : .handled }
            }
        }
        .sheet(item: $editing) { mark in EditBookmark(bookmark: mark, model: model) }
        .sheet(item: $preview) { url in PagePreview(url: url) }
        .sheet(isPresented: $tidying) { TidyUp(model: model) }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        }
    }

    private var moreMenu: some View {
        Menu {
            ForEach(BookmarkImport.chromeLikeFiles, id: \.browser) { source in
                Button("Import from \(source.browser)") {
                    guard let data = try? Data(contentsOf: source.file) else { message = "Ufolio couldn’t read \(source.browser)’s bookmarks."; return }
                    imported(BookmarkImport.chrome(data), from: source.browser)
                }
            }
            Button("Import Bookmarks File…") { importFile() }
            Button("Export Bookmarks…") { exportFile() }
            Divider()
            Button("Tidy Up…") { tidying = true }
        } label: {
            // Apple's own "more" (as Reminders and Notes), quiet grey like the + in the sidebar.
            Image(systemName: "ellipsis.circle").font(.system(size: 17))
        }
        .menuStyle(.borderlessButton)
        .tint(.secondary)   // a borderless menu draws in the tint, not the label's colour
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Import, Export and Tidy Up")
        .accessibilityLabel("More")
    }

    private func imported(_ list: [ImportedBookmark], from source: String) {
        var added = 0
        model.changeBookmarks("Import Bookmarks", undo: undo) { added = model.bookmarkStore.importing(list) }
        message = added == 0 ? "You have all of \(source)’s bookmarks already."
                             : "Added \(count(added, "bookmark", "bookmarks")) from \(source)."
    }

    /// The bookmarks file any browser exports: Safari (File › Export › Bookmarks), Firefox and more.
    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.message = "Choose a bookmarks file exported from Safari, Firefox or another browser."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else {
            message = "Ufolio couldn’t read that file."; return
        }
        imported(BookmarkImport.html(text), from: url.deletingPathExtension().lastPathComponent)
    }

    private func exportFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "Ufolio Bookmarks.html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try BookmarkExport.html(model.bookmarkStore.items).write(to: url, atomically: true, encoding: .utf8) }
        catch { message = "Ufolio couldn’t save the file." }
    }

    private func marks(_ ids: Set<UUID>) -> [Bookmark] { model.bookmarks.filter { ids.contains($0.id) } }

    private func delete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        model.changeBookmarks(ids.count == 1 ? "Delete Bookmark" : "Delete Bookmarks", undo: undo) { model.bookmarkStore.remove(ids: ids) }
    }

    @ViewBuilder private func menu(for ids: Set<UUID>) -> some View {
        if !ids.isEmpty {
            Button("Open") { marks(ids).forEach { LibraryWindow.open($0.url, newTab: ids.count > 1) } }
            Button(ids.count > 1 ? "Open in New Tabs" : "Open in New Tab") { marks(ids).forEach { LibraryWindow.open($0.url, newTab: true) } }
            if ids.count == 1, let mark = marks(ids).first { Button("Quick Look") { preview = mark.url } }
            Divider()
            if ids.count == 1, let mark = marks(ids).first { Button("Edit…") { editing = mark } }
            Menu("Move To") {
                Button("Favourites") { model.changeBookmarks("Move Bookmarks", undo: undo) { model.bookmarkStore.move(ids, toFolder: nil) } }
                ForEach(model.folders.filter { !BookmarkStore.isFavouritesFolder($0) }, id: \.self) { folder in
                    Button(folder) { model.changeBookmarks("Move Bookmarks", undo: undo) { model.bookmarkStore.move(ids, toFolder: folder) } }
                }
            }
            Button(ids.count > 1 ? "Copy Addresses" : "Copy Address") { copyAddresses(marks(ids).map(\.url)) }
            Divider()
            Button("Delete", role: .destructive) { delete(ids) }
        }
    }
}

private struct EditBookmark: View {
    let bookmark: Bookmark
    let model: LibraryModel
    @State private var title: String
    @State private var address: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undo

    init(bookmark: Bookmark, model: LibraryModel) {
        self.bookmark = bookmark
        self.model = model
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
                    if let url { model.changeBookmarks("Edit Bookmark", undo: undo) { model.bookmarkStore.update(bookmark.id, title: title, url: url) } }
                    dismiss()
                }
                .disabled(url == nil || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

/// Tidy Up: bookmarks of the same page twice, and pages that are gone, removed in one go.
private struct TidyUp: View {
    @ObservedObject var model: LibraryModel
    @State private var dead: [Bookmark]?
    @State private var checked = 0
    @State private var checking = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undo

    var body: some View {
        let duplicates = model.bookmarkStore.duplicateIDs
        VStack(alignment: .leading, spacing: 16) {
            Text("Tidy Up Bookmarks").font(.title3.weight(.semibold))
            row(symbol: "square.on.square", title: duplicates.isEmpty ? "No duplicates" : count(duplicates.count, "duplicate", "duplicates"),
                detail: "Bookmarks of a page you’ve bookmarked already. The first one stays.") {
                Button("Remove") {
                    model.changeBookmarks("Remove Duplicates", undo: undo) { model.bookmarkStore.remove(ids: duplicates) }
                }
                .disabled(duplicates.isEmpty)
            }
            row(symbol: "link.badge.plus", title: deadTitle,
                detail: "Pages that no longer exist, or sites that have closed. Slow or private pages count as fine.") {
                if let dead {
                    Button("Remove") {
                        let ids = Set(dead.map(\.id))
                        model.changeBookmarks("Remove Dead Links", undo: undo) { model.bookmarkStore.remove(ids: ids) }
                        self.dead = []
                    }
                    .disabled(dead.isEmpty)
                } else {
                    Button(checking ? "Checking…" : "Check") { check() }.disabled(checking)
                }
            }
            if let dead, !dead.isEmpty {
                List(dead) { PageRow(title: $0.title, url: $0.url) }
                    .frame(height: min(CGFloat(dead.count) * 40 + 12, 200))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var deadTitle: String {
        if checking { return "Checking \(checked) of \(model.bookmarkStore.items.count)…" }
        guard let dead else { return "Dead links" }
        return dead.isEmpty ? "No dead links" : count(dead.count, "dead link", "dead links")
    }

    private func row(symbol: String, title: String, detail: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).contentTransition(.numericText())
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            action()
        }
    }

    private func check() {
        checking = true
        checked = 0
        let marks = model.bookmarkStore.items
        Task {
            let found = await LinkChecker.dead(marks) { checked = $0 }
            dead = found
            checking = false
        }
    }
}

/// Visits each bookmark's page (a few at a time, without cookies) to find those that are gone.
private enum LinkChecker {
    static func dead(_ marks: [Bookmark], progress: @escaping @MainActor (Int) -> Void) async -> [Bookmark] {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var pending = marks[...], found: [Bookmark] = [], done = 0
        await withTaskGroup(of: (Bookmark, Bool).self) { group in
            for _ in 0..<min(6, pending.count) {
                let mark = pending.removeFirst()
                group.addTask { (mark, await isDead(mark.url, session)) }
            }
            for await (mark, gone) in group {
                done += 1
                await progress(done)
                if gone { found.append(mark) }
                if let next = pending.popFirst() { group.addTask { (next, await isDead(next.url, session)) } }
            }
        }
        return marks.filter { mark in found.contains { $0.id == mark.id } }   // in the bookmarks' own order
    }

    private static func isDead(_ url: URL, _ session: URLSession) async -> Bool {
        do {
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.httpMethod = "HEAD"
            var status = (try await session.data(for: request).1 as? HTTPURLResponse)?.statusCode
            if status.map({ $0 >= 400 }) == true {   // some sites refuse HEAD: ask for the page itself
                status = (try await session.data(for: URLRequest(url: url, timeoutInterval: 12)).1 as? HTTPURLResponse)?.statusCode
            }
            return LinkHealth.isDead(status: status, errorCode: nil)
        } catch {
            return LinkHealth.isDead(status: nil, errorCode: (error as NSError).code)
        }
    }
}

// MARK: History

private struct HistoryList: View {
    @ObservedObject var model: LibraryModel
    @AppStorage("library.historyBySite") private var bySite = false
    @State private var preview: URL?
    @Environment(\.undoManager) private var undo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LibraryHeader(title: model.search.isEmpty ? "History" : "Search Results",
                          subtitle: count(model.days.reduce(0) { $0 + $1.entries.count }, "page", "pages")) {
                Picker("Show", selection: $bySite) {
                    Text("Pages").tag(false)
                    Text("Sites").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Show each page, or group them by site")
                Button("Clear History…") { model.clearingHistory = true }
            }
            if model.days.isEmpty {
                ContentUnavailableView(model.search.isEmpty ? "No History" : "No Results", systemImage: "clock",
                                       description: Text(model.search.isEmpty ? "Pages you visit appear here." : "Try another word."))
            } else {
                List(selection: $model.historySelection) {
                    ForEach(model.days) { day in
                        Section(day.title) {
                            if bySite {
                                ForEach(HistoryGroup.bySite(day.entries)) { group in
                                    DisclosureGroup {
                                        ForEach(group.entries) { pageRow($0) }
                                    } label: {
                                        siteRow(group)
                                    }
                                }
                            } else {
                                ForEach(day.entries) { pageRow($0) }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    if !ids.isEmpty { menu(for: ids) }
                } primaryAction: { ids in
                    urls(ids).forEach { LibraryWindow.open($0, newTab: ids.count > 1) }
                }
                .onDeleteCommand { delete(model.historySelection) }
                .onKeyPress(.space) { preview = urls(model.historySelection).first; return preview == nil ? .ignored : .handled }
            }
        }
        .sheet(item: $preview) { url in PagePreview(url: url) }
        .confirmationDialog("Clear History", isPresented: $model.clearingHistory) {
            Button("The Last Hour") { model.clearHistory(since: Date(timeIntervalSinceNow: -3600), undo: undo) }
            Button("Today") { model.clearHistory(since: Calendar.current.startOfDay(for: Date()), undo: undo) }
            Button("Today and Yesterday") {
                model.clearHistory(since: Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: Date()))!, undo: undo)
            }
            Button("All History", role: .destructive) {
                model.historyStore.clear(); model.closedStore.clear()
                if model.historyStore === HistoryStore.shared { PrivacyLog.shared.clear() }   // the Privacy Report is Personal's
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pages you visited are removed from History, and from your other Macs if Sync is on. Cookies and website data stay. All History can’t be undone.")
        }
    }

    private func pageRow(_ entry: HistoryEntry) -> some View {
        PageRow(title: entry.title, url: entry.url, trailing: entry.lastVisit.formatted(date: .omitted, time: .shortened)).tag(entry.id)
    }

    private func siteRow(_ group: HistoryGroup) -> some View {
        HStack(spacing: 10) {
            if let first = group.entries.first { SiteIcon(url: first.url) }
            Text(group.site).lineLimit(1)
            Text(count(group.entries.count, "page", "pages")).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let latest = group.entries.first?.lastVisit {
                Text(latest.formatted(date: .omitted, time: .shortened)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button("Open \(group.site)") { if let url = URL(string: "https://\(group.site)") { LibraryWindow.open(url, newTab: true) } }
            Divider()
            Button("Forget This Site", role: .destructive) { model.forgetSite(group.site, undo: undo) }
        }
    }

    @ViewBuilder private func menu(for ids: Set<String>) -> some View {
        Button("Open") { urls(ids).forEach { LibraryWindow.open($0, newTab: ids.count > 1) } }
        Button(ids.count > 1 ? "Open in New Tabs" : "Open in New Tab") { urls(ids).forEach { LibraryWindow.open($0, newTab: true) } }
        if ids.count == 1, let url = urls(ids).first { Button("Quick Look") { preview = url } }
        Divider()
        Button("Add to Favourites") {
            model.changeBookmarks("Add to Favourites", undo: undo) {
                for id in ids { if let e = model.historyStore.entries[id] { model.bookmarkStore.add(url: e.url, title: e.title) } }
            }
        }
        Button(ids.count > 1 ? "Copy Addresses" : "Copy Address") { copyAddresses(urls(ids)) }
        Divider()
        Button("Delete", role: .destructive) { delete(ids) }
        if let host = urls(ids).first?.host, Set(urls(ids).compactMap { $0.host.map(Domains.site) }).count == 1 {
            Button("Forget \(Domains.site(host))", role: .destructive) { model.forgetSite(host, undo: undo) }
        }
    }

    private func delete(_ ids: Set<String>) {
        model.removeHistory(ids, name: ids.count == 1 ? "Delete Page" : "Delete Pages", undo: undo)
    }

    private func urls(_ ids: Set<String>) -> [URL] { ids.compactMap { model.historyStore.entries[$0]?.url } }
}

// MARK: Recently Closed

private struct RecentlyClosedList: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var closed: RecentlyClosed
    @State private var selection: Set<String> = []
    @State private var preview: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let shown = shownTabs
            LibraryHeader(title: model.search.isEmpty ? "Recently Closed" : "Search Results", subtitle: count(shown.count, "tab", "tabs")) {
                Button("Reopen All") { reopen(shown) }.disabled(shown.isEmpty)
            }
            if shown.isEmpty {
                if model.search.isEmpty {
                    ContentUnavailableView("No Closed Tabs", systemImage: "arrow.uturn.backward",
                                           description: Text("Tabs you close appear here, to open again."))
                } else {
                    ContentUnavailableView("No Results", systemImage: "arrow.uturn.backward", description: Text("Try another word."))
                }
            } else {
                List(selection: $selection) {
                    ForEach(shown) { tab in
                        PageRow(title: tab.title, url: tab.url, trailing: tab.closed.formatted(.relative(presentation: .named))).tag(tab.id)
                    }
                }
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    if !ids.isEmpty {
                        Button(ids.count > 1 ? "Reopen Tabs" : "Reopen Tab") { reopen(tabs(ids)) }
                        if ids.count == 1, let tab = tabs(ids).first { Button("Quick Look") { preview = tab.url } }
                        Button(ids.count > 1 ? "Copy Addresses" : "Copy Address") { copyAddresses(tabs(ids).map(\.url)) }
                        Divider()
                        Button("Remove from List", role: .destructive) { tabs(ids).forEach(closed.remove) }
                    }
                } primaryAction: { ids in
                    reopen(tabs(ids))
                }
                .onDeleteCommand { tabs(selection).forEach(closed.remove) }
                .onKeyPress(.space) { preview = tabs(selection).first?.url; return preview == nil ? .ignored : .handled }
            }
        }
        .sheet(item: $preview) { url in PagePreview(url: url) }
    }

    private func tabs(_ ids: Set<String>) -> [RecentlyClosed.Tab] { closed.tabs.filter { ids.contains($0.id) } }

    /// The closed tabs matching the search, newest first.
    private var shownTabs: [RecentlyClosed.Tab] {
        let q = model.search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return closed.tabs }
        return closed.tabs.filter { $0.title.lowercased().contains(q) || $0.url.absoluteString.lowercased().contains(q) }
    }

    /// Opens them in the front window, and they leave the list (as ⇧⌘T's do).
    private func reopen(_ list: [RecentlyClosed.Tab]) {
        for tab in list.reversed() {
            LibraryWindow.open(tab.url, newTab: true)
            closed.remove(tab)
        }
    }
}

// MARK: Quick Look

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// Space on a row: the page itself, in a sheet, without opening a tab. It loads without your
/// cookies or website data, so nothing you're signed into notices, and nothing stays behind.
private struct PagePreview: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SiteIcon(url: url)
                Text(PageRow.shortAddress(url)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("Open in New Tab") { LibraryWindow.open(url, newTab: true); dismiss() }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            PreviewWebView(url: url)
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 520, idealHeight: 640)
        .background {
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
    }
}

private struct PreviewWebView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.load(URLRequest(url: url))
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
