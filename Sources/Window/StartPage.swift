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
        var lastVisit: Date?
    }

    @Published private(set) var favourites: [Site] = []
    @Published private(set) var frequent: [Site] = []
    @Published private(set) var report = PrivacyLog.Report()
    @Published private(set) var otherMacs: [UfolioSync.Device] = []
    /// Head Start's news for this window (an update, which is for every window, comes first).
    @Published var notice: StartNotice?
    /// Bumped as icons arrive, so tiles redraw.
    @Published private(set) var icons = 0

    var onOpen: (URL, _ newTab: Bool) -> Void = { _, _ in }
    /// Shown in a window: then history arriving (it loads in the background at launch) fills it in.
    var isShown = false
    private var historyWatch: AnyCancellable?

    /// The window's profile: its Favourites and history fill the page.
    let space: ProfileSpace

    init(space: ProfileSpace? = nil) {
        let space = space ?? .personal
        self.space = space
        historyWatch = space.history.$entries
            .dropFirst()
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { if self?.isShown == true { self?.reload() } } }
    }

    func reload() {
        let marks = space.bookmarks.favourites
        favourites = marks.prefix(24).map { Site(id: $0.id.uuidString, title: $0.title, url: $0.url, bookmark: $0) }
        // The sites you go to most, one tile each, leaving out ones already in Favourites.
        let shown = Set(favourites.map { TileIcons.host($0.url) })
        var seen = shown
        frequent = space.history.entries.values
            .sorted { $0.score > $1.score }
            .filter { ["http", "https"].contains($0.url.scheme ?? "") && seen.insert(TileIcons.host($0.url)).inserted }
            .prefix(6)
            .map { Site(id: $0.id, title: $0.title.isEmpty ? TileIcons.host($0.url) : $0.title, url: $0.url, lastVisit: $0.lastVisit) }
        report = PrivacyLog.shared.report()
        otherMacs = space.isPersonal ? UfolioSync.shared.devices.filter { !$0.isThisMac && !$0.tabs.isEmpty } : []   // Sync is Personal's
        for site in favourites + frequent {
            TileIcons.shared.load(site.url) { [weak self] in self?.icons += 1 }
        }
    }

    func bumpIcons() { icons += 1 }

    func remove(_ site: Site) {
        if let bookmark = site.bookmark { space.bookmarks.remove(bookmark) } else { space.history.remove(ids: [site.id]) }
        reload()
    }
}

struct StartPageView: View {
    @ObservedObject var model: StartPageModel
    @ObservedObject var closed: RecentlyClosed
    @ObservedObject private var board = NoticeBoard.shared
    /// The suggestions grid's width, so it shows whole rows only.
    @State private var suggestionWidth: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if let notice = shownNotice {
                    StartNoticeBar(notice: notice, onAction: { act(on: notice) }, onDismiss: { dismiss(notice) })
                        .id(notice.id)
                        .transition(still ? .opacity : .asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .scale(scale: 0.97, anchor: .top).combined(with: .opacity)))
                        .padding(.bottom, -6)
                }
                header.riseIn(0)
                if !closed.tabs.isEmpty {
                    RecentlyClosedSection(tabs: Array(closed.tabs.prefix(6)), model: model).riseIn(1)
                }
                StartSection(title: "Favourites") {
                    if model.favourites.isEmpty {
                        Text("Press ⌘D on a page to add it here.").foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 104), spacing: 14, alignment: .top)],
                                  alignment: .leading, spacing: 20) {
                            ForEach(model.favourites.prefix(16)) { site in SiteTile(site: site, model: model) }
                        }
                    }
                }
                .riseIn(2)
                if !model.frequent.isEmpty {
                    StartSection(title: "Suggestions") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 158, maximum: 190), spacing: 16)],
                                  alignment: .leading, spacing: 16) {
                            ForEach(model.frequent.prefix(wholeRows(of: model.frequent.count))) { site in
                                SuggestionCard(site: site, model: model)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { suggestionWidth = $0 }
                    }
                    .riseIn(3)
                }
                ForEach(model.otherMacs) { mac in
                    StartSection(title: mac.name) { OtherMacTabs(device: mac, model: model) }
                }
            }
            .frame(maxWidth: 940, alignment: .leading)
            .padding(.horizontal, 48)
            .padding(.top, 30)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
        // Frosted glass, the desktop showing softly through, as the rest of the window; on World
        // UFO Day, a night sky.
        .background {
            if ufoDay { UFODaySky(still: still).ignoresSafeArea() } else { Frost(material: .underWindowBackground).ignoresSafeArea() }
        }
        .modifier(NightSky(on: ufoDay))
        .animation(.smooth(duration: 0.26), value: closed.tabs.count)
        .animation(still ? .easeInOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.82), value: shownNotice?.id)
        .onAppear { board.showSampleIfAsked() }
    }

    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) }
    /// 2 July (or UFOLIO_UFO_DAY=1 when testing).
    private var ufoDay: Bool { UFODay.isToday() || ProcessInfo.processInfo.environment["UFOLIO_UFO_DAY"] == "1" }

    /// An update that's downloading or ready comes first, then Head Start's news.
    private var shownNotice: StartNotice? {
        if let update = board.update, !board.updateDismissed {
            let ready = update.progress >= 1
            return StartNotice(
                id: "update:\(update.version)", kind: .update(version: update.version, progress: update.progress),
                title: ready ? "Ufolio \(update.version) is ready to install" : "Downloading Ufolio \(update.version)…",
                detail: ready ? "Downloaded and checked. Restart to finish: your tabs come back just as they were."
                              : "\(Int(update.progress * 100))% · You can keep browsing while it downloads.",
                action: "Restart to Update")
        }
        return model.notice
    }

    private func act(on notice: StartNotice) {
        switch notice.kind {
        case .update: board.install()
        case .headStart(let url): model.notice = nil; model.onOpen(url, false)
        case .milestone: model.notice = nil
        }
    }

    private func dismiss(_ notice: StartNotice) {
        switch notice.kind {
        case .update: board.dismissUpdate()
        case .headStart, .milestone: model.notice = nil
        }
    }

    /// The logo, the wordmark, then the greeting with how many ads Ufolio has blocked so far.
    private var header: some View {
        VStack(spacing: 8) {
            HushLogoTile(size: 54).padding(.bottom, 4)
            AlienTitle(size: 50)
            HStack(spacing: 8) {
                Text(greeting)
                Text("·").foregroundStyle(.tertiary)
                BlockedSoFar()
            }
            .font(.system(size: 14, design: .rounded))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var greeting: String {
        if ufoDay { return "Happy World UFO Day" }
        return switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    /// How many cards fill whole rows (six in rows of five left one card alone).
    private func wholeRows(of count: Int) -> Int {
        guard suggestionWidth > 0 else { return count }
        let columns = max(1, Int((suggestionWidth + 16) / (158 + 16)))
        return count > columns ? count / columns * columns : count
    }
}

/// "12,345 ads blocked so far": on its own, so the count ticking up redraws only these words.
private struct BlockedSoFar: View {
    @ObservedObject private var stats = BlockStats.shared

    var body: some View {
        Text(stats.total == 1 ? "1 ad blocked so far" : "\(stats.total.formatted()) ads blocked so far")
            .contentTransition(.numericText())
            .animation(.smooth(duration: 0.3), value: stats.total)
    }
}

private struct StartSection<Content: View, Accessory: View>: View {
    let title: String
    let accessory: Accessory
    let content: Content

    init(title: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 21, weight: .semibold)).tracking(-0.45).accessibilityAddTraits(.isHeader)
                Spacer()
                accessory
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RecentlyClosedSection: View {
    let tabs: [RecentlyClosed.Tab]
    @ObservedObject var model: StartPageModel

    var body: some View {
        StartSection(title: "Recently Closed Tabs") {
            Button { model.space.recentlyClosed.clear() } label: {
                Label("Clear All", systemImage: "xmark.circle.fill").font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
        } content: {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(tabs) { tab in ClosedTabPill(tab: tab, model: model) }
            }
        }
    }
}

private struct ClosedTabPill: View {
    let tab: RecentlyClosed.Tab
    @ObservedObject var model: StartPageModel
    @State private var hovering = false

    var body: some View {
        let _ = model.icons
        Button {
            model.space.recentlyClosed.remove(tab)
            model.onOpen(tab.url, NSEvent.modifierFlags.contains(.command))
        } label: {
            HStack(spacing: 9) {
                Image(nsImage: Favicons.shared.icon(for: tab.url) ?? TileIcons.shared.icon(for: tab.url) ?? Favicons.placeholder)
                    .resizable().interpolation(.high).frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                    .foregroundStyle(.secondary)
                Text(tab.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hovering ? 0.14 : 0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.16), value: hovering)
        .help(tab.url.absoluteString)
        .task(id: tab.url) { TileIcons.shared.load(tab.url) { model.bumpIcons() } }
    }
}

/// A favourite: an app-icon-style tile with its name underneath (a letter tile when it has no icon).
private struct SiteTile: View {
    let site: StartPageModel.Site
    @ObservedObject var model: StartPageModel
    @State private var hovering = false

    var body: some View {
        let _ = model.icons   // redraws as icons arrive
        Button { model.onOpen(site.url, NSEvent.modifierFlags.contains(.command)) } label: {
            VStack(spacing: 9) {
                Group {
                    if let image = TileIcons.shared.icon(for: site.url) {
                        Image(nsImage: image).resizable().interpolation(.high).background(Color.white)
                    } else {
                        LetterTile(site: site)
                    }
                }
                .frame(width: 66, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.primary.opacity(0.09)))
                .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
                .scaleEffect(hovering ? 1.05 : 1)
                Text(site.title)
                    .font(.system(size: 12))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: 92, alignment: .top)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: hovering)
        .contextMenu {
            Button("Open in New Tab") { model.onOpen(site.url, true) }
            Divider()
            Button("Remove from Favourites") { model.remove(site) }
        }
        .help(site.url.absoluteString)
        .accessibilityLabel(site.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.onOpen(site.url, false) }   // a context menu took away VoiceOver's press
        .accessibilityAction(named: "Open in New Tab") { model.onOpen(site.url, true) }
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

/// A suggestion from your history: a card tinted with the site's own colour, its icon, name,
/// address and when you were last there.
private struct SuggestionCard: View {
    let site: StartPageModel.Site
    @ObservedObject var model: StartPageModel
    @State private var hovering = false

    /// The site's colour, kept rich but dark enough for white text: (hue, saturation, brightness).
    private var tone: (Double, Double, Double) {
        if let c = TileIcons.shared.icon(for: site.url).flatMap(Self.averageColour) {
            var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
            let saturation = sat < 0.12 ? sat * 0.5 : min(max(sat * 1.05, 0.38), 0.72)
            return (Double(h), Double(saturation), Double(min(max(b, 0.46), 0.6)))
        }
        let host = TileIcons.host(site.url)
        return (Double(host.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360, 0.5, 0.52)
    }

    var body: some View {
        let _ = model.icons
        Button { model.onOpen(site.url, NSEvent.modifierFlags.contains(.command)) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if let image = TileIcons.shared.icon(for: site.url) {
                        Image(nsImage: image).resizable().interpolation(.high).background(Color.white)
                    } else {
                        LetterTile(site: site)
                    }
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
                .frame(maxWidth: .infinity)
                .frame(height: 104)
                VStack(alignment: .leading, spacing: 3) {
                    Text(site.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Text(TileIcons.host(site.url)).font(.system(size: 11.5)).opacity(0.75).lineLimit(1)
                    Spacer(minLength: 10)
                    if let date = site.lastVisit { Text(Self.when(date)).font(.system(size: 11.5)).opacity(0.7) }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 13)
                .frame(height: 92, alignment: .top)
            }
            .foregroundStyle(.white)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hue: tone.0, saturation: tone.1 * 0.9, brightness: min(tone.2 + 0.1, 0.72)),
                                                  Color(hue: tone.0, saturation: tone.1, brightness: tone.2 - 0.08)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .overlay(alignment: .top) {
                // A soft sheen across the top, like light on glass.
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .center))
                    .allowsHitTesting(false)
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
            // Lifted on hover rather than enlarged (scaling made its text go soft).
            .shadow(color: .black.opacity(hovering ? 0.26 : 0.16), radius: hovering ? 10 : 4, y: hovering ? 6 : 2)
            .offset(y: hovering ? -2 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: hovering)
        .contextMenu {
            Button("Open in New Tab") { model.onOpen(site.url, true) }
            Button("Add to Favourites") { model.space.bookmarks.add(url: site.url, title: site.title); model.reload() }
            Divider()
            Button("Remove from Suggestions") { model.remove(site) }
        }
        .help(site.url.absoluteString)
        .accessibilityLabel("\(site.title), \(TileIcons.host(site.url))")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.onOpen(site.url, false) }
    }

    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// An icon's average colour, ignoring see-through pixels (kept per icon).
    @MainActor private static var colours: [ObjectIdentifier: NSColor] = [:]
    @MainActor static func averageColour(_ image: NSImage) -> NSColor? {
        if let known = colours[ObjectIdentifier(image)] { return known }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 8, height: 8))
        NSGraphicsContext.restoreGraphicsState()
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, n: CGFloat = 0
        for x in 0..<8 { for y in 0..<8 {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
            // Near-white pixels (an icon's background) say little about the brand's colour.
            if c.redComponent > 0.92 && c.greenComponent > 0.92 && c.blueComponent > 0.92 { continue }
            r += c.redComponent; g += c.greenComponent; b += c.blueComponent; n += 1
        } }
        let colour = n > 0 ? NSColor(deviceRed: r / n, green: g / n, blue: b / n, alpha: 1) : NSColor(white: 0.5, alpha: 1)
        colours[ObjectIdentifier(image)] = colour
        return colour
    }
}

// MARK: Arriving

private struct RiseIn: ViewModifier {
    let order: Int
    @State private var shown = false

    func body(content: Content) -> some View {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion)
        content
            .opacity(shown || still ? 1 : 0)
            .offset(y: shown || still ? 0 : 14)
            .onAppear {
                guard !still else { return }
                withAnimation(.smooth(duration: 0.5).delay(0.04 + Double(order) * 0.05)) { shown = true }
            }
    }
}

private extension View {
    func riseIn(_ order: Int) -> some View { modifier(RiseIn(order: order)) }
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

// MARK: World UFO Day

/// The start page in night colours on World UFO Day.
private struct NightSky: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.environment(\.colorScheme, .dark) } else { content }
    }
}

/// A deep-blue night with a fixed field of stars (drawn once), and the saucer drifting across it
/// the first time the start page shows that day.
private struct UFODaySky: View {
    let still: Bool
    @State private var flying = false
    @State private var flown = false
    private static let flightKey = "ufoDayFlight"

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.20), Color(red: 0.02, green: 0.02, blue: 0.07)],
                               startPoint: .top, endPoint: .bottom)
                Canvas { context, size in
                    var seed: UInt64 = 0x5EED_2026
                    func next() -> Double {
                        seed = seed &* 6364136223846793005 &+ 1442695040888963407
                        return Double(seed >> 11) / Double(1 << 53)
                    }
                    for _ in 0..<160 {
                        let point = CGPoint(x: next() * size.width, y: next() * size.height)
                        let r = 0.4 + next() * 0.9
                        context.fill(Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2)),
                                     with: .color(.white.opacity(0.25 + next() * 0.6)))
                    }
                }
                .drawingGroup()
                SaucerArt(beam: 0.6)
                    .frame(width: 58, height: 58)
                    .rotationEffect(.degrees(flown ? 4 : -6))
                    .offset(x: flown ? geo.size.width + 80 : -90, y: flown ? 80 : 130)
                    .opacity(flying ? 1 : 0)
            }
        }
        .accessibilityHidden(true)
        .onAppear(perform: fly)
    }

    /// Once a day, and not at all with Reduce Motion.
    private func fly() {
        let today = Date().formatted(.iso8601.year().month().day())
        let forced = ProcessInfo.processInfo.environment["UFOLIO_UFO_DAY"] == "1"
        guard !still, forced || UserDefaults.standard.string(forKey: Self.flightKey) != today else { return }
        UserDefaults.standard.set(today, forKey: Self.flightKey)
        flying = true
        withAnimation(.easeInOut(duration: 9)) { flown = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 9.1) { flying = false }
    }
}
