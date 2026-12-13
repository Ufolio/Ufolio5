import AppKit
import SwiftUI

/// The Sync pop-up, from its toolbar button beside Force Field: whether Sync is on and up to date,
/// your Macs, and what syncs. The same cards and type as the Force Field pop-up, so the two
/// buttons read as a pair.
struct SyncPanel: View {
    @ObservedObject var sync = UfolioSync.shared
    var onSettings: () -> Void = {}

    @State private var typedCode = ""
    @State private var wrongCode = false
    @State private var turningOn = false
    @State private var confirmingStartOver = false
    @State private var removing: UfolioSync.Device?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 10) {
            header
            if !sync.isOn {
                welcome
            } else if sync.status == .needsCode {
                pairing
            } else if sync.status == .needsICloud {
                iCloudMissing
            } else {
                devices
                kinds
            }
            footer
        }
        .padding(14)
        .frame(width: 340)
        .animation(Motion.smooth, value: sync.isOn)
        .animation(Motion.smooth, value: sync.status)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            SyncBadge(status: sync.isOn ? sync.status : .off)
            VStack(alignment: .leading, spacing: 1) {
                Text("Ufolio Sync").font(.system(size: 14, weight: .semibold))
                Text(sync.isOn ? sync.statusText : "Off")
                    .font(.system(size: 12))
                    .foregroundStyle(isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 4)
            if sync.isOn {
                Button {
                    Task { await sync.syncNow() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .contentShape(Circle())
                }
                .buttonStyle(.pop)
                .foregroundStyle(.secondary)
                .background(Circle().fill(Color.primary.opacity(0.06)))
                .disabled(sync.status == .syncing)
                .help("Sync Now")
                .accessibilityLabel("Sync Now")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .guardCard()
    }

    private var isProblem: Bool {
        switch sync.status {
        case .failed, .needsICloud, .needsCode, .paused: sync.isOn
        default: false
        }
    }

    // MARK: Off

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.icloud.fill")
                .font(.system(size: 38, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.blue)
                .padding(.top, 6)
            Text("Your Ufolio on every Mac")
                .font(.system(size: 15, weight: .semibold))
            Text("Bookmarks, history, open tabs and settings, kept the same on all your Macs through your own iCloud Drive. Sealed with a key only your Macs have: no account, and no one else can read it.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                turningOn = true
                Task { await sync.turnOn(); turningOn = false }
            } label: {
                Text(turningOn ? "Turning On…" : "Turn On Sync")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(turningOn)
            .padding(.bottom, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .guardCard()
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }

    // MARK: Needs a code or iCloud

    /// This Mac found Sync already set up in your iCloud Drive: join it with the code, or start a
    /// new Sync, or turn Sync off here.
    @ViewBuilder private var pairing: some View {
        if !sync.macsInCloud.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(sync.macsInCloud.count == 1 ? "1 Mac already syncs" : "\(sync.macsInCloud.count) Macs already sync")
                ForEach(Array(sync.macsInCloud.prefix(5).enumerated()), id: \.offset) { _, seen in
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer").font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Mac").font(.system(size: 13, weight: .medium))
                            Text("Synced \(seen.formatted(.relative(presentation: .named)))").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .accessibilityElement(children: .combine)
                }
                Text("Their names show once this Mac is paired.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 10)
            }
            .guardCard()
        }
        VStack(alignment: .leading, spacing: 8) {
            Label("Pair this Mac", systemImage: "key.fill").font(.system(size: 13, weight: .semibold))
            Text("Enter the pairing code shown in Ufolio Sync on one of your other Macs.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("XXXX-XXXX-XXXX-XXXX", text: $typedCode)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))
                    .onSubmit(pair)
                Button("Pair", action: pair).disabled(typedCode.filter { $0.isLetter || $0.isNumber }.count < 16)
            }
            if wrongCode {
                Text("That code doesn’t match. Check it on your other Mac.")
                    .font(.system(size: 11)).foregroundStyle(.red)
            }
        }
        .padding(12)
        .guardCard()
        HStack {
            Button("Set Up New Sync…") { confirmingStartOver = true }
            Spacer()
            Button("Turn Off Sync") { sync.turnOff(removeThisMac: false) }
        }
        .controlSize(.small)
        .padding(.horizontal, 4)
        .alert(removing.map(UfolioSync.removeTitle) ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { device in
            Button("Remove", role: .destructive) { sync.forget(device) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text(UfolioSync.removeMessage) }
        .alert("Set up a new Sync?", isPresented: $confirmingStartOver) {
            Button("Set Up New Sync", role: .destructive) { Task { await sync.startOver() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Ufolio starts Sync afresh from this Mac with a new pairing code. Your other Macs keep everything they have, and sync again once you enter the new code on them.")
        }
    }

    private func pair() {
        Task { wrongCode = !(await sync.pair(with: typedCode)) }
    }

    private var iCloudMissing: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("iCloud Drive is off", systemImage: "exclamationmark.icloud").font(.system(size: 13, weight: .semibold))
            Text("Sync keeps its sealed files in your iCloud Drive. Turn it on in System Settings, then come back.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open iCloud Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings") { NSWorkspace.shared.open(url) }
            }
        }
        .padding(12)
        .guardCard()
    }

    // MARK: Devices

    private var devices: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Your Macs")
            if sync.devices.isEmpty {
                Text("Turn on Sync on your other Macs with this pairing code: \(SyncLock.code ?? "…")")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.bottom, 10)
            } else {
                ForEach(sync.devices) { device in
                    DeviceRow(device: device) { removing = device }
                    if device.id != sync.devices.last?.id { Divider().padding(.leading, 50) }
                }
                .padding(.bottom, 4)
            }
        }
        .guardCard()
    }

    // MARK: What syncs

    private var kinds: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Sync")
            ForEach(SyncKind.allCases) { kind in
                KindRow(kind: kind, isOn: Binding(get: { sync.syncs(kind) }, set: { sync.setSyncs(kind, $0) }))
            }
            KindRow(symbol: "key.fill", tint: .gray, title: "Passwords & AutoFill",
                    detail: "Never synced: passwords stay on this Mac, in Ufolio’s encrypted vault.", isOn: .constant(false))
                .disabled(true)
                .padding(.bottom, 4)
        }
        .guardCard()
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill").font(.system(size: 10, weight: .semibold))
            Text("End-to-end encrypted · AES-256")
                .font(.system(size: 11))
            Spacer()
            Button(action: onSettings) {
                Image(systemName: "gearshape").font(.system(size: 14))
            }
            .buttonStyle(.pop)
            .help("Sync Settings")
            .accessibilityLabel("Sync Settings")
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }
}

// MARK: Pieces

/// The round badge at the top: a cloud whose arrows turn while syncing, and that says when
/// something needs you.
private struct SyncBadge: View {
    let status: UfolioSync.Status

    var body: some View {
        ZStack {
            Circle().fill(gradient)
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: status == .syncing && !Motion.reduced)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 34, height: 34)
        .shadow(color: tint.opacity(0.35), radius: 4, y: 1)
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch status {
        case .off: "icloud"
        case .syncing: "arrow.triangle.2.circlepath"
        case .upToDate: "checkmark.icloud"
        case .needsCode: "key.icloud"
        default: "exclamationmark.icloud"
        }
    }

    private var tint: Color {
        switch status {
        case .off: .gray
        case .syncing, .upToDate: .blue
        default: .orange
        }
    }

    private var gradient: LinearGradient {
        LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .top, endPoint: .bottom)
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
    }
}

private struct DeviceRow: View {
    let device: UfolioSync.Device
    /// Asks to remove this Mac (never offered for this one).
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: device.laptop ? "laptopcomputer" : "desktopcomputer")
                    .font(.system(size: 17))
                    .foregroundStyle(device.isThisMac ? AnyShapeStyle(.blue) : AnyShapeStyle(.secondary))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if !device.isThisMac {
                // Always shown, not on hover only: easy to find, and reachable by keyboard and VoiceOver.
                Button(action: onRemove) {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove from Sync")
                .accessibilityLabel("Remove \(device.name) from Sync")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .contextMenu {
            if !device.isThisMac { Button("Remove from Sync…", role: .destructive, action: onRemove) }
        }
    }

    private var detail: String {
        let tabs = device.tabs.count == 1 ? "1 tab" : "\(device.tabs.count) tabs"
        if device.isThisMac { return "This Mac · \(tabs)" }
        return "\(device.seen.formatted(.relative(presentation: .named))) · \(tabs)"
    }
}

private struct KindRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(symbol: String, tint: Color, title: String, detail: String, isOn: Binding<Bool>) {
        self.symbol = symbol; self.tint = tint; self.title = title; self.detail = detail; _isOn = isOn
    }

    init(kind: SyncKind, isOn: Binding<Bool>) {
        let look: (String, Color) = switch kind {
        case .bookmarks: ("book.fill", .blue)
        case .history: ("clock.fill", .orange)
        case .tabs: ("square.on.square.fill", .indigo)
        case .settings: ("gearshape.fill", .gray)
        }
        self.init(symbol: look.0, tint: look.1, title: kind.title, detail: kind.detail, isOn: isOn)
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.gradient))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: $isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
                .accessibilityLabel(title)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}
