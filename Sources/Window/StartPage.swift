import AppKit
import Combine
import SwiftUI

/// What a new tab shows, as Safari's start page: Favourites (your bookmarks), Frequently Visited,
/// the Privacy Report and your other Macs' tabs. Drawn by the app, not a web page, so it's there
/// at once and costs next to nothing; one per window, filled again each time it's shown.
@MainActor
final class StartPageModel: ObservableObject {
    struct Site: Identifiable, Equatable {
        var id: String
        var title: String
        var url: URL
        var bookmark: Bookmark?
    }

    @Published private(set) var favourites: [Site] = []
    @Published private(set) var frequent: [Site] = []
    @Published private(set) var report = PrivacyLog.Report()
    @Published private(set) var otherMacs: [UfolioSync.Device] = []
    /// Bumped as icons arrive, so tiles redraw.
    @Published private(set) var icons = 0

    var onOpen: (URL, _ newTab: Bool) -> Void = { _, _ in }
    /// Shown in a window: then history arriving (it loads in the background at launch) fills it in.
    var isShown = false
    private var historyWatch: AnyCancellable?

    init() {
        historyWatch = HistoryStore.shared.$entries
            .dropFirst()
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { if self?.isShown == true { self?.reload() } } }
    }

    func reload() {
        let marks = BookmarkStore.shared.items.filter {
            $0.folder == nil || ["favourites", "favorites", "favourites bar", "favorites bar"].contains($0.folder!.lowercased())
        }
        favourites = marks.prefix(24).map { Site(id: $0.id.uuidString, title: $0.title, url: $0.url, bookmark: $0) }
        // The sites you go to most, one tile each, leaving out ones already in Favourites.
        let shown = Set(favourites.map { TileIcons.host($0.url) })
        var seen = shown
        frequent = HistoryStore.shared.entries.values
            .sorted { $0.score > $1.score }
            .filter { ["http", "https"].contains($0.url.scheme ?? "") && seen.insert(TileIcons.host($0.url)).inserted }
            .prefix(8)
            .map { Site(id: $0.id, title: $0.title.isEmpty ? TileIcons.host($0.url) : $0.title, url: $0.url) }
        report = PrivacyLog.shared.report()
        otherMacs = UfolioSync.shared.devices.filter { !$0.isThisMac && !$0.tabs.isEmpty }
        for site in favourites + frequent {
            TileIcons.shared.load(site.url) { [weak self] in self?.icons += 1 }
        }
    }

    func remove(_ site: Site) {
        if let bookmark = site.bookmark { BookmarkStore.shared.remove(bookmark) } else { HistoryStore.shared.remove(ids: [site.id]) }
        reload()
    }
}

struct StartPageView: View {
    @ObservedObject var model: StartPageModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                section("Favourites") {
                    if model.favourites.isEmpty {
                        Text("Bookmarks you add appear here.").foregroundStyle(.secondary)
                    } else {
                        TileGrid(sites: model.favourites, model: model)
                    }
                }
                if !model.frequent.isEmpty {
                    section("Frequently Visited") { TileGrid(sites: model.frequent, model: model) }
                }
                section("Privacy Report") { PrivacyCard(report: model.report) }
                ForEach(model.otherMacs) { mac in
                    section(mac.name) { OtherMacTabs(device: mac, model: model) }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

private struct TileGrid: View {
    let sites: [StartPageModel.Site]
    @ObservedObject var model: StartPageModel

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 92), spacing: 12, alignment: .top)],
                  alignment: .leading, spacing: 16) {
            ForEach(sites) { site in SiteTile(site: site, model: model) }
        }
    }
}

/// A site's icon on a rounded tile with its name underneath (a letter tile when it has no icon).
private struct SiteTile: View {
    let site: StartPageModel.Site
    @ObservedObject var model: StartPageModel
    @State private var hover = false

    var body: some View {
        let _ = model.icons   // redraws as icons arrive
        Button { model.onOpen(site.url, NSEvent.modifierFlags.contains(.command)) } label: { content }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .contextMenu {
                Button("Open in New Tab") { model.onOpen(site.url, true) }
                Divider()
                Button(site.bookmark == nil ? "Remove from Frequently Visited" : "Remove from Favourites") { model.remove(site) }
            }
            .help(site.url.absoluteString)
            .accessibilityLabel(site.title)
            .accessibilityAction(named: "Open in New Tab") { model.onOpen(site.url, true) }
    }

    private var content: some View {
        VStack(spacing: 7) {
            Group {
                if let image = TileIcons.shared.icon(for: site.url) {
                    Image(nsImage: image).resizable().interpolation(.high).background(Color.white)
                } else {
                    LetterTile(site: site)
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
            Text(site.title)
                .font(.system(size: 11.5))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: 80, alignment: .top)
        }
        .padding(.vertical, 6)
        .frame(width: 88)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(hover ? 0.6 : 0)))
        .contentShape(Rectangle())
    }
}

private struct LetterTile: View {
    let site: StartPageModel.Site
    private static let colours: [Color] = [.blue, .green, .orange, .pink, .purple, .teal, .indigo, .red, .mint, .cyan]

    var body: some View {
        let host = TileIcons.host(site.url)
        let name = site.title.first(where: \.isLetter) ?? host.first ?? "•"
        // A colour that stays the same for the site (not Swift's hash, which changes every launch).
        let colour = Self.colours[host.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % Self.colours.count]
        ZStack {
            Rectangle().fill(colour.gradient.opacity(0.85))
            Text(String(name).uppercased()).font(.system(size: 30, weight: .medium, design: .rounded)).foregroundStyle(.white)
        }
    }
}

private struct PrivacyCard: View {
    let report: PrivacyLog.Report
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 36))
                    .foregroundStyle(LinearGradient(colors: [.green, .mint], startPoint: .top, endPoint: .bottom))
                Text("Force Field stops trackers from profiling you, and blocks ads before they load.")
                    .font(.title3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Show More") { SettingsWindow.show(.forceField) }
                    .buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) {
                Text("Last 30 days").font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    stat("Trackers prevented from profiling you", report.trackers.formatted())
                    stat("Websites that contacted trackers", report.share.formatted(.percent.precision(.fractionLength(0))))
                }
                if let top = report.top {
                    stat("Most contacted tracker",
                         "\(top.tracker) was prevented from profiling you across \(top.sites) \(top.sites == 1 ? "website" : "websites")",
                         large: false)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func stat(_ title: String, _ value: String, large: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(large ? .system(size: 26, weight: .semibold, design: .rounded) : .title3.weight(.semibold))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: large ? 96 : nil, alignment: .topLeading)
        .background(scheme == .dark ? Color.black.opacity(0.75) : Color.white,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// The tabs open on another of your Macs (Sync).
private struct OtherMacTabs: View {
    let device: UfolioSync.Device
    @ObservedObject var model: StartPageModel

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(device.tabs.prefix(10).enumerated()), id: \.offset) { index, tab in
                if index > 0 { Divider().padding(.leading, 40) }
                Button { model.onOpen(tab.url, NSEvent.modifierFlags.contains(.command)) } label: {
                    HStack(spacing: 10) {
                        Image(nsImage: Favicons.shared.icon(for: tab.url) ?? Favicons.placeholder)
                            .resizable().frame(width: 16, height: 16).foregroundStyle(.secondary)
                        Text(tab.title.isEmpty ? TileIcons.host(tab.url) : tab.title).lineLimit(1)
                        Spacer()
                        Text(TileIcons.host(tab.url)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
