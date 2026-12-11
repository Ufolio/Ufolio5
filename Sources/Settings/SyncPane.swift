import SwiftUI

/// Settings › Sync: on or off, the pairing code, what syncs, and your Macs with their open tabs.
struct SyncPane: View {
    @ObservedObject private var sync = UfolioSync.shared
    @State private var typedCode = ""
    @State private var wrongCode = false
    @State private var confirmOff = false

    var body: some View {
        SettingsPage(pane: .sync) {
            Section {
                LabeledContent {
                    if sync.isOn {
                        Button("Sync Now") { Task { await sync.syncNow() } }
                            .disabled(sync.status == .syncing)
                    } else {
                        Button("Turn On") { Task { await sync.turnOn() } }
                            .buttonStyle(.borderedProminent)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ufolio Sync")
                        Text(sync.isOn ? sync.statusText : "Nothing leaves your Macs except through your own iCloud Drive, sealed with a code only your Macs have.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                if sync.isOn {
                    Button("Turn Off Sync…", role: .destructive) { confirmOff = true }
                        .buttonStyle(.link)
                }
            }

            if sync.isOn && sync.status == .needsCode {
                Section {
                    TextField("Pairing code", text: $typedCode, prompt: Text("XXXX-XXXX-XXXX-XXXX"))
                        .font(.body.monospaced())
                        .onSubmit(pair)
                    HStack {
                        if wrongCode { Text("That code didn’t match. Check it on your other Mac.").foregroundStyle(.red) }
                        Spacer()
                        Button("Pair This Mac", action: pair).disabled(typedCode.count < 16)
                    }
                } header: {
                    Text("Pair this Mac")
                } footer: {
                    Text("On a Mac that already syncs, open Settings › Sync to see its pairing code.").foregroundStyle(.secondary)
                }
            }

            if sync.isOn, let code = SyncLock.code, sync.status != .needsCode {
                Section {
                    LabeledContent("Pairing code") {
                        Text(code).font(.body.monospaced()).textSelection(.enabled)
                    }
                } footer: {
                    Text("Type this on your other Macs to sync them. Keep it to yourself: it unlocks your synced data.")
                        .foregroundStyle(.secondary)
                }
            }

            Section("What syncs") {
                ForEach(SyncKind.allCases) { kind in
                    SettingToggle(title: kind.title, detail: kind.detail, isOn: Binding(get: { sync.syncs(kind) }, set: { sync.setSyncs(kind, $0) }))
                }
            }

            if sync.isOn && !sync.devices.isEmpty {
                Section("Your Macs") {
                    ForEach(sync.devices) { device in
                        DisclosureGroup {
                            if device.tabs.isEmpty {
                                Text(device.isThisMac ? "This Mac" : "No open tabs").foregroundStyle(.secondary)
                            }
                            ForEach(device.tabs, id: \.self) { tab in
                                Button(tab.title.isEmpty ? tab.url.absoluteString : tab.title) {
                                    AppDelegate.shared?.frontNormalWindow?.openTab(tab.url, select: true)
                                }
                                .buttonStyle(.link)
                                .help(tab.url.absoluteString)
                            }
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name + (device.isThisMac ? " (this Mac)" : ""))
                                    Text(device.seen.formatted(.relative(presentation: .named))).font(.callout).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: device.laptop ? "laptopcomputer" : "desktopcomputer")
                            }
                        }
                        .contextMenu {
                            if !device.isThisMac { Button("Remove “\(device.name)”", role: .destructive) { sync.forget(device) } }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Turn off Ufolio Sync?", isPresented: $confirmOff) {
            Button("Turn Off") { sync.turnOff(removeThisMac: false) }
            Button("Turn Off and Remove This Mac", role: .destructive) { sync.turnOff(removeThisMac: true) }
        } message: {
            Text("Everything stays on this Mac. Removing it also takes this Mac’s copy out of iCloud Drive.")
        }
    }

    private func pair() {
        Task {
            wrongCode = !(await sync.pair(with: typedCode))
            if !wrongCode { typedCode = "" }
        }
    }
}
