import AppKit
import SwiftUI

/// Throwaway Email's slide-out, from the ⋯ menu: your throwaway addresses, each one's inbox, and its emails, with the
/// code or confirmation link in one ready to copy or open. Kept outside The Vault, so nothing needs unlocking.
struct ThrowawayEmailPanel: View {
    static let title = "Throwaway Email", symbol = "envelope.badge.shield.half.filled.fill"
    /// Opens an email's link in the window the card is in.
    let openLink: (URL) -> Void
    init(openLink: @escaping (URL) -> Void) { self.openLink = openLink }
    /// The tick after Copy Address, and which copy it's for.
    @State private var justCopied = false
    @State private var copies = 0
    @State private var aliases: [EmailAlias] = []
    @State private var loaded = false
    @State private var shown: EmailAlias?
    @State private var messages: [AliasMessage] = []
    @State private var checking = false
    @State private var opened: AliasMessage?
    @State private var text = ""
    @State private var opening = false
    @State private var found: (code: String?, link: URL?) = (nil, nil)
    @State private var making = false
    /// The address being burnt, while Guerrilla Mail deletes its emails.
    @State private var burning: UUID?
    @State private var problem: String?
    /// Which read of the list is newest: an older one finishing last put back an address just burnt.
    @State private var loads = 0
    private static let relative = RelativeDateTimeFormatter()
    /// "5 minutes ago"; under a minute (or ahead, by Guerrilla Mail's clock) "just now": a new address was made "in 0 seconds".
    private static func ago(_ date: Date) -> String {
        let now = Date()
        return now.timeIntervalSince(date) < 60 ? "just now" : relative.localizedString(for: date, relativeTo: now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let opened, let shown { message(opened, in: shown) }
            else if let shown { inbox(shown) }
            else { addresses }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: SlideOut.width)
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: EmailAliases.changed)) { _ in load() }
        // While an inbox is out, new email turns up by itself (a code arriving meant pressing Check each time). Stops as
        // the card goes away.
        .task(id: shown?.id) {
            guard let id = shown?.id else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let alias = shown, alias.id == id, opened == nil, !checking else { continue }
                check(alias, quietly: true)
            }
        }
    }

    // MARK: The addresses

    private var addresses: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Image(systemName: Self.symbol).font(.system(size: 18)).foregroundStyle(.secondary)
                Text(Self.title).font(.title3.weight(.semibold))
                Spacer()
                Button { make() } label: { Label(making ? "Making…" : "New", systemImage: "plus") }
                    .buttonStyle(UfolioButtonStyle(prominent: true)).disabled(making)
            }
            Text("Addresses for sign-ups, so sites never get yours. A new one is copied, ready to paste.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if loaded && aliases.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray").font(.system(size: 24)).foregroundStyle(.tertiary)
                    Text("No addresses yet").font(.headline)
                    Text("Make one here, or choose Use a Throwaway Email in a sign-up form’s email box. Guerrilla Mail keeps each email for an hour, and the address goes when you quit Ufolio, so don’t use one for an account you’ll need to recover.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(16).frame(maxWidth: .infinity).guardCard()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(aliases.enumerated()), id: \.element.id) { i, alias in
                        if i > 0 { Divider().padding(.leading, 12) }
                        Button { show(alias) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(alias.address).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                                    Text((alias.host.isEmpty ? "Made by you" : "For \(alias.host)") + " · " + Self.ago(alias.created))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Copy Address") { copyAddress(alias.address) }
                            Divider()
                            Button("Burn Address…", role: .destructive) { confirmBurn(alias) }
                        }
                    }
                }
                .guardCard()
            }
        }
    }

    // MARK: One inbox

    private func inbox(_ alias: EmailAlias) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { shown = nil; messages = []; problem = nil } label: { Label("Addresses", systemImage: "chevron.left") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                PanelIconButton(symbol: justCopied ? "checkmark" : "doc.on.doc", help: justCopied ? "Copied" : "Copy Address") { copyAddress(alias.address) }
                PanelIconButton(symbol: "arrow.clockwise", help: "Check for New Email") { check(alias) }.disabled(checking)
            }
            Text(alias.address).font(.headline).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            if messages.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray").font(.system(size: 24)).foregroundStyle(.tertiary)
                    Text(checking ? "Checking…" : "No email yet").font(.headline)
                    Text("Emails sent to this address show here by themselves, and are kept for an hour. They can take a few minutes to arrive.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(16).frame(maxWidth: .infinity).guardCard()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { i, m in
                        if i > 0 { Divider().padding(.leading, 12) }
                        Button { open(m, in: alias) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(Self.plain(m.fromName.isEmpty ? m.from : m.fromName)).font(.callout.weight(m.seen ? .regular : .semibold)).lineLimit(1)
                                    Spacer()
                                    Text(Self.ago(m.received)).font(.caption2).foregroundStyle(.tertiary)
                                }
                                Text(Self.subject(m)).font(.callout).lineLimit(1)
                                Text(Self.plain(m.intro)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .guardCard()
            }
            // Done with it: the address and its inbox go for good (it was only in the address list's right-click menu).
            Button(role: .destructive) { confirmBurn(alias) } label: {
                Label(burning == alias.id ? "Burning…" : "Burn Address", systemImage: "flame.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(UfolioButtonStyle())
            .foregroundStyle(.red)
            .disabled(burning == alias.id)
            .help("Deletes its emails at Guerrilla Mail, and this address from Ufolio")
        }
    }

    // MARK: One email

    private func message(_ m: AliasMessage, in alias: EmailAlias) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { opened = nil; problem = nil } label: { Label("Inbox", systemImage: "chevron.left") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            Text(Self.subject(m)).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text("From \(Self.plain(m.fromName.isEmpty ? m.from : "\(m.fromName) <\(m.from)>"))").font(.caption).foregroundStyle(.secondary)
            if let code = found.code {
                Button { VaultClipboard.copy(code) } label: { Label("Copy Code \(code)", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                    .buttonStyle(UfolioButtonStyle(prominent: true))
            }
            if let link = found.link {
                Button { openLink(link) } label: { Label("Open Confirmation Link", systemImage: "arrow.up.forward").frame(maxWidth: .infinity) }
                    .buttonStyle(UfolioButtonStyle()).help(link.absoluteString)
            }
            Text(opening ? "Opening…" : text.isEmpty ? "This email has no text." : text)
                .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .padding(12).guardCard()
        }
    }

    /// An email sent without a subject says so, as Mail does (its line was blank).
    private static func subject(_ m: AliasMessage) -> String {
        let subject = plain(m.subject).trimmingCharacters(in: .whitespaces)
        return subject.isEmpty ? "No subject" : subject
    }

    /// A sender's name, address or subject without the marks that turn text round, or control characters: an email
    /// "from" "moc.lapyap@" with them read as paypal.com, as a page's title did in the sidebar.
    private static func plain(_ text: String) -> String {
        let turning: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { !turning.contains($0.value) && $0.properties.generalCategory != .control })
        return String(scalars)
    }

    // MARK: Work

    /// An address isn't a secret: copied as any text is (The Vault's copy wiped it after 90 seconds, mid sign-up).
    private func copyAddress(_ address: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
        justCopied = true
        copies += 1
        let copy = copies
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { if copies == copy { justCopied = false } }
    }

    private func load() {
        loads += 1
        let asked = loads
        AutofillWork.run({ EmailAliases.all() }) { list in
            guard asked == loads else { return }
            aliases = list
            loaded = true
            if let current = shown, !list.contains(where: { $0.id == current.id }) { shown = nil; opened = nil; messages = [] }
        }
    }

    private func show(_ alias: EmailAlias) {
        problem = nil
        shown = alias
        opened = nil
        messages = []
        check(alias)
    }

    /// `quietly`: the check every few seconds, which says nothing if Guerrilla Mail is busy (it said so every 10 seconds).
    private func check(_ alias: EmailAlias, quietly: Bool = false) {
        checking = true
        Task { @MainActor in
            defer { if shown?.id == alias.id || shown == nil { checking = false } }
            do {
                let list = try await Task.detached { try await EmailAliases.messages(for: alias) }.value
                if shown?.id == alias.id { messages = list; if opened == nil { problem = nil } }
            } catch {
                // Only over the inbox it's about: you may have gone back, or on to another.
                if !quietly, shown?.id == alias.id { problem = AutofillCenter.aliasProblem(error) }
            }
        }
    }

    private func open(_ m: AliasMessage, in alias: EmailAlias) {
        problem = nil
        opened = m
        opening = true
        text = ""
        found = (nil, nil)
        Task { @MainActor in
            do {
                // The code and link looked for off the main thread too: the link finder alone, over a long email, held up the
                // window as it opened.
                let (body, code, link) = try await Task.detached { () -> (String, String?, URL?) in
                    let body = try await EmailAliases.body(of: m, in: alias)
                    return (body, EmailAliases.confirmationCode(in: body), EmailAliases.confirmLink(in: body))
                }.value
                if opened?.id == m.id { opening = false; text = body; found = (code, link) }
            } catch {
                guard opened?.id == m.id else { return }   // gone back, or on to another email, since
                opened = nil
                problem = AutofillCenter.aliasProblem(error)
            }
        }
    }

    private func make() {
        making = true
        problem = nil
        Task { @MainActor in
            defer { making = false }
            do {
                let alias = try await Task.detached { try await EmailAliases.makeAlias(for: "") }.value
                copyAddress(alias.address)
                show(alias)
            } catch {
                problem = AutofillCenter.aliasProblem(error)
            }
        }
    }

    private func confirmBurn(_ alias: EmailAlias) {
        guard let window = NSApp.keyWindow else { return }
        let alert = UfolioAlert()
        alert.symbol = "flame.fill"
        alert.messageText = "Burn This Address?"
        alert.informativeText = "Every email sent to \(alias.address) is deleted at Guerrilla Mail, and Ufolio forgets the address. You won’t see email sent to it any more."
        let delete = alert.addButton(withTitle: "Burn")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            burning = alias.id
            Task { @MainActor in
                do {
                    try await Task.detached { try await EmailAliases.remove(alias) }.value
                    if shown?.id == alias.id { shown = nil; opened = nil; messages = [] }   // back to the list
                } catch { problem = AutofillCenter.aliasProblem(error) }
                burning = nil
            }
        }
    }
}
