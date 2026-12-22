import AppKit
import Contacts
import SwiftUI

/// Settings › Passwords: AutoFill's switches, when filling asks for Touch ID, and your saved
/// passwords and cards (Ufolio2's Passwords & AutoFill, in v5's style). The list stays locked
/// until Touch ID or your Mac password; seeing or copying a password asks too, and it locks again
/// when you leave the pane or switch to another app. The vault is read and written off the main
/// thread.
struct PasswordsPane: View {
    @AppStorage(Prefs.autofillPasswords) private var passwords = true
    @AppStorage(Prefs.autofillCards) private var cards = true
    @AppStorage(Prefs.autofillContact) private var contact = true
    @AppStorage(Prefs.offerTrials) private var trials = true
    @AppStorage(Prefs.offerReceipts) private var receipts = true
    @AppStorage(Prefs.passwordFillLock) private var fillLock = UserAuth.FillLock.never.rawValue
    @AppStorage(Prefs.vaultUnlockPeriod) private var vaultUnlock = VaultUnlockPeriod.away.rawValue

    @State private var unlocked = false
    @State private var lockCount = 0
    /// Touch ID or the password prompt is up: Ufolio stepping back for it doesn't lock the list.
    @State private var asking = false
    @State private var logins: [SavedLogin] = []
    @State private var revealed: [String: String] = [:]
    @State private var search = ""
    @State private var copiedID: String?
    @State private var editing: LoginSheet.Target?
    @State private var deletingLogin: SavedLogin?

    @State private var cardList: [CardVault.Summary] = []
    @State private var addingCard = false
    @State private var deletingCard: CardVault.Summary?

    @State private var neverSave = PasswordVault.neverSave
    /// Worked out in the background when the pane appears (asking Contacts takes macOS a moment).
    @State private var contactStatus: CNAuthorizationStatus?
    @State private var myName: String?
    @State private var problem: String?
    /// The Vault set up: passwords and cards live there, behind its own door, not in this pane.
    @State private var vaultSetUp = Vault.isSetUp
    /// Bumped when a picked time isn't kept (not unlocked, Touch ID cancelled, not saved): the two pickers are drawn
    /// again showing the setting in use (they were left reading the choice refused, as History's did).
    @State private var pickerRedraw = 0

    /// Keeping The Vault open longer asks first: anyone at the Mac could set it to a day while it was locked, and it
    /// then stayed open all day, through the screen locking, from your next unlock. A shorter time needs no asking.
    private var unlockPeriod: Binding<String> {
        // An unknown value is until you step away, as VaultUnlockPeriod.current reads it (the picker showed blank).
        Binding(get: { VaultUnlockPeriod(rawValue: vaultUnlock)?.rawValue ?? VaultUnlockPeriod.away.rawValue }, set: { new in
            // Either way it's kept inside The Vault, so it has to be open (opened properly, not just to fill): a shorter
            // time chosen while it was locked was never kept there, and a longer one in the settings then counted.
            guard !Vault.isSetUp || TheVault.shared.state == .open else { problem = "Unlock The Vault first to change this."; pickerRedraw += 1; return }
            // Compared with the time that applies now (after an update, the settings could say longer than that).
            let longer = (VaultUnlockPeriod(rawValue: new)?.duration ?? 0) > (VaultUnlockPeriod.current.duration ?? 0)
            guard longer else {
                vaultUnlock = new
                AutofillWork.run({ Vault.update { $0.unlockPeriod = new } }) { _ in }
                return
            }
            confirm("keep The Vault unlocked for longer") {
                AutofillWork.run({ Vault.update { $0.unlockPeriod = new } }) { saved in
                    if saved { vaultUnlock = new } else { problem = "That couldn’t be saved in The Vault."; pickerRedraw += 1 }
                }
            }
        })
    }
    /// Asking less often before filling asks first, likewise (anyone at the Mac could switch it to Never).
    private var fillLockChoice: Binding<String> {
        // An unknown value is Never, as FillLock.current reads it (the picker showed blank).
        Binding(get: { UserAuth.FillLock(rawValue: fillLock)?.rawValue ?? UserAuth.FillLock.never.rawValue }, set: { new in
            let order = UserAuth.FillLock.allCases
            let rank = { (raw: String) in order.firstIndex { $0.rawValue == raw } ?? 0 }
            guard rank(new) < rank(fillLock) else { fillLock = new; return }
            confirm("ask less often before filling passwords") { fillLock = new }
        })
    }

    private var filtered: [SavedLogin] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()   // a stray space found nothing
        return q.isEmpty ? logins : logins.filter { $0.host.lowercased().contains(q) || $0.account.lowercased().contains(q) }
    }

    var body: some View {
        SettingsPage(pane: .passwords) {
            Section {
                LabeledContent {
                    Button(vaultSetUp ? "Open The Vault…" : "Set Up The Vault…") { VaultWindow.show() }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("The Vault")
                            Text(vaultSetUp
                                 ? "Your passwords, cards, bank details, PINs and notes, locked behind your code and password."
                                 : "Keep your passwords, cards, bank details, PINs and notes behind a code and password of your own. Your saved passwords and cards move in.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "lock.shield.fill").foregroundStyle(.green)
                    }
                }
            } footer: {
                if vaultSetUp {
                    Text(VaultCrypto.summary).font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
            }

            if vaultSetUp {
                Section {
                    Picker("Keep The Vault unlocked", selection: unlockPeriod) {
                        ForEach(VaultUnlockPeriod.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .id(pickerRedraw)
                } footer: {
                    if let period = VaultUnlockPeriod(rawValue: vaultUnlock), period.duration != nil {
                        Label {
                            Text("Not recommended. Once unlocked, The Vault stays open \(period == .day ? "for a day" : period.label.lowercased()), even while you’re away, your Mac sleeps or its screen locks: anyone using your Mac can see everything in it. It still locks when Ufolio quits, and you can lock it yourself at any time.")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .font(.callout)
                        .foregroundStyle(.orange)
                    } else {
                        Text("The Vault locks after 15 minutes away, when your Mac sleeps or its screen locks, and when Ufolio quits.")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                SettingToggle(title: "Free trials",
                              detail: "Offers to remind you before a trial starts charging.",
                              symbol: "bell.fill", color: .orange, isOn: $trials)
                SettingToggle(title: "Receipts",
                              detail: "Offers to keep an order’s total and last day to return it.",
                              symbol: "bag.fill", color: .teal, isOn: $receipts)
            } footer: {
                Text("Pages are read on this Mac, and only those that look like an order or a subscription. Nothing is kept unless you say so. Not in private windows, and English pages only for now. A reminder’s name, date and page are also kept outside The Vault, so it can reach you while The Vault is locked.")
                    .foregroundStyle(.secondary)
            }

            Section {
                SettingToggle(title: "Usernames and passwords",
                              detail: "Offers to save passwords when you sign in, and fills them in next time.",
                              symbol: "key.fill", color: .gray, isOn: $passwords)
                SettingToggle(title: "Credit cards",
                              detail: "Fills in card details on checkout pages. Security codes are never stored.",
                              symbol: "creditcard.fill", color: .blue, isOn: $cards)
                SettingToggle(title: "Using information from my contact card",
                              detail: myName.map { "Fills in forms as \($0)." } ?? "Fills in names, emails, phone numbers and addresses.",
                              symbol: "person.crop.circle.fill", color: .green, isOn: $contact)
                if contact, let contactStatus {
                    LabeledContent(contactStatus == .authorized ? "Your details come from your card in Contacts."
                                   : contactStatus == .notDetermined ? "Ufolio needs your permission to read your contact card."
                                   : "Ufolio isn’t allowed to read your contact card.") {
                        if contactStatus == .notDetermined {
                            Button("Allow Access…") { askForContacts() }
                        } else if contactStatus == .authorized {
                            Button("Open Contacts") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Contacts.app")) }
                        } else {
                            Button("Open System Settings…") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") { NSWorkspace.shared.open(url) }
                            }
                        }
                    }
                }
            } header: {
                Text("AutoFill web forms")
            } footer: {
                Text("AutoFill only fills in secure (https) pages, and only fills a password in on the exact site it was saved for.")
                    .foregroundStyle(.secondary)
            }

            if !vaultSetUp {
            Section {
                Picker("Ask for Touch ID or your Mac password before filling", selection: fillLockChoice) {
                    ForEach(UserAuth.FillLock.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .id(pickerRedraw)
            } header: {
                Text("Security")
            } footer: {
                Text("Seeing or copying a password here always asks. Your passwords are encrypted on this Mac and never synced, and FileVault protects them while your Mac is locked or off.")
                    .foregroundStyle(.secondary)
            }

            Section {
                passwordList
            } header: {
                Text("Passwords")
            }

            Section {
                if cardList.isEmpty {
                    EmptyNote("No cards saved.")
                }
                ForEach(cardList) { card in
                    HStack(spacing: 10) {
                        Image(systemName: "creditcard.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(card.label)
                        Spacer()
                        Button { deletingCard = card } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Delete")
                            .accessibilityLabel("Delete \(card.label)")
                    }
                    .contextMenu { Button("Delete…") { deletingCard = card } }
                }
                LabeledContent("") {
                    Button("Add Card…") { addingCard = true }
                }
            } header: {
                Text("Credit cards")
            }
            }

            if !neverSave.isEmpty {
                Section("Never save passwords for") {
                    ForEach(neverSave, id: \.self) { host in
                        HStack(spacing: 8) {
                            SiteFavicon(host: host)
                            Text(host)
                            Spacer()
                            Button("Remove") {
                                PasswordVault.neverSave = PasswordVault.neverSave.filter { $0 != host }
                                withAnimation(Motion.contentSmooth) { neverSave = PasswordVault.neverSave }
                            }
                            .accessibilityLabel("Remove \(host)")
                        }
                    }
                }
            }
        }
        .animation(Motion.contentSmooth, value: unlocked)
        // While the list is open, Settings stays out of screenshots and screen sharing, as The Vault's window does: a
        // password shown here was in every recording and shared screen. (On the whole pane: a row scrolled out of sight
        // leaves the window.)
        .background { if unlocked { KeepOutOfCaptures() } }
        .onAppear { vaultSetUp = Vault.isSetUp; load() }
        .onChange(of: TheVault.shared.revision) { _, _ in
            let now = Vault.isSetUp
            guard now != vaultSetUp else { return }
            withAnimation(Motion.contentSmooth) { vaultSetUp = now }
            lock()
            // The Vault erased: the cards listed before it was set up came back, though they'd gone.
            if now { cardList = [] } else { reloadCards() }
        }
        .onDisappear(perform: lock)
        // The pane outlives its closed window, so closing Settings locks too.
        // Opened again, the sites you've said Never for since are listed (the pane outlives its window, so onAppear
        // didn't come again and the list was as it was when Settings last closed).
        .onChange(of: SettingsWindow.model.isOpen) { _, open in if open { neverSave = PasswordVault.neverSave } else { lock() } }
        // Locks again as soon as you switch to another app.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in if !asking { lock() } }
        // And when the Mac sleeps or its screen locks, as The Vault does: Ufolio stays the active app then, so
        // the list (and any password shown) was still there when you came back.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in lock() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in lock() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked")).receive(on: RunLoop.main)) { _ in lock() }
        .sheet(item: $editing) { target in
            // Passwords shown are hidden again: one just changed stayed on show as the old one.
            LoginSheet(target: target, existing: logins, confirm: confirm) { revealed = [:]; reloadLogins() }
        }
        .sheet(isPresented: $addingCard) {
            CardSheet { reloadCards() }
        }
        .ask(about: $deletingLogin) { login in
            .delete("Delete the password for \(login.host)?",
                    "\(login.account.isEmpty ? "This password" : "The password for \(login.account)") will be deleted from Ufolio. This can’t be undone.") { delete(login) }
        }
        .ask(about: $deletingCard) { card in
            .delete("Delete “\(card.label)”?", "This card will be deleted from Ufolio. This can’t be undone.") { delete(card) }
        }
        .ask(about: $problem) { .problem($0) }
    }

    // MARK: Passwords

    @ViewBuilder private var passwordList: some View {
        if !unlocked {
            LabeledContent {
                // No Return shortcut: Return in the sidebar's search asked for Touch ID.
                Button("Unlock…", action: unlock)
            } label: {
                Label("Your passwords are locked.", systemImage: "lock.fill")
            }
        } else {
            HStack(spacing: 8) {
                SidebarSearchField(text: $search)
                Button("Add Password…") { editing = .new }
                // Asks again on Unlock: the minute's grace from the last Touch ID let Unlock… straight after Lock show
                // every password without asking.
                Button("Lock") { UserAuth.lock(); lock() }
            }
            // Filtered once a redraw (it was twice: every saved password lowercased and searched again for each).
            let shown = filtered
            if logins.isEmpty {
                EmptyNote("No saved passwords yet. Ufolio offers to save one when you sign in to a website.")
            } else if shown.isEmpty {
                // A search that matched nothing left a blank list, as if every password had gone.
                EmptyNote("No passwords match “\(search.trimmingCharacters(in: .whitespaces))”.")
            }
            ForEach(shown) { login in
                LoginRow(login: login, revealed: revealed[login.id], copied: copiedID == login.id,
                         onReveal: { toggleReveal(login) }, onCopy: { copy(login) },
                         onEdit: { editing = .edit(login) }, onDelete: { deletingLogin = login })
            }
        }
    }

    /// Touch ID or the Mac's password, then `then` (on the main thread) if you passed.
    private func confirm(_ reason: String, then: @escaping () -> Void) {
        asking = true
        UserAuth.confirm(reason) { ok in
            asking = false
            if ok { then() } else { pickerRedraw += 1 }   // a picker's refused choice isn't left showing
        }
    }

    private func unlock() {
        confirm("show your saved passwords") {
            // Settings closed while it asked: the list was unlocked behind it, and showing when next opened.
            guard SettingsWindow.model.isOpen else { return }
            let asked = lockCount
            AutofillWork.run({ PasswordVault.logins() }) { all in
                // Locked again while they were being read (you switched apps): they stay locked.
                guard asked == lockCount else { return }
                logins = all
                unlocked = true
            }
        }
    }

    private func lock() {
        lockCount += 1
        unlocked = false
        revealed = [:]
        logins = []
        search = ""
        editing = nil
        deletingLogin = nil   // its question stayed up over the locked list, and still deleted
    }

    private func reloadLogins() {
        guard unlocked else { return }
        AutofillWork.run({ PasswordVault.logins() }) { all in if unlocked { logins = all } }
    }

    /// Shows or hides a password. Read in the background: an older password still in the keychain
    /// makes macOS ask once, and Ufolio used to freeze behind that question.
    private func toggleReveal(_ login: SavedLogin) {
        if revealed[login.id] != nil { revealed[login.id] = nil; return }
        confirm("show your password for \(login.host)") {
            guard unlocked else { return }
            AutofillWork.run({ PasswordVault.password(for: login) }) { password in
                guard unlocked else { return }
                if let password { revealed[login.id] = password } else { problem = "That password couldn’t be read." }
            }
        }
    }

    /// Copies a password and clears it from the clipboard 90 s later (if it's still there).
    private func copy(_ login: SavedLogin) {
        confirm("copy your password for \(login.host)") {
            guard unlocked else { return }
            AutofillWork.run({ PasswordVault.password(for: login) }) { password in
                // Locked while it was read (you switched apps): not copied after all.
                guard unlocked else { return }
                guard let password else { problem = "That password couldn’t be read."; return }
                // As The Vault copies: hidden from clipboard-history apps, cleared after 90 s, as Ufolio quits and as The
                // Vault locks (copied here, it stayed after locking, and each copy added a watch for quitting).
                VaultClipboard.copy(password)
                withAnimation(Motion.contentHover) { copiedID = login.id }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if copiedID == login.id { withAnimation(Motion.contentHover) { copiedID = nil } }
                }
            }
        }
    }

    private func delete(_ login: SavedLogin) {
        AutofillWork.run({ PasswordVault.delete(login) }) { ok in
            if ok { withAnimation(Motion.contentSmooth) { logins.removeAll { $0.id == login.id } } }
            else { problem = "The password for \(login.host) couldn’t be deleted." }
            revealed[login.id] = nil
        }
    }

    // MARK: Cards and your contact card

    private func load() {
        neverSave = PasswordVault.neverSave
        if !Vault.isSetUp { reloadCards() }
        // Asked in the background: checking the Contacts permission takes macOS about 0.2 s, and
        // this pane used to freeze for that long every time it opened.
        AutofillWork.run({ () -> (CNAuthorizationStatus, String?) in
            let status = MyCard.status
            return (status, status == .authorized ? MyCard.displayName : nil)
        }) { status, name in
            contactStatus = status
            myName = name
        }
    }

    private func reloadCards() {
        AutofillWork.run({ CardVault.list() }) { cardList = $0 }
    }

    private func delete(_ card: CardVault.Summary) {
        AutofillWork.run({ CardVault.delete(card.id) }) { ok in
            if !ok { problem = "That card couldn’t be deleted." }
            reloadCards()
        }
    }

    private func askForContacts() {
        MyCard.requestAccess { _ in load() }
    }
}

/// One saved password: its site, username, the password (dots until shown) and what you can do.
private struct LoginRow: View {
    let login: SavedLogin
    let revealed: String?
    let copied: Bool
    let onReveal: () -> Void
    let onCopy: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            SiteFavicon(host: login.host)
            VStack(alignment: .leading, spacing: 1) {
                Text(login.host).lineLimit(1).truncationMode(.middle)
                Text(login.account.isEmpty ? "(no username)" : login.account)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(revealed ?? "••••••••")
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityLabel(revealed == nil ? "Password hidden" : "Password")
                .accessibilityValue(revealed ?? "")
            Button(action: onReveal) { Image(systemName: revealed == nil ? "eye" : "eye.slash") }
                .help(revealed == nil ? "Show Password" : "Hide Password")
                .accessibilityLabel(revealed == nil ? "Show password" : "Hide password")
            Button(action: onCopy) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").symbolSwaps(on: copied)
            }
            .help("Copy Password (cleared from the clipboard after 90 seconds)")
            .accessibilityLabel(copied ? "Copied" : "Copy password")
            Button(action: onEdit) { Image(systemName: "pencil") }
                .help("Edit")
                .accessibilityLabel("Edit password for \(login.host)")
            Button(action: onDelete) { Image(systemName: "trash") }
                .help("Delete")
                .accessibilityLabel("Delete password for \(login.host)")
        }
        .buttonStyle(.borderless)
        .contextMenu {
            Button(revealed == nil ? "Show Password" : "Hide Password", action: onReveal)
            Button("Copy Password", action: onCopy)
            if !login.account.isEmpty {
                Button("Copy Username") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(login.account, forType: .string)
                }
            }
            Divider()
            Button("Edit…", action: onEdit)
            Button("Delete…", action: onDelete)
        }
    }
}

/// A site's icon from the icon cache (a globe until one is known).
private struct SiteFavicon: View {
    let host: String
    var body: some View {
        Group {
            if let icon = Favicons.shared.icon(for: URL(string: "https://\(host)")) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "globe").foregroundStyle(.secondary)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Keeps the window it's in out of screenshots and screen sharing while it's there (as The Vault's window is), and lets
/// it be seen again once it's gone.
private struct KeepOutOfCaptures: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Shield() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Shield: NSView {
        private weak var shielded: NSWindow?
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== shielded { shielded?.sharingType = .readOnly; shielded = nil }
            super.viewWillMove(toWindow: newWindow)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            shielded = window
            window.sharingType = .none
        }
    }
}

// MARK: - Adding or editing a password

private struct LoginSheet: View {
    enum Target: Identifiable {
        case new
        case edit(SavedLogin)
        var id: String {
            switch self {
            case .new: return "new"
            case .edit(let login): return login.id
            }
        }
    }

    let target: Target
    /// The passwords already saved, to say when one would be replaced.
    let existing: [SavedLogin]
    /// The pane's own asking (Touch ID or your Mac password), so its prompt doesn't count as leaving
    /// Ufolio: asked here directly, the list locked and this sheet closed under it.
    let confirm: (String, @escaping () -> Void) -> Void
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var website = ""
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    /// The saved password as read (only that one asks before it shows).
    @State private var saved: String?
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?

    private var original: SavedLogin? {
        if case .edit(let login) = target { return login }
        return nil
    }
    /// Its own site, left as it is, is always fine: one saved on a local name ("https://nas") couldn't be edited at all.
    private var host: String? { website == original?.host ? website : PasswordVault.host(from: website) }
    private var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Another saved password this one would replace.
    private var replaces: SavedLogin? {
        guard let host else { return nil }
        return existing.first { $0.host == host && $0.account == account && $0.id != original?.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(original == nil ? "Add a Password" : "Edit Password").font(.headline)
            Form {
                // Never "corrected" as typed, as in The Vault's editor (a password was saved as something you never typed).
                TextField("Website", text: $website, prompt: Text("example.com")).autocorrectionDisabled()
                TextField("Username", text: $username, prompt: Text("Optional")).autocorrectionDisabled()
                LabeledContent("Password") {
                    HStack(spacing: 6) {
                        Group {
                            if showPassword {
                                TextField("Password", text: $password).font(.body.monospaced()).autocorrectionDisabled()
                            } else {
                                SecureField("Password", text: $password)
                            }
                        }
                        .labelsHidden()
                        .disabled(loading)
                        Button { toggleShown() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                            .buttonStyle(.borderless)
                            .disabled(loading)   // before the saved one is in, it showed it without asking
                            .help(showPassword ? "Hide Password" : "Show Password")
                            .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                        Button { password = PasswordGenerator.make(); showPassword = true } label: { Image(systemName: "wand.and.stars") }
                            .buttonStyle(.borderless)
                            .disabled(loading)   // the saved one then replaced the new one, and showed without asking
                            .help("Use a Strong Password")
                            .accessibilityLabel("Use a strong password")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .transition(.opacity)
            } else if let replaces {
                Text("This replaces the saved password for \(replaces.account.isEmpty ? "(no username)" : replaces.account) on \(replaces.host).")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "Add Password" : "Save", action: save)
                    .buttonStyle(UfolioButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                    .disabled(host == nil || password.isEmpty || loading || saving)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(KeepOutOfCaptures())   // the password it shows, out of screenshots and screen sharing
        .animation(Motion.contentSmooth, value: error)
        .onAppear(perform: fillIn)
        // "Couldn’t be saved" stayed up (hiding the "This replaces…" note) after you'd changed what was typed, as the card sheet clears its own.
        .onChange(of: website) { if !loading { error = nil } }
        .onChange(of: username) { if !loading { error = nil } }
        .onChange(of: password) { if !loading { error = nil } }
    }

    /// Showing a saved password asks first, as everywhere else in the pane: the list stays unlocked while
    /// you're in it, and the eye here showed it to whoever was at the Mac. One you're typing, or one just
    /// made, shows straight away.
    private func toggleShown() {
        guard !showPassword, let original, password == saved else { showPassword.toggle(); return }
        confirm("show your password for \(original.host)") { showPassword = true }
    }

    /// Editing: the saved values, with the password read in the background (the list was
    /// unlocked with Touch ID or your Mac password to get here).
    private func fillIn() {
        guard let original else { return }
        website = original.host
        username = original.account
        loading = true
        AutofillWork.run({ PasswordVault.password(for: original) }) { saved in
            loading = false
            if let saved { password = saved; self.saved = saved } else { error = "The saved password couldn’t be read." }
        }
    }

    private func save() {
        guard let host else { error = "Enter a website, like example.com."; return }
        guard !password.isEmpty else { error = "Enter a password."; return }
        saving = true
        let account = account, password = password, original = original
        AutofillWork.run({ () -> Bool in
            if let original { return PasswordVault.replace(original, host: host, account: account, password: password) }
            return PasswordVault.save(host: host, account: account, password: password)
        }) { ok in
            saving = false
            guard ok else { error = "The password couldn’t be saved."; return }
            onSave()
            dismiss()
        }
    }
}

// MARK: - Adding a card

private struct CardSheet: View {
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var name = ""
    // Cards are dated in the Gregorian calendar whatever the Mac's: on a Buddhist one, a new card expired in 2571.
    private static let calendar = Calendar(identifier: .gregorian)
    @State private var month = Self.calendar.component(.month, from: Date())
    @State private var year = Self.calendar.component(.year, from: Date()) + 2
    @State private var error: String?
    @State private var saving = false

    private var thisYear: Int { Self.calendar.component(.year, from: Date()) }
    private var digits: String { number.filter { $0.isASCII && $0.isNumber } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a Card").font(.headline)
            Text("Saved encrypted on this Mac. The security code is never stored.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Card number", text: $number, prompt: Text("1234 5678 9012 3456"))
                    .monospacedDigit()
                    .onChange(of: number) { _, typed in
                        // Grouped in fours as you type, and no longer than a card number can be.
                        let d = String(typed.filter { $0.isASCII && $0.isNumber }.prefix(19))
                        let grouped = stride(from: 0, to: d.count, by: 4).map { i -> String in
                            let start = d.index(d.startIndex, offsetBy: i)
                            return String(d[start..<d.index(start, offsetBy: min(4, d.count - i))])
                        }.joined(separator: " ")
                        if grouped != typed { number = grouped }
                        error = nil
                    }
                TextField("Name on card", text: $name, prompt: Text("As it appears on the card")).autocorrectionDisabled()
                LabeledContent("Expires") {
                    HStack(spacing: 6) {
                        Picker("Month", selection: $month) {
                            ForEach(1...12, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                        }
                        .onChange(of: month) { error = nil }
                        Picker("Year", selection: $year) {
                            ForEach(thisYear...(thisYear + 15), id: \.self) { Text(String($0)).tag($0) }
                        }
                        .onChange(of: year) { error = nil }   // "That card has expired." stayed after you fixed the date
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Card", action: save)
                    .buttonStyle(UfolioButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                    .disabled(digits.count < 12 || saving)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(KeepOutOfCaptures())   // the card number typed, out of screenshots and screen sharing
        .animation(Motion.contentSmooth, value: error)
    }

    private func save() {
        guard SavedCard.isValidNumber(digits) else {
            error = "That card number doesn’t look right."
            return
        }
        let now = Self.calendar.dateComponents([.year, .month], from: Date())
        if year < now.year ?? 0 || (year == now.year && month < now.month ?? 0) {
            error = "That card has expired."   // it was saved, and offered at checkouts to be declined
            return
        }
        let card = SavedCard(name: name.trimmingCharacters(in: .whitespaces), number: digits, expMonth: month, expYear: year)
        saving = true
        AutofillWork.run({ CardVault.save(card) }) { ok in
            saving = false
            guard ok else { error = "The card couldn’t be saved."; return }
            onSave()
            dismiss()
        }
    }
}
