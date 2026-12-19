import SwiftUI

/// Settings › Profiles: off until you switch it on. Then Personal plus any profiles you add, each
/// with its own name, icon and colour, and its own history, Favourites, cookies and website data.
struct ProfilesPane: View {
    @AppStorage(Prefs.profilesEnabled) private var enabled = false
    /// Read again after each change (profiles live in UserDefaults, not an observable store), and
    /// when the pane appears rather than each time Settings redraws it.
    @State private var profiles: [Profile] = []
    @State private var editing: Profile?
    @State private var adding = false
    @State private var deleting: Profile?

    var body: some View {
        SettingsPage(pane: .profiles) {
            Section {
                SettingToggle(title: "Use profiles",
                              detail: "Each profile has its own history, Favourites, cookies and website data, and opens in its own windows. Personal is the browser as you know it.",
                              symbol: "person.2.fill", color: .green, isOn: $enabled)
            }
            if enabled {
                Section {
                    ForEach(profiles) { profile in
                        HStack(spacing: 10) {
                            ProfileBadge(profile: profile, size: 26)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(profile.name)
                                if profile.isPersonal {
                                    Text("Extensions and Sync work here").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("New Window") { AppDelegate.shared?.openWindow([BrowserWindowController.newPage(Prefs.newWindowPage)], profile: profile.id) }
                                // Named for its profile: VoiceOver read "New Window" on every row alike.
                                .accessibilityLabel("New Window in \(profile.name)")
                            Button("Edit…") { editing = profile }
                                .accessibilityLabel("Edit \(profile.name)")
                            if !profile.isPersonal {
                                Button("Delete…", role: .destructive) { deleting = profile }
                                    .accessibilityLabel("Delete \(profile.name)")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Profiles")
                } footer: {
                    HStack {
                        Text("File › New Window in Profile, or the profile button in the toolbar, opens a window in any profile.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("New Profile…") { adding = true }
                    }
                }
            }
        }
        .onAppear { profiles = Profiles.all() }
        // A profile added, renamed or deleted from the toolbar's profile button (or by Sync) while this showed, or while
        // Settings was closed (its panes stay alive, so onAppear never came again), wasn't listed until a restart.
        .onChange(of: SettingsWindow.model.isOpen) { _, open in if open { profiles = Profiles.all() } }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            guard SettingsWindow.model.isOpen else { return }   // block counts are saved several times a second as you browse
            let now = Profiles.all()
            if now != profiles { profiles = now }
        }
        // File › New Window in Profile shows or hides as the switch moves. It used to wait for a browser
        // window's toolbar to notice, so with only Settings open the menu stayed as it was.
        .onChange(of: enabled) { MainMenu.refreshProfileItem() }
        .sheet(item: $editing) { profile in
            ProfileEditor(title: "Edit Profile", profile: profile) { changed in
                Profiles.update(changed)
                profiles = Profiles.all()
            }
        }
        .sheet(isPresented: $adding) {
            ProfileEditor(title: "New Profile", profile: Profile(id: UUID(), name: "", symbol: "briefcase.fill", color: .orange)) { made in
                Profiles.add(name: made.name, symbol: made.symbol, color: made.color)
                profiles = Profiles.all()
            }
        }
        .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let id = deleting?.id { AppDelegate.shared?.deleteProfile(id) }
                deleting = nil
                profiles = Profiles.all()
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("Its windows close, and its history, bookmarks, Orbits, website permissions, cookies and website data are deleted from this Mac. This can’t be undone.")
        }
    }
}

/// A profile's icon in a circle of its colour.
struct ProfileBadge: View {
    let profile: Profile
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: profile.symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color(nsColor: ProfileLook.color(profile.color)).gradient))
            .accessibilityHidden(true)
    }
}

/// Name, icon and colour for a new or existing profile.
private struct ProfileEditor: View {
    let title: String
    let save: (Profile) -> Void
    @State private var profile: Profile
    @Environment(\.dismiss) private var dismiss

    init(title: String, profile: Profile, save: @escaping (Profile) -> Void) {
        self.title = title
        self.save = save
        _profile = State(initialValue: profile)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ProfileBadge(profile: profile, size: 40)
                Text(title).font(.headline)
            }
            TextField("Name", text: $profile.name, prompt: Text("Work, School…"))
                .textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 8) {
                Text("Icon").font(.subheadline).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 8), count: 6), alignment: .leading, spacing: 8) {
                    ForEach(Profiles.symbols, id: \.self) { symbol in
                        Button { profile.symbol = symbol } label: {
                            Image(systemName: symbol)
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 34, height: 34)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(profile.symbol == symbol ? AnyShapeStyle(Brand.ink.opacity(0.16)) : AnyShapeStyle(Color.primary.opacity(0.06))))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(profile.symbol == symbol ? AnyShapeStyle(Brand.ink.opacity(0.9)) : AnyShapeStyle(.clear), lineWidth: 1.5))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel(Profiles.symbolName(symbol))
                        .accessibilityAddTraits(profile.symbol == symbol ? .isSelected : [])
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Colour").font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(Profile.Tint.allCases) { tint in
                        Button { profile.color = tint } label: {
                            Circle()
                                .fill(Color(nsColor: ProfileLook.color(tint)).gradient)
                                .frame(width: 20, height: 20)
                                .overlay(Circle().strokeBorder(.white.opacity(profile.color == tint ? 0.95 : 0), lineWidth: 2).padding(2))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel(tint.spoken)
                        .accessibilityAddTraits(profile.color == tint ? .isSelected : [])
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(profile); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(profile.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}
