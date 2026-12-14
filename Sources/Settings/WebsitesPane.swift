import SwiftUI

/// Settings › Websites: the sites you've let use (or kept from) your camera and microphone, and
/// what sites you haven't answered get. Follows the front window's profile, as Orbits do.
struct WebsitesPane: View {
    var body: some View {
        let space = AppDelegate.shared?.frontNormalWindow?.space ?? .personal
        WebsitesSections(store: space.permissions, profile: profileNote(space))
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

    private var noun: String { kind == .camera ? "camera" : "microphone" }

    var body: some View {
        SettingsPage(pane: .websites) {
            Section {
                Picker("Permission", selection: $kind) {
                    Text("Camera").tag(PermissionKind.camera)
                    Text("Microphone").tag(PermissionKind.microphone)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)
                .frame(maxWidth: .infinity)
            }
            Section {
                if rows.isEmpty {
                    EmptyNote("Sites that ask to use your \(noun) will appear here.")
                } else {
                    ForEach(rows, id: \.requester) { row in
                        SiteRow(requester: row.requester, answer: Binding(
                            get: { row.answer },
                            set: { answer in withAnimation(Motion.smooth) { store.set(answer, kind, for: row.requester) } }))
                        .contextMenu {
                            Button("Remove") { withAnimation(Motion.smooth) { store.set(.ask, kind, for: row.requester) } }
                        }
                    }
                }
            }
            Section {
                Picker("When visiting other websites", selection: Binding(
                    get: { store.defaults[kind] ?? .ask },
                    set: { store.defaults[kind] = $0 == .ask ? nil : $0 })) {
                    Text("Ask").tag(PermissionAnswer.ask)
                    Text("Deny").tag(PermissionAnswer.deny)
                }
            } footer: {
                if let profile { Text(profile).foregroundStyle(.secondary) }
            }
        }
        .animation(Motion.smooth, value: kind)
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
                    .accessibilityHidden(true)
                Text(requester.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}
