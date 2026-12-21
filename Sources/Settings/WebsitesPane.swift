import SwiftUI

/// Settings › Websites: the sites you've let use (or kept from) your camera and microphone, and
/// what sites you haven't answered get. Follows the front window's profile, as Orbits do.
struct WebsitesPane: View {
    /// Counts browser windows coming to the front: read below, so the pane looks again at whose
    /// window is in front (it kept showing, and changing, the profile it first opened with).
    @State private var frontChanges = 0

    var body: some View {
        let _ = frontChanges
        let space = AppDelegate.shared?.frontNormalWindow?.space ?? .personal
        WebsitesSections(store: space.permissions, profile: profileNote(space))
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification)) { _ in
                // Not with Settings closed (its panes stay alive): every window you clicked rebuilt it unseen.
                if SettingsWindow.model.isOpen { frontChanges += 1 }
            }
    }
}

private struct WebsitesSections: View {
    @ObservedObject var store: SitePermissionStore
    /// "Showing your … profile." when there's more than one.
    let profile: String?
    @State private var kind = PermissionKind.camera

    private var rows: [(requester: PermissionRequester, answer: PermissionAnswer)] {
        (store.answers[kind] ?? [:]).map { ($0.key, $0.value) }
            .sorted { $0.requester.displayName.localizedStandardCompare($1.requester.displayName) == .orderedAscending }
    }

    private var noun: String { kind.noun }

    var body: some View {
        SettingsPage(pane: .websites) {
            Section {
                Picker("Permission", selection: $kind) {
                    Text("Camera").tag(PermissionKind.camera)
                    Text("Microphone").tag(PermissionKind.microphone)
                    Text("Location").tag(PermissionKind.location)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 340)
                .frame(maxWidth: .infinity)
            }
            Section {
                let listed = rows   // gathered and sorted once a redraw (it was twice)
                if listed.isEmpty {
                    EmptyNote("Sites that ask to use your \(noun) will appear here.")
                } else {
                    ForEach(listed, id: \.requester) { row in
                        SiteRow(requester: row.requester, answer: Binding(
                            get: { row.answer },
                            set: { answer in withAnimation(Motion.contentSmooth) { store.set(answer, kind, for: row.requester) } }))
                        .contextMenu {
                            Button("Remove") { withAnimation(Motion.contentSmooth) { store.set(.ask, kind, for: row.requester) } }
                        }
                        // Within reach of VoiceOver too: only a right-click offered it.
                        .accessibilityAction(named: "Remove") { store.set(.ask, kind, for: row.requester) }
                    }
                }
            }
            Section {
                Picker("When visiting other websites", selection: Binding(
                    // Allow isn't a choice here (a hand-edited or older file can hold it): Ask, the nearest, rather than a blank picker.
                    get: { let chosen = store.defaults[kind] ?? .ask; return chosen == .allow ? .ask : chosen },
                    set: { store.defaults[kind] = $0 == .ask ? nil : $0 })) {
                    Text("Ask").tag(PermissionAnswer.ask)
                    Text("Deny").tag(PermissionAnswer.deny)
                }
            } footer: {
                if let profile { Text(profile).foregroundStyle(.secondary) }
            }
        }
        .animation(Motion.contentSmooth, value: kind)
    }
}

private struct SiteRow: View {
    let requester: PermissionRequester
    @Binding var answer: PermissionAnswer

    private var icon: NSImage {
        URL(string: requester.origin).flatMap { Favicons.shared.icon(for: $0) } ?? Favicons.placeholder
    }

    var body: some View {
        Picker(selection: $answer) {
            Text("Ask").tag(PermissionAnswer.ask)
            Text("Allow").tag(PermissionAnswer.allow)
            Text("Deny").tag(PermissionAnswer.deny)
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: Design.Radius.favicon, style: .continuous))
                    .accessibilityHidden(true)
                Text(requester.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}
