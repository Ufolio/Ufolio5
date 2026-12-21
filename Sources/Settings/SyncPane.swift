import SwiftUI

/// Settings › Sync: on or off, the pairing code, what syncs, and your Macs with their open tabs.
struct SyncPane: View {
    @ObservedObject private var sync = UfolioSync.shared
    @State private var typedCode = ""
    @State private var wrongCode = false
    /// A pairing under way (iCloud can be slow): Pair isn't pressed twice.
    @State private var pairingNow = false
    @State private var confirmOff = false
    @State private var confirmingStartOver = false
    @State private var removing: UfolioSync.Device?
    /// The pairing code, read from its file when Sync's state changes (it was read on every redraw).
    @State private var pairingCode: String?

    var body: some View {
        SettingsPage(pane: .sync) {
            Section {
                // Ticks while it's showing: "Up to date · 1 minute ago" stayed as it was.
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    SettingRow(symbol: sync.status.symbol, color: sync.status.color, title: "Ufolio Sync",
                               detail: sync.isOn ? sync.statusText : "Nothing leaves your Macs except through your own iCloud Drive, sealed with a code only your Macs have.") {
                        if sync.isOn {
                            Button("Sync Now") { Task { await sync.syncNow() } }
                                .disabled(sync.status == .syncing)
                        } else {
                            Button("Turn On") { Task { await sync.turnOn() } }
                                .buttonStyle(UfolioButtonStyle(prominent: true))
                        }
                    }
                }
                .animation(Motion.contentSmooth, value: sync.status)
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
                        .onSubmit { if canPair { pair() } }
                        .onChange(of: typedCode) { wrongCode = false }   // not still saying a code you've since fixed was wrong
                    HStack {
                        if wrongCode { Text("That code didn’t match. Check it on your other Mac.").foregroundStyle(.red) }
                        Spacer()
                        // iCloud can be slow: Pair was simply greyed, with no sign anything was happening.
                        if pairingNow { ProgressView().controlSize(.small).accessibilityLabel("Pairing") }
                        Button("Pair This Mac", action: pair).disabled(!canPair)
                    }
                    // Without it, a Mac whose other Macs are gone could only turn Sync off.
                    HStack {
                        Spacer()
                        Button("Set Up New Sync…") { confirmingStartOver = true }
                    }
                } header: {
                    Text("Pair this Mac")
                } footer: {
                    Text("On a Mac that already syncs, open Settings › Sync to see its pairing code.").foregroundStyle(.secondary)
                }
            }

            // Other Macs' files without their pairing: Sync waits for it, and only you can start afresh.
            if sync.isOn && sync.waitingForMacs {
                Section {
                    HStack {
                        Spacer()
                        Button("Set Up New Sync…") { confirmingStartOver = true }
                    }
                } header: {
                    Text("Waiting for your other Macs")
                } footer: {
                    Text("Your other Macs’ files are in iCloud Drive, but not their pairing yet. Open Ufolio on a Mac that already syncs and leave it a few minutes. If you no longer have one, set up a new Sync.").foregroundStyle(.secondary)
                }
            }

            if sync.isOn, let code = pairingCode, sync.status != .needsCode {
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
                    SettingToggle(title: kind.title, detail: kind.detail, symbol: kind.symbol, color: kind.color, isOn: Binding(get: { sync.syncs(kind) }, set: { sync.setSyncs(kind, $0) }))
                }
            }

            if sync.isOn && !sync.devices.isEmpty {
                Section("Your Macs") {
                    ForEach(sync.devices) { device in
                        DisclosureGroup {
                            if device.tabs.isEmpty {
                                // This Mac's own tabs are never listed here: opened, its row said just "This Mac".
                                Text(device.isThisMac ? "This Mac’s own tabs aren’t listed here." : "No open tabs").foregroundStyle(.secondary)
                            }
                            // By place, not by value: the same page open twice on another Mac gave two rows one identity.
                            ForEach(Array(device.tabs.enumerated()), id: \.offset) { _, tab in
                                // A new window if none is open (it did nothing then). Web and file pages only: a synced
                                // file can name any scheme (javascript:, a custom app's), and it was opened as it came.
                                let opens = ["http", "https", "file"].contains(tab.url.scheme?.lowercased() ?? "")
                                Button(tab.title.isEmpty ? tab.url.absoluteString : tab.title) { if opens { LibraryWindow.open(tab.url, newTab: true) } }
                                .buttonStyle(.link)
                                .disabled(!opens)
                                .help(tab.url.absoluteString)
                            }
                            if !device.isThisMac {
                                Button("Remove from Sync…", role: .destructive) { removing = device }
                                    .accessibilityLabel("Remove \(device.name) from Sync")
                            }
                        } label: {
                            // The same tile as every other row here, as System Settings lists your devices.
                            TimelineView(.periodic(from: .now, by: 30)) { _ in
                                SettingRow(symbol: device.laptop ? "laptopcomputer" : "desktopcomputer", color: .gray,
                                           title: device.name + (device.isThisMac ? " (this Mac)" : ""),
                                           detail: device.seen.formatted(.relative(presentation: .named))) { EmptyView() }
                            }
                        }
                        .contextMenu {
                            if !device.isThisMac { Button("Remove from Sync…", role: .destructive) { removing = device } }
                        }
                    }
                }
            }
        }
        .onAppear { pairingCode = SyncLock.code }
        .onChange(of: sync.status) { pairingCode = SyncLock.code }
        .onChange(of: sync.isOn) { pairingCode = SyncLock.code }
        .ask(about: $removing) { device in
            .delete(UfolioSync.removeTitle(device), UfolioSync.removeMessage, button: "Remove") { sync.forget(device) }
        }
        .ask($confirmingStartOver) {
            .delete("Set up a new Sync?", "Ufolio starts Sync afresh from this Mac with a new pairing code. Your other Macs keep everything they have, and sync again once you enter the new code on them.",
                    button: "Set Up New Sync", symbol: "arrow.triangle.2.circlepath") { Task { await sync.startOver() } }
        }
        .ask($confirmOff) {
            Ask(title: "Turn off Ufolio Sync?",
                message: "Everything stays on this Mac. Removing it also takes this Mac’s copy out of iCloud Drive.",
                symbol: "arrow.triangle.2.circlepath",
                answers: [.init(title: "Turn Off") { sync.turnOff(removeThisMac: false) },
                          .init(title: "Turn Off and Remove This Mac", destructive: true) { sync.turnOff(removeThisMac: true) }])
        }
    }

    /// A whole code: counted with its dashes, a code three characters short could be tried (and called wrong).
    private var canPair: Bool { !pairingNow && SyncLock.normalized(typedCode) != nil }

    private func pair() {
        pairingNow = true
        Task {
            wrongCode = !(await sync.pair(with: typedCode))
            if !wrongCode { typedCode = "" }
            pairingNow = false
        }
    }
}

/// Each kind's icon, as Settings shows it elsewhere (Tabs, General) and System Settings' iCloud list does.
private extension SyncKind {
    var symbol: String {
        switch self {
        case .bookmarks: "book.fill"
        case .history: "clock.fill"
        case .tabs: "square.on.square"
        case .settings: "gearshape.fill"
        }
    }
    var color: Color {
        switch self {
        case .bookmarks: .blue
        case .history: .orange
        case .tabs: .teal
        case .settings: .gray
        }
    }
}

/// Sync's state at a glance, before its words: the same tile as the rows below.
private extension UfolioSync.Status {
    var symbol: String {
        switch self {
        case .off: "icloud.slash"
        case .syncing: "arrow.triangle.2.circlepath.icloud.fill"
        case .upToDate: "checkmark.icloud.fill"
        case .needsICloud, .needsCode, .paused: "exclamationmark.icloud.fill"
        case .failed: "xmark.icloud.fill"
        }
    }
    var color: Color {
        switch self {
        case .off: .gray
        case .syncing: .blue
        case .upToDate: .green
        case .needsICloud, .needsCode, .paused: .orange
        case .failed: .red
        }
    }
}
