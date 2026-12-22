import AppKit
import SwiftUI

/// Ufolio's Settings window (⌘,): a home page (a search, how Ufolio's doing, and a card for every pane) with the
/// main panes as tabs along the top, as a Mac app's settings have them. Liquid Glass on macOS 26.
@MainActor
enum SettingsWindow {
    private static var controller: NSWindowController?
    static let model = SettingsModel()

    private static var savedWatch: NSObjectProtocol?
    private static var unhideWatch: NSObjectProtocol?
    private static var lastSettings = NSDictionary()

    /// The settings "Saved" watches: the ones Prefs registers, and those Settings stores with no registered default
    /// (Force Field's site defaults, its notices and HaGeZi, Private Browsing's engine, what Sync sends): switching
    /// those flashed nothing. Listed once: it was gathered and sorted again at every settings write.
    /// Not what a browser window keeps for itself as you use it (the side tabs' width, a split's divider, the setup
    /// guide seen): dragging those in a window beside Settings flashed "Saved" over and over.
    private static let watchedKeys: [String] = Array(Prefs.defaults.keys).filter {
        ![Prefs.sideTabsWidth, Prefs.splitRatio, Prefs.hasOnboarded].contains($0)
    } + Array(Prefs.tabDefaults.keys) + [
        Prefs.scriptPolicy, Prefs.fingerprintMode, Prefs.cookiePolicy, Prefs.privateSearchEngine, Prefs.autoplayWaits,
        Prefs.siteForgottenNotices, KeptSites.key, "hagezi.level", "hagezi.popupAds",
    ] + SyncKind.allCases.map { "sync.kind." + $0.rawValue }

    /// Every setting's value now.
    private static func settingsNow() -> NSDictionary {
        let store = UserDefaults.standard
        var now: [String: Any] = [:]
        for key in watchedKeys { now[key] = store.object(forKey: key) }
        return NSDictionary(dictionary: now)
    }

    /// "Saved" flashes when a setting changes while Settings is on screen.
    private static func watchForSaves() {
        guard savedWatch == nil else { return }
        lastSettings = settingsNow()
        savedWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                // Nothing to do with Settings out of sight: block counts are saved several times a second as you browse.
                guard model.isOpen, let window = controller?.window, window.isVisible, !window.isMiniaturized else { return }
                let now = settingsNow()
                guard !now.isEqual(lastSettings) else { return }
                lastSettings = now
                model.saved += 1
            }
        }
        // Ufolio hidden (⌘H) hides Settings too: what Sync changed meanwhile isn't "Saved" once it's back.
        unhideWatch = NotificationCenter.default.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { forgetUnseenChanges() }
        }
    }

    /// Settings changed while it was out of sight (minimised, or Ufolio hidden) aren't "Saved" once it's back: they
    /// went unrecorded, so the next write of anything (block counts, several a second) flashed "Saved" for nothing.
    static func forgetUnseenChanges() {
        guard model.isOpen else { return }
        lastSettings = settingsNow()
    }

    /// Settings is open and can be seen: not minimised to the Dock nor hidden behind other windows.
    static var isOnScreen: Bool {
        guard model.isOpen, let window = controller?.window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    static func show(_ pane: SettingsPane? = nil) {
        watchForSaves()
        // Settings changed elsewhere while it was closed aren't "Saved" here.
        if !model.isOpen { lastSettings = settingsNow() }
        if let pane {
            model.open(pane)
        } else if !model.isOpen {
            model.goHome()   // opened afresh: the home page, its search cleared
        }
        if controller == nil {
            let host = NSHostingView(rootView: SettingsRoot(model: model))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 640),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            // Black Liquid Glass, edge to edge: the window itself is clear and the glass is its whole content. Always
            // dark (the owner's choice), so the website's colours read as they do on its night sky.
            window.appearance = NSAppearance(named: .darkAqua)
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.cornerRadius = 16
                glass.contentView = host
                window.contentView = glass
                window.isOpaque = false
                window.backgroundColor = .clear
            } else {
                window.contentView = host
            }
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unified
            window.title = "Settings"
            window.titleVisibility = .hidden   // drawn over the tabs instead (SettingsTabs)
            window.isRestorable = false
            window.minSize = NSSize(width: 720, height: 500)
            // Where you left it last time; centred only the first time (centring after moved it every launch).
            if !window.setFrameUsingName("Settings") { window.center() }
            // A size saved by the old sidebar layout could be under the tabs' minimum.
            if window.frame.width < 720 || window.frame.height < 500 {
                window.setContentSize(NSSize(width: max(780, window.frame.width), height: max(640, window.frame.height)))
            }
            FrameSaver.remember(window, as: "Settings")   // once a move or resize ends, not at every step
            let windowController = SettingsWindowController(window: window)
            window.delegate = windowController
            controller = windowController
        }
        model.isOpen = true
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
    }
}

/// File › Close Tab (⌘W) closes Settings, as in every Mac app.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    @objc func closeCurrentTab(_ sender: Any?) { window?.performClose(sender) }

    /// The panes stay alive behind a closed window: Passwords locks, and the memory figure stops.
    func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { SettingsWindow.model.isOpen = false }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        MainActor.assumeIsolated { SettingsWindow.forgetUnseenChanges() }
    }
}

@MainActor @Observable
final class SettingsModel {
    var pane: SettingsPane = .general
    /// The home page is showing (rather than `pane`).
    var home = true
    /// Goes up each time a setting is changed here: "Saved" flashes (SavedFlash).
    var saved = 0
    /// Goes up for ⌘F: Home, with the keyboard in its search.
    var searchRequest = 0
    /// ⌘F from a pane, not yet taken up by Home's field (it appears only after the switch).
    var searchPending = false
    var search = ""

    func open(_ pane: SettingsPane) {
        self.pane = pane
        home = false
    }
    func goHome() {
        home = true
        search = ""
    }
    /// The window is on screen (it's kept, not released, when you close it).
    var isOpen = false
}

/// The panes, in sidebar order, with what each one is called and how it looks.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance, tabs, search, profiles, sync, performance, extensions, forceField, privacy, passwords, websites, updates, advanced, shortcuts
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .tabs: "Tabs"
        case .search: "Search"
        case .profiles: "Profiles"
        case .sync: "Sync"
        case .performance: "Performance"
        case .extensions: "Extensions"
        case .forceField: "Force Field"
        case .privacy: "Privacy & Security"
        case .passwords: "Passwords"
        case .websites: "Websites"
        case .updates: "Updates"
        case .advanced: "Advanced"
        case .shortcuts: "Shortcuts"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "paintbrush.pointed.fill"
        case .tabs: "square.on.square"
        case .search: "magnifyingglass"
        case .profiles: "person.2.fill"
        case .sync: "arrow.triangle.2.circlepath.icloud.fill"
        case .performance: "speedometer"
        case .extensions: "puzzlepiece.extension.fill"
        case .forceField: "shield.lefthalf.filled"
        case .privacy: "hand.raised.fill"
        case .passwords: "key.fill"
        case .websites: "globe"
        case .updates: "arrow.down.circle.fill"
        case .advanced: "slider.horizontal.3"
        case .shortcuts: "command"
        }
    }
    var color: Color {
        switch self {
        case .general, .updates, .advanced, .shortcuts: .gray
        case .appearance: .indigo
        case .tabs: .teal
        case .search: .blue
        case .profiles: .green
        case .sync: .cyan
        case .performance: .red
        case .extensions: .orange
        case .forceField: .purple
        case .privacy: .blue
        case .passwords: .gray
        case .websites: .blue
        }
    }
    var group: String {
        switch self {
        case .general, .appearance, .tabs, .search, .profiles, .sync: ""
        case .performance, .extensions: "Browsing"
        case .forceField, .privacy, .passwords, .websites: "Protection"
        case .updates, .advanced, .shortcuts: "Ufolio"
        }
    }
    var subtitle: String {
        switch self {
        case .general: "How Ufolio starts, and the pages new windows and tabs open with."
        case .appearance: "How tabs are laid out, and how the toolbar looks."
        case .tabs: "Orbits, and how tabs open and close."
        case .search: "Where your searches go, and the suggestions as you type."
        case .profiles: "Keep work, school and personal browsing apart, each in its own windows."
        case .sync: "Your bookmarks, history, tabs and settings on every Mac, through your own iCloud Drive."
        case .performance: "Ufolio stays quick and light, even with hundreds of tabs open."
        case .extensions: "Add features to Ufolio with Safari and web extensions."
        case .forceField: "Ads, trackers and cookie pop-ups, stopped before they load."
        case .privacy: "Ufolio keeps what you do on one site from following you to the next."
        case .passwords: "Kept encrypted on this Mac. Save a password once and it fills in from then on, only on its own site."
        case .websites: "Choose which websites can use your camera, microphone and location."
        case .updates: "Keep Ufolio up to date with the latest features and fixes."
        case .advanced: "Accessibility, style sheets, proxies and tools for web developers."
        case .shortcuts: "Keys and clicks for links, tabs, favourites and Orbits."
        }
    }
    /// Words a search in the sidebar matches, beyond the title.
    var keywords: String {
        switch self {
        case .general: "default browser homepage new window new tab opens with setup guide last tab downloads save folder remove download items history keep delete clear"
        case .appearance: "layout vertical original sidebar full address picture in picture motion zoom compact accent colour color website colour sound arrival launch dark light mode theme system reduce"
        case .tabs: "open pages windows tabs active orbits close tabs automatically pop-up pinned next to current last used favourites bookmarks picture"
        case .search: "engine google duckduckgo bing brave ecosia suggestions private head start preload history bookmarks open tabs"
        case .profiles: "profile work school personal separate cookies history favourites"
        case .sync: "icloud pairing code macs devices bookmarks history tabs settings"
        case .performance: "memory limit inactive pause free up sleep tabs head start preload cache media energy memory saver warp cruise glide low power battery clear disk notices sound video auto optimiser optimise optimize optimise now heat hot thermal busy tabs page copies speed"
        case .extensions: "safari web extension add-on chrome web store unpacked"
        case .forceField: "ads trackers block cookie banners annoyances filter lists hagezi scripts fingerprinting shred keep hidden elements milestone pop-up autoplay videos notices busy tabs forgotten miners ad walls chat widgets crypto app"
        case .privacy: "tracking https links redirects amp look-alike fraud javascript website data cookies http warning global privacy control reset erase"
        case .passwords: "autofill passwords credit cards contact card keychain vault touch id lock ask fill save keep unlocked unlock hour hours day free trial reminder subscription receipt order return"
        case .websites: "camera microphone location permissions allow deny ask websites"
        case .updates: "update version beta channel automatic install download release notes"
        case .shortcuts: "keyboard command click shift option control switch tabs favourites orbits reopen undo new tab new window keys glance peek preview option-click links"
        case .advanced: "font size tab highlight style sheet proxies developer inspector smooth text minimum font accessibility spelling grammar full screen escape esc proxy web"
        }
    }

    static let groups: [String] = ["", "Browsing", "Protection", "Ufolio"]

    /// Its name on a tab (short enough to sit under an icon).
    var shortTitle: String { self == .privacy ? "Privacy" : title }

    /// A few words for its card on the home page.
    var blurb: String {
        switch self {
        case .general: "Start-up, new tabs and downloads"
        case .appearance: "Theme, tab layout and toolbar"
        case .tabs: "Orbits, and how tabs open and close"
        case .search: "Search engine and suggestions"
        case .profiles: "Work, school and personal kept apart"
        case .sync: "Your Macs, through iCloud Drive"
        case .performance: "Speed, memory and battery"
        case .extensions: "Safari and Chrome extensions"
        case .forceField: "Ads, trackers and uBlock Origin"
        case .privacy: "Tracking, links and cookies"
        case .passwords: "Passwords and cards, encrypted"
        case .websites: "Camera, microphone and location"
        case .updates: "Ufolio’s version and updates"
        case .advanced: "Accessibility and web developer tools"
        case .shortcuts: "Keys and clicks"
        }
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        // Each word on its own ("camera allow" found nothing, though both words are this pane's).
        let words = q.split(separator: " ").map(String.init)
        return q.isEmpty || title.lowercased().contains(q)
            || words.allSatisfy { w in title.lowercased().contains(w) || keywords.contains(w) }
    }
}

struct SettingsRoot: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabs(model: model)
            Divider().opacity(0.6)
            Group {
                if model.home { SettingsHome(model: model) } else { pane(model.pane) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollContentBackground(.hidden)
        }
        .overlay(alignment: .topTrailing) {
            SavedFlash(count: model.saved).padding(.top, 6).padding(.trailing, 16)   // level with the window's buttons
        }
        .background {
            // ⌘F, from any pane: Home's search.
            Button("Search Settings") {
                if !model.home { model.home = true; model.searchPending = true }
                model.searchRequest += 1
            }
            .keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
        // Liquid Glass on macOS 26 (the window's own, see SettingsWindow); dark frost before it.
        .background {
            if #unavailable(macOS 26.0) { Frost(material: .hudWindow).ignoresSafeArea() }
        }
        .ignoresSafeArea(edges: .top)
        .brandTint()
    }

    @ViewBuilder private func pane(_ pane: SettingsPane) -> some View {
        switch pane {
        case .general: GeneralPane()
        case .appearance: AppearancePane()
        case .tabs: TabsPane()
        case .search: SearchPane()
        case .profiles: ProfilesPane()
        case .sync: SyncPane()
        case .performance: PerformancePane()
        case .extensions: ExtensionsPane()
        case .forceField: ForceFieldPane()
        case .privacy: PrivacyPane()
        case .passwords: PasswordsPane()
        case .websites: WebsitesPane()
        case .updates: UpdatesPane()
        case .advanced: AdvancedPane()
        case .shortcuts: ShortcutsPane()
        }
    }
}

/// "Saved", in green with a tick, in the window's top right corner: it flashes three times each time a setting
/// changes, then goes. A change during the flashes starts them again.
private struct SavedFlash: View {
    let count: Int
    @State private var shown = false
    @State private var flashing: Task<Void, Never>?

    var body: some View {
        Label("Saved", systemImage: "checkmark.circle.fill")
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Website.green)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Website.green.opacity(0.14), in: Capsule())
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)   // never in the way of a click
            .accessibilityHidden(!shown)
            // Put away mid-flash, it isn't left showing "Saved" for good.
            .onDisappear { flashing?.cancel(); shown = false }
            .onChange(of: count) { _, _ in flash() }
    }

    private func flash() {
        flashing?.cancel()
        flashing = Task { @MainActor in
            for _ in 0..<3 {
                withAnimation(.easeOut(duration: 0.12)) { shown = true }
                try? await Task.sleep(for: .milliseconds(380))
                if Task.isCancelled { return }
                withAnimation(.easeIn(duration: 0.18)) { shown = false }
                try? await Task.sleep(for: .milliseconds(260))
                if Task.isCancelled { return }
            }
        }
        // Said once for VoiceOver, not three times.
        AccessibilityNotification.Announcement("Saved").post()
    }
}

/// The top of the window, as a Mac app's settings: the window's title, then the main panes as icon tabs, Home first.
/// A pane opened from Home that has no tab of its own gets one at the end while it's open.
private struct SettingsTabs: View {
    @Bindable var model: SettingsModel
    static let pinned: [SettingsPane] = [.general, .appearance, .tabs, .forceField, .privacy, .extensions, .performance, .updates]

    var body: some View {
        let panes = Self.pinned + (model.home || Self.pinned.contains(model.pane) ? [] : [model.pane])
        VStack(spacing: 4) {
            Text(model.home ? "Settings" : model.pane.title)
                .font(.system(size: 13, weight: .semibold))
                .frame(height: 28)   // the title bar's own height, level with the window's buttons
                .accessibilityAddTraits(.isHeader)
            TabRow {
                homeTab
                ForEach(panes) { pane in
                    tab(pane.shortTitle, symbol: pane.symbol, color: pane.color, selected: !model.home && model.pane == pane) { model.open(pane) }
                }
            }
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity)
    }

    private struct TabRow<Content: View>: View {
        @ViewBuilder let content: Content
        var body: some View { HStack(spacing: 2) { content } }
    }

    /// Home: Ufolio's own icon, alone and as tall as a tab's symbol and name together.
    private var homeTab: some View {
        Button { model.goHome() } label: {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: 40, height: 40)
                .opacity(model.home ? 1 : 0.8)
                .frame(width: 52, height: 39)
                .padding(.vertical, 5)
                .padding(.horizontal, 3)
                .modifier(SelectedGlass(selected: model.home))
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(TabHover())
        .accessibilityLabel("Home")
        .accessibilityAddTraits(model.home ? [.isSelected] : [])
        .help("Home")
    }

    /// A tab: its symbol over its name. (Home, the one tab drawn with Ufolio's icon, is `homeTab`.)
    private func tab(_ title: String, symbol: String, color: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(selected ? AnyShapeStyle(color.gradient) : AnyShapeStyle(.secondary))
                    .frame(height: 22)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .frame(minWidth: 66)
            .padding(.vertical, 5)
            .padding(.horizontal, 3)
            .modifier(SelectedGlass(selected: selected))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(TabHover())
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// The chosen tab sits on a soft pale wash with a fine rim. (Liquid Glass on the window's own glass hardly
    /// showed, and lost itself when the tab changed.)
    private struct SelectedGlass: ViewModifier {
        let selected: Bool
        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
            content
                .background(selected ? Color.white.opacity(0.1) : .clear, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(selected ? 0.12 : 0), lineWidth: 0.5))
        }
    }

    /// A faint wash on the tab under the pointer.
    private struct TabHover: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { Hovered(configuration: configuration) }
        struct Hovered: View {
            let configuration: Configuration
            @State private var hovering = false
            var body: some View {
                configuration.label
                    .background(hovering || configuration.isPressed ? Color.primary.opacity(configuration.isPressed ? 0.1 : 0.04) : .clear,
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))   // the chosen tab's own corners
                    .animation(Motion.contentHover, value: hovering)
                    .onHover { hovering = $0 }
            }
        }
    }
}

/// Settings' home page: a greeting with how Ufolio's doing, a search of every setting, three readings (Force Field,
/// its updates, what it stopped this week), and a card for every pane, grouped as the panes are.
private struct SettingsHome: View {
    @Bindable var model: SettingsModel
    @FocusState private var searching: Bool
    @AppStorage(Prefs.blockingMode) private var mode = "strict"
    @AppStorage(Prefs.adBlockEnabled) private var blocksAds = true
    @AppStorage(Prefs.trackerBlockEnabled) private var blocksTrackers = true
    @ObservedObject private var updates = UpdateCenter.shared
    @ObservedObject private var ublock = UBlockOrigin.shared

    var body: some View {
        ScrollView {
            OneGlass {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    searchField.padding(.top, 20)
                    let query = model.search.trimmingCharacters(in: .whitespaces)
                    if query.isEmpty {
                        readings.padding(.top, 12)
                        ForEach(SettingsPane.groups, id: \.self) { group in
                            Text(group.isEmpty ? "Everyday" : group)
                                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.secondary)
                                .padding(.top, 24).padding(.bottom, 8).padding(.leading, 2)
                                .accessibilityAddTraits(.isHeader)
                            grid(SettingsPane.allCases.filter { $0.group == group })
                        }
                    } else {
                        let found = SettingsPane.allCases.filter { $0.matches(query) }
                        if found.isEmpty {
                            Text("No settings match “\(query)”.").foregroundStyle(.secondary).padding(.top, 24)
                        } else {
                            grid(found).padding(.top, 18)
                        }
                    }
                    footer.padding(.top, 30)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: model.searchRequest) { _, _ in searching = true }
        // ⌘F from a pane: the field has only just appeared. Only that once: after any ⌘F, every later visit to Home put
        // the keyboard in its search.
        .task { if model.searchPending { model.searchPending = false; searching = true } }
    }

    // MARK: Parts

    /// As the website's hero: the "landed" pill, a two-line headline with its second line in alien green, a line
    /// under it, and the app icon beside it.
    private var header: some View {
        let state = headline
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Circle().fill(Website.green).frame(width: 7, height: 7)
                        .shadow(color: Website.green.opacity(0.8), radius: 4)
                    Text("Ufolio \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5")")
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                .padding(.bottom, 14)
                // Keeps up with the clock: left open, it said "Good evening" the next morning.
                TimelineView(.everyMinute) { _ in
                    Text("\(Self.greeting).").font(.system(size: 34, weight: .heavy)).tracking(-1.1)
                }
                Text(state.accent).font(.system(size: 34, weight: .heavy)).tracking(-1.1).foregroundStyle(state.colour)
                Text(state.lede).font(.system(size: 14.5)).lineSpacing(3).foregroundStyle(Website.text2)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            UfolioLogoTile(size: 104)   // the app icon, as the setup guide and start page have it; grey with Force Field off
                .saturation(BlockingMode(rawValue: mode) == .off ? 0 : 1)
                .opacity(BlockingMode(rawValue: mode) == .off ? 0.6 : 1)
                // Drawn into one picture, with room for its shadows: its two soft shadows were made again as it scrolled.
                .padding(48).drawingGroup().padding(-48)
                .allowsHitTesting(false)
                .padding(.trailing, 10)
                .accessibilityHidden(true)
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
            TextField("Search all settings", text: $model.search)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($searching)
                .onExitCommand { model.search = "" }   // Esc clears it
                .onSubmit {
                    // Return opens the first pane found (with nothing typed, every pane matched and General opened).
                    guard !model.search.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    if let first = SettingsPane.allCases.first(where: { $0.matches(model.search) }) { model.open(first) }
                }
            if model.search.isEmpty {
                Text("⌘F").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.tertiary, lineWidth: 0.5))
                    .accessibilityHidden(true)
            } else {
                Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.press).help("Clear").accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .modifier(LiquidGlass(shape: RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous)))   // the cards' corners
        .modifier(LitEdge(shape: RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous), lit: searching))
    }

    private var readings: some View {
        let level = BlockingMode(rawValue: mode) ?? .strict
        let on = level != .off
        let filters = UBlockOrigin.isOn && ublock.filterCount > 0 ? " · \(ublock.filterCount.formatted()) filters" : ""
        return HStack(spacing: 12) {
            Reading(title: "Force Field", value: on ? "\(level.label)\(filters)" : "Off", tint: on ? Website.green : Website.hot) { model.open(.forceField) }
            // Redrawn each minute, so "5 minutes ago" stays true.
            TimelineView(.everyMinute) { _ in
                Reading(title: "Rule updates", value: updatesLine.text, tint: updatesLine.ok ? Website.teal : Website.gold) { model.open(.forceField) }
            }
            WeekReading { model.open(.forceField) }
        }
    }

    private func grid(_ panes: [SettingsPane]) -> some View {
        CardGrid {
            ForEach(panes) { pane in PaneCard(pane: pane) { model.open(pane) } }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 22, height: 22)
            Text("Small but mighty. Free and open source.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Words

    private static var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    private static let relative = RelativeDateTimeFormatter()

    private var headline: (accent: String, colour: Color, lede: String) {
        if BlockingMode(rawValue: mode) == .off {
            return ("Force Field is off.", Website.hot, "Ads and trackers get through until you switch it back on.")
        }
        // Switched off by themselves: it still said both were stopped.
        if !blocksAds || !blocksTrackers {
            let through = blocksAds ? "Trackers get" : blocksTrackers ? "Ads get" : "Ads and trackers get"
            return ("Partly protected.", Website.gold, "\(through) through until you turn that back on in Force Field.")
        }
        if !updatesLine.ok {
            return ("Updates need a look.", Website.gold, "Force Field couldn’t check for updates. It’ll try again shortly.")
        }
        return ("You’re protected.", Website.green, "Ads and trackers are stopped before they load, and Force Field keeps itself up to date.")
    }

    private var updatesLine: (text: String, ok: Bool) {
        if !updates.running.isEmpty { return ("Checking…", true) }
        let records = updates.records.values
        // Only sources still checked: one switched off kept its last problem, and Home said so for good.
        let failing = updates.sources.contains { !$0.isSwitchedOff && updates.records[$0.id]?.problem != nil }
        if failing { return ("Couldn’t check", false) }
        guard let last = records.compactMap(\.checked).max() else { return ("Not checked yet", true) }
        if Date().timeIntervalSince(last) < 60 { return ("Checked just now", true) }
        let ago = Self.relative.localizedString(for: last, relativeTo: Date())
        return ("Checked \(ago)", true)
    }
}

/// The website's colours (ufoliobrowser.com, styles.css).
enum Website {
    static let green = Color(red: 0x5f / 255, green: 0xd9 / 255, blue: 0x5f / 255)
    static let gold = Color(red: 1, green: 0xc2 / 255, blue: 0x3d / 255)
    static let hot = Color(red: 1, green: 0x5a / 255, blue: 0x5f / 255)
    static let teal = Color(red: 0x5f / 255, green: 0xd4 / 255, blue: 0xc8 / 255)
    static let text2 = Color.white.opacity(0.62)
}

/// Liquid Glass on macOS 26 (tinted if asked, and lively under the pointer), flat frosted glass before it, as the
/// slide-outs' groups.
private struct LiquidGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var lit = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(tint.map { Glass.regular.tint($0.opacity(0.3)).interactive() } ?? Glass.regular.interactive(), in: shape)
        } else {
            content
                .background(tint.map { shape.fill($0.opacity(0.12)) })
                .modifier(PanelGlass(shape: shape, lit: lit))
        }
    }
}

/// The home page's glass (its search, readings and cards) drawn as one on macOS 26. Each of the 19 pieces blurred what's
/// behind it by itself at every step of a scroll; no other pane has any. No spacing: the pieces never melt together.
private struct OneGlass<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        if #available(macOS 26.0, *) { GlassEffectContainer(spacing: 0) { content } } else { content }
    }
}

/// The home page's cards: as many equal columns as fit at 200 points or more, 12 apart, as an adaptive LazyVGrid sets
/// them. Every card is made as Home opens: a lazy grid made each row, glass and all, as it scrolled into view.
private struct CardGrid: Layout {
    private let minimum: CGFloat = 200, gap: CGFloat = 12

    private func columns(in width: CGFloat) -> (count: Int, width: CGFloat) {
        let count = max(1, Int((width + gap) / (minimum + gap)))
        return (count, max(0, (width - gap * CGFloat(count - 1)) / CGFloat(count)))
    }

    /// Each row's height: its tallest card's.
    private func rows(_ subviews: Subviews, count: Int, width: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: count).map { first in
            subviews[first..<min(first + count, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // No width given (or an endless one): three columns.
        let width = proposal.width.flatMap { $0 < 10_000 ? $0 : nil } ?? (minimum * 3 + gap * 2)
        let column = columns(in: width)
        let heights = rows(subviews, count: column.count, width: column.width)
        return CGSize(width: width, height: heights.reduce(0, +) + gap * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = columns(in: bounds.width)
        var y = bounds.minY
        for (row, height) in rows(subviews, count: column.count, width: column.width).enumerated() {
            let first = row * column.count
            for i in first..<min(first + column.count, subviews.count) {
                subviews[i].place(at: CGPoint(x: bounds.minX + CGFloat(i - first) * (column.width + gap), y: y + height / 2),
                                  anchor: .leading, proposal: ProposedViewSize(width: column.width, height: nil))
            }
            y += height + gap
        }
    }
}

/// What Force Field stopped this week. On its own, so the count ticking up as you browse redraws this alone, not
/// the whole home page.
private struct WeekReading: View {
    let action: () -> Void
    @ObservedObject private var stats = BlockStats.shared
    var body: some View {
        Reading(title: "This week", value: "\(stats.week.formatted()) stopped", tint: .white, action: action)
    }
}

/// One of the home page's three readings: a small title over a line, in a tint, opening its pane.
private struct Reading: View {
    let title: String
    let value: String
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(tint.opacity(0.85))
                Text(value).font(.system(size: 14, weight: .semibold)).tracking(-0.2).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(tint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .modifier(LiquidGlass(shape: RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous), tint: tint, lit: hovering))
            .modifier(LitEdge(shape: RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous), lit: hovering))
            .contentShape(RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous))
        }
        .buttonStyle(.press)
        .onHover { hovering = $0 }
        .animation(Motion.contentHover, value: hovering)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A pane's card on the home page, as the slide-outs' cards: flat frosted glass, its title and a line, and its
/// symbol stamped into the corner over the address sheet's glow (CardStamp).
private struct PaneCard: View {
    let pane: SettingsPane
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(pane.title).font(.system(size: 14.5, weight: .semibold)).tracking(-0.25)
                Text(pane.blurb).font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(1.5)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            }
            .padding(.trailing, 46)   // the symbol's side
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .background(alignment: .topTrailing) { CardStamp(symbol: pane.symbol, tint: pane.color, lit: hovering) }
            // Not clipped: the words and the symbol sit well inside the corners, and a clip is one more mask to draw for
            // every card at every step of a scroll.
            .background(shape.fill(Color.white.opacity(hovering ? 0.08 : 0.04)))
            .modifier(LiquidGlass(shape: shape, lit: hovering))
            .modifier(LitEdge(shape: shape, lit: hovering))
            .contentShape(shape)
        }
        .buttonStyle(.press)
        .onHover { hovering = $0 }
        .animation(Motion.contentHover, value: hovering)
        .accessibilityLabel(pane.title)
        .accessibilityHint(pane.blurb)
    }
}

/// A pane's symbol in its card's corner: crisp, in the pane's colour (lighter at the top, as the website's flat
/// colour with a little light on it), with a fine shadow under it. No glow or fade: those made it look hazy. Every
/// symbol is fitted to the same box, so wide ones (Profiles, Extensions) look as big as narrow ones. A touch
/// brighter while the pointer's on the card.
private struct CardStamp: View {
    let symbol: String
    let tint: Color
    var lit = false

    var body: some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .frame(width: 30, height: 30)
            .foregroundStyle(LinearGradient(colors: [tint.mix(with: .white, by: lit ? 0.4 : 0.3), tint],
                                            startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.35), radius: 0.5, y: 1)
            .frame(width: 44, height: 44)
            .padding(10)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: Shared parts

/// The standard Mac search field (as System Settings' sidebar has), for the lists of website data and passwords.
struct SidebarSearchField: NSViewRepresentable {
    @Binding var text: String
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search"
        field.controlSize = .large
        field.delegate = context.coordinator
        // Cleared with its ⓧ or Esc, which don't count as typing: the panes stayed filtered by what had gone.
        field.target = context.coordinator
        field.action = #selector(Coordinator.searched(_:))
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        // The binding of now: the one kept from making the field could be an older view's, and typing went there.
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
        @objc func searched(_ field: NSSearchField) {
            if text.wrappedValue != field.stringValue { text.wrappedValue = field.stringValue }
        }
    }
}

/// The system's frosted material (blurs what's behind the window; plain when the window isn't in
/// front, solid with Reduce Transparency).
struct Frost: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}

/// A small coloured square with a white symbol, as System Settings uses.
struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The top of a pane: its tile, the group in the accent colour, a big title and what's here.
struct PaneHeader: View {
    let pane: SettingsPane

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            IconTile(symbol: pane.symbol, color: pane.color, size: 52).padding(.bottom, 10)
            // SF Pro Display at its size, set tight as Apple sets its own headings; the line under it a little
            // larger and looser, so it reads easily.
            // As the website's headlines: heavy and tight, with the line under it in the site's lilac grey.
            Text(pane.title).font(.system(size: 34, weight: .heavy)).tracking(-1.1)
            Text(pane.subtitle).font(.system(size: 15)).lineSpacing(3).foregroundStyle(Website.text2).fixedSize(horizontal: false, vertical: true)
        }
        .textCase(nil)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A pane's first heading: a Form greys the one right under the pane's title, while every later one is in the text colour.
struct PaneHeading: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View { Text(title).foregroundStyle(Color.primary) }
}

/// A pane: its header, then grouped sections, as System Settings.
struct SettingsPage<Content: View>: View {
    let pane: SettingsPane
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            Section { EmptyView() } header: { PaneHeader(pane: pane) }
            content
        }
        .formStyle(.grouped)
        // Every row's text a touch larger and set as SF Pro sets it at that size; section titles follow.
        .font(.system(size: 13.5))
        .labeledContentStyle(CentredRow())
    }
}

/// A title with a control (or a value, in grey) at the row's end, both in the row's middle as System Settings has them. A
/// Form sets the title at the top, which put it above the words of the button beside it.
private struct CentredRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content.foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }
}

/// A switch with an optional coloured icon and a grey line saying what it does.
struct SettingToggle: View {
    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    var color: Color = .blue
    @Binding var isOn: Bool

    var body: some View {
        // Not Toggle(isOn:label:): a Form lines its switch up with the title's first line, so on a
        // two-line row it sat above the icon's middle. System Settings centres it on the row.
        // The switch carries the title and detail for VoiceOver, so the text beside it isn't read twice.
        SettingRow(symbol: symbol, color: color, title: title, detail: detail, textIsLabel: true) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .switchTint()
                .controlSize(.small)   // a touch larger than System Settings' own (owner's choice)
                .accessibilityHint(detail ?? "")
        }
    }
}

/// A settings row: an optional coloured icon, a title with a grey line under it, and a control on
/// the right, all centred on the row as System Settings draws them.
struct SettingRow<Control: View>: View {
    var symbol: String? = nil
    var color: Color = .blue
    let title: String
    var detail: String? = nil
    /// The control already says the title (a switch labelled with it): VoiceOver skips the text.
    var textIsLabel = false
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 10) {
            if let symbol { IconTile(symbol: symbol, color: color, size: 26) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5)).tracking(-0.15)
                if let detail { Text(detail).font(.system(size: 12)).lineSpacing(2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHidden(textIsLabel)
            Spacer(minLength: 12)
            control
        }
    }
}

/// What a list shows when there's nothing in it: one grey sentence, on the leading edge.
struct EmptyNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Showing your Work profile." under panes that follow the front window's profile, once there's more than one.
/// Not with Profiles switched off and Personal in front: the panes still said "Showing your Personal profile."
/// for profiles you'd stopped using. (A window of another profile still open says whose it is.)
@MainActor func profileNote(_ space: ProfileSpace) -> String? {
    guard Profiles.all().count > 1, Prefs.bool(Prefs.profilesEnabled) || !space.profile.isPersonal else { return nil }
    return "Showing your \(space.profile.name) profile."
}

/// A large choice with a tile, a title and a line (blocking modes).
struct ChoiceCard: View {
    let title: String
    let detail: String
    let symbol: String
    let color: Color
    /// What you can expect, ticked in the card's colour (Performance modes).
    var points: [String] = []
    let selected: Bool
    let action: () -> Void
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous) }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    IconTile(symbol: symbol, color: color, size: 28)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? AnyShapeStyle(Brand.ink) : AnyShapeStyle(.tertiary))
                        .font(.title3)
                        .accessibilityHidden(true)   // the card's Selected trait says it
                }
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                if !points.isEmpty {
                    Divider().padding(.vertical, 2)
                    ForEach(points, id: \.self) { point in
                        Label {
                            Text(point).font(.callout).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(color)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(selected ? 0.9 : 0.5), in: shape)
            .modifier(LitEdge(shape: shape))
            .overlay(shape.strokeBorder(selected ? AnyShapeStyle(Brand.ink.opacity(0.9)) : AnyShapeStyle(.clear), lineWidth: 2))
            .contentShape(shape)
        }
        .buttonStyle(.press)
        .animation(Motion.contentHover, value: selected)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
