import AppKit
@preconcurrency import LocalAuthentication
import SwiftUI

/// What's in The Vault, behind the door: Today (what needs you, and what you used lately), then four places, each with a
/// list and the one you picked.
struct VaultInterior: View {
    private var vault: TheVault { TheVault.shared }
    @State private var model = VaultContents()
    @State private var place: VaultPlace = .today
    /// One kind within the place; nil for all of it.
    @State private var category: VaultCategory?
    /// Something just saved, to be shown in its place even from Today.
    @State private var added: VaultEntry.ID?
    @State private var search = ""
    @State private var selection: VaultEntry.ID?
    @State private var editing: VaultEditTarget?
    @State private var changingCodes = false
    @State private var confirmingNewKey = false
    /// Your codes asked for again first, for what lets someone into The Vault later.
    @State private var codesFor: ConfirmCodesSheet.Purpose?
    /// A tool picked under the kinds (Password Health, Two-Factor Codes…): it takes the list and detail space.
    @State private var tool: VaultTool?
    @State private var importing = false
    /// The padlock in the empty pane opens as you come in, once each time The Vault is unlocked.
    @State private var padlockOpen = Motion.contentStill
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 210)
                .background(Color(white: 0.085))
            Divider().overlay(Color.white.opacity(0.06))
            if let tool {
                tool.view
                    .id(tool)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: 0.045))
            } else if place == .today {
                VaultTodayView(model: model, show: show, fix: { place = .passwords; tool = .health }, copy: copy, search: startSearch)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: 0.045))
            } else {
                list
                    .frame(width: 270)
                    .background(Color(white: 0.06))
                Divider().overlay(Color.white.opacity(0.06))
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: 0.045))
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { model.load() }
        .onChange(of: vault.revision) { _, _ in model.load() }
        .onChange(of: place) { _, _ in if !shown.contains(where: { $0.id == selection }) { selection = shown.first?.id } }
        .onChange(of: category) { _, _ in if !shown.contains(where: { $0.id == selection }) { selection = shown.first?.id } }
        // A search that hides the one you had open moves to the first it finds (it stayed showing, beside a list without it).
        .onChange(of: search) { _, _ in if !shown.contains(where: { $0.id == selection }) { selection = shown.first?.id } }
        .onChange(of: model.entries) { _, _ in
            // Something just added that belongs elsewhere (a card, from Passwords): to its place, or it was saved and
            // nowhere in the list.
            if search.isEmpty, place != .today || added == selection, let entry = model.entries.first(where: { $0.id == selection }), !shown.contains(where: { $0.id == entry.id }) {
                category = nil
                place = VaultPlace.holding(entry)
            }
            added = nil
            if selection == nil || !model.entries.contains(where: { $0.id == selection }) { selection = shown.first?.id }
        }
        .sheet(item: $editing) { target in
            VaultEditor(target: target) { saved in
                editing = nil
                // Out of a tool (⌘N works from one): the new password was saved behind it, with nothing to show for it.
                if let saved { tool = nil; selection = saved; added = saved; vault.changed() }
            }
        }
        .sheet(isPresented: $changingCodes) { ChangeCodesSheet { changingCodes = false } }
        .sheet(isPresented: $importing) { VaultImportSheet { importing = false } }
        // Something that couldn't be deleted says so (it was set, but never shown: nothing seemed to happen).
        .ask(about: $model.problem) { .problem($0) }
        // Your old key stops working the moment a new one is made: asked first, as it was gone with one click.
        .ask($confirmingNewKey) {
            Ask(title: "Make a New Recovery Key?",
                message: "Your current recovery key will stop working. Keep the new one somewhere safe.", symbol: "key.fill",
                answers: [.init(title: "Make New Key") { codesFor = .newRecoveryKey }])
        }
        .sheet(item: $codesFor) { purpose in ConfirmCodesSheet(purpose: purpose) { codesFor = nil } }
        .sheet(item: Binding(get: { vault.madeRecoveryKey.map(IdentifiedString.init) }, set: { vault.madeRecoveryKey = $0?.value })) { key in
            NewRecoveryKeySheet(key: key.value, pending: vault.pendingRecovery != nil) {
                Task { if await !vault.finishRecoveryKey() { model.problem = "The new recovery key couldn’t be put in use, so your old one still works. Try making one again." } }
            }
        }
        .background {
            // ⌘F to search, ⌘N for a new password, ⌘L to lock.
            Group {
                // Back to the list first: with a tool showing, the search field wasn't on screen and ⌘F did nothing.
                Button("Search", action: startSearch).keyboardShortcut("f")
                Button("New Password") { editing = .newLogin }.keyboardShortcut("n")
                Button("Lock") { vault.lock() }.keyboardShortcut("l")
            }
            .opacity(0).accessibilityHidden(true)
        }
    }

    private var shown: [VaultEntry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        // A search looks through everything, wherever you are.
        guard q.isEmpty else { return model.entries.filter { $0.matches(q) } }
        let kinds = category.map { [$0] } ?? place.kinds
        return model.entries.filter { entry in kinds.contains { $0.includes(entry) } }
    }

    /// ⌘F, from anywhere: Today and the tools have no list to search.
    private func startSearch() {
        if place == .today { place = .passwords }
        tool = nil
        DispatchQueue.main.async { searchFocused = true }
    }

    /// Picks something from Today: to its place, with it open.
    private func show(_ entry: VaultEntry) {
        search = ""
        tool = nil
        category = nil
        selection = entry.id
        place = VaultPlace.holding(entry)
        used(entry)
    }

    private func used(_ entry: VaultEntry) {
        let id = entry.id
        AutofillWork.run({ VaultLately.note(id) }) { _ in }
    }

    /// `done` hears whether it was copied: Today said "Copied" when the password couldn't be read.
    private func copy(_ entry: VaultEntry, done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        switch entry {
        case .login(let login):
            AutofillWork.run({ PasswordVault.password(for: login) }) { p in
                // The Vault can lock while the password is read: then nothing was copied, and it isn't said to be.
                guard let p else { NSSound.beep(); done(false); return }
                done(VaultClipboard.copyFromVault(p))
            }
        case .card(let card): done(VaultClipboard.copyFromVault(card.digits))
        case .item: return
        }
        used(entry)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill").foregroundStyle(VaultLight.open.color)
                Text("The Vault").font(.system(size: 15, weight: .bold))
            }
            .padding(.horizontal, 14)
            .padding(.top, 44)
            .padding(.bottom, 12)
            ForEach(VaultPlace.allCases) { item in
                let here = place == item
                SidebarRow(title: item.title, symbol: item.symbol, count: item == .today ? model.needs?.count ?? 0 : 0,
                           picked: here && category == nil && tool == nil) { go(item) }
                // The place you're in opens to its kinds and tools, where it has more than one.
                if here, item.kinds.count + item.tools.count > 1 {
                    ForEach(item.kinds) { kind in
                        SidebarRow(title: kind.title, count: model.counts[kind] ?? 0, inset: true, picked: tool == nil && category == kind) { go(item, kind: kind) }
                    }
                    ForEach(item.tools) { each in
                        SidebarRow(title: each.title, inset: true, picked: tool == each) { go(item, tool: each) }
                    }
                }
            }
            Spacer()
            Divider().overlay(Color.white.opacity(0.06))
            HStack {
                Menu {
                    Button("Import Passwords…") { importing = true }
                    Button("Move In Passwords from the Keychain") {
                        AutofillWork.run({ Vault.moveAllFromKeychain() }) { result in
                            vault.changed()
                            model.problem = result.moved == 0 && result.left == 0 ? "There’s nothing of Ufolio’s left in the keychain."
                                : "\(result.moved) moved into The Vault and removed from the keychain." + (result.left > 0 ? " \(result.left) couldn’t be moved (macOS may have asked)." : "")
                        }
                    }
                    Divider()
                    if Vault.touchIDPossible {
                        Toggle("Unlock with Touch ID", isOn: Binding(get: { _ = vault.revision; return Vault.touchIDIsOn },
                                                                     set: { on in Task {
                                                                         // Turning it on takes your codes (as the Mac password does).
                                                                         if on { codesFor = .touchID; return }
                                                                         _ = await vault.setTouchID(false)
                                                                     } }))
                    }
                    // Also while it's on, so it can always be turned off.
                    if !Vault.touchIDPossible || Vault.isRememberedOnThisMac {
                        Toggle("Use Mac Password Instead of Code", isOn: Binding(get: { _ = vault.revision; return Vault.isRememberedOnThisMac },
                                                                                 set: { on in Task {
                                                                                     if on { codesFor = .remember; return }
                                                                                     if await !vault.setRemembered(false) { model.problem = "The Vault’s key couldn’t be removed from your login keychain, so your Mac’s password still opens The Vault. Delete “Ufolio – The Vault” in Keychain Access." }
                                                                                 } }))
                    }
                    Divider()
                    Button("Change Code and Password…") { changingCodes = true }
                    Button("Make a New Recovery Key…") { confirmingNewKey = true }
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Codes and Recovery Key")
                .accessibilityLabel("Codes and Recovery Key")
                Spacer()
                Button { vault.lock() } label: {
                    Label("Lock", systemImage: "lock.fill")
                }
                .buttonStyle(UfolioButtonStyle(size: .large, dark: true))
                .help("Lock The Vault")
            }
            .padding(10)
        }
    }

    private func go(_ to: VaultPlace, kind: VaultCategory? = nil, tool next: VaultTool? = nil) {
        search = ""
        place = to
        category = kind
        tool = next
        if to == .today { model.load() }   // what you've used since it was last looked at
    }

    // MARK: List

    private var list: some View {
        // Filtered once for the list (it was worked out again for the empty check and the rows, on every keystroke).
        let shown = self.shown
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.45)).font(.system(size: 11))
                    TextField("Search The Vault", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($searchFocused)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.4)) }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07)))
                Menu {
                    Button("Password") { editing = .newLogin }
                    Button("Card") { editing = .newCard }
                    Divider()
                    ForEach(VaultItem.Record.allCases) { record in
                        Button(record.title) { editing = .item(.starting(record), isNew: true) }
                    }
                    Divider()
                    ForEach(VaultItem.Kind.allCases) { kind in
                        Button(kind.title) { editing = .item(VaultItem(kind: kind), isNew: true) }
                    }
                    Divider()
                    Button("Import from Another App…") { importing = true }
                } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add to The Vault")
                .accessibilityLabel("Add to The Vault")
            }
            .padding(.horizontal, 10)
            .padding(.top, 40)
            .padding(.bottom, 8)

            if shown.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: search.isEmpty ? category?.symbol ?? place.symbol : "magnifyingglass")
                        .font(.system(size: 28)).foregroundStyle(.white.opacity(0.2))
                    Text(search.isEmpty ? (model.loading ? "Opening…" : "Nothing here yet") : "No results")
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.45))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(shown) { entry in
                            VaultRow(entry: entry, selected: entry.id == selection)
                                .onTapGesture { selection = entry.id; used(entry) }
                                // Something for VoiceOver to press, as Documents' rows have (a tap alone gave it none).
                                .accessibilityAction { selection = entry.id; used(entry) }
                                .contextMenu { rowMenu(entry) }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
        }
    }

    @ViewBuilder private func rowMenu(_ entry: VaultEntry) -> some View {
        Button("Edit…") { edit(entry) }
        switch entry {
        case .login(let login):
            Button("Copy Username") { VaultClipboard.copyFromVault(login.account) }.disabled(login.account.isEmpty)
            Button("Copy Password") { copy(entry) }
        case .card:
            Button("Copy Card Number") { copy(entry) }
        case .item: EmptyView()
        }
    }

    private func edit(_ entry: VaultEntry) {
        switch entry {
        case .login(let login): editing = .login(login)
        case .card(let card): editing = .card(card)
        case .item(let item): editing = .item(item, isNew: false)
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let entry = model.entries.first(where: { $0.id == selection }) {
            // Made afresh when it's edited too: a password shown or copied before an edit stayed the old one.
            VaultDetail(entry: entry, onEdit: { edit(entry) }, onDelete: { delete(entry) })
                .id(entry)
        } else {
            VStack(spacing: 10) {
                Image(systemName: padlockOpen ? "lock.open.fill" : "lock.fill").font(.system(size: 34)).foregroundStyle(VaultLight.open.color.opacity(0.5))
                    .symbolSwaps(on: padlockOpen)
                    .task { try? await Task.sleep(for: .milliseconds(300)); padlockOpen = true }
                Text(model.unreadable ? "The Vault couldn’t be read" : model.entries.isEmpty ? "The Vault is empty" : "Choose something on the left")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                if model.entries.isEmpty {
                    Text(model.unreadable
                         ? "Its file is damaged, or can’t be read just now. It’s left exactly as it is, and nothing new can be saved. Lock The Vault and try again, or restore TheVault.sealed from a backup."
                         : "Passwords and cards you save as you browse appear here. Add anything else with +.")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                        .multilineTextAlignment(.center).frame(maxWidth: 260)
                }
            }
        }
    }

    private func delete(_ entry: VaultEntry) {
        let next = shown.firstIndex(where: { $0.id == entry.id }).flatMap { i in
            shown.indices.contains(i + 1) ? shown[i + 1].id : (i > 0 ? shown[i - 1].id : nil)
        }
        AutofillWork.run({ () -> Bool in
            switch entry {
            case .login(let login): return PasswordVault.delete(login)
            case .card(let card): return CardVault.delete(card.id)
            case .item(let item): return VaultItems.delete(item.id)
            }
        }) { ok in
            if ok, case .item(let item) = entry { Reminders.shared.forget(item.id) }
            if ok { selection = next } else { model.problem = "That couldn’t be deleted. Try again." }
            vault.changed()
        }
    }
}

private struct IdentifiedString: Identifiable { let value: String; var id: String { value } }

// MARK: - What's inside, read off the main thread

@MainActor @Observable
final class VaultContents {
    var entries: [VaultEntry] = []
    /// What Today shows: nil until it's been worked out.
    private(set) var needs: [VaultNeed]?
    private(set) var lately: [VaultEntry] = []
    /// How many of each kind, for the sidebar (worked out as the entries come in, not on every redraw).
    private(set) var counts: [VaultCategory: Int] = [:]
    var loading = false
    /// Its file couldn't be read (it said "The Vault is empty", as if everything had gone).
    private(set) var unreadable = false
    var problem: String?
    private var generation = 0

    private struct Found: Sendable {
        var entries: [VaultEntry] = []
        var unreadable = false
        var needs: [VaultNeed] = []
        var lately: [VaultEntry] = []
    }

    func load() {
        generation += 1
        let asked = generation
        loading = entries.isEmpty
        let done = Set(Reminders.shared.items.filter(\.done).map(\.id))
        AutofillWork.run({ () -> Found in
            guard !Vault.isLocked else { return Found() }
            let contents = Vault.read()
            let logins = PasswordVault.logins().map(VaultEntry.login)
            let cards = contents.cards.map(VaultEntry.card)
            let items = (contents.items ?? []).map(VaultEntry.item)
            let all = (logins + cards + items).sorted { $0.sortKey < $1.sortKey }
            let reports = PasswordHealth.reports(for: contents.logins, breaches: contents.breachChecks ?? [], breachKey: Vault.derivedKey(for: "breach fingerprints"))
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return Found(entries: all, unreadable: Vault.isUnreadable(), needs: VaultNeed.all(items: contents.items ?? [], reports: reports, done: done),
                         lately: VaultLately.recent(among: all.map(\.id)).prefix(4).compactMap { byID[$0] })
        }) { [weak self] result in
            guard let self, asked == self.generation else { return }
            let found = result.entries
            self.entries = found
            self.unreadable = result.unreadable
            self.needs = result.needs
            self.lately = result.lately
            // A trial or receipt that came another way (Sync, an import) gets its reminder too.
            for case .item(let item) in found { Reminders.shared.follow(item) }
            self.counts = Dictionary(uniqueKeysWithValues: VaultCategory.allCases.map { kind in (kind, found.filter { kind.includes($0) }.count) })
            self.loading = false
        }
    }
}

enum VaultEntry: Identifiable, Hashable {
    case login(SavedLogin)
    case card(SavedCard)
    case item(VaultItem)

    var id: String {
        switch self {
        case .login(let l): "l" + l.id
        case .card(let c): "c" + c.id.uuidString
        case .item(let i): "i" + i.id.uuidString
        }
    }

    var title: String {
        switch self {
        case .login(let l): l.host
        case .card(let c): c.label
        case .item(let i): i.title.isEmpty ? i.kindTitle : i.title
        }
    }

    var subtitle: String {
        switch self {
        case .login(let l): l.account.isEmpty ? "(no username)" : l.account
        case .card(let c): [c.name, c.expMonth == 0 ? "" : "Expires \(c.expiry)"].filter { !$0.isEmpty }.joined(separator: " · ")
        case .item(let i): i.summary.isEmpty ? i.kindTitle : i.summary
        }
    }

    var symbol: String {
        switch self {
        case .login: "key.fill"
        case .card: "creditcard.fill"
        case .item(let i): i.kindSymbol
        }
    }

    var tint: Color {
        switch self {
        case .login: VaultCategory.passwords.tint
        case .card: VaultCategory.cards.tint
        case .item(let i): VaultCategory(i).tint
        }
    }

    var sortKey: String { title.lowercased() + "\u{0}" + subtitle.lowercased() }

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        switch self {
        // The site lowercased too: one saved or imported as "GitHub.com" was never found by a search, which is lowercased.
        case .login(let l): return l.host.lowercased().contains(query) || l.account.lowercased().contains(query)
        case .card(let c): return c.label.lowercased().contains(query) || c.name.lowercased().contains(query)
        case .item(let i): return i.matches(query)
        }
    }
}

/// Where things are in The Vault: nine kinds and four tools, in five places.
enum VaultPlace: String, CaseIterable, Identifiable {
    case today, passwords, money, you, notes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: "Today"
        case .passwords: "Passwords"
        case .money: "Money"
        case .you: "About You"
        case .notes: "Notes and Files"
        }
    }
    var symbol: String {
        switch self {
        case .today: "sun.max.fill"
        case .passwords: "key.fill"
        case .money: "creditcard.fill"
        case .you: "person.text.rectangle.fill"
        case .notes: "note.text"
        }
    }
    var kinds: [VaultCategory] {
        switch self {
        case .today: []
        case .passwords: [.passwords, .pin]
        case .money: [.cards, .bank, .trials, .receipts]
        case .you: [.identity]
        case .notes: [.note, .other]
        }
    }
    var tools: [VaultTool] {
        switch self {
        case .passwords: [.codes, .passkeys, .health]
        case .notes: [.documents]
        default: []
        }
    }
    static func holding(_ entry: VaultEntry) -> VaultPlace { allCases.first { $0.kinds.contains { $0.includes(entry) } } ?? .notes }
}

enum VaultCategory: String, CaseIterable, Identifiable {
    case passwords, cards, bank, identity, pin, note, trials, receipts, other
    var id: String { rawValue }

    init(_ item: VaultItem) {
        if let record = item.record { self = record == .trial ? .trials : .receipts; return }
        switch item.kind {
        case .bank: self = .bank
        case .identity: self = .identity
        case .pin: self = .pin
        case .note: self = .note
        case .other: self = .other
        }
    }

    var kind: VaultItem.Kind? {
        switch self {
        case .bank: .bank
        case .identity: .identity
        case .pin: .pin
        case .note: .note
        case .other: .other
        default: nil
        }
    }

    var title: String {
        switch self {
        case .passwords: "Passwords"
        case .cards: "Cards"
        case .trials: VaultItem.Record.trial.plural
        case .receipts: VaultItem.Record.receipt.plural
        default: kind?.plural ?? ""
        }
    }

    var symbol: String {
        switch self {
        case .passwords: "key.fill"
        case .cards: "creditcard.fill"
        case .trials: VaultItem.Record.trial.symbol
        case .receipts: VaultItem.Record.receipt.symbol
        default: kind?.symbol ?? "questionmark"
        }
    }

    var tint: Color {
        switch self {
        case .passwords: Color(red: 0.35, green: 0.85, blue: 1.0)
        case .cards: Color(red: 1.0, green: 0.72, blue: 0.3)
        case .bank: Color(red: 0.4, green: 0.9, blue: 0.55)
        case .identity: Color(red: 0.75, green: 0.6, blue: 1.0)
        case .pin: Color(red: 1.0, green: 0.45, blue: 0.5)
        case .note: Color(red: 1.0, green: 0.9, blue: 0.45)
        case .trials: Color(red: 1.0, green: 0.58, blue: 0.35)
        case .receipts: Color(red: 0.35, green: 0.9, blue: 0.8)
        case .other: Color(white: 0.65)
        }
    }

    func includes(_ entry: VaultEntry) -> Bool {
        switch (self, entry) {
        case (.passwords, .login): true
        case (.cards, .card): true
        case (_, .item(let item)): VaultCategory(item) == self
        default: false
        }
    }
}

// MARK: - A row in the sidebar

private struct SidebarRow: View {
    let title: String
    var symbol: String? = nil
    var count = 0
    /// One of a place's kinds, under it.
    var inset = false
    let picked: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).frame(width: 18)
                }
                Text(title).font(.system(size: inset ? 12.5 : 13, weight: inset ? .regular : .medium)).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 { Text("\(count)").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.white.opacity(0.5)) }
            }
            .foregroundStyle(.white.opacity(picked ? 1 : inset ? 0.7 : 0.88))
            .padding(.leading, inset ? 37 : 10)
            .padding(.trailing, 10)
            .frame(height: inset ? 26 : 30)
            .background(RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous).fill(Color.white.opacity(picked ? 0.13 : hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .onHover { hovering = $0 }
        .accessibilityLabel(count > 0 ? "\(title), \(count)" : title)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

// MARK: - A row in the list

private struct VaultRow: View {
    let entry: VaultEntry
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            VaultIcon(entry: entry)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(entry.subtitle).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous)
            .fill(selected ? Color.white.opacity(0.13) : hovering ? Color.white.opacity(0.05) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Something's picture: its site's, or its kind's symbol.
struct VaultIcon: View {
    let entry: VaultEntry
    @ViewBuilder var body: some View {
        if case .login(let login) = entry, let image = Favicons.shared.icon(for: URL(string: "https://" + login.host)) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: 20, height: 20)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.9)))
        } else {
            Image(systemName: entry.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(entry.tint)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(entry.tint.opacity(0.16)))
        }
    }
}
