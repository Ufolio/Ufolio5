import AppKit
import SwiftUI

/// Settings › Tabs › Orbits: name, icon and colour for each, their order, and deleting one.
/// The Orbits shown are those of the profile of the browser window you used last.
struct OrbitsSection: View {
    @ObservedObject var store: OrbitStore
    let space: ProfileSpace
    @State private var editing: Orbit?
    @State private var adding = false
    @State private var deleting: Orbit?
    /// The Orbits the sheet or alert was opened for: another profile's window coming to the front meanwhile changed
    /// `store`, and the edit or delete went to an Orbit of that profile.
    @State private var target: (store: OrbitStore, space: ProfileSpace)?

    init(space: ProfileSpace) {
        self.space = space
        store = space.orbits
    }

    var body: some View {
        Section {
            ForEach(store.orbits) { orbit in
                HStack(spacing: 10) {
                    OrbitBadge(orbit: orbit, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(orbit.name)
                        Text(orbit.pinned.isEmpty ? "No pinned tabs" : "\(orbit.pinned.count) pinned \(orbit.pinned.count == 1 ? "tab" : "tabs")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.orbits.count > 1 {
                        Button { move(orbit, by: -1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.borderless)
                            .disabled(store.index(of: orbit.id) == 0)
                            .help("Move Up")
                            .accessibilityLabel("Move \(orbit.name) Up")
                        Button { move(orbit, by: 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.borderless)
                            .disabled(store.index(of: orbit.id) == store.orbits.count - 1)
                            .help("Move Down")
                            .accessibilityLabel("Move \(orbit.name) Down")
                    }
                    Button("Edit…") { target = (store, space); editing = orbit }
                        .accessibilityLabel("Edit \(orbit.name)")
                    if store.orbits.count > 1 {
                        Button("Delete…", role: .destructive) { target = (store, space); deleting = orbit }
                            .accessibilityLabel("Delete \(orbit.name)")
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            PaneHeading("Orbits")
        } footer: {
            HStack(alignment: .top) {
                Text("Each Orbit keeps its own tabs and pinned tabs, like Arc’s Spaces. With one Orbit, nothing about Orbits shows in the window."
                     + (profileNote(space).map { " " + $0 } ?? ""))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("New Orbit…") { target = (store, space); adding = true }
                    .disabled(store.orbits.count >= OrbitStore.limit)
            }
        }
        // Put away, it lets go of the profile it was opened for: Settings outlives its window, and a deleted profile's
        // stores (its whole History among them) stayed in memory with it.
        .sheet(item: $editing, onDismiss: letGoOfTarget) { orbit in
            OrbitEditor(title: "Edit Orbit", orbit: orbit) { changed in
                (target?.store ?? store).edit(orbit.id, name: changed.name, icon: changed.icon, colour: changed.colour)
            }
        }
        .sheet(isPresented: $adding, onDismiss: letGoOfTarget) {
            OrbitEditor(title: "New Orbit", orbit: Orbit(id: OrbitID(), name: "", icon: Orbit.symbols[store.orbits.count % Orbit.symbols.count], colour: .orange)) { made in
                (target?.store ?? store).add(name: made.name, icon: made.icon, colour: made.colour)
            }
        }
        .ask(about: $deleting) { orbit in
            // By name: the last Orbit's tabs go to the one before it, not "the next".
            .delete("Delete “\(orbit.name)”?", "Its open tabs move to \(heirName), and its pinned tabs are unpinned.") {
                OrbitActions.delete(orbit.id, in: target?.space ?? space, store: target?.store ?? store)
            }
        }
        .onChange(of: deleting?.id) { _, id in if id == nil { letGoOfTarget() } }
    }

    private func letGoOfTarget() {
        if editing == nil, !adding, deleting == nil { target = nil }
    }

    private var heirName: String {
        let orbits = target?.store ?? store
        guard let id = deleting?.id, let heir = orbits.heir(of: id) else { return "the next Orbit" }
        return "“\(orbits.resolve(heir).name)”"
    }

    private func move(_ orbit: Orbit, by offset: Int) {
        guard let i = store.index(of: orbit.id) else { return }
        withAnimation(Motion.contentSmooth) { store.move(orbit.id, to: i + offset) }
    }
}

/// An Orbit's icon: its emoji, or its symbol on a circle of its colour.
struct OrbitBadge: View {
    let orbit: Orbit
    var size: CGFloat = 22

    var body: some View {
        Group {
            if orbit.iconIsEmoji {
                Text(orbit.icon).font(.system(size: size * 0.62))
            } else {
                Image(systemName: orbit.icon)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .background(Circle().fill(Color(nsColor: ProfileLook.color(orbit.colour)).gradient.opacity(orbit.iconIsEmoji ? 0.25 : 1)))
        .accessibilityHidden(true)
    }
}

/// Name, icon (a symbol or an emoji) and colour for a new or existing Orbit.
private struct OrbitEditor: View {
    let title: String
    let save: (Orbit) -> Void
    @State private var orbit: Orbit
    @State private var emoji: String
    /// The symbol to go back to when the emoji is cleared.
    @State private var lastSymbol: String
    @Environment(\.dismiss) private var dismiss

    init(title: String, orbit: Orbit, save: @escaping (Orbit) -> Void) {
        self.title = title
        self.save = save
        _orbit = State(initialValue: orbit)
        _emoji = State(initialValue: orbit.iconIsEmoji ? orbit.icon : "")
        _lastSymbol = State(initialValue: orbit.iconIsEmoji ? (Orbit.symbols.first ?? orbit.icon) : orbit.icon)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                OrbitBadge(orbit: orbit, size: 40)
                Text(title).font(.headline)
            }
            TextField("Name", text: $orbit.name, prompt: Text("Work, Study…"))
                .textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 8) {
                Text("Icon").font(.subheadline).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 8), count: 8), alignment: .leading, spacing: 8) {
                    ForEach(Orbit.symbols, id: \.self) { symbol in
                        Button { orbit.icon = symbol; emoji = "" } label: {
                            Image(systemName: symbol)
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 34, height: 34)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(orbit.icon == symbol ? AnyShapeStyle(Brand.ink.opacity(0.16)) : AnyShapeStyle(Color.primary.opacity(0.06))))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(orbit.icon == symbol ? AnyShapeStyle(Brand.ink.opacity(0.9)) : AnyShapeStyle(.clear), lineWidth: 1.5))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel(Profiles.symbolName(symbol))
                        .accessibilityAddTraits(orbit.icon == symbol ? .isSelected : [])
                    }
                }
                HStack(spacing: 8) {
                    Text("Or an emoji").foregroundStyle(.secondary)
                    // Named for VoiceOver, which read it as an unlabelled text field.
                    TextField("Emoji", text: $emoji, prompt: Text("🚀"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 56)
                        .onChange(of: emoji) { _, new in
                            // Cleared: back to the symbol (the emoji stayed the icon though the field was empty).
                            if new.isEmpty, orbit.iconIsEmoji { orbit.icon = lastSymbol; return }
                            // Keep only the last emoji typed (the picker may add one after another).
                            // Not an emoji: the field goes back to the one in use (a letter typed after it cleared it, and the icon with it).
                            guard let last = new.last.map(String.init), Orbit.isEmoji(last) else {
                                let kept = orbit.iconIsEmoji ? orbit.icon : ""
                                if new != kept { emoji = kept }
                                return
                            }
                            if emoji != last { emoji = last }
                            if !orbit.iconIsEmoji { lastSymbol = orbit.icon }
                            orbit.icon = last
                        }
                    Button("Emoji & Symbols") { NSApp.orderFrontCharacterPalette(nil) }
                        .buttonStyle(.link)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Colour").font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(Profile.Tint.allCases) { tint in
                        Button { orbit.colour = tint } label: {
                            Circle()
                                .fill(Color(nsColor: ProfileLook.color(tint)).gradient)
                                .frame(width: 20, height: 20)
                                .overlay(Circle().strokeBorder(.white.opacity(orbit.colour == tint ? 0.95 : 0), lineWidth: 2).padding(2))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel(tint.spoken)
                        .accessibilityAddTraits(orbit.colour == tint ? .isSelected : [])
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(orbit); dismiss() }
                    .buttonStyle(UfolioButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                    // As OrbitStore.clean reads it: a pasted name of line breaks was let through, and the Orbit was named "Orbit 3".
                    .disabled(orbit.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
