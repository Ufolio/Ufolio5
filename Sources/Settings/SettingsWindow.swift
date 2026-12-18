import AppKit
import SwiftUI

/// Ufolio's Settings window (⌘,), laid out like System Settings: a searchable sidebar of
/// panes on the left, the chosen pane's grouped settings on the right.
@MainActor
enum SettingsWindow {
    private static var controller: NSWindowController?
    static let model = SettingsModel()

    static func show(_ pane: SettingsPane? = nil) {
        if let pane {
            model.pane = pane
            // A search left typed would hide it from the sidebar (Check for Updates… opened a pane nothing was lit for).
            if !pane.matches(model.search) { model.search = "" }
        }
        if controller == nil {
            let hosting = NSHostingController(rootView: SettingsRoot(model: model))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unified
            window.title = "Settings"
            window.titleVisibility = .hidden   // each pane's big title says where you are
            window.isRestorable = false
            window.minSize = NSSize(width: 700, height: 480)
            window.setContentSize(NSSize(width: 780, height: 640))
            // Where you left it last time; centred only the first time (centring after moved it every launch).
            if !window.setFrameUsingName("Settings") { window.center() }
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
}

@MainActor @Observable
final class SettingsModel {
    var pane: SettingsPane = .general
    var search = ""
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
        case .updates: "Software Update"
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
        case .general: "default browser homepage new window new tab opens with setup guide last tab downloads save folder remove download items"
        case .appearance: "layout vertical original sidebar full address picture in picture motion zoom compact accent colour color website colour sound arrival launch dark light mode theme system reduce"
        case .tabs: "open pages windows tabs active orbits close tabs automatically pop-up pinned next to current last used favourites bookmarks picture"
        case .search: "engine google duckduckgo bing ecosia suggestions private head start preload history bookmarks open tabs"
        case .profiles: "profile work school personal separate cookies history favourites"
        case .sync: "icloud pairing code macs devices bookmarks history tabs settings"
        case .performance: "memory sleep tabs head start preload cache media energy memory saver warp cruise glide low power battery clear disk notices sound video"
        case .extensions: "safari web extension add-on chrome web store unpacked"
        case .forceField: "ads trackers block cookie banners annoyances filter lists hagezi scripts fingerprinting shred keep hidden elements milestone pop-up autoplay videos notices busy tabs forgotten miners ad walls chat widgets crypto app"
        case .privacy: "tracking https links redirects amp look-alike fraud javascript website data cookies http warning global privacy control reset erase"
        case .passwords: "autofill passwords credit cards contact card keychain vault touch id lock ask fill save"
        case .websites: "camera microphone location permissions allow deny ask websites"
        case .updates: "update version beta channel automatic install download release notes"
        case .shortcuts: "keyboard command click shift option control switch tabs favourites orbits reopen undo new tab new window keys"
        case .advanced: "font size tab highlight style sheet proxies developer inspector smooth text minimum font accessibility spelling grammar full screen escape esc proxy web"
        }
    }

    static let groups: [String] = ["", "Browsing", "Protection", "Ufolio"]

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
        // Not a NavigationSplitView: macOS 26 draws its sidebar as a separate floating panel in a
        // different grey. Here the sidebar and the pane share one frosted sheet, edge to edge.
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                SidebarSearchField(text: $model.search)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)   // clear of the window's buttons, as System Settings
                List(selection: $model.pane) {
                    AppRow()
                    // A search that matches no pane says so: the sidebar went blank beside the pane last shown.
                    if !SettingsPane.allCases.contains(where: { $0.matches(model.search) }) {
                        Text("No Results").foregroundStyle(.secondary).selectionDisabled()
                    }
                    ForEach(SettingsPane.groups, id: \.self) { group in
                        let panes = SettingsPane.allCases.filter { $0.group == group && $0.matches(model.search) }
                        if group.isEmpty {
                            // The first panes sit just under Ufolio's row: an empty heading left a tall gap.
                            Section { ForEach(panes, content: paneRow) }
                        } else if !panes.isEmpty {
                            Section(group) { ForEach(panes, content: paneRow) }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
            .frame(width: 235)
            pane(model.pane)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scrollContentBackground(.hidden)
        }
        // Frosted edge to edge (the owner's call), sidebar and pane alike.
        .background { Frost(material: .sidebar).ignoresSafeArea() }
        .brandTint()
        .onChange(of: model.search) { _, query in
            if !model.pane.matches(query), let first = SettingsPane.allCases.first(where: { $0.matches(query) }) {
                model.pane = first
            }
        }
    }

    private func paneRow(_ pane: SettingsPane) -> some View {
        Label { Text(pane.title).font(.system(size: 13.5)).tracking(-0.1) } icon: { IconTile(symbol: pane.symbol, color: pane.color, size: 22) }
            .tag(pane)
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

/// Ufolio itself at the top of the sidebar, as your account is in System Settings.
private struct AppRow: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text("Ufolio Browser").font(.headline)
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .selectionDisabled()
        .accessibilityElement(children: .combine)
    }
}

// MARK: Shared parts

/// The standard Mac search field (as System Settings' sidebar has), for the sidebar.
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
            Text(pane.title).font(.system(size: 34, weight: .bold)).tracking(-0.9)
            Text(pane.subtitle).font(.system(size: 15)).lineSpacing(3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    IconTile(symbol: symbol, color: color, size: 28)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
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
            .background(.quaternary.opacity(selected ? 0.9 : 0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.pop)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
