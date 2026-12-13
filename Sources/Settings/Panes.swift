import AppKit
import SwiftUI
import WebKit

// MARK: General

struct GeneralPane: View {
    @AppStorage(Prefs.opensWith) private var opensWith = "lastSession"
    @AppStorage(Prefs.newWindowPage) private var newWindowPage = "startPage"
    @AppStorage(Prefs.newTabPage) private var newTabPage = "startPage"
    @AppStorage(Prefs.lastTabPage) private var lastTabPage = "startPage"
    @AppStorage(Prefs.homepage) private var homepage = ""
    @State private var isDefault = DefaultBrowser.isDefault

    var body: some View {
        SettingsPage(pane: .general) {
            Section {
                LabeledContent(isDefault ? "Ufolio is your default web browser." : "Ufolio isn’t your default web browser.") {
                    if !isDefault {
                        Button("Set Default…") { DefaultBrowser.set { isDefault = DefaultBrowser.isDefault } }
                    }
                }
                LabeledContent("Bookmarks, search, Force Field and how Ufolio looks, a step at a time.") {
                    Button("Show Setup Guide…") { SetupGuide.show() }
                }
            }
            Section {
                Picker("Ufolio opens with", selection: $opensWith) {
                    Text("A new window").tag("newWindow")
                    Text("All windows from last session").tag("lastSession")
                }
                Picker("New windows open with", selection: $newWindowPage) {
                    Text("Start Page").tag("startPage")
                    Text("Homepage").tag("homepage")
                }
                Picker("New tabs open with", selection: $newTabPage) {
                    Text("Start Page").tag("startPage")
                    Text("Homepage").tag("homepage")
                }
                Picker("Closing the last tab shows", selection: $lastTabPage) {
                    Text("Start Page").tag("startPage")
                    Text("Homepage").tag("homepage")
                }
                TextField("Homepage", text: $homepage, prompt: Text("apple.com"))
                LabeledContent("") {
                    HStack {
                        Button("Set to Current Page") {
                            if let url = AppDelegate.shared?.frontWindow?.selectedWebView?.url { homepage = url.absoluteString }
                        }
                        Menu("Choose Bookmark") {
                            ForEach(BookmarkStore.shared.items) { mark in
                                Button(mark.title.isEmpty ? (mark.url.host ?? mark.url.absoluteString) : mark.title) {
                                    homepage = mark.url.absoluteString
                                }
                            }
                        }
                        .fixedSize()
                        .disabled(BookmarkStore.shared.items.isEmpty)
                    }
                }
            }
        }
        .onAppear { isDefault = DefaultBrowser.isDefault }
    }
}

enum DefaultBrowser {
    static var isDefault: Bool {
        guard let http = URL(string: "https://apple.com") else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: http)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    /// macOS asks you to confirm; `done` runs once it has answered.
    @MainActor static func set(done: @escaping @MainActor () -> Void) {
        let app = Bundle.main.bundleURL
        NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "http") { _ in
            NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "https") { _ in
                Task { @MainActor in done() }
            }
        }
    }
}

// MARK: Appearance

struct AppearancePane: View {
    @AppStorage(Prefs.appearance) private var appearance = "automatic"
    @AppStorage(Prefs.tabLayout) private var layout = TabLayout.top.rawValue
    @AppStorage(Prefs.compactMode) private var compact = false
    @AppStorage(Prefs.showFullAddress) private var fullAddress = false
    @AppStorage(Prefs.showWebsiteColor) private var websiteColor = false
    @AppStorage(Prefs.useMacAccent) private var useMacAccent = false
    @AppStorage(Prefs.autoPictureInPicture) private var pip = true
    @AppStorage(Prefs.autoPictureInPictureAway) private var pipAway = true
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @AppStorage(Prefs.defaultZoom) private var zoom = 1.0

    var body: some View {
        SettingsPage(pane: .appearance) {
            Section {
                Picker("Appearance", selection: $appearance) {
                    Text("Automatic").tag("automatic")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
            } footer: {
                Text(appearance == "automatic" ? "Ufolio follows your Mac. Websites with a light and a dark look follow too."
                     : "Websites with a light and a dark look follow Ufolio. Private windows are always dark.")
                    .foregroundStyle(.secondary)
            }
            Section("Tab layout") {
                HStack(spacing: 18) {
                    ForEach(LayoutChoice.allCases, id: \.self) { option in
                        LayoutCard(choice: option, selected: option == LayoutChoice(layout: layout, compact: compact)) {
                            layout = option.layout.rawValue
                            compact = option == .compact
                        }
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }
            Section("Toolbar and tabs") {
                SettingToggle(title: "Show full website address", isOn: $fullAddress)
                SettingToggle(title: "Show website colour in toolbar",
                              detail: "With tabs along the top, a site’s own colour fills the toolbar behind its glass.",
                              isOn: $websiteColor)
                SettingToggle(title: "Use your Mac’s accent colour",
                              detail: "Off: buttons, switches and selections are Ufolio’s alien green.",
                              isOn: $useMacAccent)
                SettingToggle(title: "Pop playing videos out into Picture in Picture when you switch tabs",
                              symbol: "pip.exit", color: .blue, isOn: $pip)
                SettingToggle(title: "…and when you switch to another app or minimise the window", isOn: $pipAway)
                    .disabled(!pip)
            }
            Section("Motion and zoom") {
                SettingToggle(title: "Reduce motion", detail: "Fewer animations, and Force Field’s saucer stays still.", isOn: $reduceMotion)
                Picker("Page zoom", selection: $zoom) {
                    ForEach([0.75, 0.85, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0], id: \.self) { Text("\(Int(($0 * 100).rounded()))%").tag($0) }
                }
            }
        }
    }
}

/// A small picture of each layout, as Safari's Tab layout choice.
/// Settings › Appearance › Tab layout: tabs along the top, the same with the chrome tucked away
/// (Compact Mode), or down the side.
private enum LayoutChoice: CaseIterable {
    case original, compact, vertical

    init(layout: String, compact: Bool) {
        self = TabLayout(rawValue: layout) == .side ? .vertical : compact ? .compact : .original
    }
    var layout: TabLayout { self == .vertical ? .side : .top }
    var label: String {
        switch self {
        case .original: "Original"
        case .compact: "Compact"
        case .vertical: "Vertical"
        }
    }
}

private struct LayoutCard: View {
    let choice: LayoutChoice
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.background)
                    HStack(spacing: 0) {
                        if choice == .vertical {
                            VStack(alignment: .leading, spacing: 4) {
                                dots
                                ForEach(0..<3, id: \.self) { _ in Capsule().fill(.quaternary).frame(width: 30, height: 5) }
                            }
                            .padding(7)
                            .frame(width: 48, alignment: .topLeading)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .background(.quaternary.opacity(0.6))
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            if choice == .compact {
                                // The page has the whole window; a hint of the chrome waits at the top edge.
                                Capsule().fill(.tint.opacity(0.5)).frame(width: 26, height: 3).frame(maxWidth: .infinity)
                            } else {
                                HStack(spacing: 4) {
                                    if choice == .original { dots }
                                    Capsule().fill(.quaternary).frame(height: 6)
                                }
                            }
                            if choice == .original {
                                HStack(spacing: 3) { ForEach(0..<3, id: \.self) { i in Capsule().fill(i == 0 ? AnyShapeStyle(.tint.opacity(0.5)) : AnyShapeStyle(.quaternary)).frame(height: 5) } }
                            }
                            RoundedRectangle(cornerRadius: choice == .vertical ? 4 : 0).fill(.quaternary.opacity(0.4))
                        }
                        .padding(7)
                    }
                }
                .frame(width: 128, height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: selected ? 3 : 1))
                Text(choice.label).font(.callout)
            }
        }
        .buttonStyle(.pop)
        .accessibilityLabel(choice.label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var dots: some View {
        HStack(spacing: 2.5) {
            Circle().fill(.red).frame(width: 5)
            Circle().fill(.yellow).frame(width: 5)
            Circle().fill(.green).frame(width: 5)
        }
    }
}

// MARK: Tabs

struct TabsPane: View {
    @AppStorage(Prefs.pagesInTabs) private var pagesInTabs = "automatic"
    @AppStorage(Prefs.commandClickTabs) private var commandClick = true
    @AppStorage(Prefs.newTabsActive) private var newActive = false
    @AppStorage(Prefs.commandNumberTabs) private var commandNumber = true
    @AppStorage(Prefs.autoCloseTabs) private var autoClose = "manually"

    var body: some View {
        SettingsPage(pane: .tabs) {
            OrbitsSection(space: AppDelegate.shared?.allWindows.last { !$0.isPrivate }?.space ?? .personal)
            Section {
                Picker("Open pages in tabs instead of windows", selection: $pagesInTabs) {
                    Text("Never").tag("never")
                    Text("Automatically").tag("automatic")
                    Text("Always").tag("always")
                }
                Picker("Automatically close tabs", selection: $autoClose) {
                    ForEach(TabAutoClose.choices, id: \.tag) { Text($0.title).tag($0.tag) }
                }
            } footer: {
                Text("Automatically: a page that asks for a small window of its own (a sign-in pop-up, say) gets one; everything else opens in a tab. Tabs closed automatically are kept in Recently Closed.")
                    .foregroundStyle(.secondary)
            }
            Section {
                SettingToggle(title: "⌘-click opens a link in a new tab", isOn: $commandClick)
                SettingToggle(title: "When a new tab or window opens, make it active", isOn: $newActive)
                SettingToggle(title: "Use ⌘-1 to ⌘-9 to switch tabs", isOn: $commandNumber)
            } header: {
                Text("Navigation")
            } footer: {
                Grid(alignment: .leading, verticalSpacing: 3) {
                    GridRow { Text("⌘-click").gridColumnAlignment(.trailing); Text("Opens a link in a new tab.") }
                    GridRow { Text("⌘-Shift-click"); Text("Opens a link in a new tab and makes it the active tab.") }
                    GridRow { Text("⌘-Option-click"); Text("Opens a link in a new window.") }
                    GridRow { Text("⌘-Option-Shift-click"); Text("Opens a link in a new window and makes it the active window.") }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Search

struct SearchPane: View {
    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue
    @AppStorage(Prefs.searchSuggestions) private var suggestions = true
    @AppStorage(Prefs.preloadPages) private var headStart = true
    @AppStorage(Prefs.privateSearchSame) private var privateSame = true
    @AppStorage(Prefs.privateSearchEngine) private var privateEngine = SearchEngine.google.rawValue
    @AppStorage(Prefs.quickWebsiteSearch) private var quickSearch = true
    @State private var managing = false

    var body: some View {
        SettingsPage(pane: .search) {
            Section {
                Picker("Search engine", selection: $engine) {
                    ForEach(SearchEngine.allCases) { Text($0.name).tag($0.rawValue) }
                }
                Toggle("Also use in Private Browsing", isOn: $privateSame)
                Picker("Private Browsing search engine", selection: privateSame ? $engine : $privateEngine) {
                    ForEach(SearchEngine.allCases) { Text($0.name).tag($0.rawValue) }
                }
                .disabled(privateSame)
            } footer: {
                Text("Private Browsing suggests searches from this Mac only: nothing you type there is sent to the search engine until you search.")
                    .foregroundStyle(.secondary)
            }
            Section("Address bar") {
                SettingToggle(title: "Include search engine suggestions",
                              detail: "What you type is sent to your search engine as you type, without cookies, so it can suggest searches.",
                              symbol: "magnifyingglass", color: .blue, isOn: $suggestions)
                SettingToggle(title: "Preload top hit in the background",
                              detail: "Part of Head Start: the search or page you’re about to open starts loading before you press Return.",
                              symbol: "bolt.fill", color: .orange, isOn: $headStart)
                SettingToggle(title: "Enable Quick Website Search",
                              detail: "Type a site’s name and what you’re looking for, like “wikipedia mac”, to search that site. Ufolio learns a site when you use its own search box.",
                              symbol: "text.magnifyingglass", color: .green, isOn: $quickSearch)
                LabeledContent("Websites") {
                    Button("Manage Websites…") { managing = true }
                }
                .disabled(!quickSearch)
            }
            .sheet(isPresented: $managing) { ManageQuickSearchSheet() }
        }
    }
}

/// Settings › Search › Manage Websites: the sites Quick Website Search knows.
private struct ManageQuickSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sites = QuickSearch.all()
    @State private var selection = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick Website Search").font(.headline)
            Text("Type a site’s name followed by what you’re looking for to search it from the address field.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(sites, selection: $selection) { site in
                HStack(spacing: 10) {
                    SiteIcon(host: site.host).frame(width: 16, height: 16)
                    Text(site.host.hasPrefix("www.") ? String(site.host.dropFirst(4)) : site.host)
                    Spacer()
                    Text("\(site.name) …").foregroundStyle(.secondary).font(.callout)
                }
                .tag(site.host)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 220)
            .overlay { if sites.isEmpty { Text("No Websites").foregroundStyle(.secondary) } }
            .onDeleteCommand { remove(selection) }
            HStack {
                Button("Remove") { remove(selection) }.disabled(selection.isEmpty)
                Button("Remove All") { QuickSearch.removeAll(); sites = []; selection = [] }.disabled(sites.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func remove(_ hosts: Set<String>) {
        for host in hosts { QuickSearch.remove(host) }
        sites = QuickSearch.all()
        selection = []
    }
}

/// A site's icon from the icon cache (a globe until one is known).
private struct SiteIcon: View {
    let host: String
    var body: some View {
        if let icon = Favicons.shared.icon(for: URL(string: "https://\(host)")) {
            Image(nsImage: icon).resizable().interpolation(.high)
        } else {
            Image(systemName: "globe").foregroundStyle(.secondary)
        }
    }
}

// MARK: Performance

struct PerformancePane: View {
    @AppStorage(Prefs.performanceMode) private var mode = PerformanceMode.cruise.rawValue
    @AppStorage(Prefs.pauseBackgroundMedia) private var pauseMedia = false
    @AppStorage(Prefs.tabSleepMinutes) private var tabSleep = 60.0
    @AppStorage(Prefs.freeMemoryAutomatically) private var freeMemory = true
    @AppStorage(Prefs.memorySaver) private var memorySaver = true
    @AppStorage(Prefs.memoryLimitGB) private var memoryLimit = 0.0
    @AppStorage(Prefs.preloadPages) private var headStart = true
    @AppStorage(Prefs.headStartNotices) private var headStartNotices = true
    @AppStorage(Prefs.clearCacheOnQuit) private var clearCache = true
    @State private var usage = MemoryUsage.now()
    private static func color(_ mode: PerformanceMode) -> Color {
        switch mode {
        case .warp: .orange
        case .cruise: .blue
        case .glide: .green
        }
    }
    private var gliding: Bool { PerformanceMode.effective(chosen: mode, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) == .glide }

    var body: some View {
        SettingsPage(pane: .performance) {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(PerformanceMode.allCases) { option in
                        ChoiceCard(title: option.title, detail: option.tagline, symbol: option.symbol, color: Self.color(option),
                                   points: option.expectations, selected: (PerformanceMode(rawValue: mode) ?? .cruise) == option) {
                            mode = option.rawValue
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
            } header: {
                Text("Performance mode")
            } footer: {
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    Text("Your Mac is in Low Power Mode, so Ufolio glides until it’s off.").foregroundStyle(.secondary)
                }
            }
            Section("Energy") {
                // Glide always pauses them: the switch shows that rather than your own choice.
                SettingToggle(title: "Pause sound and video in background tabs",
                              detail: gliding ? "Glide pauses them to save battery."
                                  : "When you switch tabs, the one you leave stops playing. Leave this off if you listen to music in another tab.",
                              symbol: "pause.circle.fill", color: .green, isOn: gliding ? .constant(true) : $pauseMedia)
                    .disabled(gliding)
            }
            Section {
                HStack(alignment: .firstTextBaseline) {
                    Text(usage.bytes.formatted(.byteCount(style: .memory))).font(.system(size: 30, weight: .semibold)).monospacedDigit()
                    Text("used by Ufolio and \(usage.liveTabs) open \(usage.liveTabs == 1 ? "tab" : "tabs")").foregroundStyle(.secondary)
                    Spacer()
                    Button("Sleep Background Tabs") {
                        AppDelegate.shared?.sleepBackgroundTabs()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { usage = MemoryUsage.now() }
                    }
                }
                .accessibilityElement(children: .combine)
                Picker("Sleep inactive tabs", selection: $tabSleep) {
                    Text("Never").tag(0.0)
                    Text("After 5 minutes").tag(5.0)
                    Text("After 15 minutes").tag(15.0)
                    Text("After 30 minutes").tag(30.0)
                    Text("After 1 hour").tag(60.0)
                    Text("After 2 hours").tag(120.0)
                }
                SettingToggle(title: "Memory Saver",
                              detail: "Ufolio keeps itself under a memory limit: past it, the background tabs you've used least go to sleep.",
                              symbol: "gauge.with.dots.needle.33percent", color: .purple, isOn: $memorySaver)
                if memorySaver {
                    Picker("Memory limit", selection: $memoryLimit) {
                        Text("Automatic (\(MemoryLimit.bytes(chosenGB: 0, installed: ProcessInfo.processInfo.physicalMemory).formatted(.byteCount(style: .memory))))").tag(0.0)
                        ForEach([1.0, 2, 4, 8, 16], id: \.self) { Text("\(Int($0)) GB").tag($0) }
                    }
                }
                SettingToggle(title: "Free up memory automatically",
                              detail: "Background tabs you leave alone a while give back the memory they can rebuild and stay as they were. When your Mac runs low on memory, they go to sleep straight away.",
                              symbol: "memorychip.fill", color: .blue, isOn: $freeMemory)
            } header: {
                Text("Memory")
            } footer: {
                Text("Sleeping tabs free their memory and wake with the page as you left it. Tabs playing sound never sleep."
                     + (gliding && tabSleep > 15 ? " In Glide, tabs sleep after 15 minutes at most." : ""))
                    .foregroundStyle(.secondary)
            }
            Section("Speed") {
                SettingToggle(title: "Head Start",
                              detail: "When you’ve as good as chosen a page (the suggestion you’ve arrowed to, or the search you’ve paused on), Ufolio loads it in the background so it’s ready when you press Return. The site sees the visit as it loads.",
                              symbol: "bolt.fill", color: .orange, isOn: $headStart)
                SettingToggle(title: "Head Start notices",
                              detail: "Every third time a site you visit often opens instantly, a notice in the corner says Head Start preloaded it. Mute it for a site from the notice.",
                              isOn: $headStartNotices)
                    .disabled(!headStart)
            }
            Section {
                SettingToggle(title: "Clear page cache when Ufolio quits",
                              detail: "Ufolio takes almost no disk space between sessions. Sites load a little slower the first time after you open Ufolio. Sign-ins and cookies are kept.",
                              symbol: "internaldrive.fill", color: .blue, isOn: $clearCache)
            } header: { Text("Disk") }
        }
        .task {
            while !Task.isCancelled {   // the figure stays current while the pane is open
                usage = MemoryUsage.now()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

/// Ufolio's memory: the app plus each page's web process, counted once each.
struct MemoryUsage {
    var bytes: Int64
    var liveTabs: Int

    @MainActor static func now() -> MemoryUsage {
        let views = AppDelegate.shared?.allWindows.flatMap { Array($0.container.webViews.values) } ?? []
        var pids = Set(views.compactMap { WebKitExtras.processID($0) }.filter { $0 > 0 })
        pids.insert(getpid())
        return MemoryUsage(bytes: pids.reduce(Int64(0)) { $0 + footprint($1) }, liveTabs: views.count)
    }

    /// A process's memory as Activity Monitor counts it (0 if it's gone).
    static func footprint(_ pid: pid_t) -> Int64 {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? Int64(info.ri_phys_footprint) : 0
    }
}

// MARK: Privacy & Security

struct PrivacyPane: View {
    @AppStorage(Prefs.blockThirdPartyCookies) private var crossSite = true
    @AppStorage(Prefs.httpsUpgrade) private var https = true
    @AppStorage(Prefs.cleanLinks) private var cleanLinks = true
    @AppStorage(Prefs.debounceLinks) private var redirects = true
    @AppStorage(Prefs.deAMP) private var amp = true
    @AppStorage(Prefs.lookalikeWarning) private var lookalike = true
    @AppStorage(Prefs.globalPrivacyControl) private var gpc = true
    @AppStorage(Prefs.sessionTrackingGuard) private var sessionGuard = true
    @AppStorage(Prefs.fraudWarning) private var fraud = true
    @AppStorage(Prefs.warnHTTP) private var warnHTTP = false
    @AppStorage(Prefs.javaScript) private var javaScript = true
    @State private var showData = false

    var body: some View {
        SettingsPage(pane: .privacy) {
            Section("Tracking protection") {
                LabeledContent {
                    Button("Force Field Settings…") { SettingsWindow.model.pane = .forceField }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ads, cookies, scripts and fingerprinting")
                        Text("Set for every site, or one site at a time, in Force Field.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                SettingToggle(title: "Prevent cross-site tracking", detail: "Sites can’t use cookies to follow you from one site to the next.",
                              symbol: "eye.slash.fill", color: .indigo, isOn: $crossSite)
                SettingToggle(title: "Upgrade connections to HTTPS", detail: "Loads the secure version of a site whenever it exists.",
                              symbol: "lock.fill", color: .green, isOn: $https)
                SettingToggle(title: "Clean tracking from links", detail: "Removes tags like utm_source and fbclid that follow you between sites.",
                              symbol: "link", color: .teal, isOn: $cleanLinks)
                SettingToggle(title: "Skip tracking redirects", detail: "Goes straight to the real page instead of through link trackers like l.facebook.com.",
                              symbol: "arrow.uturn.right", color: .teal, isOn: $redirects)
                SettingToggle(title: "Open original pages instead of AMP", detail: "Swaps Google’s AMP copies of articles for the publisher’s real page.",
                              symbol: "bolt.slash.fill", color: .orange, isOn: $amp)
                SettingToggle(title: "Stop tracking between sites in a tab", detail: "Clears the name a tab carries when it moves to another site, which trackers use to pass an ID along.",
                              symbol: "arrow.left.arrow.right", color: .indigo, isOn: $sessionGuard)
                SettingToggle(title: "Ask websites not to sell or share my data", detail: "Sends the Global Privacy Control signal, which some laws require sites to honour.",
                              symbol: "person.crop.circle.badge.xmark", color: .purple, isOn: $gpc)
            }
            Section("Security") {
                SettingToggle(title: "Warn about look-alike websites", detail: "Stops fake copies of sites you use, like paypa1.com, before they load.",
                              symbol: "exclamationmark.triangle.fill", color: .orange, isOn: $lookalike)
                SettingToggle(title: "Warn when visiting a fraudulent website", detail: "Uses the same Safe Browsing check as Safari.",
                              symbol: "shield.lefthalf.filled.trianglebadge.exclamationmark", color: .red, isOn: $fraud)
                SettingToggle(title: "Warn before connecting to a website over HTTP", detail: "Plain HTTP isn’t encrypted. Your own Mac and local network are never warned about.",
                              symbol: "lock.open.fill", color: .gray, isOn: $warnHTTP)
                SettingToggle(title: "Enable JavaScript", detail: "Most sites need it. Turn it off for one site at a time in Force Field.",
                              symbol: "curlybraces", color: .gray, isOn: $javaScript)
            }
            Section("Website data") {
                LabeledContent("Cookies and data saved by websites") {
                    Button("Manage Website Data…") { showData = true }
                }
            }
        }
        // The profile you're browsing in, as Websites and Orbits use: each keeps its own data.
        .sheet(isPresented: $showData) { WebsiteDataSheet(space: AppDelegate.shared?.allWindows.last { !$0.isPrivate }?.space ?? .personal) }
    }
}

/// Sites that have stored cookies, caches or other data, and a way to remove them.
private struct WebsiteDataSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var records: [WKWebsiteDataRecord] = []
    @State private var selection = Set<String>()
    @State private var filter = ""
    @State private var loading = true
    let space: ProfileSpace
    private var store: WKWebsiteDataStore { space.dataStore }
    private let types = WKWebsiteDataStore.allWebsiteDataTypes()

    private var shown: [WKWebsiteDataRecord] {
        filter.isEmpty ? records : records.filter { $0.displayName.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text((Profiles.all().count > 1 ? "In your \(space.profile.name) profile, these" : "These")
                 + " websites have stored data that can be used to track your browsing. Removing it may sign you out of them.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(shown, id: \.displayName, selection: $selection) { record in
                Text(record.displayName)
            }
            .overlay { if loading { ProgressView() } else if shown.isEmpty { Text("No website data").foregroundStyle(.secondary) } }
            .frame(minHeight: 280)
            HStack {
                Button("Remove") { remove(records.filter { selection.contains($0.displayName) }) }.disabled(selection.isEmpty)
                Button("Remove All") { remove(records) }.disabled(records.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .searchable(text: $filter)
        .padding(20)
        .frame(width: 480, height: 440)
        .task { await load() }
    }

    private func load() async {
        records = await store.dataRecords(ofTypes: types).sorted { $0.displayName < $1.displayName }
        loading = false
    }

    private func remove(_ chosen: [WKWebsiteDataRecord]) {
        Task {
            await store.removeData(ofTypes: types, for: chosen)
            selection = []
            await load()
        }
    }
}

// MARK: Advanced

struct AdvancedPane: View {
    @AppStorage(Prefs.minimumFontSize) private var minimumFont = 0.0
    @AppStorage(Prefs.smoothText) private var smoothText = true
    @AppStorage(Prefs.tabHighlightsLinks) private var tabLinks = false
    @AppStorage(Prefs.styleSheet) private var styleSheet = ""
    @AppStorage(Prefs.developerFeatures) private var developer = false

    var body: some View {
        SettingsPage(pane: .advanced) {
            Section {
                SettingToggle(title: "Smooth text on websites",
                              detail: "Draws web text with the finer smoothing Apple uses on its own sites. Pages open as fast as ever.",
                              isOn: $smoothText)
            } header: { Text("Text") }
            Section("Accessibility") {
                Toggle("Never use font sizes smaller than", isOn: Binding(get: { minimumFont > 0 }, set: { minimumFont = $0 ? 9 : 0 }))
                if minimumFont > 0 {
                    Picker("Smallest font size", selection: $minimumFont) {
                        ForEach([9.0, 10, 11, 12, 14, 18, 24], id: \.self) { Text("\(Int($0)) pt").tag($0) }
                    }
                }
                SettingToggle(title: "Press Tab to highlight each item on a web page", detail: "Option-Tab highlights each item.", isOn: $tabLinks)
            }
            Section {
                LabeledContent("Style sheet") {
                    HStack {
                        Text(styleSheet.isEmpty ? "None Selected" : (styleSheet as NSString).lastPathComponent).foregroundStyle(.secondary)
                        if !styleSheet.isEmpty { Button("Clear") { styleSheet = "" } }
                        Button("Choose…") { chooseStyleSheet() }
                    }
                }
                LabeledContent("Proxies") {
                    Button("Change Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                }
            } footer: {
                Text("A style sheet applies to pages opened after you choose it. Proxies are set for your whole Mac in System Settings › Network.")
                    .foregroundStyle(.secondary)
            }
            Section {
                SettingToggle(title: "Show features for web developers",
                              detail: "Inspect Element in a page’s right-click menu opens Web Inspector.",
                              symbol: "hammer.fill", color: .gray, isOn: $developer)
            }
        }
    }

    private func chooseStyleSheet() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "css")].compactMap { $0 }
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { styleSheet = url.path }
    }
}
