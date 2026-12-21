import AppKit
import SwiftUI

// Rows for Settings › Search (suggestion sources), General (downloads), Appearance (System, Light
// or Dark), Force Field (list status and Update Now) and Privacy & Security (Reset Ufolio…), kept
// here so each pane only gains a line.

// MARK: Search › Address bar

/// Which of this Mac's pages are suggested as you type, under "Include search engine suggestions".
struct SuggestionSourceRows: View {
    @AppStorage(Prefs.suggestHistory) private var history = true
    @AppStorage(Prefs.suggestBookmarks) private var bookmarks = true
    @AppStorage(Prefs.suggestOpenTabs) private var openTabs = true

    var body: some View {
        SettingToggle(title: "History", detail: "Pages you’ve visited that match what you type.",
                      symbol: "clock.fill", color: .gray, isOn: $history)
        SettingToggle(title: "Bookmarks", detail: "Your bookmarks that match what you type.",
                      symbol: "book.fill", color: .indigo, isOn: $bookmarks)
        SettingToggle(title: "Open tabs", detail: "“Switch to tab” for a page that’s already open in this profile, instead of opening it again.",
                      symbol: "square.on.square", color: .teal, isOn: $openTabs)
    }
}

// MARK: General › Downloads

/// How long history is kept. It was a year, with nothing here to show or change it.
struct HistorySettingsSection: View {
    @AppStorage(Prefs.historyRetention) private var stored = HistoryRetention.year.rawValue
    /// A shorter time picked, until you've said yes: it deletes pages straight away.
    @State private var shorter: HistoryRetention?
    /// Bumped when the question is answered: the menu is drawn again, showing the time in use (cancelled, it was left
    /// reading the shorter one).
    @State private var redraw = 0

    private var current: HistoryRetention { HistoryRetention(rawValue: stored) ?? .year }
    private var selection: Binding<HistoryRetention> {
        Binding(get: { current }, set: { picked in
            if (picked.maxAge ?? .infinity) < (current.maxAge ?? .infinity) { shorter = picked } else { stored = picked.rawValue }
        })
    }

    var body: some View {
        Section("History") {
            Picker("Remove history items", selection: selection) {
                ForEach(HistoryRetention.allCases) { Text($0.label).tag($0) }
            }
            .id(redraw)
            .onChange(of: shorter) { _, asking in if asking == nil { redraw += 1 } }
            .accessibilityHint("How long Ufolio remembers the pages you’ve visited. Manually keeps them until you clear them.")
            // On the row, not the Section: a Section's modifiers go on each of its rows, and it would ask twice.
            .ask(about: $shorter) { picked in
                .delete("Remove history \(picked.label.lowercased())?",
                        "Pages you last visited longer ago than that are removed now, in every profile. If you sync settings, your other Macs do the same. This can’t be undone.",
                        button: "Remove") {
                    stored = picked.rawValue
                    ProfileSpace.pruneHistories()
                }
            }
        }
    }
}

struct DownloadsSettingsSection: View {
    @AppStorage(Prefs.downloadsFolder) private var stored = ""
    @AppStorage(Prefs.removeDownloads) private var removeAfter = DownloadAutoRemove.manually.rawValue
    private static let other = "\u{0}other"
    /// Bumped when "Other…" is cancelled: the menu is drawn again, showing the folder still in
    /// use (it was left reading "Other…").
    @State private var redraw = 0

    private var location: DownloadLocation { DownloadLocation(stored: stored) }
    private var selection: Binding<String> {
        // As downloads read it: a stored value that isn't a full path is Downloads (it showed a blank picker).
        Binding(get: { location.stored }, set: { picked in
            guard picked == Self.other else { stored = picked; return }
            // After the menu has closed, so the panel isn't opened from inside it.
            DispatchQueue.main.async { if let path = DownloadsFolder.chooseFolder() { stored = path } else { redraw += 1 } }
        })
    }

    var body: some View {
        Section("Downloads") {
            Picker("Save downloads to", selection: selection) {
                FolderLabel(title: "Downloads", path: DownloadsFolder.systemDownloads.path).tag("")
                if case .folder(let path) = location {
                    // Said when it's gone (an ejected disk): downloads quietly went to Downloads while this
                    // still named the folder.
                    FolderLabel(title: FileManager.default.displayName(atPath: path)
                                    + (DownloadsFolder.isFolder(path) ? "" : " (unavailable — using Downloads)"), path: path).tag(path)
                }
                Label("Ask each time", systemImage: "questionmark.folder").tag("ask")
                Divider()
                Text("Other…").tag(Self.other)
            }
            .id(redraw)
            .accessibilityHint("Where Ufolio saves files you download")
            // As DownloadAutoRemove.current reads it: an unknown value (synced from a newer version) left it blank.
            Picker("Remove download items", selection: Binding(get: { (DownloadAutoRemove(rawValue: removeAfter) ?? .manually).rawValue },
                                                               set: { removeAfter = $0 })) {
                ForEach(DownloadAutoRemove.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .accessibilityHint("When finished downloads leave the downloads list. Their files stay.")
        }
    }
}

/// A folder's name with its Finder icon.
private struct FolderLabel: View {
    let title: String
    let path: String
    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(nsImage: Self.icon(path))
        }
        .accessibilityLabel(title)
    }
    /// Kept once read: the Finder was asked for each folder's icon again every time General redrew.
    @MainActor private static var icons: [String: NSImage] = [:]
    @MainActor private static func icon(_ path: String) -> NSImage {
        if let known = icons[path] { return known }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 16, height: 16)
        if icons.count > 20 { icons.removeAll() }
        icons[path] = image
        return image
    }
}

// MARK: Appearance

struct AppearanceChoiceSection: View {
    @AppStorage(Prefs.appearance) private var appearance = AppearanceChoice.system.rawValue

    var body: some View {
        Section {
            HStack(spacing: 18) {
                ForEach(AppearanceChoice.allCases) { option in
                    AppearanceCard(choice: option, selected: option == AppearanceChoice(rawValue: appearance) ?? .system) {
                        appearance = option.rawValue
                    }
                }
                Spacer()
            }
            .padding(.vertical, 4)
        } header: { PaneHeading("Appearance") }
    }
}

/// The ring round a chosen picture, set a little off it as macOS's own: drawn on the edge, a white ring was lost on the
/// Light picture.
struct ChoiceRing: ViewModifier {
    let selected: Bool
    /// Watched, so the ring changes the moment the setting does.
    @AppStorage(Prefs.useMacAccent) private var useMac = false

    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.separator, lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder((useMac ? Color.accentColor : .primary).opacity(0.9), lineWidth: 2)
                .padding(-4)
                .opacity(selected ? 1 : 0))
            .animation(Motion.contentHover, value: selected)
    }
}

/// A picture of a window in each look, in Tab layout's card (LayoutCard's size, corners and outline).
private struct AppearanceCard: View {
    let choice: AppearanceChoice
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    switch choice {
                    case .light: MiniWindow(dark: false)
                    case .dark: MiniWindow(dark: true)
                    case .system:
                        // Light on the left, dark on the right, as macOS draws Auto.
                        MiniWindow(dark: false)
                        MiniWindow(dark: true).mask(HStack(spacing: 0) { Color.clear; Color.black })
                    }
                }
                .frame(width: 128, height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .modifier(ChoiceRing(selected: selected))
                Text(choice.label).font(.callout)
            }
        }
        .buttonStyle(.press)
        .accessibilityLabel(choice.spoken)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// A small window in light or dark, whatever the Mac is set to: toolbar, tabs and a page.
private struct MiniWindow: View {
    let dark: Bool

    var body: some View {
        let frame = Color(white: dark ? 0.17 : 0.96)
        let bar = Color(white: dark ? 0.30 : 0.84)
        let page = Color(white: dark ? 0.11 : 1)
        let text = Color(white: dark ? 0.32 : 0.82)
        ZStack(alignment: .topLeading) {
            frame
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    HStack(spacing: 2.5) {
                        Circle().fill(.red).frame(width: 5)
                        Circle().fill(.yellow).frame(width: 5)
                        Circle().fill(.green).frame(width: 5)
                    }
                    Capsule().fill(bar).frame(height: 6)
                }
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { i in
                        Capsule().fill(i == 0 ? Color(white: dark ? 0.56 : 0.60) : bar).frame(height: 5)
                    }
                }
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(page)
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 3) {
                            Capsule().fill(text).frame(width: 44, height: 4)
                            Capsule().fill(text).frame(width: 70, height: 3)
                            Capsule().fill(text).frame(width: 58, height: 3)
                        }
                        .padding(6)
                    }
            }
            .padding(7)
        }
        .accessibilityHidden(true)
    }
}

// MARK: Force Field › Your filter lists

/// When the lists were last downloaded, how many rules are in force, and Update Now.
struct BlockListStatusRow: View {
    @ObservedObject var blocker: ContentBlocker
    @State private var updating = false

    var body: some View {
        let summary = BlockListSummary(lists: blocker.lists)
        let canUpdate = !BlockListSummary.refreshable(blocker.lists).isEmpty
        SettingRow(symbol: "checkmark.shield.fill", color: .green, title: summary.rulesLine,
                   detail: summary.updatedLine() ?? "No filter lists yet") {
            HStack(spacing: 8) {
                if updating && blocker.isWorking {
                    ProgressView().controlSize(.small).accessibilityLabel("Updating filter lists")
                }
                Button(updating && blocker.isWorking ? "Updating…" : "Update Now") {
                    updating = true
                    withAnimation(Motion.contentSmooth) { _ = blocker.updateAllListsNow() }
                }
                .disabled(blocker.isWorking || !canUpdate)
                .accessibilityHint("Downloads your web filter lists again")
            }
        }
        .onChange(of: blocker.isWorking) { _, working in if !working { updating = false } }
    }
}

// MARK: Privacy & Security › Reset

struct ResetUfolioSection: View {
    var body: some View {
        Section {
            LabeledContent {
                Button("Reset Ufolio…") { ResetUfolio.confirm(in: NSApp.keyWindow) }
                    .buttonStyle(UfolioButtonStyle())
                    .accessibilityHint("Asks twice before clearing anything")
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reset Ufolio")
                    Text("History, website data, settings, open tabs, bookmarks, Orbits and extensions go, and Ufolio reopens as new. You choose whether The Vault (passwords, cards and the rest) goes too.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
