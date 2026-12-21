import AppKit
import SwiftUI

/// Ufolio's Settings window (⌘,): a sidebar of panes (a search, how Ufolio's doing, then every pane) with the chosen pane
/// beside it, as System Settings has them. Liquid Glass on macOS 26.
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
        // Opened afresh, the sidebar's search is cleared, as System Settings does: opened at a pane (Check for Updates,
        // Manage Profiles), the last time's search was left filtering the sidebar, the chosen pane often not in it.
        if !model.isOpen { model.search = "" }
        if let pane { model.open(pane) }   // otherwise the pane you left
        if controller == nil {
            let host = NSHostingView(rootView: SettingsRoot(model: model))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 640),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            // As System Settings: the sidebar its own glass (SettingsSidebar), the panes on the window's own background.
            // Always dark (the owner's choice), so Ufolio's colours read as they do on the website's night sky.
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unified
            window.title = "Settings"
            window.titleVisibility = .hidden   // the pane's name is drawn over it instead (SettingsTitleBar)
            window.isRestorable = false
            window.minSize = NSSize(width: 780, height: 520)
            // Where you left it last time; centred only the first time (centring after moved it every launch).
            if !window.setFrameUsingName("Settings") { window.center() }
            // A size saved by the old layout could be under the sidebar's minimum.
            if window.frame.width < 780 || window.frame.height < 520 {
                window.setContentSize(NSSize(width: max(860, window.frame.width), height: max(640, window.frame.height)))
            }
            window.setFrameAutosaveName("Settings")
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
    /// Goes up each time a setting is changed here: "Saved" flashes (SavedFlash).
    var saved = 0
    /// Goes up for ⌘F: the keyboard goes to the sidebar's search.
    var searchRequest = 0
    var search = ""

    func open(_ pane: SettingsPane) {
        self.pane = pane
        // Opened from elsewhere (Privacy's Force Field Settings…, an announcement) while a search hid its row: the
        // sidebar showed no pane chosen.
        if !pane.matches(search) { search = "" }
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
        case .forceField: Color(red: 0.22, green: 0.66, blue: 0.27)   // Ufolio's alien green, deep enough for a white symbol
        case .privacy: .blue
        case .passwords: .gray
        case .websites: .mint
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

    /// A few words on what's in it, for its row's tooltip in the sidebar.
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

/// The window, as System Settings: a sidebar of panes (a search, then Ufolio's own row, then the panes in groups with a
/// little space between), and the chosen pane beside it under a plain title bar.
struct SettingsRoot: View {
    @Bindable var model: SettingsModel

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model)
            VStack(spacing: 0) {
                SettingsTitleBar(model: model)
                pane(model.pane)
                    .id(model.pane)   // each pane from its top, not scrolled where the last one was
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scrollContentBackground(.hidden)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .background {
            // ⌘F, from any pane: the sidebar's search.
            Button("Search Settings") { model.searchRequest += 1 }
                .keyboardShortcut("f").opacity(0).accessibilityHidden(true)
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

/// The panes in the sidebar, in groups as System Settings has them: a little space between, no headings.
extension SettingsPane {
    static let sidebar: [[SettingsPane]] = [
        [.general, .appearance, .tabs, .search],
        [.forceField, .privacy, .passwords, .websites],
        [.profiles, .sync, .performance, .extensions],
        [.shortcuts, .advanced, .updates],
    ]
}

/// The pane's name over the pane, in the title bar's own height, with "Saved" at its far end. The window can be dragged
/// by it, as by any title bar.
private struct SettingsTitleBar: View {
    @Bindable var model: SettingsModel

    var body: some View {
        HStack(spacing: 8) {
            Text(model.pane.title)
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.2)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            SavedFlash(count: model.saved)
        }
        .padding(.horizontal, 22)
        .frame(height: 52)
        .background(WindowDragArea())
    }
}

/// Lets the window be moved by dragging this view (a title bar drawn by the app itself).
private struct WindowDragArea: NSViewRepresentable {
    final class Handle: NSView { override var mouseDownCanMoveWindow: Bool { true } }
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// System Settings' sidebar: room for the window's buttons, the search field, Ufolio's own row (how Force Field is
/// doing), then every pane. A search narrows the list to the panes that match; Return opens the first.
private struct SettingsSidebar: View {
    @Bindable var model: SettingsModel

    var body: some View {
        let query = model.search.trimmingCharacters(in: .whitespaces)
        VStack(spacing: 0) {
            Color.clear.frame(height: 44)   // the window's close, minimise and zoom buttons
            SidebarSearchField(text: $model.search, focusRequest: model.searchRequest) {
                if let first = SettingsPane.sidebar.joined().first(where: { $0.matches(model.search) }) { model.open(first) }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if query.isEmpty {
                        UfolioRow { model.open(.forceField) }
                            .padding(.bottom, 10)
                        ForEach(Array(SettingsPane.sidebar.enumerated()), id: \.offset) { index, group in
                            if index > 0 { Spacer().frame(height: 14) }
                            ForEach(group) { row($0) }
                        }
                    } else {
                        let found = SettingsPane.sidebar.joined().filter { $0.matches(query) }
                        if found.isEmpty {
                            Text("No Results").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity).padding(.top, 24)
                        }
                        ForEach(found) { row($0) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            // The chosen pane in sight: opened at Updates (Check for Updates…), the foot of the list, in a short window
            // its row was below the fold, and nothing in the sidebar looked chosen.
            .onChange(of: model.pane, initial: true) { _, pane in
                DispatchQueue.main.async { withAnimation(Motion.contentHover) { proxy.scrollTo(pane) } }
            }
            }
        }
        .frame(width: 226)
        .background { SidebarBackground() }
        .animation(Motion.contentHover, value: query.isEmpty)
    }

    private func row(_ pane: SettingsPane) -> some View {
        SidebarRow(pane: pane, selected: model.pane == pane) { model.open(pane) }
            .id(pane)
    }
}

/// The sidebar's own surface: Liquid Glass floating just inside the window on macOS 26, as System Settings has it;
/// the Mac's sidebar material before.
private struct SidebarBackground: View {
    var body: some View {
        if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.vertical, 8).padding(.leading, 8).padding(.trailing, 2)
                .ignoresSafeArea()
        } else {
            Frost(material: .sidebar).ignoresSafeArea()
                .overlay(alignment: .trailing) { Divider() }
        }
    }
}

/// A pane in the sidebar: its coloured tile and name; the chosen one on the accent colour, as the Mac draws a selection.
private struct SidebarRow: View {
    let pane: SettingsPane
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                IconTile(symbol: pane.symbol, color: pane.color, size: 22)
                Text(pane.title)
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 30)
            .background(background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.contentHover, value: hovering)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(pane.blurb)
    }

    private var background: Color {
        if selected { return Color.accentColor }
        return hovering ? Color.primary.opacity(0.06) : .clear
    }
}

/// Ufolio's own row at the top of the sidebar, where System Settings has your account: the app's icon, its name and
/// version, and how Force Field is doing. Opens Force Field.
private struct UfolioRow: View {
    let action: () -> Void
    @AppStorage(Prefs.blockingMode) private var mode = "strict"
    @ObservedObject private var stats = BlockStats.shared
    @State private var hovering = false

    var body: some View {
        let on = BlockingMode(rawValue: mode) != .off
        Button(action: action) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high)
                    .frame(width: 38, height: 38)
                    .saturation(on ? 1 : 0)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ufolio \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5")")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(on ? Website.green : Website.hot).frame(width: 6, height: 6)
                        Text(on ? "\(stats.week.formatted()) stopped this week" : "Force Field is off")
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 7)
            .background(hovering ? Color.primary.opacity(0.06) : .clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Force Field")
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

/// The website's colours (ufoliobrowser.com, styles.css).
enum Website {
    static let green = Color(red: 0x5f / 255, green: 0xd9 / 255, blue: 0x5f / 255)
    static let gold = Color(red: 1, green: 0xc2 / 255, blue: 0x3d / 255)
    static let hot = Color(red: 1, green: 0x5a / 255, blue: 0x5f / 255)
    static let teal = Color(red: 0x5f / 255, green: 0xd4 / 255, blue: 0xc8 / 255)
    static let text2 = Color.white.opacity(0.62)
}

/// The standard Mac search field (as System Settings' sidebar has), for the sidebar.
struct SidebarSearchField: NSViewRepresentable {
    @Binding var text: String
    /// Goes up for ⌘F: the keyboard goes to the field.
    var focusRequest = 0
    /// Return in the field.
    var onSubmit: () -> Void = {}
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
        context.coordinator.onSubmit = onSubmit
        if field.stringValue != text { field.stringValue = text }
        if focusRequest != context.coordinator.focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(text: $text, focusRequest: focusRequest) }
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var focusRequest: Int
        var onSubmit: () -> Void = {}
        init(text: Binding<String>, focusRequest: Int) { self.text = text; self.focusRequest = focusRequest }
        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
        @objc func searched(_ field: NSSearchField) {
            if text.wrappedValue != field.stringValue { text.wrappedValue = field.stringValue }
            // The field also sends its action as you type: only Return opens a pane.
            if let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
               !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { onSubmit() }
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

/// The top of a pane, in a card of its own as System Settings has it: the pane's tile, its name, what's here, and for
/// the panes that have one, how things stand now.
struct PaneHeader: View {
    let pane: SettingsPane

    var body: some View {
        VStack(spacing: 0) {
            IconTile(symbol: pane.symbol, color: pane.color, size: 54)
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                .padding(.bottom, 12)
            Text(pane.title)
                .font(.system(size: 17, weight: .bold))
                .tracking(-0.3)
            Text(pane.subtitle)
                .font(.system(size: 12.5))
                .lineSpacing(2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)
                .padding(.top, 4)
            PaneStatus(pane: pane).padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// How things stand, under a pane's header: a dot in Ufolio's colours and a few words. Only where there's something
/// worth saying at a glance (Force Field, Performance, Updates); nothing elsewhere.
private struct PaneStatus: View {
    let pane: SettingsPane
    @AppStorage(Prefs.blockingMode) private var mode = "strict"
    @ObservedObject private var stats = BlockStats.shared
    /// Followed, so Performance's line changes with its cards and with Low Power Mode (it said the mode the pane
    /// opened with, above a different card chosen).
    @AppStorage(Prefs.performanceMode) private var performanceMode = PerformanceMode.cruise.rawValue
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        Group {
            if let line {
                HStack(spacing: 6) {
                    Circle().fill(line.colour).frame(width: 7, height: 7)
                    Text(line.text).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(line.colour.opacity(0.14), in: Capsule())
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private var line: (text: String, colour: Color)? {
        switch pane {
        case .forceField:
            let level = BlockingMode(rawValue: mode) ?? .strict
            return level == .off ? ("Off: ads and trackers get through", Website.hot)
                : ("\(level.label) · \(stats.week.formatted()) stopped this week", Website.green)
        case .performance:
            let now = PerformanceMode.effective(chosen: performanceMode, lowPower: lowPower)
            return ("\(now.title) mode", Website.teal)
        case .updates:
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5"
            return ("Ufolio \(version)", Website.teal)
        default:
            return nil
        }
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
            Section { PaneHeader(pane: pane) }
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
