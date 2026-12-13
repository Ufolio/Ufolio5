import SwiftUI

/// Settings › Software Update: this version, checking and installing, and the update channel.
struct UpdatesPane: View {
    @ObservedObject private var updater = Updater.shared
    @AppStorage(Prefs.autoCheckUpdates) private var autoCheck = true
    @AppStorage(Prefs.autoInstallUpdates) private var autoInstall = true
    @AppStorage(Prefs.betaUpdates) private var beta = false

    var body: some View {
        SettingsPage(pane: .updates) {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 56, height: 56)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Ufolio Browser \(updater.currentVersion)")
                            .font(.system(size: 15, weight: .semibold))
                        status
                    }
                    Spacer()
                    action
                }
                .padding(.vertical, 4)
                if case .downloading(_, let progress) = updater.state {
                    ProgressView(value: progress)
                }
            }
            if let notes = updater.releaseNotes, showsRelease {
                Section {
                    ScrollView {
                        Text(notes)
                            .font(.system(size: 12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    if let page = updater.releasePage { Link("View on GitHub", destination: page) }
                } header: { Text("What’s New") }
            }
            Section {
                SettingToggle(title: "Check for updates automatically", isOn: $autoCheck)
                SettingToggle(title: "Download and install updates automatically",
                              detail: "New versions download in the background and install the next time you quit Ufolio.",
                              isOn: $autoInstall)
                    .disabled(!autoCheck)
            } header: { Text("Automatic Updates") }
            Section {
                // The channel in use: a beta copy follows Beta until you choose (`beta` keeps it live).
                Picker("Update channel", selection: Binding(get: { usesBeta }, set: { wanted in
                    guard wanted != usesBeta else { return }
                    beta = wanted
                    Task { await Updater.shared.check(userInitiated: false) }
                })) {
                    ForEach(Updater.Channel.allCases) { Text($0.title).tag($0 == .beta) }
                }
            } footer: {
                Text("\((usesBeta ? Updater.Channel.beta : .stable).detail) Every update is checked against Ufolio’s signature and GitHub’s fingerprint before it installs.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var usesBeta: Bool { _ = beta; return Updater.channel == .beta }

    private var showsRelease: Bool {
        switch updater.state {
        case .available, .downloading, .ready: true
        default: false
        }
    }

    @ViewBuilder private var status: some View {
        switch updater.state {
        case .idle:
            Text(updater.lastChecked.map { "Last checked \($0.formatted(.relative(presentation: .named)))" } ?? "Not checked yet")
                .foregroundStyle(.secondary)
        case .checking:
            Text("Checking for updates…").foregroundStyle(.secondary)
        case .upToDate:
            Label("Ufolio is up to date", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .available(let version):
            Label("Version \(version) is available", systemImage: "sparkles").foregroundStyle(Color.accentColor)
        case .downloading(let version, let progress):
            Text("Downloading \(version)… \(Int(progress * 100))%").foregroundStyle(.secondary)
        case .ready(let version):
            Label("Version \(version) is ready to install", systemImage: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var action: some View {
        switch updater.state {
        case .checking, .downloading:
            ProgressView().controlSize(.small)
        case .available:
            Button("Download and Install") { Task { await updater.download() } }
        case .ready:
            Button("Restart to Update") { updater.restartToUpdate() }
                .keyboardShortcut(.defaultAction)
        default:
            Button("Check Now") { Task { await updater.check(userInitiated: true) } }
        }
    }
}
