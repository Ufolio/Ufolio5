import AppKit
import SwiftUI

/// History and Bookmarks in the sidebar (the book button beside Sidebar): scroll through them,
/// click to open, and the button at the bottom opens the full History & Bookmarks window.
struct SidebarLibraryView: View {
    @ObservedObject var model: LibraryModel
    let open: (URL, Bool) -> Void

    private var showingHistory: Binding<Bool> {
        Binding(get: { model.place == .history }, set: { model.place = $0 ? .history : .favourites })
    }

    var body: some View {
        VStack(spacing: 0) {
            // One column: the switch and the search field the same width, on the same edges as
            // the rows below, as in Finder's and Music's sidebars.
            VStack(spacing: 8) {
                FullWidthSegments(labels: ["Bookmarks", "History"],
                                  selection: Binding(get: { showingHistory.wrappedValue ? 1 : 0 },
                                                     set: { showingHistory.wrappedValue = $0 == 1 }))
                    .frame(height: 24)
                SidebarSearchField(text: $model.search)
                    .frame(height: 28)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)
            List {
                if model.place == .history { history } else { bookmarks }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Divider().opacity(0.5)
            Button {
                LibraryWindow.show(model.place == .history ? .history : .favourites)
            } label: {
                Label(model.place == .history ? "Show All History" : "Show All Bookmarks",
                      systemImage: model.place == .history ? "clock" : "book")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.bordered)
            .padding(10)
        }
        .onAppear { model.refresh() }
    }

    @ViewBuilder private var bookmarks: some View {
        let store = BookmarkStore.shared
        let q = model.search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            ForEach(model.bookmarks) { row($0.title, $0.url) }
        } else {
            Section("Favourites") {
                ForEach(store.items.filter { $0.folder == nil }) { row($0.title, $0.url) }
            }
            ForEach(model.folders, id: \.self) { folder in
                Section(folder) {
                    ForEach(store.items.filter { $0.folder == folder }) { row($0.title, $0.url) }
                }
            }
        }
    }

    @ViewBuilder private var history: some View {
        if model.days.isEmpty { Text(model.search.isEmpty ? "No History" : "No Results").foregroundStyle(.secondary) }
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

/// The system segmented control with equal segments across the full width (SwiftUI's segmented
/// picker keeps to its content's width).
private struct FullWidthSegments: NSViewRepresentable {
    let labels: [String]
    @Binding var selection: Int

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: context.coordinator,
                                         action: #selector(Coordinator.changed(_:)))
        control.segmentDistribution = .fillEqually
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        if control.selectedSegment != selection { control.selectedSegment = selection }
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<Int>
        init(selection: Binding<Int>) { self.selection = selection }
        @objc func changed(_ sender: NSSegmentedControl) { selection.wrappedValue = sender.selectedSegment }
    }
}
