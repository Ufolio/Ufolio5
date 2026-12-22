import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Extensions: what's added, with switches; add more from the Chrome Web Store, a file or
/// folder, the Chrome extensions already in your other browsers, or the Safari extensions on this Mac.
struct ExtensionsPane: View {
    @ObservedObject private var store = ExtensionStore.shared
    @State private var webStoreLink = ""
    @State private var askingLink = false
    @State private var safari: [SafariExtensionInfo] = []
    @State private var chrome: [ChromeExtensionInfo] = []
    /// Add All going through the Chrome list, one by one.
    @State private var addingAll = false
    /// Removing asks first: its files were deleted at once, from a right-click.
    @State private var removing: InstalledExtension?
    /// The Safari and Chrome extensions on this Mac are being looked for.
    @State private var looking = false

    var body: some View {
        SettingsPage(pane: .extensions) {
            if !ExtensionStore.isSupported {
                Section { Text("Extensions need macOS 15.4 or later.").foregroundStyle(.secondary) }
            }
            Section {
                if store.installed.isEmpty {
                    EmptyNote("No extensions yet.")
                }
                ForEach(store.installed) { ext in
                    // Kept in the extensions' own file, not settings: "Saved" is told itself.
                    Toggle(isOn: Binding(get: { ext.enabled }, set: { store.setEnabled(ext, $0); SettingsWindow.model.saved += 1 })) {
                        HStack(spacing: 10) {
                            ExtensionIcon(ext: ext)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ext.name)
                                // No "Version " left hanging for an extension that gives none.
                                let about = [ext.version.isEmpty ? nil : "Version \(ext.version)", ext.isSafari ? "Safari extension" : nil]
                                    .compactMap { $0 }.joined(separator: " · ")
                                if !about.isEmpty { Text(about).font(.callout).foregroundStyle(.secondary) }
                                if #available(macOS 15.4, *), ext.enabled, ExtensionManager.isCreated {
                                    ExtensionProblem(id: ext.id, manager: .shared)
                                }
                            }
                        }
                    }
                    .toggleStyle(.switch)
                    .switchTint()
                    .controlSize(.small)
                    // Not while an install is running: it reads this list after its awaits.
                    .disabled(store.isWorking)
                    .contextMenu {
                        Button("Remove “\(ext.name)”…", role: .destructive) { removing = ext }.disabled(store.isWorking)
                    }
                    // Within reach of VoiceOver and the keyboard too: only a right-click offered it.
                    .accessibilityAction(named: "Remove") { if !store.isWorking { removing = ext } }
                }
                HStack {
                    Button("Add from Chrome Web Store…") { askForLink() }
                    Button("Add from File…") { addFile() }
                    Spacer()
                    if store.isWorking { ProgressView().controlSize(.small).accessibilityLabel("Adding extension") }
                }
                .disabled(!ExtensionStore.isSupported || store.isWorking)
                if let status = store.status {
                    Label(status, systemImage: store.statusIsError ? "exclamationmark.triangle.fill" : (store.isWorking ? "arrow.down.circle" : store.statusIsAdded ? "checkmark.circle.fill" : "info.circle"))
                        .font(.callout)
                        .foregroundStyle(store.statusIsError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .transition(.opacity)
                }
            } header: {
                PaneHeading("Your extensions")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text("Right-click an extension to remove it. Its button lives under the puzzle piece in the toolbar.")
                    Spacer()
                    // The store's own pages offer to add an extension as you look at it.
                    Button("Browse the Chrome Web Store") {
                        LibraryWindow.open(URL(string: "https://chromewebstore.google.com/category/extensions")!, newTab: true)
                    }
                    .buttonStyle(.link)
                }
                .foregroundStyle(.secondary)
            }
            let fromChrome = chrome.filter { info in !store.installed.contains { $0.id == info.id } }
            if !fromChrome.isEmpty, ExtensionStore.isSupported {
                Section {
                    ForEach(fromChrome) { info in
                        SettingRow(title: info.name, detail: "In " + ListFormatter.localizedString(byJoining: info.browsers)) {
                            Button("Add") { Task { await store.install(fromWebStore: info.id) } }
                                .disabled(store.isWorking)
                                .accessibilityLabel("Add \(info.name)")
                        }
                        .modifier(LeadingIcon(png: info.icon))
                    }
                } header: {
                    HStack {
                        Text("From your other browsers")
                        Spacer()
                        if fromChrome.count > 1 {
                            Button(addingAll ? "Adding…" : "Add All") { addAll(fromChrome) }
                                .controlSize(.small)
                                .disabled(store.isWorking || addingAll)
                        }
                    }
                } footer: {
                    Text("Chrome Web Store extensions you have in another browser. Each is added fresh from the Web Store, and asks first.")
                        .foregroundStyle(.secondary)
                }
            }
            let available = safari.filter { info in info.kind == .webExtension && !store.installed.contains { $0.id == "safari-\(info.bundleID)" } }
            if !available.isEmpty, ExtensionStore.isSupported {   // as the list above: Add could only fail
                Section {
                    ForEach(available) { info in
                        LabeledContent {
                            Button("Add") { Task { await store.install(safari: info) } }.disabled(store.isWorking)
                                .accessibilityLabel("Add \(info.name)")   // every row's button was read as a bare "Add"
                        } label: {
                            HStack(spacing: 10) {
                                Image(nsImage: Self.appIcon(info.appURL))
                                    .resizable().interpolation(.high).frame(width: 26, height: 26).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(info.name)
                                    Text("From \(info.appName)").font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Safari extensions on this Mac")
                }
            }
        }
        .task { await lookAround() }
        .animation(.easeOut(duration: 0.2), value: store.status)
        // Looked for again when you come back to Ufolio: an app installed meanwhile (from the App Store,
        // say) didn't show its Safari extension here until Settings was opened afresh.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard SettingsWindow.model.isOpen else { return }   // the pane stays alive behind a closed Settings
            Task { await lookAround() }
        }
        .ask(about: $removing) { ext in
            .delete("Remove “\(ext.name)”?", ext.isSafari ? "It stays on your Mac in its app, and you can add it again here."
                                                         : "Its files are deleted from Ufolio. You can add it again from where you found it.",
                    button: "Remove", symbol: "puzzlepiece.extension.fill") {
                // Not if an install has started since it asked (Add All's next one): an install reads the list after its awaits.
                if !store.isWorking { store.remove(ext) }
            }
        }
        .ask($askingLink) {
            Ask(title: "Add from the Chrome Web Store",
                message: "Open the extension’s page in the Chrome Web Store, copy its address and paste it here.",
                symbol: "puzzlepiece.extension.fill",
                field: .init(placeholder: "https://chromewebstore.google.com/detail/…", text: $webStoreLink),
                answers: [.init(title: "Add") {
                    let link = webStoreLink
                    webStoreLink = ""
                    Task { await store.install(fromWebStore: link) }
                }],
                cancelled: { webStoreLink = "" })
        }
    }

    /// An app's icon, asked of Launch Services once per app: the pane redraws at every step of an install, and
    /// each Safari row asked again each time.
    @MainActor private static let appIcons = NSCache<NSString, NSImage>()
    @MainActor private static func appIcon(_ app: URL) -> NSImage {
        if let icon = appIcons.object(forKey: app.path as NSString) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        appIcons.setObject(icon, forKey: app.path as NSString)
        return icon
    }

    /// The Safari extensions in your apps, and the Chrome ones in your other browsers.
    private func lookAround() async {
        // One look at a time: switching apps back and forth started a scan of every browser's extensions each time,
        // and an older, slower one could land after a newer one.
        guard !looking else { return }
        looking = true
        defer { looking = false }
        async let found = Task.detached { SafariExtensionFinder.find() }.value
        async let others = Task.detached { ChromeExtensionFinder.find() }.value
        (safari, chrome) = await (found, others)
    }

    /// The link box, filled in already when you've just copied a Web Store link.
    private func askForLink() {
        // Read only where macOS lets Ufolio read it freely: otherwise this click brought up macOS's
        // “allow paste” prompt though you hadn't pasted anything. The field takes ⌘V as ever.
        var mayRead = true
        if #available(macOS 15.4, *) { mayRead = NSPasteboard.general.accessBehavior == .alwaysAllow }
        let copied = mayRead ? (NSPasteboard.general.string(forType: .string) ?? "") : ""
        webStoreLink = WebStoreLink.id(from: copied) != nil ? copied.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        askingLink = true
    }

    /// Each in turn, each asking first as it does alone; a Cancel skips that one and goes on.
    private func addAll(_ list: [ChromeExtensionInfo]) {
        addingAll = true
        Task {
            for info in list where !store.installed.contains(where: { $0.id == info.id }) {
                await store.install(fromWebStore: info.id)
            }
            addingAll = false
        }
    }

    /// A .crx or .zip, as Chrome extensions are saved, or an unpacked folder (a developer's).
    private func addFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .zip] + [UTType(filenameExtension: "crx")].compactMap { $0 }
        panel.prompt = "Add"
        panel.message = "Choose a .crx or .zip file, or the folder that holds an extension’s manifest.json."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            Task { await store.install(fromFolder: url) }
        } else {
            Task { await store.install(fromFile: url) }
        }
    }
}

/// An extension's own icon once it's running, or a coloured tile until then (and for one switched off).
private struct ExtensionIcon: View {
    let ext: InstalledExtension
    var body: some View {
        // Only once extensions have started: asking `shared` here started WebKit's extension system just to draw a tile.
        if #available(macOS 15.4, *), ExtensionManager.isCreated { RunningExtensionIcon(ext: ext, manager: .shared) } else { Self.tile(ext) }
    }
    static func tile(_ ext: InstalledExtension) -> some View {
        IconTile(symbol: ext.isSafari ? "safari.fill" : "puzzlepiece.extension.fill", color: ext.isSafari ? .blue : .orange, size: 26)
    }
}

/// Follows the extensions running: one switched on starts a moment later, and kept its plain tile until the pane next redrew.
@available(macOS 15.4, *)
private struct RunningExtensionIcon: View {
    let ext: InstalledExtension
    @ObservedObject var manager: ExtensionManager
    var body: some View {
        if let image = manager.contexts[ext.id]?.webExtension.icon(for: CGSize(width: 52, height: 52)) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: 26, height: 26).accessibilityHidden(true)
        } else {
            ExtensionIcon.tile(ext)
        }
    }
}

/// Why one that's switched on isn't running (a Safari extension whose app has gone, say): its switch said on, and nothing more.
@available(macOS 15.4, *)
private struct ExtensionProblem: View {
    let id: String
    @ObservedObject var manager: ExtensionManager
    var body: some View {
        if let problem = manager.problems[id] { Text("Couldn’t start: \(problem)").font(.callout).foregroundStyle(.red) }
    }
}

/// An icon from PNG data before a row (a coloured tile when there's none).
private struct LeadingIcon: ViewModifier {
    let png: Data?
    /// Decoded once: the pane redraws at every step of an install, and each row's PNG was decoded again each time.
    @MainActor private static let decoded = NSCache<NSData, NSImage>()
    @MainActor private var image: NSImage? {
        guard let png else { return nil }
        if let image = Self.decoded.object(forKey: png as NSData) { return image }
        guard let image = NSImage(data: png) else { return nil }
        Self.decoded.setObject(image, forKey: png as NSData)
        return image
    }
    func body(content: Content) -> some View {
        HStack(spacing: 10) {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).frame(width: 26, height: 26).accessibilityHidden(true)
            } else {
                IconTile(symbol: "puzzlepiece.extension.fill", color: .orange, size: 26)
            }
            content
        }
    }
}
