import AppKit
import SwiftUI

/// Settings › Extensions: what's added, with switches; add more from the Chrome Web Store, a
/// folder, or the Safari extensions already on this Mac.
struct ExtensionsPane: View {
    @ObservedObject private var store = ExtensionStore.shared
    @State private var webStoreLink = ""
    @State private var askingLink = false
    @State private var safari: [SafariExtensionInfo] = []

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
                    Toggle(isOn: Binding(get: { ext.enabled }, set: { store.setEnabled(ext, $0) })) {
                        HStack(spacing: 10) {
                            IconTile(symbol: ext.isSafari ? "safari.fill" : "puzzlepiece.extension.fill",
                                     color: ext.isSafari ? .blue : .orange, size: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ext.name)
                                Text("Version \(ext.version)\(ext.isSafari ? " · Safari extension" : "")")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    // Not while an install is running: it reads this list after its awaits.
                    .disabled(store.isWorking)
                    .contextMenu {
                        Button("Remove “\(ext.name)”", role: .destructive) { store.remove(ext) }.disabled(store.isWorking)
                    }
                }
                HStack {
                    Button("Add from Chrome Web Store…") { askingLink = true }
                    Button("Add Unpacked Folder…") { addFolder() }
                    Spacer()
                    if store.isWorking { ProgressView().controlSize(.small) }
                }
                .disabled(!ExtensionStore.isSupported || store.isWorking)
                if let status = store.status {
                    Text(status).font(.callout).foregroundStyle(store.statusIsError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
            } header: {
                Text("Your extensions")
            } footer: {
                Text("Right-click an extension to remove it. Its button lives under the puzzle piece in the toolbar.")
                    .foregroundStyle(.secondary)
            }
            let available = safari.filter { info in info.kind == .webExtension && !store.installed.contains { $0.id == "safari-\(info.bundleID)" } }
            if !available.isEmpty {
                Section {
                    ForEach(available) { info in
                        LabeledContent {
                            Button("Add") { Task { await store.install(safari: info) } }.disabled(store.isWorking)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.name)
                                Text("From \(info.appName)").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Safari extensions on this Mac")
                }
            }
        }
        .task { safari = await Task.detached { SafariExtensionFinder.find() }.value }
        .alert("Add from the Chrome Web Store", isPresented: $askingLink) {
            TextField("https://chromewebstore.google.com/detail/…", text: $webStoreLink)
            Button("Add") {
                let link = webStoreLink
                webStoreLink = ""
                Task { await store.install(fromWebStore: link) }
            }
            Button("Cancel", role: .cancel) { webStoreLink = "" }
        } message: {
            Text("Open the extension’s page in the Chrome Web Store, copy its address and paste it here.")
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add"
        panel.message = "Choose the folder that holds the extension’s manifest.json."
        if panel.runModal() == .OK, let url = panel.url { Task { await store.install(fromFolder: url) } }
    }
}
