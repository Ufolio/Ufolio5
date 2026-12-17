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
    @State private var pairingNow = false
    @State private var turningOn = false
    @State private var confirmingStartOver = false
    @State private var removing: UfolioSync.Device?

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
        // Here, not on the pairing part: the Macs list (where you remove one) shows only when
        // pairing doesn't, so its minus button asked a question nothing was there to show.
        .alert(removing.map(UfolioSync.removeTitle) ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { device in
            Button("Remove", role: .destructive) { sync.forget(device) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text(UfolioSync.removeMessage) }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            SyncBadge(status: sync.isOn ? sync.status : .off)
            VStack(alignment: .leading, spacing: 1) {
                Text("Ufolio Sync").font(.system(size: 14, weight: .semibold))
                // Ticks while the panel is open: "Up to date · 1 minute ago" used to stay as it was when it opened.
                TimelineView(.periodic(from: .now, by: 30)) { _ in Text(sync.isOn ? sync.statusText : "Off") }
                    .font(.system(size: 12))
                    .foregroundStyle(isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 4)
            if sync.isOn {
                PanelIconButton(symbol: "arrow.clockwise", help: "Sync Now") { Task { await sync.syncNow() } }
                    .disabled(sync.status == .syncing)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .guardCard(radius: 16)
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
            // The iCloud lock in a soft halo of frosted light.
            ZStack {
                Circle().fill(RadialGradient(colors: [Color.blue.opacity(0.32), .clear], center: .center, startRadius: 4, endRadius: 46))
                    .frame(width: 92, height: 92)
                Image(systemName: "lock.icloud.fill")
                    .font(.system(size: 30, weight: .regular))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, LinearGradient(colors: [Color(red: 0.42, green: 0.68, blue: 1), .blue], startPoint: .top, endPoint: .bottom))
                    .frame(width: 60, height: 60)
                    .modifier(PanelGlass(shape: Circle(), lit: true))
            }
            .frame(height: 76)
            .accessibilityHidden(true)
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
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PanelButtonStyle(prominent: true, height: 36))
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
            HStack(spacing: 8) {
                TextField("XXXX-XXXX-XXXX-XXXX", text: $typedCode)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .modifier(PanelGlass(shape: RoundedRectangle(cornerRadius: 9, style: .continuous), lit: true))
                    .onSubmit { if canPair { pair() } }
                    .onChange(of: typedCode) { wrongCode = false }   // not still saying a code you've since fixed was wrong
                // Says it's working while iCloud is slow (it was only greyed).
                Button(pairingNow ? "Pairing…" : "Pair", action: pair)
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .disabled(!canPair)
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
        .buttonStyle(PanelButtonStyle(height: 26))
        .padding(.horizontal, 4)
        .alert("Set up a new Sync?", isPresented: $confirmingStartOver) {
            Button("Set Up New Sync", role: .destructive) { Task { await sync.startOver() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Ufolio starts Sync afresh from this Mac with a new pairing code. Your other Macs keep everything they have, and sync again once you enter the new code on them.")
        }
    }

    /// A whole code, as Settings › Sync checks it: Return on a half-typed one called it wrong, and Pair
    /// pressed twice while iCloud was slow paired twice.
    private var canPair: Bool { !pairingNow && SyncLock.normalized(typedCode) != nil }

    private func pair() {
        pairingNow = true
        Task {
            wrongCode = !(await sync.pair(with: typedCode))
            if !wrongCode { typedCode = "" }
            pairingNow = false
        }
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
            .buttonStyle(PanelButtonStyle())
        }
        .padding(12)
        .guardCard()
    }

    // MARK: Devices

    private var devices: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Your Macs")
            if !sync.devices.contains(where: { !$0.isThisMac }) {   // this Mac is always listed
                Text("Turn on Sync on your other Macs with this pairing code: \(SyncLock.code ?? "…")")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.bottom, 10)
            } else {
                ForEach(sync.devices) { device in
                    DeviceRow(device: device) { removing = device }
                    if device.id != sync.devices.last?.id { Divider().padding(.leading, 48) }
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
            PanelIconButton(symbol: "gearshape.fill", help: "Sync Settings", action: onSettings)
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
            Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: status == .syncing && !Motion.reduced)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 36, height: 36)
        .shadow(color: tint.opacity(0.4), radius: 5, y: 1)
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
        LinearGradient(colors: [tint.mix(with: .white, by: 0.22), tint], startPoint: .top, endPoint: .bottom)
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
                SymbolTile(symbol: device.laptop ? "laptopcomputer" : "desktopcomputer", tint: device.isThisMac ? .blue : .gray)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(device.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        if device.isThisMac {
                            Text("This Mac").font(.system(size: 10, weight: .semibold)).foregroundStyle(.blue)
                                .padding(.horizontal, 6).frame(height: 16)
                                .background(Capsule().fill(Color.blue.opacity(0.15)))
                        }
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { _ in Text(detail) }.font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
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
        // This Mac's own tabs aren't listed (it always read "0 tabs"): when it last synced instead.
        if device.isThisMac { return "Synced \(device.seen.formatted(.relative(presentation: .named)))" }
        let tabs = device.tabs.count == 1 ? "1 tab" : "\(device.tabs.count) tabs"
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
            SymbolTile(symbol: symbol, tint: tint)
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
