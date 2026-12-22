import AppKit
import Combine
import SwiftUI

/// The Favourites bar under the toolbar (View › Show Favourites Bar, ⇧⌘B): your Favourites, then
/// your folders as menus. Centred under the address bar with tabs along the top; starting under
/// Back and Forward with tabs down the side.
@MainActor
final class FavouritesBarModel: ObservableObject {
    enum Anchor: Equatable { case centre(CGFloat), leading(CGFloat) }
    @Published var anchor: Anchor = .centre(0)
    var onOpen: (URL, Bool) -> Void = { _, _ in }
    /// The pointer rests on a favourite (nil: it left): Head Start loads it ahead.
    var onRest: (URL?) -> Void = { _ in }
}

@MainActor
enum FavouritesBar {
    static let height: CGFloat = 30

    static func makeView(_ model: FavouritesBarModel, store: BookmarkStore) -> NSView {
        FavouritesStrip(model: model, store: store)
    }
}

/// Places the row of chips in the bar: under the address field or Back and Forward, or filling the bar and scrolling
/// when there are more than fit. Plain AppKit, so resizing the window only moves the row. (As one wide SwiftUI view,
/// every frame of a resize laid the whole bar out again: about half of a resize's work.)
@MainActor
private final class FavouritesStrip: NSView {
    private let scroll = NSScrollView()
    private let row: RowHost
    private var anchor: FavouritesBarModel.Anchor
    private var watch: AnyCancellable?

    init(model: FavouritesBarModel, store: BookmarkStore) {
        // Two points below the middle: between the toolbar and the page.
        row = RowHost(rootView: AnyView(FavouritesRow(model: model, store: store).fixedSize()
            .frame(height: FavouritesBar.height).offset(y: 2).brandTint()))
        anchor = model.anchor
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: FavouritesBar.height))
        row.sizingOptions = [.intrinsicContentSize]
        row.onResize = { [weak self] in self?.needsLayout = true }
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = row
        addSubview(scroll)
        watch = model.$anchor.sink { [weak self] anchor in
            self?.anchor = anchor   // told just before the model changes
            self?.place()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        let size = NSSize(width: row.width, height: FavouritesBar.height)
        guard size.width > 0, bounds.width > 0 else { return }
        let room = max(0, bounds.width - size.width)
        let lead: CGFloat = switch anchor {
        case .centre(let x): max(0, min(x - size.width / 2, room))
        case .leading(let x): max(0, min(x - 6, room))
        }
        if row.frame.size != size { row.setFrameSize(size) }
        let frame = NSRect(x: lead, y: bounds.height - size.height, width: min(size.width, bounds.width), height: size.height)
        if scroll.frame != frame { scroll.frame = frame }
        let elasticity: NSScrollView.Elasticity = room > 0 ? .none : .automatic   // all of it shows: nothing to pull
        if scroll.horizontalScrollElasticity != elasticity { scroll.horizontalScrollElasticity = elasticity }
    }

    /// The row says when its width changes (a favourite added, a name changed).
    private final class RowHost: NSHostingView<AnyView> {
        var onResize: () -> Void = {}
        /// Measured once, until the row says it changed (it was measured again at every step of a resize).
        private var measured: CGFloat?
        var width: CGFloat {
            if let measured { return measured }
            let width = ceil(intrinsicContentSize.width)
            if width > 0 { measured = width }
            return width
        }
        override func invalidateIntrinsicContentSize() {
            super.invalidateIntrinsicContentSize()
            measured = nil
            onResize()
        }
    }
}

/// The chips themselves.
private struct FavouritesRow: View {
    let model: FavouritesBarModel
    @ObservedObject var store: BookmarkStore

    var body: some View {
        HStack(spacing: 2) {
            let marks = store.favourites
            let folders = store.otherFolders
            if marks.isEmpty && folders.isEmpty {
                Text("Pages you add to Favourites show here")
                    .font(.subheadline).foregroundStyle(.tertiary).padding(.horizontal, 8)
            }
            ForEach(marks) { mark in Chip(bookmark: mark, store: store, open: model.onOpen, rest: model.onRest) }
            let inFolder = Dictionary(grouping: store.items.filter { $0.folder != nil }, by: { $0.folder ?? "" })
            ForEach(folders, id: \.self) { folder in
                FolderChip(folder: folder, marks: inFolder[folder] ?? [], open: model.onOpen)
            }
        }
    }
}

/// A bookmark's small icon: this session's, else the start page's saved one (fetched if needed).
private struct SiteIcon: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            } else {
                Image(systemName: "globe").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: 14, height: 14)
        .task(id: url) {
            // Off the main thread from disk (TileIcons), fetched only once the disk has been looked at.
            let fetch = { TileIcons.shared.load(url) { image = TileIcons.shared.icon(for: url) { } } }
            image = Favicons.shared.icon(for: url) ?? TileIcons.shared.icon(for: url) {
                image = TileIcons.shared.icon(for: url) { }
                if image == nil { fetch() }   // not on disk
            }
            if image == nil, TileIcons.shared.knownMissing(url) { fetch() }   // no disk read coming: fetch now
        }
    }
}

private struct Chip: View {
    let bookmark: Bookmark
    let store: BookmarkStore
    let open: (URL, Bool) -> Void
    let rest: (URL?) -> Void
    @State private var hovering = false
    @State private var editing = false
    @State private var resting: Task<Void, Never>?

    /// A favourite saved without a name (a page that had no title) goes by its site: its chip was an icon alone. So does
    /// one named only in spaces, and a name loses characters that turned it round.
    private var name: String { StartPageModel.named(bookmark.title, or: TileIcons.host(bookmark.url)) }

    var body: some View {
        HStack(spacing: 5) {
            SiteIcon(url: bookmark.url)
            Text(name).font(.system(size: 12)).lineLimit(1).frame(maxWidth: 150, alignment: .leading).fixedSize()
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Color(nsColor: Design.fill(.hover)) : .clear))
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            resting?.cancel()
            if inside {
                let url = bookmark.url
                resting = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))   // resting on it, not passing over
                    if !Task.isCancelled { rest(url) }
                }
            } else {
                rest(nil)
            }
        }
        .onTapGesture {
            resting?.cancel()   // clicked before the rest: nothing to load ahead now
            open(bookmark.url, NSEvent.modifierFlags.contains(.command))
        }
        // Gone from under the pointer (deleted from its menu, the bar hidden): no "left" ever came, and the page it had
        // loaded ahead was kept its full half minute.
        .onDisappear {
            resting?.cancel()
            if hovering { hovering = false; rest(nil) }
        }
        .help("\(name)\n\(bookmark.url.absoluteString)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(bookmark.url, false) }
        .contextMenu {
            Button("Open in New Tab") { open(bookmark.url, true) }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(bookmark.url.absoluteString, forType: .string)
            }
            Divider()
            Button("Edit…") { editing = true }
            Button("Delete") { store.remove(bookmark) }
        }
        .popover(isPresented: $editing, arrowEdge: .bottom) { EditBookmarkForm(bookmark: bookmark, store: store) }
    }
}

private struct FolderChip: View {
    let folder: String
    let marks: [Bookmark]
    let open: (URL, Bool) -> Void

    var body: some View {
        Menu {
            ForEach(marks) { mark in Button(StartPageModel.named(mark.title, or: TileIcons.host(mark.url))) { open(mark.url, NSEvent.modifierFlags.contains(.command)) } }
            if marks.isEmpty { Text("Empty") }
            if marks.count > 1 {
                Divider()
                Button("Open in New Tabs") { marks.forEach { open($0.url, true) } }
            }
        } label: {
            Label(folder, systemImage: "folder").font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 7)
        .frame(height: 24)
    }
}

/// Name and address, in a popover from the bar.
struct EditBookmarkForm: View {
    let bookmark: Bookmark
    var store: BookmarkStore = .shared
    @State private var title: String
    @State private var address: String
    @Environment(\.dismiss) private var dismiss

    init(bookmark: Bookmark, store: BookmarkStore = .shared) {
        self.bookmark = bookmark
        self.store = store
        _title = State(initialValue: bookmark.title)
        _address = State(initialValue: bookmark.url.absoluteString)
    }

    private var url: URL? {
        // Left as it was, its own address, as in the Library: a bookmarklet (javascript:…) couldn't be renamed here.
        if address == bookmark.url.absoluteString { return bookmark.url }
        return AddressInput.isAddress(address) ? AddressInput.resolve(address, search: Prefs.searchURL(for:)) : nil
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            Form {
                TextField("Name", text: $title)
                TextField("Address", text: $address)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let url { store.update(bookmark.id, title: title.trimmingCharacters(in: .whitespacesAndNewlines), url: url) }
                    dismiss()
                }
                .buttonStyle(UfolioButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                // Line breaks too, as Save trims them: a name of only a pasted line break saved the bookmark unnamed.
                // (One with no name already can stay so, as in the Library: its address couldn't be changed.)
                .disabled(url == nil || (title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !bookmark.title.isEmpty))
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}
