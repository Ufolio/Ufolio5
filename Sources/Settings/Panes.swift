import AppKit
import SwiftUI
import WebKit

// MARK: General

/// Set to Current Page and Choose Bookmark, beside the homepage. Looked at again whenever a window
/// comes to the front: the page, the profile and its bookmarks used to be as they were when the
/// pane was drawn, so Set to Current Page could stay greyed (or set an old page).
private struct HomepageShortcuts: View {
    let choose: (String) -> Void
    /// Never a private window's page.
    @State private var currentPage: URL?
    @State private var store: BookmarkStore = .shared

    var body: some View {
        HStack {
            Button("Set to Current Page") {
                if let url = currentPage { choose(url.absoluteString) }
            }
            .disabled(currentPage == nil)
            BookmarkChooser(store: store, choose: choose)
        }
        .onAppear(perform: look)
        // Not with Settings closed (its panes stay alive): every window you clicked redrew it unseen. Looked at
        // again as Settings opens instead.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification)) { _ in
            if SettingsWindow.model.isOpen { look() }
        }
        .onChange(of: SettingsWindow.model.isOpen) { _, open in if open { look() } }
    }

    private func look() {
        // A web page only: a blob: or data: page (a PDF a site made, say) became a homepage that opened nothing, and
        // one as long as a whole picture was kept in settings (and synced).
        let page = AppDelegate.shared?.frontNormalWindow?.selectedWebView?.url
        currentPage = page.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        // The bookmarks of the profile you're browsing in, not always Personal's.
        let front = MenuFiller.front?.space.bookmarks ?? .shared
        if front !== store { store = front }
    }
}

/// The bookmarks to choose a homepage from: Favourites, then a submenu for each folder. Follows
/// the store, so a bookmark added with Settings open is there (it was one flat list, fixed when drawn).
private struct BookmarkChooser: View {
    @ObservedObject var store: BookmarkStore
    let choose: (String) -> Void

    var body: some View {
        let favourites = store.items.filter { BookmarkStore.isFavouritesFolder($0.folder) }
        Menu("Choose Bookmark") {
            ForEach(favourites, content: item)
            ForEach(store.folders.filter { !BookmarkStore.isFavouritesFolder($0) }, id: \.self) { folder in
                let marks = store.items.filter { $0.folder == folder }
                if !marks.isEmpty { Menu(folder) { ForEach(marks, content: item) } }
            }
        }
        .fixedSize()
        .disabled(store.items.isEmpty)
    }

    private func item(_ mark: Bookmark) -> some View {
        Button(mark.title.isEmpty ? (mark.url.host ?? mark.url.absoluteString) : mark.title) { choose(mark.url.absoluteString) }
    }
}

struct GeneralPane: View {
    @AppStorage(Prefs.opensWith) private var opensWith = "lastSession"
    @AppStorage(Prefs.newWindowPage) private var newWindowPage = "startPage"
    @AppStorage(Prefs.newTabPage) private var newTabPage = "startPage"
    @AppStorage(Prefs.lastTabPage) private var lastTabPage = "startPage"
    @AppStorage(Prefs.homepage) private var homepage = ""
    /// What's typed, saved on Return or when you leave the field (not a half-typed address on every key).
    @State private var homepageDraft = ""
    @FocusState private var homepageFocused: Bool
    /// Asked when the pane appears, not each time Settings redraws it (every key typed in its search).
    @State private var isDefault = true

    var body: some View {
        SettingsPage(pane: .general) {
            Section {
                LabeledContent(isDefault ? "Ufolio is your default web browser." : "Ufolio isn’t your default web browser.") {
                    if !isDefault {
                        Button("Set Default…") { DefaultBrowser.set { isDefault = DefaultBrowser.isDefault } }
                    }
                }
                LabeledContent("Bookmarks, search engine, Force Field and tab layout, a step at a time.") {
                    Button("Show Setup Guide…") { SetupGuide.show() }
                }
            }
            // Each picker as the rest of Ufolio reads its setting: a value this version doesn't know (synced from a newer
            // one) left it blank.
            Section {
                Picker("Ufolio opens with", selection: Binding(get: { opensWith == "lastSession" ? "lastSession" : "newWindow" }, set: { opensWith = $0 })) {
                    Text("A new window").tag("newWindow")
                    Text("All windows from last session").tag("lastSession")
                }
                Picker("New windows open with", selection: Self.page($newWindowPage)) {
                    Text("Start Page").tag("startPage")
                    Text("Homepage").tag("homepage")
                }
                Picker("New tabs open with", selection: Self.page($newTabPage)) {
                    Text("Start Page").tag("startPage")
                    Text("Homepage").tag("homepage")
                }
                Picker("Closing the last tab shows", selection: Self.page($lastTabPage)) {
                    Text("Start Page").tag("startPage")
                    Text("Homepage").tag("homepage")
                }
                TextField("Homepage", text: $homepageDraft, prompt: Text("apple.com"))
                    .focused($homepageFocused)
                    .onSubmit { saveHomepage() }
                    .onChange(of: homepageFocused) { _, focused in if !focused { saveHomepage() } }
                    .onDisappear { saveHomepage() }   // typed, then Settings closed
                LabeledContent("") {
                    HomepageShortcuts(choose: setHomepage)
                }
            }
            HistorySettingsSection()   // Remove history items (SettingsExtras.swift)
            DownloadsSettingsSection()   // Save downloads to, Remove download items (SettingsExtras.swift)
        }
        .onAppear { isDefault = DefaultBrowser.isDefault; homepageDraft = homepage }
        // Changed in System Settings while this was open: it still said the old answer when you came back.
        // Not with Settings closed (its panes stay alive): Launch Services was asked each time you came back to Ufolio.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if SettingsWindow.model.isOpen { isDefault = DefaultBrowser.isDefault }
        }
        .onChange(of: SettingsWindow.model.isOpen) { _, open in
            if open { isDefault = DefaultBrowser.isDefault } else { saveHomepage() }   // typed, then Settings closed (the pane stays alive, so onDisappear never came)
        }
        .onChange(of: homepage) { _, saved in if !homepageFocused { homepageDraft = saved } }   // changed by Sync
    }

    /// Only "homepage" opens the homepage (BrowserWindowController.newPage): anything else is the Start Page.
    private static func page(_ setting: Binding<String>) -> Binding<String> {
        Binding(get: { setting.wrappedValue == "homepage" ? "homepage" : "startPage" }, set: { setting.wrappedValue = $0 })
    }

    private func setHomepage(_ address: String) {
        homepage = address
        homepageDraft = address
    }

    /// What's typed, without the spaces around it: a pasted " apple.com" was kept as it was, and new
    /// windows searched for it instead of opening the site.
    private func saveHomepage() {
        let typed = homepageDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if homepage != typed { homepage = typed }
        if homepageDraft != typed, !homepageFocused { homepageDraft = typed }
    }
}

/// The choice closest to `value`, for a picker whose stored setting (synced, or from an older version) isn't one
/// of its choices: it showed blank. Not a number gives the first choice, infinity the last.
func nearestChoice(_ value: Double, in choices: [Double]) -> Double {
    guard value.isFinite else { return value > 0 ? (choices.last ?? value) : (choices.first ?? value) }
    return choices.min { abs($0 - value) < abs($1 - value) } ?? value
}

enum DefaultBrowser {
    static var isDefault: Bool {
        guard let http = URL(string: "https://apple.com") else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: http)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    /// macOS asks you to confirm; `done` runs once it has answered.
    @MainActor static func set(done: @escaping @MainActor () -> Void) {
        let app = Bundle.main.bundleURL
        NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "http") { error in
            // Declined (or failed): not asked a second time straight away for https.
            if error != nil { Task { @MainActor in done() }; return }
            NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "https") { _ in
                Task { @MainActor in done() }
            }
        }
    }
}

// MARK: Appearance

struct AppearancePane: View {
    @AppStorage(Prefs.tabLayout) private var layout = TabLayout.top.rawValue
    @AppStorage(Prefs.compactMode) private var compact = false
    @AppStorage(Prefs.showFullAddress) private var fullAddress = false
    @AppStorage(Prefs.showWebsiteColor) private var websiteColor = true
    @AppStorage(Prefs.useMacAccent) private var useMacAccent = false
    @AppStorage(Prefs.autoPictureInPicture) private var pip = true
    @AppStorage(Prefs.autoPictureInPictureAway) private var pipAway = true
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @AppStorage(Prefs.defaultZoom) private var zoom = 1.0
    @AppStorage(Prefs.arrivalSound) private var arrivalSound = true
    private static let zooms = [0.75, 0.85, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0]

    var body: some View {
        SettingsPage(pane: .appearance) {
            AppearanceChoiceSection()   // System, Light or Dark (SettingsExtras.swift)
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
                SettingToggle(title: "Show website colour",
                              detail: "The window’s frosted glass takes on the colour of the site you’re on.",
                              isOn: $websiteColor)
                SettingToggle(title: "Use your Mac’s accent colour",
                              detail: "Off: buttons and selections are white and graphite.",
                              isOn: $useMacAccent)
                // No tile: the pane's other rows have none, so this one lined up with nothing.
                SettingToggle(title: "Pop playing videos out into Picture in Picture when you switch tabs", isOn: $pip)
                // Shown off while the switch above is: it read on, though nothing pops out with that off.
                SettingToggle(title: "Also when you switch apps or minimise the window", isOn: pip ? $pipAway : .constant(false))
                    .disabled(!pip)
            }
            Section("Motion and zoom") {
                SettingToggle(title: "Reduce motion", detail: "Keeps tabs, the sidebar, menus, cards and icons still.", isOn: $reduceMotion)
                // The nearest choice, as "When to shred" does: a zoom not listed (synced, or 0 for 100%) left the picker blank.
                Picker("Page zoom", selection: Binding(get: { nearestChoice(zoom > 0 ? zoom : 1, in: Self.zooms) }, set: { zoom = $0 })) {
                    ForEach(Self.zooms, id: \.self) { Text("\(Int(($0 * 100).rounded()))%").tag($0) }
                }
            }
            Section("Sound") {
                SettingToggle(title: "Play the arrival sound when Ufolio opens",
                              detail: "Warp Bloom: a soft rise that blooms into a shimmering chord.",
                              isOn: $arrivalSound)
                LabeledContent("Hear the arrival sound") {
                    Button("Play") { ArrivalSoundPlayer.play() }
                        .controlSize(.small)
                }
            }
        }
    }
}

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
                                Capsule().fill(.primary.opacity(0.45)).frame(width: 26, height: 3).frame(maxWidth: .infinity)
                            } else {
                                HStack(spacing: 4) {
                                    if choice == .original { dots }
                                    Capsule().fill(.quaternary).frame(height: 6)
                                }
                            }
                            if choice == .original {
                                HStack(spacing: 3) { ForEach(0..<3, id: \.self) { i in Capsule().fill(i == 0 ? AnyShapeStyle(.primary.opacity(0.45)) : AnyShapeStyle(.quaternary)).frame(height: 5) } }
                            }
                            RoundedRectangle(cornerRadius: choice == .vertical ? 4 : 0).fill(.quaternary.opacity(0.4))
                        }
                        .padding(7)
                    }
                }
                .frame(width: 128, height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .modifier(ChoiceRing(selected: selected))
                Text(choice.label).font(.callout)
            }
        }
        .buttonStyle(.press)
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
    @AppStorage(Prefs.newTabsActive) private var newActive = false
    @AppStorage(Prefs.autoCloseTabs) private var autoClose = "manually"
    @AppStorage(Prefs.newTabsNextToCurrent) private var nextToCurrent = true
    @AppStorage(Prefs.closeGoesToLastUsed) private var closeToLastUsed = false
    @AppStorage(Prefs.bookmarksInNewTabs) private var bookmarksInNewTabs = false
    @AppStorage(Prefs.confirmClosePinned) private var askPinned = false
    @AppStorage(Prefs.confirmClosePictureInPicture) private var askPiP = true
    /// As Settings › Websites: the Orbits shown follow the profile of the window in front.
    @State private var frontChanges = 0

    var body: some View {
        let _ = frontChanges
        SettingsPage(pane: .tabs) {
            OrbitsSection(space: AppDelegate.shared?.frontNormalWindow?.space ?? .personal)
            Section {
                // As the window reads them: anything but Never or Automatically opens in a tab, and anything but a listed
                // time closes tabs by hand. An unknown value (synced from a newer version) left these blank.
                Picker("Open pages in tabs instead of windows", selection: Binding(
                    get: { ["never", "automatic"].contains(pagesInTabs) ? pagesInTabs : "always" }, set: { pagesInTabs = $0 })) {
                    Text("Never").tag("never")
                    Text("Automatically").tag("automatic")
                    Text("Always").tag("always")
                }
                Picker("Close tabs", selection: Binding(get: { TabAutoClose.after(autoClose) == nil ? "manually" : autoClose },
                                                        set: { autoClose = $0 })) {
                    ForEach(TabAutoClose.choices, id: \.tag) { Text($0.title).tag($0.tag) }
                }
            } footer: {
                Text("Automatically: a page that asks for a small window of its own (a sign-in pop-up, say) gets one; everything else opens in a tab. Tabs closed automatically are kept in Recently Closed.")
                    .foregroundStyle(.secondary)
            }
            Section("Opening and closing") {
                SettingToggle(title: "When a new tab or window opens, make it active", isOn: $newActive)
                SettingToggle(title: "Open new tabs next to the current tab", detail: "Off: they open at the end.", isOn: $nextToCurrent)
                SettingToggle(title: "When closing a tab, go back to the last tab you used", detail: "Off: the tab beside it is shown.", isOn: $closeToLastUsed)
                SettingToggle(title: "Open bookmarks in new tabs", detail: "Favourites too.", isOn: $bookmarksInNewTabs)
                SettingToggle(title: "Ask before closing a pinned tab", isOn: $askPinned)
                SettingToggle(title: "Ask before closing a tab playing Picture in Picture", detail: "Or a window with one.", isOn: $askPiP)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification)) { _ in
            // Not with Settings closed (its panes stay alive): every window you clicked rebuilt it unseen.
            if SettingsWindow.model.isOpen { frontChanges += 1 }
        }
    }
}

// MARK: Shortcuts

/// Every key and click shortcut in one place, at the foot of the sidebar: they were spread through Tabs and Orbits.
struct ShortcutsPane: View {
    @AppStorage(Prefs.commandClickTabs) private var commandClick = true
    @AppStorage(Prefs.optionClickGlances) private var optionGlance = true
    @AppStorage(Prefs.newTabsActive) private var newActive = false
    @AppStorage(Prefs.commandNumberTabs) private var commandNumber = true
    @AppStorage(Prefs.commandOptionNumberFavourites) private var optionNumber = true
    @AppStorage(Prefs.commandZReopensTab) private var commandZ = true

    var body: some View {
        SettingsPage(pane: .shortcuts) {
            Section {
                SettingToggle(title: "Option-click opens a link in Glance",
                              detail: "Its page floats over the one you’re on. Esc puts it away, or open it as a tab.", isOn: $optionGlance)
                SettingToggle(title: "⌘-click opens a link in a new tab", isOn: $commandClick)
            } header: {
                Text("Links")
            } footer: {
                // Shift swaps whether the new tab comes to the front, so the table follows Tabs' "make it active".
                if commandClick {
                    Grid(alignment: .leading, verticalSpacing: 3) {
                        GridRow { Text("⌘-click").gridColumnAlignment(.trailing); Text(newActive ? TabsPane.tabFront : TabsPane.tabBehind) }
                        GridRow { Text("⌘-Shift-click"); Text(newActive ? TabsPane.tabBehind : TabsPane.tabFront) }
                        GridRow { Text("⌘-Option-click"); Text(newActive ? TabsPane.windowFront : TabsPane.windowBehind) }
                        GridRow { Text("⌘-Option-Shift-click"); Text(newActive ? TabsPane.windowBehind : TabsPane.windowFront) }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
            Section("Tabs and favourites") {
                SettingToggle(title: "Use ⌘-1 to ⌘-9 to switch tabs", isOn: $commandNumber)
                SettingToggle(title: "Use ⌥⌘-1 to ⌥⌘-9 to open favourites", detail: "In the order of the Favourites bar.", isOn: $optionNumber)
                SettingToggle(title: "⌘Z reopens the last closed tab", detail: "When there’s nothing to undo. Typing still undoes as usual.", isOn: $commandZ)
            }
            Section("Orbits") {
                LabeledContent("Switch to an Orbit") { Text("⌃1 to ⌃9").foregroundStyle(.secondary) }
                LabeledContent("Next or previous Orbit") { Text("⌃⌘→ and ⌃⌘←").foregroundStyle(.secondary) }
            }
        }
    }
}

extension TabsPane {
    static let tabBehind = "Opens a link in a new tab."
    static let tabFront = "Opens a link in a new tab and makes it the active tab."
    static let windowBehind = "Opens a link in a new window."
    static let windowFront = "Opens a link in a new window and makes it the active window."
}

// MARK: Search

struct SearchPane: View {
    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue
    @AppStorage(Prefs.searchSuggestions) private var suggestions = true
    @AppStorage(Prefs.preloadPages) private var headStart = true
    @AppStorage(Prefs.privateSearchSame) private var privateSame = true
    @AppStorage(Prefs.privateSearchEngine) private var privateEngine = SearchEngine.google.rawValue
    @AppStorage(Prefs.performanceMode) private var performanceMode = PerformanceMode.cruise.rawValue
    /// Low Power Mode as it is now, followed while the pane shows (see PerformancePane).
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var gliding: Bool { PerformanceMode.effective(chosen: performanceMode, lowPower: lowPower) == .glide }

    /// Turning it off when Private Browsing's engine was never chosen: the picker showed Google
    /// while searches went to your main engine, so it starts as that engine.
    private var privateSameBinding: Binding<Bool> {
        Binding(get: { privateSame }, set: { same in
            if !same, UserDefaults.standard.object(forKey: Prefs.privateSearchEngine) == nil { privateEngine = engine }
            privateSame = same
        })
    }

    var body: some View {
        SettingsPage(pane: .search) {
            Section {
                // As SearchEngine.current reads it: an engine this version doesn't know (synced from a newer one) left the
                // picker blank while searches went to Google.
                Picker("Search engine", selection: Binding(get: { SearchEngine(rawValue: engine)?.rawValue ?? SearchEngine.google.rawValue },
                                                           set: { engine = $0 })) {
                    ForEach(SearchEngine.allCases) { Text($0.name).tag($0.rawValue) }
                }
                Toggle("Also use in Private Browsing", isOn: privateSameBinding)
                    .switchTint()
                    .controlSize(.small)
                Picker("Private Browsing search engine", selection: Binding(
                    get: { SearchEngine(rawValue: privateSame ? engine : privateEngine)?.rawValue ?? (SearchEngine(rawValue: engine) ?? .google).rawValue },
                    set: { if privateSame { engine = $0 } else { privateEngine = $0 } })) {
                    ForEach(SearchEngine.allCases) { Text($0.name).tag($0.rawValue) }
                }
                .disabled(privateSame)
            }
            Section {
                SettingToggle(title: "Include search engine suggestions",
                              detail: "What you type is sent to your search engine as you type, without cookies, so it can suggest searches.",
                              symbol: "magnifyingglass", color: .blue, isOn: $suggestions)
                SuggestionSourceRows()   // History, Bookmarks, Open tabs (SettingsExtras.swift)
                // Glide turns Head Start off: the switch shows that, as Performance's does.
                SettingToggle(title: "Head Start",
                              detail: gliding ? "Glide turns Head Start off to save battery."
                                  : "Pages you’re about to open start loading before you press Return. More in Performance.",
                              symbol: "bolt.fill", color: .orange, isOn: gliding ? .constant(false) : $headStart)
                    .disabled(gliding)
            } header: {
                Text("Address bar")
            } footer: {
                Text("Private Browsing suggests searches from this Mac only: nothing you type there is sent to the search engine until you search.")
                    .foregroundStyle(.secondary)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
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
    @AppStorage(Prefs.autoOptimiser) private var autoOptimiser = true
    /// Low Power Mode, followed while the pane shows: switched on or off with Settings open, the pane kept
    /// saying what it said before (Glide's notes and greyed switches, or none).
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private static func color(_ mode: PerformanceMode) -> Color {
        switch mode {
        case .warp: .orange
        case .cruise: .blue
        case .glide: .green
        }
    }
    /// The mode in force, as the rest of Ufolio reads it (Glide in Low Power Mode).
    private var effectiveMode: PerformanceMode { PerformanceMode.effective(chosen: mode, lowPower: lowPower) }
    private var gliding: Bool { effectiveMode == .glide }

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
                PaneHeading("Performance mode")
            } footer: {
                if lowPower {
                    Text("Your Mac is in Low Power Mode, so Ufolio glides until it’s off.").foregroundStyle(.secondary)
                }
            }
            Section {
                SettingToggle(title: "Auto Optimiser",
                              detail: "Ufolio keeps itself running smoothly as you browse: background pages that keep your Mac busy are rested, tabs sleep when your Mac runs hot, and saved page copies and spare memory are cleared while you’re away.",
                              symbol: "wand.and.sparkles", color: .green, isOn: $autoOptimiser)
                    .onChange(of: autoOptimiser) { _, on in if on { AutoOptimiser.shared.switchedOn() } }
                OptimiserHealth(on: autoOptimiser)
            } header: {
                Text("Auto Optimiser")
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
                MemoryFigure()
                // The nearest choice: a time not listed (synced from elsewhere) left the picker blank. 0 or less is Never.
                Picker("Sleep inactive tabs", selection: Binding(get: { tabSleep > 0 ? nearestChoice(tabSleep, in: [5, 15, 30, 60, 120]) : 0 },
                                                                 set: { tabSleep = $0 })) {
                    Text("Never").tag(0.0)
                    Text("After 5 minutes").tag(5.0)
                    Text("After 15 minutes").tag(15.0)
                    Text("After 30 minutes").tag(30.0)
                    Text("After 1 hour").tag(60.0)
                    Text("After 2 hours").tag(120.0)
                }
                SettingToggle(title: "Memory Saver",
                              detail: "Ufolio keeps itself under a memory limit: past it, the background tabs you’ve used least go to sleep.",
                              symbol: "gauge.with.dots.needle.33percent", color: .purple, isOn: $memorySaver)
                if memorySaver {
                    // Only less than this Mac has: a bigger limit is really all of it, and Memory Saver never acted.
                    let limits = [1.0, 2, 4, 8, 16].filter { UInt64($0) * 1_073_741_824 < ProcessInfo.processInfo.physicalMemory || $0 == memoryLimit }
                    // The nearest choice, as MemoryLimit reads it (0 or less is Automatic): a limit not listed (3 GB, synced
                    // from a bigger Mac) left the picker blank.
                    Picker("Memory limit", selection: Binding(get: { memoryLimit > 0 && memoryLimit.isFinite && !limits.isEmpty ? nearestChoice(memoryLimit, in: limits) : 0 },
                                                              set: { memoryLimit = $0 })) {
                        Text("Automatic (\(MemoryLimit.bytes(chosenGB: 0, installed: ProcessInfo.processInfo.physicalMemory, share: effectiveMode.memoryShare).formatted(.byteCount(style: .memory))))").tag(0.0)
                        ForEach(limits, id: \.self) { Text("\(Int($0)) GB").tag($0) }
                    }
                }
                SettingToggle(title: "Free up memory automatically",
                              detail: "Background tabs left alone give back memory they can rebuild. When your Mac runs low, they sleep straight away.",
                              symbol: "memorychip.fill", color: .blue, isOn: $freeMemory)
            } header: {
                Text("Memory")
            } footer: {
                Text("Sleeping tabs free their memory and wake with the page as you left it. Tabs playing sound never sleep."
                     + (gliding && tabSleep > 15 ? " In Glide, tabs sleep after 15 minutes at most." : ""))
                    .foregroundStyle(.secondary)
            }
            Section("Speed") {
                // Glide turns Head Start off: the switches show that rather than your own choice.
                SettingToggle(title: "Head Start",
                              detail: gliding ? "Glide turns Head Start off to save battery."
                                  : "Ufolio starts loading the suggestion you’ve arrowed to, or the search you’ve paused on, so it’s ready when you press Return. On sites that allow it, resting on a link to another of their pages fetches that page early too. The site sees the visit.",
                              symbol: "bolt.fill", color: .orange, isOn: gliding ? .constant(false) : $headStart)
                    .disabled(gliding)
                SettingToggle(title: "Head Start notices",
                              detail: "When you visit a site Head Start has learned you use often, or open a page it loaded ahead, a notice in the corner says so. Mute a site from the notice.",
                              isOn: (gliding || !headStart) ? .constant(false) : $headStartNotices)   // off while Head Start is
                    .disabled(!headStart || gliding)
            }
            Section {
                SettingToggle(title: "Clear page cache when it’s over 1 GB",
                              detail: "Sites open faster with their saved copies kept. When those pass 1 GB, they’re cleared as Ufolio quits. Web apps’ offline copies, sign-ins, cookies, passwords and AutoFill are never touched.",
                              symbol: "internaldrive.fill", color: .blue, isOn: $clearCache)
            } header: { Text("Disk") }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}

/// Auto Optimiser's report: how Ufolio's doing (memory against its limit, saved page copies, heat, busy background
/// pages), what the optimiser did lately, and Optimise Now.
private struct OptimiserHealth: View {
    let on: Bool
    @ObservedObject private var optimiser = AutoOptimiser.shared

    var body: some View {
        let h = optimiser.health
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                gauge("Memory", h.memory > 0 ? h.memory.formatted(.byteCount(style: .memory)) : "—",
                      fill: h.memoryLimit > 0 ? Double(h.memory) / Double(h.memoryLimit) : 0, symbol: "memorychip")
                gauge("Page copies", h.cache.map { $0.formatted(.byteCount(style: .file)) } ?? "—",
                      fill: h.cache.map { Double($0) / Double(PageCache.limit) } ?? 0, symbol: "internaldrive")
                gauge("Heat", heat(h.thermal).text, fill: heat(h.thermal).fill, symbol: "thermometer.medium")
                gauge("Busy tabs", "\(h.busyTabs)", fill: min(1, Double(h.busyTabs) / 3), symbol: "cpu")
            }
            HStack(alignment: .firstTextBaseline) {
                Group {
                    if optimiser.checking { Text("Checking…") }
                    else if let last = optimiser.lastCheck {
                        // "Checked just now", then "1 min ago"…, kept current while it shows.
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            let ago = context.date.timeIntervalSince(last) < 60 ? "just now"
                                : last.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
                            Text("Checked \(ago)") + summary
                        }
                    } else { Text(on ? "First check in a moment" : "Off: nothing is checked") }
                }
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Optimise Now") { optimiser.optimiseNow() }
                    .disabled(optimiser.checking)
            }
            if !optimiser.actions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(optimiser.actions) { action in
                        Label {
                            Text(action.text) + Text("  ") + Text(action.date, style: .time).foregroundStyle(.tertiary)
                        } icon: {
                            Image(systemName: action.symbol).foregroundStyle(.green)
                        }
                        .font(.callout)
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.vertical, 4)
        .opacity(on ? 1 : 0.6)
    }

    private var summary: Text {
        var parts: [String] = []
        if optimiser.tabsRested > 0 { parts.append("\(optimiser.tabsRested) \(optimiser.tabsRested == 1 ? "tab" : "tabs") rested") }
        if optimiser.bytesFreed > 0 { parts.append("\(optimiser.bytesFreed.formatted(.byteCount(style: .memory))) freed") }
        return Text(parts.isEmpty ? "" : " · " + parts.joined(separator: " · ") + " since Ufolio opened")
    }

    private func heat(_ state: ProcessInfo.ThermalState) -> (text: String, fill: Double) {
        switch state {
        case .nominal: ("Cool", 0.15)
        case .fair: ("Warm", 0.45)
        case .serious: ("Hot", 0.8)
        case .critical: ("Very hot", 1)
        @unknown default: ("—", 0)
        }
    }

    /// One reading: its symbol and name, the figure, and a bar that turns amber then red as it fills.
    private func gauge(_ title: String, _ value: String, fill: Double, symbol: String) -> some View {
        let f = max(0, min(1, fill.isFinite ? fill : 0))
        let tint: Color = f > 0.9 ? .red : f > 0.7 ? .orange : .green
        return VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
            Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(tint.gradient).frame(width: max(4, g.size.width * f))
                }
            }
            .frame(height: 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Design.Radius.settings, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// The memory figure and Sleep Background Tabs. A view of its own, so measuring every 3 seconds
/// redraws only this row: kept on the pane, the whole Performance pane was rebuilt each time, a
/// hitch in Settings' scrolling.
private struct MemoryFigure: View {
    @State private var usage = MemoryUsage(bytes: 0, liveTabs: 0)

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            // The figure and its words read as one; the button stays its own.
            HStack(alignment: .firstTextBaseline) {
                Text(usage.bytes.formatted(.byteCount(style: .memory))).font(.system(size: 30, weight: .semibold)).monospacedDigit()
                // Sleeping tabs aren't counted: it said "open tabs", far fewer than you had open.
                Text("used by Ufolio and \(usage.liveTabs) awake \(usage.liveTabs == 1 ? "tab" : "tabs")").foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button("Sleep Background Tabs") {
                AppDelegate.shared?.sleepBackgroundTabs()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { measure() }
            }
        }
        // Stays current while the pane is showing, and stops when Settings closes.
        .task(id: SettingsWindow.model.isOpen) {
            while SettingsWindow.model.isOpen, !Task.isCancelled {
                // Not while Settings is minimised or covered: it went on measuring every tab's process unseen.
                if SettingsWindow.isOnScreen { measure() }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// Only a changed figure redraws.
    private func measure() {
        let now = MemoryUsage.now()
        if now != usage { usage = now }
    }
}

/// Ufolio's memory: the app plus each page's web process, counted once each.
struct MemoryUsage: Equatable {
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
    @AppStorage(Prefs.cookiePolicy) private var cookiePolicy: String?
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
    /// The profile whose data the sheet lists, fixed as it opens: worked out again whenever the pane redrew (a setting
    /// changed by Sync, say), another window's profile could come in under the sheet, and Remove went to that
    /// profile's data with the first one's list.
    @State private var dataSpace: ProfileSpace?

    /// Force Field's Cookies default, read as ShieldSettings does (the older switch until it's chosen).
    private var cookies: CookiePolicy {
        cookiePolicy.flatMap(CookiePolicy.init(rawValue:)) ?? (crossSite ? .blockThirdParty : .allowAll)
    }
    /// The switch is that Cookies default: once one was chosen, the old pref alone changed nothing.
    private var preventCrossSite: Binding<Bool> {
        Binding(get: { cookies != .allowAll }, set: { on in
            cookiePolicy = (on ? CookiePolicy.blockThirdParty : .allowAll).rawValue
            crossSite = on   // kept in step for the content blocker's rebuild check
        })
    }

    var body: some View {
        SettingsPage(pane: .privacy) {
            Section {
                LabeledContent {
                    Button("Force Field Settings…") { SettingsWindow.show(.forceField) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ads, cookies, scripts and fingerprinting")
                        Text("Set for every site, or one site at a time, in Force Field.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                SettingToggle(title: "Prevent cross-site tracking", detail: "Sites can’t use cookies to follow you from one site to the next.",
                              symbol: "eye.slash.fill", color: .indigo, isOn: preventCrossSite)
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
            } header: { PaneHeading("Tracking protection") }
            Section("Security") {
                SettingToggle(title: "Warn about look-alike websites", detail: "Stops fake copies of sites you use, like paypa1.com, before they load.",
                              symbol: "exclamationmark.triangle.fill", color: .orange, isOn: $lookalike)
                SettingToggle(title: "Warn when visiting a fraudulent website", detail: "Uses the same Safe Browsing check as Safari.",
                              symbol: "shield.lefthalf.filled.trianglebadge.exclamationmark", color: .red, isOn: $fraud)
                SettingToggle(title: "Warn before connecting to a website over HTTP",
                              detail: "When a website has no secure version, Ufolio asks before opening it over HTTP.",
                              symbol: "lock.open.fill", color: .gray, isOn: $warnHTTP)
                SettingToggle(title: "Enable JavaScript", detail: "Most sites need it. Turn it off for one site at a time in Force Field.",
                              symbol: "curlybraces", color: .gray, isOn: $javaScript)
            }
            Section("Website data") {
                LabeledContent("Cookies and data saved by websites") {
                    Button("Manage Website Data…") {
                        dataSpace = AppDelegate.shared?.frontNormalWindow?.space ?? .personal
                        showData = true
                    }
                }
            }
            ResetUfolioSection()   // Reset Ufolio… (SettingsExtras.swift)
        }
        // The profile you're browsing in, as Websites and Orbits use: each keeps its own data.
        // Put away, it lets go of the profile: Settings outlives its window, and a deleted profile's stores stayed with it.
        .sheet(isPresented: $showData, onDismiss: { dataSpace = nil }) { WebsiteDataSheet(space: dataSpace ?? .personal) }
    }
}

/// Sites that have stored cookies, caches or other data, and a way to remove them.
private struct WebsiteDataSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var records: [WKWebsiteDataRecord] = []
    @State private var selection = Set<String>()
    @State private var filter = ""
    @State private var loading = true
    /// Remove All asks first, as Safari does: one click signed you out of every site, with no way back.
    @State private var confirmingAll = false
    let space: ProfileSpace
    private var store: WKWebsiteDataStore { space.dataStore }
    private let types = WKWebsiteDataStore.allWebsiteDataTypes()

    private var shown: [WKWebsiteDataRecord] {
        filter.isEmpty ? records : records.filter { $0.displayName.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Website Data").font(.headline)
            Text((profileNote(space) != nil ? "In your \(space.profile.name) profile, these" : "These")
                 + " websites have stored data that can be used to track your browsing. Removing it may sign you out of them.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // A field of its own: .searchable in a sheet has no toolbar to sit in, so there was no way to search.
            SidebarSearchField(text: $filter)
            List(shown, id: \.displayName, selection: $selection) { record in
                Text(record.displayName)
            }
            // Delete removes what's selected, as in Safari's list (only the Remove button did).
            .onDeleteCommand {
                let chosen = shown.filter { selection.contains($0.displayName) }
                if !chosen.isEmpty { remove(chosen) }
            }
            .overlay { if loading { ProgressView().accessibilityLabel("Loading website data") } }
            .overlay(alignment: .topLeading) { if !loading && shown.isEmpty { EmptyNote(filter.isEmpty ? "No website data." : "No websites match “\(filter)”.").padding(10) } }
            .frame(minHeight: 280)
            HStack {
                // What's listed: a row selected and then filtered out of sight isn't removed, and while searching,
                // Remove All is "all of these" (it removed every site's data, the hidden ones too).
                Button("Remove") { remove(shown.filter { selection.contains($0.displayName) }) }
                    .disabled(!shown.contains { selection.contains($0.displayName) })
                Button(filter.isEmpty ? "Remove All…" : "Remove All Shown…") { confirmingAll = true }.disabled(shown.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(UfolioButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 440)
        // Esc closes it, as it does the other sheets (only Done did).
        .background {
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
        .task { await load() }
        .ask($confirmingAll) {
            .delete(filter.isEmpty ? "Remove all data stored by websites?"
                        : shown.count == 1 ? "Remove the data stored by this website?" : "Remove the data stored by these \(shown.count) websites?",
                    "You may be signed out of them. This can’t be undone.", button: "Remove Now") { remove(shown) }
        }
    }

    private func load() async {
        records = await store.dataRecords(ofTypes: types).sorted { $0.displayName < $1.displayName }
        loading = false
    }

    private func remove(_ chosen: [WKWebsiteDataRecord]) {
        loading = true   // until the list is read again: a long removal showed nothing
        Task {
            PagePool.letGo()   // a page of it kept ready would still be signed in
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
    @AppStorage(Prefs.checkSpellingWhileTyping) private var checkSpelling = true
    @AppStorage(Prefs.correctSpellingAutomatically) private var correctSpelling = false
    @AppStorage(Prefs.escapeKeepsFullScreen) private var escapeKeepsFullScreen = false
    private static let fontSizes = [9.0, 10, 11, 12, 14, 18, 24]

    var body: some View {
        SettingsPage(pane: .advanced) {
            Section {
                SettingToggle(title: "Smooth text on websites",
                              detail: "Draws web text with the finer smoothing Apple uses on its own sites. Pages open as fast as ever.",
                              isOn: $smoothText)
            } header: { PaneHeading("Text") }
            Section("Spelling") {
                SettingToggle(title: "Check spelling while typing", detail: "Underlines misspelt words on web pages.", isOn: $checkSpelling)
                SettingToggle(title: "Correct spelling automatically", isOn: $correctSpelling)
            }
            .onChange(of: checkSpelling) { SpellingSettings.apply() }
            .onChange(of: correctSpelling) { SpellingSettings.apply() }
            Section("Full screen") {
                SettingToggle(title: "Esc doesn’t leave full screen", detail: "Esc goes to the page instead.", isOn: $escapeKeepsFullScreen)
            }
            Section("Accessibility") {
                // One row, as Safari has it: the size waits at 9 pt while the switch is off.
                SettingRow(title: "Never use font sizes smaller than", textIsLabel: true) {
                    // The nearest choice: a size not listed (13 pt, synced) left the picker blank.
                    Picker("Smallest font size", selection: Binding(get: { minimumFont > 0 ? nearestChoice(minimumFont, in: Self.fontSizes) : 9 },
                                                                    set: { minimumFont = $0 })) {
                        ForEach(Self.fontSizes, id: \.self) { Text("\(Int($0)) pt").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(!(minimumFont > 0))   // as the switch reads it: a negative or NaN size (synced) left the picker live with the switch off
                    Toggle("Never use font sizes smaller than", isOn: Binding(get: { minimumFont > 0 }, set: { minimumFont = $0 ? 9 : 0 }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .switchTint()
                        .controlSize(.small)
                }
                SettingToggle(title: "Press Tab to highlight each item on a web page",
                              detail: tabLinks ? "Option-Tab skips links." : "Option-Tab highlights each item.", isOn: $tabLinks)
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
            Section("Web developers") {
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
