import AppKit
import SwiftUI

/// History and Bookmarks in the card that slides out over the page (LibraryCard): scroll through
/// them, click to open, and the button at the bottom opens the full History & Bookmarks window.
struct SidebarLibraryView: View {
    @ObservedObject var model: LibraryModel
    let open: (URL, Bool) -> Void
    /// Puts the card away.
    let close: () -> Void
    @FocusState private var searchFocused: Bool

    private var showingHistory: Binding<Bool> {
        Binding(get: { model.place == .history }, set: { model.place = $0 ? .history : .favourites })
    }

    var body: some View {
        VStack(spacing: 0) {
            // The switch on its own at the top, the search under it: one quiet column of controls.
            VStack(spacing: 10) {
                LibrarySwitch(showingHistory: showingHistory)
                LibrarySearchField(text: $model.search, prompt: model.place == .history ? "Search History" : "Search Bookmarks",
                                   focused: $searchFocused)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 6)
            List {
                if model.place == .history { history } else { bookmarks }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Divider().opacity(0.5)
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
        .onAppear { model.refresh() }
    }

    @ViewBuilder private var bookmarks: some View {
        let store = model.bookmarkStore
        let q = model.search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            ForEach(model.bookmarks) { row($0.title, $0.url) }
        } else {
            Section("Favourites") {
                ForEach(store.favourites) { row($0.title, $0.url) }
            }
            ForEach(store.otherFolders, id: \.self) { folder in
                Section(folder) {
                    ForEach(store.items.filter { $0.folder == folder }) { row($0.title, $0.url) }
                }
            }
        }
    }

    @ViewBuilder private var history: some View {
        if model.days.isEmpty && !model.sortingHistory { Text(model.search.isEmpty ? "No History" : "No Results").foregroundStyle(.secondary) }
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
    @Binding var showingHistory: Bool
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 2) {
            choice("Bookmarks", symbol: "book", history: false)
            choice("History", symbol: "clock", history: true)
        }
        .padding(3)
        .modifier(SwitchGlass())
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
    }

    private func choice(_ title: String, symbol: String, history: Bool) -> some View {
        let showing = showingHistory == history
        return Button {
            withAnimation(Motion.spring) { showingHistory = history }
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
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(showing ? .isSelected : [])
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
