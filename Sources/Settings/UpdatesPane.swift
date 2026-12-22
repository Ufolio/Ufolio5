import SwiftUI

/// Settings › Updates: this version, checking and installing, and the update channel.
struct UpdatesPane: View {
    @ObservedObject private var updater = Updater.shared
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
                        Text(Self.readable(notes))
                            .font(.system(size: 12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    if let page = updater.releasePage { Link("View on GitHub", destination: page).buttonStyle(.link) }
                } header: { Text("What’s New") }
            }
            Section {
                SettingToggle(title: "Install updates automatically",
                              detail: "Updates always download in the background. With this on, each one installs by itself within 7 days, or when you quit Ufolio. Important security fixes install straight away.",
                              isOn: $autoInstall)
                    .onChange(of: autoInstall) { AutoInstall.shared.review() }
            } header: { Text("Automatic updates") }
            Section {
                // The channel in use: a beta copy follows Beta until you choose (`beta` keeps it live).
                Picker("Update channel", selection: Binding(get: { usesBeta }, set: { wanted in
                    guard wanted != usesBeta else { return }
                    beta = wanted
                    Task { @MainActor in Updater.shared.channelChanged() }
                    // Each channel has its own minimum version: the warning (or the screen over your windows)
                    // stayed as it was for the old channel until the next check, up to 6 hours later.
                    Task { await UpdateGate.shared.check() }
                })) {
                    ForEach(Updater.Channel.allCases) { Text($0.title).tag($0 == .beta) }
                }
            } footer: {
                Text("\((usesBeta ? Updater.Channel.beta : .stable).detail) Every update is checked against Ufolio’s signature and GitHub’s fingerprint before it installs.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Release notes as GitHub writes them, in Markdown: headings, bullets, bold and links. Shown as
    /// they came, the "## " and "**" were printed in the text.
    @MainActor static func readable(_ notes: String) -> AttributedString {
        // Read once per release: the pane redraws at every percent of a download, and parsed them again each time.
        if let last = lastReadable, last.notes == notes { return last.text }
        let lines = notes.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let trimmed = line.drop { $0 == " " }
            // A heading ("## Fixes"), not any line starting with "#" ("#123 fixed" kept its number).
            if let heading = trimmed.range(of: #"^#{1,6} +"#, options: .regularExpression) { return String(trimmed[heading.upperBound...]) }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") { return "• " + trimmed.dropFirst(2) }
            return String(line)
        }
        let text = lines.joined(separator: "\n")
        let parsed = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        // Web links only: the notes come from GitHub, and a javascript:, file: or app link in them opened as any link
        // does, with a click.
        let readable = parsed.transformingAttributes(\.link) { link in
            // And to GitHub only: the notes are shown before the update's signature is checked, so anyone who could
            // publish a release could put a link in Ufolio's own Settings ("re-verify your Vault at…").
            if let url = link.value, !Signing.isOwnPage(url) { link.value = nil }
        }
        lastReadable = (notes, readable)
        return readable
    }
    @MainActor private static var lastReadable: (notes: String, text: AttributedString)?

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
            // Ticks while it's showing ("Last checked 1 minute ago" stayed as it was when the pane opened).
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text(updater.lastChecked.map { "Last checked \($0.formatted(.relative(presentation: .named)))" } ?? "Not checked yet")
            }
            .foregroundStyle(.secondary)
        case .checking:
            Text("Checking for updates…").foregroundStyle(.secondary)
        case .upToDate:
            tinted("Ufolio is up to date", "checkmark.circle.fill", .green)
        case .available(let version):
            tinted("Version \(version) is available", "sparkles", Brand.ink)
        case .downloading(let version, let progress):
            Text("Downloading \(version)… \(Int(progress * 100))%").foregroundStyle(.secondary)
        case .ready(let version):
            // Downloaded again after it couldn't be put in place: said only "ready", as if nothing had gone wrong.
            if updater.installFailed == version, let problem = updater.installProblem {
                tinted(problem, "exclamationmark.triangle.fill", .orange).fixedSize(horizontal: false, vertical: true)
            } else {
                tinted("Version \(version) is ready to install", "arrow.down.circle.fill", Brand.ink)
            }
        case .failed(let message):
            tinted(message, "exclamationmark.triangle.fill", .orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A status line in the primary colour: only its icon carries the colour (green text read poorly).
    private func tinted(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label { Text(text) } icon: { Image(systemName: symbol).foregroundStyle(color) }
    }

    @ViewBuilder private var action: some View {
        switch updater.state {
        case .checking:
            ProgressView().controlSize(.small).accessibilityLabel("Checking for updates")
        case .downloading:
            ProgressView().controlSize(.small).accessibilityLabel("Downloading update")
        case .available:
            Button("Download and Install") { Task { await updater.download() } }
        case .ready:
            // No Return shortcut: Return in Settings' search field restarted Ufolio.
            Button("Install Now") { updater.restartToUpdate() }
        default:
            Button("Check Now") { Task { await updater.check(userInitiated: true) } }
        }
    }
}
