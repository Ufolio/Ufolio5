import AppKit
import SwiftUI

// MARK: - The one you picked

struct VaultDetail: View {
    let entry: VaultEntry
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var deleting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: entry.symbol)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(entry.tint)
                        .frame(width: 52, height: 52)
                        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(entry.tint.opacity(0.16)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).font(.system(size: 19, weight: .bold)).lineLimit(2).textSelection(.enabled)
                        Text(kindName).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    }
                    Spacer()
                }
                VStack(spacing: 0) { rows }
                    .background(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous).fill(Color.white.opacity(0.05)))
                if case .item(let item) = entry, !item.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Notes").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                            Spacer()
                            Button("Copy") { VaultClipboard.copyFromVault(item.notes) }
                                .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                        }
                        Text(item.notes).font(.system(size: 13)).textSelection(.disabled)   // copied with Copy (cleared on lock), not ⌘C
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous).fill(Color.white.opacity(0.05)))
                    }
                }
                HStack {
                    if case .item(let item) = entry, item.record != nil, let link = item.link {
                        Button(item.record == .trial ? (link.path.count > 1 ? "Open Cancel Page" : "Open Site") : "Open Order") { AppDelegate.shared?.openFromVault(link) }
                            .buttonStyle(UfolioButtonStyle(prominent: true, size: .large, dark: true))
                            .help(link.absoluteString)
                    }
                    Button("Edit…", action: onEdit).buttonStyle(UfolioButtonStyle(size: .large, dark: true))
                    Button("Delete…") { deleting = true }.buttonStyle(UfolioButtonStyle(size: .large, dark: true))
                    Spacer()
                }
                if let changed { Text(changed).font(.system(size: 11)).foregroundStyle(.white.opacity(0.35)) }
            }
            .padding(.horizontal, 24)
            .padding(.top, 44)
            .padding(.bottom, 24)
        }
        .ask($deleting) { .delete("Delete “\(entry.title)”?", "It’s removed from The Vault for good.", action: onDelete) }
    }

    private var kindName: String {
        switch entry {
        case .login: "Password"
        case .card(let c): c.brand
        case .item(let i): i.kindTitle
        }
    }

    private var changed: String? {
        let date: Date?
        switch entry {
        case .login(let l): date = l.modified
        case .card: date = nil
        case .item(let i): date = i.modified
        }
        return date.map { "Last changed " + $0.formatted(date: .abbreviated, time: .shortened) }
    }

    @ViewBuilder private var rows: some View {
        switch entry {
        case .login(let login):
            VaultFieldRow(label: "Website", value: login.host)
            divider
            VaultFieldRow(label: "Username", value: login.account)
            divider
            VaultFieldRow(label: "Password", value: nil, secret: true, load: { PasswordVault.password(for: login) })
        case .card(let card):
            VaultFieldRow(label: "Name on Card", value: card.name)
            divider
            VaultFieldRow(label: "Card Number", value: grouped(card.digits), secret: true, masked: "•••• •••• •••• " + card.last4, copyValue: card.digits)
            if card.expMonth != 0 {
                divider
                VaultFieldRow(label: "Expires", value: card.expiry)
            }
        case .item(let item):
            let fields = item.fields.filter { !$0.value.isEmpty }
            if fields.isEmpty {
                Text("No details yet. Choose Edit to add some.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                if index > 0 { divider }
                VaultFieldRow(label: field.label, value: field.value, secret: field.secret)
            }
        }
    }

    private var divider: some View { Divider().overlay(Color.white.opacity(0.05)).padding(.leading, 14) }

    private func grouped(_ digits: String) -> String {
        stride(from: 0, to: digits.count, by: 4).map { i in
            let start = digits.index(digits.startIndex, offsetBy: i)
            return String(digits[start..<digits.index(start, offsetBy: min(4, digits.count - i))])
        }.joined(separator: " ")
    }
}

/// One labelled value, with Copy, and an eye for secret ones (hidden until you ask).
struct VaultFieldRow: View {
    let label: String
    /// Nil: read when needed with `load` (a password, read from the vault only when shown or copied).
    var value: String?
    var secret = false
    var masked = "••••••••••"
    var copyValue: String?
    var load: (@Sendable () -> String?)?
    @State private var shown = false
    @State private var loaded: String?
    @State private var copied = false
    /// Copies so far: only the last one's timer puts the copy icon back (a second copy lost its tick early).
    @State private var copies = 0

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                Text(display)
                    .font(.system(size: 13.5, design: secret && shown ? .monospaced : .default))
                    .foregroundStyle(currentValue?.isEmpty ?? false ? .white.opacity(0.3) : .white)
                    // A secret is copied only with its button (kept off other devices, cleared again): selected and ⌘C'd,
                    // it went to your iPhone's clipboard too and stayed there.
                    .modifier(SelectableText(on: !secret))
                    .lineLimit(secret ? 1 : 4)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if secret {
                Button { reveal() } label: { Image(systemName: shown ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless)
                    .help(shown ? "Hide" : "Show")
                    .accessibilityLabel(shown ? "Hide \(label)" : "Show \(label)")
            }
            if !(currentValue?.isEmpty ?? false) {
                Button { copy() } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied ? VaultLight.open.color : .white.opacity(0.7))
                        .symbolSwaps(on: copied)
                }
                .buttonStyle(.borderless)
                .help("Copy \(label)")
                .accessibilityLabel(copied ? "Copied" : "Copy \(label)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var currentValue: String? { value ?? loaded }

    private var display: String {
        guard let current = currentValue else { return secret && !shown ? masked : "…" }
        if current.isEmpty { return "—" }
        return secret && !shown ? masked : current
    }

    private func withValue(_ use: @escaping @MainActor (String) -> Void) {
        if let current = currentValue { use(current); return }
        guard let load else { return }
        AutofillWork.run(load) { value in
            guard let value else { NSSound.beep(); return }   // couldn't be read: Show and Copy did nothing at all
            loaded = value
            use(value)
        }
    }

    private func reveal() {
        // Hidden again: a password read for showing isn't kept on (Copy reads it afresh).
        if shown { shown = false; if value == nil { loaded = nil }; return }
        withValue { _ in shown = true }
    }

    private func copy() {
        withValue { value in
            let ok = VaultClipboard.copyFromVault(copyValue ?? value)
            if !shown, self.value == nil { loaded = nil }   // read only to copy: not kept on screen's state
            guard ok else { return }   // The Vault locked as it was read: no tick for a copy that never happened
            withAnimation(nil) { copied = true }
            copies += 1
            let copy = copies
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { if copies == copy { withAnimation(nil) { copied = false } } }
        }
    }
}

// MARK: - Adding and editing

enum VaultEditTarget: Identifiable {
    case newLogin
    case login(SavedLogin)
    case newCard
    case card(SavedCard)
    case item(VaultItem, isNew: Bool)

    var id: String {
        switch self {
        case .newLogin: "newLogin"
        case .login(let l): "l" + l.id
        case .newCard: "newCard"
        case .card(let c): "c" + c.id.uuidString
        case .item(let i, _): "i" + i.id.uuidString
        }
    }
}

struct VaultEditor: View {
    let target: VaultEditTarget
    /// Done: the saved entry's id, or nil if cancelled.
    let done: (String?) -> Void

    var body: some View {
        Group {
            switch target {
            case .newLogin: LoginEditor(original: nil, done: done)
            case .login(let login): LoginEditor(original: login, done: done)
            case .newCard: CardEditor(original: nil, done: done)
            case .card(let card): CardEditor(original: card, done: done)
            case .item(let item, let isNew): ItemEditor(item: item, isNew: isNew, done: done)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct EditorFrame<Content: View>: View {
    let title: String
    let canSave: Bool
    let saving: Bool
    let problem: String?
    let save: () -> Void
    let cancel: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle.fill").foregroundStyle(VaultLight.wrong.color).font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(UfolioButtonStyle(prominent: true, dark: true)).keyboardShortcut(.defaultAction).disabled(!canSave || saving)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

private struct LoginEditor: View {
    let original: SavedLogin?
    let done: (String?) -> Void
    @State private var website = ""
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    /// The site and username whose saved password you've agreed to replace.
    @State private var agreed = ""
    @State private var loading = false
    @State private var saving = false
    @State private var problem: String?

    var body: some View {
        EditorFrame(title: original == nil ? "New Password" : "Edit Password", canSave: !website.isEmpty && !password.isEmpty && !loading,
                    saving: saving, problem: problem, save: save, cancel: { done(nil) }) {
            Form {
                TextField("Website", text: $website, prompt: Text("example.com")).autocorrectionDisabled()
                TextField("Username", text: $username, prompt: Text("Optional")).autocorrectionDisabled()
                LabeledContent("Password") {
                    HStack(spacing: 6) {
                        Group {
                            if showPassword { TextField("Password", text: $password).font(.body.monospaced()).autocorrectionDisabled() }   // never "corrected"
                            else { SecureField("Password", text: $password) }
                        }
                        .labelsHidden()
                        .disabled(loading)
                        Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                            .buttonStyle(.borderless).accessibilityLabel(showPassword ? "Hide password" : "Show password")
                        Button { password = PasswordGenerator.make(); showPassword = true } label: { Image(systemName: "wand.and.stars") }
                            .disabled(loading)   // the saved one, arriving after, replaced the new one
                            .buttonStyle(.borderless).help("Use a Strong Password").accessibilityLabel("Use a strong password")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            guard let original else { return }
            website = original.host
            username = original.account
            loading = true
            AutofillWork.run({ PasswordVault.password(for: original) }) { saved in
                loading = false
                if let saved { password = saved } else { problem = "The saved password couldn’t be read." }
            }
        }
    }

    private func save() {
        // Its own site, left as it is, is always fine: one saved on a local name ("https://nas") couldn't be edited at all.
        guard let host = website == original?.host ? website : PasswordVault.host(from: website) else { problem = "Enter a website, like example.com."; return }
        saving = true
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines), password = password, original = original
        let key = host + "\u{0}" + account, agreed = agreed == key
        // nil: another login already has this site and username. Asked first: its password was replaced without a word.
        AutofillWork.run({ () -> Bool? in
            if !agreed, original?.host != host || original?.account != account,
               Vault.read().logins.contains(where: { $0.host == host && $0.account == account }) { return nil }
            if let original { return PasswordVault.replace(original, host: host, account: account, password: password) }
            return PasswordVault.save(host: host, account: account, password: password)
        }) { ok in
            saving = false
            guard let ok else {
                self.agreed = key
                problem = "There’s already a password for \(account.isEmpty ? "this website" : account) on \(host). Save again to replace it."
                return
            }
            if ok { done("l" + host + "\u{0}" + account) } else { problem = "It couldn’t be saved. Is The Vault still unlocked?" }
        }
    }
}

private struct CardEditor: View {
    let original: SavedCard?
    let done: (String?) -> Void
    @State private var name = ""
    @State private var number = ""
    // Cards are dated in the Gregorian calendar whatever the Mac's: on a Buddhist one, a new card expired in 2571.
    private static let calendar = Calendar(identifier: .gregorian)
    @State private var month = Self.calendar.component(.month, from: Date())
    @State private var year = Self.calendar.component(.year, from: Date()) + 2
    @State private var saving = false
    @State private var problem: String?

    /// Saved with no expiry (some imported cards are): it stays so unless you choose one.
    private var undated: Bool { original.map { !(1...12).contains($0.expMonth) || $0.expYear <= 0 } ?? false }
    private var digits: String { number.filter { $0.isASCII && $0.isNumber } }

    var body: some View {
        EditorFrame(title: original == nil ? "New Card" : "Edit Card", canSave: !digits.isEmpty, saving: saving, problem: problem,
                    save: save, cancel: { done(nil) }) {
            Form {
                // Never "corrected" as typed, as every other Vault field (a name on a card was changed to a word).
                TextField("Name on Card", text: $name).autocorrectionDisabled()
                TextField("Card Number", text: $number).autocorrectionDisabled()
                Picker("Expiry Month", selection: $month) {
                    if undated { Text("None").tag(0) }
                    ForEach(1...12, id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
                }
                Picker("Expiry Year", selection: $year) {
                    if undated { Text("None").tag(0) }
                    let now = Self.calendar.component(.year, from: Date())
                    ForEach(Array(Set((now - 1)...(now + 20)).union(year > 0 ? [year] : [])).sorted(), id: \.self) { y in Text(String(y)).tag(y) }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            guard let original else { return }
            name = original.name; number = original.digits
            // One with no expiry shows None (given a made-up month and year, AutoFill typed them at checkouts).
            month = undated ? 0 : original.expMonth
            year = undated ? 0 : original.expYear
        }
    }

    private func save() {
        guard SavedCard.isValidNumber(digits) else { problem = "That isn’t a card number. Check the digits."; return }
        // An expiry in the past, as Settings › Passwords refuses it (it was saved, and offered at checkouts to be
        // declined). An old card kept as it was can still have its name corrected.
        guard (month == 0) == (year == 0) else { problem = "Choose both an expiry month and year, or neither."; return }
        let now = Self.calendar.dateComponents([.year, .month], from: Date())
        let dateChanged = original.map { $0.expMonth != month || $0.expYear != year } ?? true
        if dateChanged, month > 0, year < now.year ?? 0 || (year == now.year && month < now.month ?? 0) {
            problem = "That card has expired."
            return
        }
        saving = true
        var card = original ?? SavedCard(name: "", number: "", expMonth: month, expYear: year)
        card.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        card.number = digits
        card.expMonth = month
        card.expYear = year
        AutofillWork.run({ CardVault.save(card) }) { ok in
            saving = false
            if ok { done("c" + card.id.uuidString) } else { problem = "It couldn’t be saved. Is The Vault still unlocked?" }
        }
    }
}

/// A day in a trial or receipt: picked, or left out. Kept as words ("12 January 2027").
private struct RecordDateField: View {
    let label: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            if let date = RecordDate.read(text) {
                DatePicker(label, selection: Binding(get: { date }, set: { text = RecordDate.text($0) }), displayedComponents: .date)
                    .labelsHidden()
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(label)")
            } else {
                Button("Add a Day") { text = RecordDate.text(Date()) }
                    .accessibilityLabel("Add a day for \(label)")
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ItemEditor: View {
    @State var item: VaultItem
    let isNew: Bool
    let done: (String?) -> Void
    @State private var saving = false
    @State private var problem: String?
    @State private var shownSecrets: Set<UUID> = []

    /// A field found by its id, not its place: removing the one being typed in left its text box writing to a place
    /// that was no longer there, which can crash.
    private func binding(for field: VaultItem.Field) -> Binding<VaultItem.Field> {
        Binding(get: { item.fields.first { $0.id == field.id } ?? field },
                set: { new in if let i = item.fields.firstIndex(where: { $0.id == field.id }) { item.fields[i] = new } })
    }

    var body: some View {
        EditorFrame(title: (isNew ? "New " : "Edit ") + item.kindTitle, canSave: true, saving: saving, problem: problem,
                    save: save, cancel: { done(nil) }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Title", text: $item.title, prompt: Text(item.kindTitle))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 14, weight: .semibold))
                    ForEach(item.fields) { field in
                        let live = binding(for: field)
                        HStack(spacing: 6) {
                            TextField("Label", text: live.label)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 130)
                                .accessibilityLabel("Label")
                            Group {
                                if field.isDate {
                                    RecordDateField(label: field.label, text: live.value)
                                } else if field.secret && !shownSecrets.contains(field.id) {
                                    SecureField(field.label, text: live.value)
                                } else {
                                    TextField(field.label, text: live.value)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()   // account numbers, PINs and codes: autocorrect changed them as typed
                            if field.secret {
                                Button {
                                    if shownSecrets.contains(field.id) { shownSecrets.remove(field.id) } else { shownSecrets.insert(field.id) }
                                } label: { Image(systemName: shownSecrets.contains(field.id) ? "eye.slash" : "eye") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(shownSecrets.contains(field.id) ? "Hide \(field.label)" : "Show \(field.label)")
                            }
                            Menu {
                                Toggle("Hidden Until Shown", isOn: live.secret)
                                Button("Remove Field", role: .destructive) { item.fields.removeAll { $0.id == field.id } }
                            } label: { Image(systemName: "ellipsis.circle") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .accessibilityLabel("Options for \(field.label)")
                        }
                    }
                    Button { item.fields.append(VaultItem.Field(label: "New Field")) } label: { Label("Add Field", systemImage: "plus") }
                        .buttonStyle(.borderless)
                    Text("Notes").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $item.notes)
                        .font(.system(size: 13))
                        .frame(height: item.kind == .note ? 160 : 80)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 420)
        }
    }

    private func save() {
        saving = true
        var item = item
        item.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if item.title.isEmpty { item.title = item.record == nil && !item.summary.isEmpty ? item.summary : item.value(for: VaultItem.Key.shop) ?? item.kindTitle }
        AutofillWork.run({ VaultItems.save(item) }) { ok in
            saving = false
            if ok { Reminders.shared.follow(item); done("i" + item.id.uuidString) } else { problem = "It couldn’t be saved. Is The Vault still unlocked?" }
        }
    }
}

// MARK: - New codes and a new recovery key

struct ChangeCodesSheet: View {
    let done: () -> Void
    @State private var pin = ""
    @State private var password = ""
    @State private var newPIN = ""
    @State private var confirmPIN = ""
    @State private var newPassword = ""
    @State private var confirm = ""
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focus: VaultField?

    var body: some View {
        VaultPanel(width: 360) {
            VaultHeading(title: "Change Codes", subtitle: "Your current code and password, then new ones. Everything in The Vault is sealed again with a new key.")
            caption("Your current 4-digit code")
            PINBoxes(pin: $pin, focused: $focus, field: .currentPIN, onComplete: { focus = .current }, label: "Current 4-digit code")
            VaultSecureField(title: "Current password", text: $password, focused: $focus, field: .current)
            Divider().overlay(Color.white.opacity(0.1))
            // The new code twice, as when setting up: one mistyped digit used to lock you out until the recovery key.
            caption("A new 4-digit code")
            PINBoxes(pin: $newPIN, focused: $focus, field: .newPIN, onComplete: { focus = .confirmPIN }, label: "New 4-digit code")
            caption("The new code again")
            PINBoxes(pin: $confirmPIN, focused: $focus, field: .confirmPIN, onComplete: { focus = .newPassword }, label: "New 4-digit code again")
            VaultSecureField(title: "New password", text: $newPassword, focused: $focus, field: .newPassword)
            VaultSecureField(title: "New password again", text: $confirm, focused: $focus, field: .confirm, onSubmit: go)
            PasswordChecklist(password: newPassword).frame(maxWidth: .infinity, alignment: .leading)
            if let problem = problem ?? mismatch { Text(problem).font(.system(size: 11.5)).foregroundStyle(VaultLight.wrong.color) }
            HStack {
                // Not once it's changing them: it went on regardless, and the codes you thought you'd kept no longer worked.
                Button("Cancel", action: done).buttonStyle(UfolioButtonStyle(size: .large, dark: true)).keyboardShortcut(.cancelAction).disabled(busy)
                Button(busy ? "Changing…" : "Change", action: go).buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true)).disabled(!ready)
            }
        }
        .padding(20)
        .background(Color.black)
        .onAppear { focus = .currentPIN }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).accessibilityHidden(true)
    }

    private var mismatch: String? {
        if confirmPIN.count == 4, newPIN.count == 4, confirmPIN != newPIN { return "The two new codes aren’t the same." }
        if !confirm.isEmpty, confirm.count >= newPassword.count, confirm != newPassword { return "The two new passwords aren’t the same." }
        return nil
    }

    private var ready: Bool {
        VaultCrypto.isValidPIN(pin) && !password.isEmpty && VaultCrypto.isValidPIN(newPIN) && newPIN == confirmPIN
            && VaultCrypto.passwordNeeds(newPassword).isEmpty && newPassword == confirm && !busy
    }

    private func go() {
        guard ready else { return }
        if let wait = TheVault.shared.waitBeforeTrying { problem = wait; return }
        busy = true
        problem = nil
        let (pin, password, newPIN, newPassword) = (pin, password, newPIN, newPassword)
        AutofillWork.run({ () -> (right: Bool, changed: Vault.ChangedCodes?) in
            guard Vault.codesAreRight(pin: pin, password: password) else { return (false, nil) }
            return (true, Vault.changeCodes(pin: pin, password: password, newPIN: newPIN, newPassword: newPassword))
        }) { result in
            busy = false
            if let wrong = TheVault.shared.codesTried(right: result.right) { problem = wrong; self.password = ""; return }
            guard let changed = result.changed else { problem = "Your codes couldn’t be changed. Nothing was changed."; return }
            done()
            // A Vault from before new keys came in gets a new recovery key with its new key: the old one opens nothing now.
            if let key = changed.newRecoveryKey { TheVault.shared.madeRecoveryKey = key }
            TheVault.shared.changed()
        }
    }
}

/// Your code and password again, before anything that lets someone into The Vault later without them: a new recovery
/// key, or the Mac's password instead. (Only the Mac's own password was asked, so anyone who knew it, at a Mac left
/// with The Vault open, could make a recovery key of their own and set codes you didn't know.) Wrong ones count as tries.
struct ConfirmCodesSheet: View {
    enum Purpose: String, Identifiable {
        case newRecoveryKey, remember, touchID
        var id: String { rawValue }
    }
    let purpose: Purpose
    let done: () -> Void
    @State private var pin = ""
    @State private var password = ""
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focus: VaultField?

    var body: some View {
        VaultPanel(width: 340) {
            VaultHeading(title: purpose.title, subtitle: purpose.subtitle)
            PINBoxes(pin: $pin, focused: $focus, field: .currentPIN, onComplete: { focus = .current }, label: "Your 4-digit code")
            VaultSecureField(title: "Password", text: $password, focused: $focus, field: .current, onSubmit: go)
            if let problem { Text(problem).font(.system(size: 11.5)).foregroundStyle(VaultLight.wrong.color).multilineTextAlignment(.center) }
            HStack {
                Button("Cancel", action: done).buttonStyle(UfolioButtonStyle(size: .large, dark: true)).keyboardShortcut(.cancelAction).disabled(busy)
                Button(busy ? "Checking…" : "Continue", action: go)
                    .buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true))
                    .disabled(!VaultCrypto.isValidPIN(pin) || password.isEmpty || busy)
            }
        }
        .padding(20)
        .background(Color.black)
        .onAppear { focus = .currentPIN }
    }

    private func go() {
        guard VaultCrypto.isValidPIN(pin), !password.isEmpty, !busy else { return }
        let vault = TheVault.shared
        if let wait = vault.waitBeforeTrying { problem = wait; return }
        busy = true
        problem = nil
        let (pin, password, purpose) = (pin, password, purpose)
        AutofillWork.run({ () -> (right: Bool, key: Vault.PendingRecovery?) in
            guard Vault.codesAreRight(pin: pin, password: password) else { return (false, nil) }
            return (true, purpose == .newRecoveryKey ? Vault.prepareNewRecoveryKey(pin: pin, password: password) : nil)
        }) { result in
            busy = false
            if let wrong = vault.codesTried(right: result.right) { problem = wrong; self.password = ""; return }
            switch purpose {
            case .newRecoveryKey:
                // Locked as it was worked out: dropped, as locking does (its keys stayed in memory behind the locked door).
                guard let pending = result.key, vault.isOpen else { problem = "A new recovery key couldn’t be made. Is The Vault still unlocked?"; return }
                done()
                vault.pendingRecovery = pending
                vault.madeRecoveryKey = pending.text
            case .touchID:
                busy = true   // the codes are checked again, a second or so: Continue looked ready to press meanwhile
                Task {
                    defer { busy = false }
                    if await vault.setTouchID(true, pin: pin, password: password) { done() }
                    else { problem = "Touch ID couldn’t be turned on. Check a fingerprint is set up in System Settings › Touch ID & Password." }
                }
            case .remember:
                busy = true
                Task {
                    defer { busy = false }
                    if await vault.setRemembered(true, pin: pin, password: password) { done() }
                    else { problem = "The Vault’s key couldn’t be kept in your login keychain, so your code is still needed." }
                }
            }
        }
    }
}

extension ConfirmCodesSheet.Purpose {
    var title: String {
        switch self {
        case .newRecoveryKey: "New Recovery Key"
        case .remember: "Use Mac Password"
        case .touchID: "Unlock with Touch ID"
        }
    }
    var subtitle: String {
        switch self {
        case .newRecoveryKey: "Enter your code and password to make a new recovery key."
        case .remember: "Enter your code and password to let your Mac’s password open The Vault instead."
        case .touchID: "Enter your code and password to let Touch ID open The Vault."
        }
    }
}

struct NewRecoveryKeySheet: View {
    let key: String
    /// Made inside The Vault: the old key keeps working until Done (at setup or after recovery it's already in use).
    var pending = false
    let done: () -> Void
    @State private var kept = false

    var body: some View {
        VaultPanel(width: 380) {
            VaultHeading(title: "New Recovery Key", subtitle: pending
                         ? "Write this down and keep it somewhere safe. When you click Done, it replaces your old recovery key, which then stops working."
                         : "Your old recovery key no longer works. Write this one down and keep it somewhere safe. It won’t be shown again.")
            Text(key)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .padding(10)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous).fill(Color.white.opacity(0.07)))
                // Read a character at a time, as at setup (VoiceOver read it as one long word).
                .accessibilityLabel("Recovery key: \(key.map { String($0) }.joined(separator: " "))")
            HStack {
                Button("Copy") { VaultClipboard.copyFromVault(key) }.buttonStyle(UfolioButtonStyle(size: .large, dark: true))
                Button("Print…") { RecoveryPrint.print(key) }.buttonStyle(UfolioButtonStyle(size: .large, dark: true))
            }
            Toggle("I’ve written it down somewhere safe", isOn: $kept).toggleStyle(.checkbox).font(.system(size: 12))
            Button("Done", action: done).buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true)).disabled(!kept).keyboardShortcut(.defaultAction)
        }
        .padding(20)
        .background(Color.black)
    }
}

/// Text you can select, or not (secrets: copied only through VaultClipboard).
struct SelectableText: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.textSelection(.enabled) } else { content.textSelection(.disabled) }
    }
}
