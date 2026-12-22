import AppKit
import SwiftUI

// The pieces of History & Bookmarks' Overview and History: favourites along the top, then a timeline of your days.

/// Where things sit across the window's right side, so the heading, the favourites and the timeline line up.
enum LibraryLayout {
    static let edge: CGFloat = 20
    /// The same inside a list, which keeps 8 points of its own on the left and 9 on the right.
    static let row = EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 11)
    static let time: CGFloat = 58
    static let dot: CGFloat = 26
}

/// One row of the timeline. The cards are drawn in slices, a row each, so a sitting of 300 pages scrolls as a list does.
struct TimelineRow: View {
    let row: HistoryRow
    var selected = false

    var body: some View {
        switch row {
        case .day(let title, let pages):
            DayHeading(title: title, pages: pages).padding(LibraryLayout.row).padding(.top, 8).padding(.bottom, 10)
        case .sitting(let sitting, let last):
            HStack(spacing: 0) {
                Text(sitting.latest.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(width: LibraryLayout.time, alignment: .leading)
                ZStack {
                    if !last { TimelineLine().padding(.top, 20) }
                    Circle().fill(Color.orange.gradient).frame(width: 9, height: 9)
                }
                .frame(width: LibraryLayout.dot)
                HStack(spacing: 10) {
                    Text(sitting.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(sitting.sites == 1 ? "1 site" : "\(sitting.sites.formatted()) sites").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity)
                .background { CardSlice(top: true, bottom: false) }
            }
            .frame(height: 40)
            .padding(LibraryLayout.row)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        case .page(let entry, let end, let last):
            HStack(spacing: 0) {
                ZStack { if !last { TimelineLine() } }
                    .frame(width: LibraryLayout.dot).padding(.leading, LibraryLayout.time)
                LibraryPage(title: entry.title, url: entry.url, trailing: entry.lastVisit.formatted(date: .omitted, time: .shortened))
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background { if selected { PickedRow().padding(.horizontal, 6) } }
                    .padding(.bottom, end ? 6 : 0)
                    .background { CardSlice(top: false, bottom: end) }
            }
            .frame(height: end ? 50 : 44)
            .padding(LibraryLayout.row)
        case .gap(_, let last):
            HStack(spacing: 0) {
                ZStack { if !last { TimelineLine() } }.frame(width: LibraryLayout.dot).padding(.leading, LibraryLayout.time)
                Spacer(minLength: 0)
            }
            .frame(height: last ? 16 : 12)
            .padding(LibraryLayout.row)
            .accessibilityHidden(true)
        }
    }
}

struct DayHeading: View {
    let title: String
    let pages: Int
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 18, weight: .bold)).tracking(-0.3)
            Text(pages == 1 ? "1 page" : "\(pages.formatted()) pages").font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The line from one card's dot to the next.
private struct TimelineLine: View {
    var body: some View { Rectangle().fill(.primary.opacity(0.14)).frame(width: 1.5).frame(maxHeight: .infinity) }
}

/// The row you've picked: a wash of the accent colour, inside its card.
struct PickedRow: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Design.Radius.control(40), style: .continuous).fill(Color.accentColor.opacity(0.30)).padding(.vertical, 1)
    }
}

/// A card's top, middle or bottom: one card once they're stacked.
struct CardSlice: View {
    let top: Bool
    let bottom: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let t = top ? Design.Radius.tile : 0, b = bottom ? Design.Radius.tile : 0
        UnevenRoundedRectangle(topLeadingRadius: t, bottomLeadingRadius: b, bottomTrailingRadius: b, topTrailingRadius: t, style: .continuous)
            .fill(.primary.opacity(0.06))
            .overlay { SliceEdge(top: top, bottom: bottom).stroke(.primary.opacity(contrast == .increased ? 0.35 : 0.10), lineWidth: contrast == .increased ? 1 : 0.5) }
    }
}

/// The edge of a slice, open where it meets the next one.
private struct SliceEdge: Shape {
    let top: Bool
    let bottom: Bool
    func path(in given: CGRect) -> Path {
        let r = Design.Radius.tile
        let box = CGRect(x: given.minX + 0.25, y: given.minY + (top ? 0.25 : 0), width: given.width - 0.5,
                         height: given.height - (top ? 0.25 : 0) - (bottom ? 0.25 : 0))
        var path = Path()
        if top {
            path.move(to: CGPoint(x: box.minX, y: box.maxY))
            path.addArc(tangent1End: CGPoint(x: box.minX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.minY), radius: r)
            path.addArc(tangent1End: CGPoint(x: box.maxX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.maxY), radius: r)
            path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
        } else if bottom {
            path.move(to: CGPoint(x: box.minX, y: box.minY))
            path.addArc(tangent1End: CGPoint(x: box.minX, y: box.maxY), tangent2End: CGPoint(x: box.maxX, y: box.maxY), radius: r)
            path.addArc(tangent1End: CGPoint(x: box.maxX, y: box.maxY), tangent2End: CGPoint(x: box.maxX, y: box.minY), radius: r)
            path.addLine(to: CGPoint(x: box.maxX, y: box.minY))
        } else {
            path.move(to: CGPoint(x: box.minX, y: box.minY))
            path.addLine(to: CGPoint(x: box.minX, y: box.maxY))
            path.move(to: CGPoint(x: box.maxX, y: box.minY))
            path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
        }
        return path
    }
}

/// A page in the timeline: its site's picture, its title and address, and when.
struct LibraryPage: View {
    let title: String
    let url: URL
    var trailing: String?

    var body: some View {
        HStack(spacing: 11) {
            SiteArtwork(url: url, title: title)
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 24 * 0.235, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title.isEmpty ? (url.host?.strippingWWW ?? url.absoluteString) : title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(PageRow.shortAddress(url)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit().fixedSize() }
        }
        .help(url.absoluteString)
        .accessibilityElement(children: .combine)
    }
}

/// A page in a list that's one card from its first row to its last: bookmarks, and closed tabs.
struct CardPage: View {
    let title: String
    let url: URL
    var trailing: String?
    let first: Bool
    let last: Bool
    let selected: Bool
    /// Set in under what it belongs to.
    var indent: CGFloat = 0

    var body: some View {
        LibraryPage(title: title, url: url, trailing: trailing)
            .padding(.leading, indent)
            .frame(height: 44)
            .cardRow(first: first, last: last, selected: selected)
    }
}

extension View {
    /// A row of a card, which starts with the `first` and ends with the `last`.
    func cardRow(first: Bool, last: Bool, selected: Bool = false) -> some View {
        padding(.horizontal, 14)
            .background { if selected { PickedRow().padding(.horizontal, 6) } }
            .padding(.top, first ? 6 : 0).padding(.bottom, last ? 6 : 0)
            .background {
                if first && last {
                    let shape = RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous)
                    shape.fill(.primary.opacity(0.06)).overlay { shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.5) }
                } else {
                    CardSlice(top: first, bottom: last)
                }
            }
            .padding(LibraryLayout.row)
            .bareRow()
    }

    /// Edge to edge, with nothing of the list's own drawn.
    func bareRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.backgroundProminence, .standard)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    /// A list whose rows are cards of ours.
    func cardList() -> some View {
        listStyle(.plain).environment(\.defaultMinListRowHeight, 1).background { QuietSelection() }
    }
}

/// Your Favourites along the top of the Overview, as many as fit in a row.
struct FavouritesShelf<Items: View>: View {
    let marks: [Bookmark]
    let open: (Bookmark) -> Void
    @ViewBuilder let menu: (Bookmark) -> Items
    @State private var width: CGFloat = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous)
        let fits = max(1, Int((width - 16) / 92))
        Group {
            if marks.isEmpty {
                Text("Pages you add to Favourites appear here.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 0) {
                    ForEach(marks.prefix(fits)) { mark in
                        FavouriteTile(mark: mark) { open(mark) }
                            .frame(maxWidth: .infinity)
                            .draggable(mark.id.uuidString)
                            .contextMenu { menu(mark) }
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 112)
        .background(shape.fill(.primary.opacity(0.06)))
        .overlay { shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.5) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private struct FavouriteTile: View {
    let mark: Bookmark
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        let name = mark.title.isEmpty ? TileIcons.host(mark.url) : mark.title
        Button(action: open) {
            VStack(spacing: 8) {
                SiteArtwork(url: mark.url, title: mark.title)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 52 * 0.235, style: .continuous))
                    .shadow(color: .black.opacity(hovering ? 0.3 : 0.15), radius: hovering ? 6 : 3, y: hovering ? 3 : 1)
                    .offset(y: hovering && !Motion.contentStill ? -2 : 0)
                Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: 88)
            .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .onHover { hovering = $0 }
        .animation(Motion.contentSpring, value: hovering)
        .task(id: mark.url) { TileIcons.shared.load(mark.url) {} }
        .help(mark.url.absoluteString)
        .accessibilityLabel(name)
    }
}

/// The Overview's day: its name, and the days to choose from.
struct DayPicker: View {
    let days: [LibraryModel.Day]
    let shown: LibraryModel.Day
    let pick: (LibraryModel.Day) -> Void
    let showAll: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            DayHeading(title: shown.title, pages: shown.entries.count).fixedSize()
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    ForEach([4, 3, 2], id: \.self) { n in
                        HStack(spacing: 2) { ForEach(days.prefix(n)) { chip($0) } }
                    }
                    Color.clear.frame(width: 0, height: 0)
                }
                Menu {
                    ForEach(days.prefix(30)) { day in
                        Toggle(day.title, isOn: Binding(get: { day.id == shown.id }, set: { _ in pick(day) }))
                    }
                    Divider()
                    Button("Show All History", action: showAll)
                } label: {
                    Image(systemName: "calendar").foregroundStyle(.primary)
                }
                .menuStyle(.button)
                .buttonStyle(UfolioButtonStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Choose a day")
                .accessibilityLabel("Choose a day")
            }
        }
    }

    private func chip(_ day: LibraryModel.Day) -> some View {
        let on = day.id == shown.id
        return Button { pick(day) } label: {
            Text(day.short).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? .primary : .secondary)
                .fixedSize()
                .padding(.horizontal, 10).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: Design.Radius.control(26), style: .continuous).fill(.primary.opacity(on ? 0.13 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .help(day.title)
        .accessibilityLabel(day.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Turns off a list's own blue bar, for lists that draw their picked row themselves. Picking, the arrow keys and
/// right-clicks stay the list's.
struct QuietSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.quieten() }

    final class Finder: NSView {
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); quieten() }
        override func layout() { super.layout(); quieten() }
        func quieten() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let root = window?.contentView else { return }
                // The list this is behind, told by where it is: SwiftUI puts the window's lists side by side, and the
                // first one found was the sidebar's.
                let middle = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)
                var tables: [NSTableView] = []
                Self.gather(root, into: &tables)
                for table in tables where table.selectionHighlightStyle != .none {
                    guard let scroll = table.enclosingScrollView, scroll.convert(scroll.bounds, to: nil).contains(middle) else { continue }
                    table.selectionHighlightStyle = .none
                }
            }
        }
        private static func gather(_ view: NSView, into tables: inout [NSTableView]) {
            if let table = view as? NSTableView { tables.append(table); return }
            for child in view.subviews { gather(child, into: &tables) }
        }
    }
}
