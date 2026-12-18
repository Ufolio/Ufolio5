import AppKit
import CoreImage
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The Vault's tools, under its kinds in the sidebar: Password Health, Two-Factor Codes, Passkeys,
/// Documents and Throwaway Email. Each takes the list and detail space when picked.
enum VaultTool: String, CaseIterable, Identifiable {
    case health, codes, passkeys, documents, email
    var id: String { rawValue }
    var title: String {
        switch self {
        case .health: "Password Health"
        case .codes: "Two-Factor Codes"
        case .passkeys: "Passkeys"
        case .documents: "Documents"
        case .email: "Throwaway Email"
        }
    }
    var symbol: String {
        switch self {
        case .health: "heart.text.square.fill"
        case .codes: "number.square.fill"
        case .passkeys: "person.badge.key.fill"
        case .documents: "doc.fill"
        case .email: "envelope.badge.shield.half.filled.fill"
        }
    }
    var tint: Color {
        switch self {
        case .health: Color(red: 1.0, green: 0.42, blue: 0.5)
        case .codes: Color(red: 0.45, green: 0.75, blue: 1.0)
        case .passkeys: Color(red: 0.55, green: 0.95, blue: 0.85)
        case .documents: Color(red: 0.95, green: 0.8, blue: 0.5)
        case .email: Color(red: 0.8, green: 0.65, blue: 1.0)
        }
    }

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .health: VaultHealthView()
        case .codes: VaultCodesView()
        case .passkeys: VaultPasskeysView()
        case .documents: VaultDocumentsView()
        case .email: VaultEmailView()
        }
    }
}

// MARK: - Shared pieces

/// A tool's title bar: its symbol, name and a line about it, with its buttons on the right.
private struct ToolHeader<Trailing: View>: View {
    let tool: VaultTool
    let subtitle: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: tool.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tool.tint)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tool.tint.opacity(0.14)))
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.title).font(.system(size: 17, weight: .bold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(2)
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 22)
        .padding(.top, 40)
        .padding(.bottom, 14)
    }
}

/// An empty tool: a symbol, a heading and a line on what goes here.
private struct ToolEmpty: View {
    let symbol: String
    let title: String
    let text: String
    var body: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.white.opacity(0.22))
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            Text(text).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center).frame(maxWidth: 340)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// A row card in a tool's list.
private struct ToolCard<Content: View>: View {
    var selected = false
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.white.opacity(0.11) : Color.white.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
    }
}

private struct ToolButton: View {
    let title: String
    var symbol: String?
    var prominent = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .buttonStyle(VaultButtonStyle(prominent: prominent))
        .fixedSize()
    }
}

private let relative: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .full
    return f
}()

// MARK: - Password Health

private struct VaultHealthView: View {
    private var vault: TheVault { TheVault.shared }
    @State private var reports: [PasswordHealth.Report] = []
    @State private var total = 0
    @State private var checking = false
    /// The breach check under way: called off when this screen goes (it carried on in the background).
    @State private var checkTask: Task<Void, Never>?
    @State private var lastChecked: Date?
    @State private var loaded = false
    @State private var offline = false

    var body: some View {
        VStack(spacing: 0) {
            ToolHeader(tool: .health, subtitle: subtitle) {
                ToolButton(title: checking ? "Checking…" : "Check for Breaches", symbol: "arrow.clockwise") { check(force: true) }
                    .disabled(checking || total == 0)
                    .help("Checks your passwords against known data breaches. Only the first 5 characters of a scrambled copy of each password are sent; the passwords themselves never leave your Mac.")
            }
            if !loaded {
                ToolEmpty(symbol: "heart.text.square", title: "Looking…", text: "")
            } else if total == 0 {
                ToolEmpty(symbol: "key", title: "No Passwords Yet", text: "Once you’ve saved some, Password Health shows which are weak, reused or found in a breach.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        scoreCard
                        if reports.isEmpty {
                            ToolEmpty(symbol: "checkmark.shield.fill", title: "All Healthy", text: "None of your passwords are weak, reused or in a known breach.")
                                .frame(height: 200)
                        }
                        ForEach(PasswordHealth.Issue.allCases, id: \.self) { issue in
                            let group = reports.filter { $0.issues.first == issue }
                            if !group.isEmpty {
                                section(issue, group)
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
            }
        }
        .onAppear { load(); check(force: false) }
        .onDisappear { checkTask?.cancel(); checkTask = nil; checking = false }
        .onChange(of: vault.revision) { _, _ in load() }
    }

    private var subtitle: String {
        if checking { return "Checking your passwords against known breaches…" }
        if offline { return "Couldn’t reach the breach list; showing the last results." }
        if let lastChecked { return "Breaches last checked \(relative.localizedString(for: lastChecked, relativeTo: Date()))." }
        return "Weak, reused and breached passwords, and how to fix them."
    }

    private var score: Int { PasswordHealth.score(reports, total: total) }

    private var scoreCard: some View {
        let colour: Color = score >= 85 ? VaultLight.open.color : (score >= 60 ? VaultLight.working.color : VaultLight.wrong.color)
        let count = { (issue: PasswordHealth.Issue) in reports.filter { $0.issues.contains(issue) }.count }
        return ToolCard {
            HStack(spacing: 18) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.08), lineWidth: 7)
                    Circle().trim(from: 0, to: CGFloat(score) / 100).stroke(colour, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(score)").font(.system(size: 22, weight: .bold).monospacedDigit())
                }
                .frame(width: 70, height: 70)
                .accessibilityElement().accessibilityLabel("Health score \(score) out of 100")
                VStack(alignment: .leading, spacing: 6) {
                    Text(score >= 85 ? "Looking good" : (score >= 60 ? "A few to fix" : "Needs attention"))
                        .font(.system(size: 14, weight: .semibold))
                    HStack(spacing: 14) {
                        stat(count(.breached), "Breached", PasswordHealth.Issue.breached.symbol)
                        stat(count(.reused), "Reused", PasswordHealth.Issue.reused.symbol)
                        stat(count(.weak), "Weak", PasswordHealth.Issue.weak.symbol)
                        stat(count(.old), "Old", PasswordHealth.Issue.old.symbol)
                    }
                }
                Spacer()
            }
        }
    }

    private func stat(_ n: Int, _ label: String, _ symbol: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(n > 0 ? .white.opacity(0.8) : .white.opacity(0.3))
            Text("\(n) \(label)").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(n > 0 ? .white.opacity(0.85) : .white.opacity(0.4))
        }
    }

    private func section(_ issue: PasswordHealth.Issue, _ group: [PasswordHealth.Report]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(issue.title, systemImage: issue.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(issue == .breached ? VaultLight.wrong.color : .white.opacity(0.7))
                .padding(.top, 4)
            Text(issue.advice).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5)).fixedSize(horizontal: false, vertical: true)
            ForEach(group) { report in
                ToolCard {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(report.host).font(.system(size: 13, weight: .medium))
                            Text(detail(report)).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(2)
                        }
                        Spacer()
                        if let url = report.changeURL {
                            ToolButton(title: "Change Password", symbol: "arrow.up.forward") {
                                LibraryWindow.open(url, newTab: true)
                            }
                            .help("Opens \(report.host)’s change-password page")
                        }
                    }
                }
            }
        }
    }

    private func detail(_ r: PasswordHealth.Report) -> String {
        var parts: [String] = [r.account.isEmpty ? "(no username)" : r.account]
        if r.timesBreached > 0 { parts.append(r.timesBreached == 1 ? "seen once in breaches" : "seen \(r.timesBreached.formatted()) times in breaches") }
        if !r.sharedWith.isEmpty { parts.append("also used on " + r.sharedWith.prefix(3).joined(separator: ", ") + (r.sharedWith.count > 3 ? "…" : "")) }
        if r.issues.contains(.weak) { parts.append("weak") }
        return parts.joined(separator: " · ")
    }

    private func load() {
        AutofillWork.run({ () -> ([PasswordHealth.Report], Int, Date?) in
            guard !Vault.isLocked else { return ([], 0, nil) }
            let contents = Vault.read()
            let checks = contents.breachChecks ?? []
            return (PasswordHealth.reports(for: contents.logins, breaches: checks, breachKey: Vault.derivedKey(for: "breach fingerprints")), contents.logins.filter { !$0.password.isEmpty }.count,
                    checks.map(\.checked).max())
        }) { found in
            reports = found.0
            total = found.1
            lastChecked = found.2
            loaded = true
        }
    }

    /// Checks for breaches: when opened, only passwords not checked this week (or changed since).
    private func check(force: Bool) {
        guard !checking else { return }
        checking = true
        offline = false
        checkTask = Task.detached {
            // Asked for: everything's checked again now; on opening, only what's a week old (or changed).
            let (_, unreachable) = await BreachCheck.refresh(maxAge: force ? 0 : 7 * 24 * 3600)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                checking = false
                offline = unreachable
                TheVault.shared.changed()
            }
        }
    }
}

// MARK: - Two-factor codes

private struct VaultCodesView: View {
    private var vault: TheVault { TheVault.shared }
    @State private var codes: [OneTimeCode] = []
    @State private var adding = false
    @State private var copied: UUID?

    var body: some View {
        VStack(spacing: 0) {
            ToolHeader(tool: .codes, subtitle: "The six-digit codes sites ask for after your password, filled in for you.") {
                ToolButton(title: "Add Code", symbol: "plus", prominent: false) { adding = true }
            }
            if codes.isEmpty {
                ToolEmpty(symbol: "number.square", title: "No Codes Yet",
                          text: "When a site offers two-factor sign-in, choose \"authenticator app\", then add its setup link, QR code or secret here.")
            } else {
                ScrollView {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        LazyVStack(spacing: 8) {
                            ForEach(codes) { code in row(code, at: context.date) }
                        }
                        .padding(.horizontal, 22)
                        .padding(.bottom, 22)
                    }
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: vault.revision) { _, _ in load() }
        .sheet(isPresented: $adding) { AddCodeSheet { added in adding = false; if added { vault.changed() } } }
    }

    private func row(_ code: OneTimeCode, at date: Date) -> some View {
        let value = code.code(at: date)
        let left = code.secondsLeft(at: date)
        let shown = value.count == 6 ? value.prefix(3) + " " + value.suffix(3) : Substring(value)
        return ToolCard {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(code.issuer.isEmpty ? (code.host.isEmpty ? "Code" : code.host) : code.issuer).font(.system(size: 13, weight: .medium))
                    Text([code.account, code.host].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
                Text(String(shown)).font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .foregroundStyle(left <= 5 ? VaultLight.working.color : .white)
                    .accessibilityLabel("Code \(value.map(String.init).joined(separator: " "))")
                ZStack {
                    Circle().stroke(Color.white.opacity(0.1), lineWidth: 3)
                    Circle().trim(from: 0, to: CGFloat(left) / CGFloat(max(code.period, 1)))
                        .stroke(left <= 5 ? VaultLight.working.color : VaultTool.codes.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(left)").font(.system(size: 9, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                }
                .frame(width: 24, height: 24)
                .accessibilityLabel("Changes in \(left) seconds")
                Button {
                    VaultClipboard.copy(code.code())
                    copied = code.id
                    // Back to the copy icon, as a copied field does (the tick stayed for good).
                    let id = code.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { if copied == id { copied = nil } }
                } label: {
                    Image(systemName: copied == code.id ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
                .help("Copy Code").accessibilityLabel("Copy code")
            }
        }
        .contextMenu {
            Button("Copy Setup Link") { VaultClipboard.copy(code.setupURL) }
            Divider()
            Button("Delete…", role: .destructive) { confirmDelete(code) }
        }
    }

    private func confirmDelete(_ code: OneTimeCode) {
        guard let window = NSApp.keyWindow else { return }
        let alert = UfolioAlert()
        alert.symbol = "number.square.fill"
        alert.messageText = "Delete This Code?"
        alert.informativeText = "Turn two-factor sign-in off on \(code.host.isEmpty ? "the site" : code.host) first, or set it up somewhere else: without the code you may not be able to sign in."
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            AutofillWork.run({ OneTimeCodes.delete(code.id) }) { _ in TheVault.shared.changed() }
        }
    }

    private func load() {
        AutofillWork.run({ Vault.isLocked ? [] : OneTimeCodes.all() }) { found in
            codes = found.sorted { ($0.issuer.isEmpty ? $0.host : $0.issuer).lowercased() < ($1.issuer.isEmpty ? $1.host : $1.issuer).lowercased() }
        }
    }
}

/// Adding a two-factor code: a setup link or secret pasted in, or a QR code read from a picture.
private struct AddCodeSheet: View {
    let done: (Bool) -> Void
    @State private var text = ""
    @State private var site = ""
    @State private var account = ""
    @State private var problem: String?
    /// Being saved: Return pressed twice added the code twice.
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a Two-Factor Code").font(.system(size: 15, weight: .bold))
            Text("Paste the setup link or the secret the site shows, or read the QR code from a screenshot or the clipboard.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("otpauth://… or the secret", text: $text).textFieldStyle(.roundedBorder)
            HStack {
                Button("Read QR Code from Clipboard") { readQR(from: NSImage(pasteboard: .general)) }
                Button("Choose Picture…") { choosePicture() }
            }
            TextField("Website (e.g. github.com)", text: $site).textFieldStyle(.roundedBorder)
            TextField("Username (optional)", text: $account).textFieldStyle(.roundedBorder)
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(VaultLight.wrong.color) }
            HStack {
                Spacer()
                Button("Cancel") { done(false) }.keyboardShortcut(.cancelAction)
                Button("Add") { add() }.keyboardShortcut(.defaultAction).disabled(saving || text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func add() {
        guard !saving else { return }
        let typed = site.trimmingCharacters(in: .whitespaces)
        // A name, not an address ("GitHub"): kept as typed, it matched no site, and the code was never offered.
        guard let host = typed.isEmpty ? "" : VaultImport.host(from: typed) else {
            problem = "Type the website’s address, like github.com."
            return
        }
        do {
            var code = try OneTimeCodes.parse(text, host: host, account: account.trimmingCharacters(in: .whitespaces))
            // A setup link names the site only as its issuer: kept, and the website matched from it if none was typed.
            // Only when the issuer is itself an address ("gitlab.com"): a name like "Amazon Web Services" can't be
            // guessed into one, so the website is asked for instead.
            if code.host.isEmpty, code.issuer.contains("."), let fromIssuer = VaultImport.host(from: code.issuer) { code.host = fromIssuer }
            guard !code.host.isEmpty else {
                problem = "Type the website these codes are for, so AutoFill knows where to offer them."
                return
            }
            saving = true
            AutofillWork.run({ OneTimeCodes.save(code) }) { ok in
                saving = false
                if ok { done(true) } else { problem = "The Vault couldn’t save it. Is it still unlocked?" }
            }
        } catch OneTimeCodes.Problem.unsupported {
            problem = "That’s a counter-based code, which Ufolio doesn’t support. Ask the site for a time-based (TOTP) one."
        } catch OneTimeCodes.Problem.unusual {
            problem = "This site’s codes aren’t the usual kind (6 to 8 digits, each lasting up to 5 minutes), so Ufolio can’t make them."
        } catch {
            problem = "That doesn’t look like a two-factor setup link or secret."
        }
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        readQR(from: NSImage(contentsOf: url))
    }

    private func readQR(from image: NSImage?) {
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else {
            problem = "No picture to read."
            return
        }
        let found = detector.features(in: CIImage(cgImage: cg)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        guard let link = found.first(where: { $0.lowercased().hasPrefix("otpauth://") }) else {
            problem = "No two-factor QR code found in that picture."
            return
        }
        text = link
        problem = nil
        if let code = try? OneTimeCodes.parse(link), account.isEmpty { account = code.account }
    }
}

// MARK: - Passkeys

private struct VaultPasskeysView: View {
    private var vault: TheVault { TheVault.shared }
    @State private var passkeys: [Passkey] = []

    var body: some View {
        VStack(spacing: 0) {
            ToolHeader(tool: .passkeys, subtitle: "Sign in without a password. Sites only ever get a key that’s useless to anyone else.") { EmptyView() }
            if passkeys.isEmpty {
                ToolEmpty(symbol: "person.badge.key", title: "No Passkeys Yet",
                          text: "When a site offers to make a passkey (often in its security settings), Ufolio asks to save it here.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(passkeys) { key in
                            ToolCard {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(key.rpID).font(.system(size: 13, weight: .medium))
                                        Text([key.userName, key.lastUsed.map { "used " + relative.localizedString(for: $0, relativeTo: Date()) }
                                              ?? "made " + relative.localizedString(for: key.created, relativeTo: Date())]
                                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                                    }
                                    Spacer()
                                    Button { confirmDelete(key) } label: { Image(systemName: "trash") }
                                        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.55))
                                        .help("Delete Passkey").accessibilityLabel("Delete passkey for \(key.rpID)")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: vault.revision) { _, _ in load() }
    }

    private func confirmDelete(_ key: Passkey) {
        guard let window = NSApp.keyWindow else { return }
        let alert = UfolioAlert()
        alert.symbol = "person.badge.key.fill"
        alert.subtitle = key.rpID
        alert.messageText = "Delete This Passkey?"
        alert.informativeText = "You won’t be able to sign in to \(key.rpID) with it again. Remove it in the site’s settings too."
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            AutofillWork.run({ PasskeyAuthenticator.delete(key.id) }) { _ in TheVault.shared.changed() }
        }
    }

    private func load() {
        AutofillWork.run({ Vault.isLocked ? [] : PasskeyAuthenticator.all() }) { found in
            passkeys = found.sorted { $0.rpID < $1.rpID }
        }
    }
}

// MARK: - Documents

private struct VaultDocumentsView: View {
    private var vault: TheVault { TheVault.shared }
    @State private var documents: [VaultDocument] = []
    @State private var selected: VaultDocument.ID?
    @State private var preview: NSImage?
    @State private var pdf: PDFDocument?
    /// The picked one being unsealed, or couldn't be (both said "No preview for this kind of file").
    @State private var opening = false
    @State private var unopened = false
    @State private var problem: String?
    @State private var dropping = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ToolHeader(tool: .documents, subtitle: "Scans and files, encrypted. They open only while The Vault does.") {
                    ToolButton(title: "Add", symbol: "plus") { choose() }
                }
                if documents.isEmpty {
                    ToolEmpty(symbol: "doc.badge.plus", title: "No Documents Yet", text: "Drop files here, or choose Add. A copy is sealed in The Vault; the original is left where it is.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(documents) { doc in
                                ToolCard(selected: doc.id == selected) {
                                    HStack(spacing: 10) {
                                        Image(nsImage: NSWorkspace.shared.icon(for: doc.utType ?? .data)).resizable().frame(width: 28, height: 28)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(doc.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                            Text(ByteCountFormatter.string(fromByteCount: Int64(doc.size), countStyle: .file) + " · added "
                                                 + relative.localizedString(for: doc.added, relativeTo: Date()))
                                                .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                                        }
                                        Spacer()
                                    }
                                }
                                .onTapGesture { open(doc) }
                                // One button to VoiceOver, saying when it's the one shown (a tap alone gave it nothing to press).
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(doc.id == selected ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { open(doc) }
                                .contextMenu {
                                    Button("Save a Copy…") { saveCopy(doc) }
                                    Divider()
                                    Button("Delete…", role: .destructive) { confirmDelete(doc) }
                                }
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.bottom, 22)
                    }
                }
            }
            .frame(width: 340)
            Divider().overlay(Color.white.opacity(0.06))
            previewPane.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(VaultTool.documents.tint, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { add(url) }
                }
            }
            return true
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK", role: .cancel) {} }
        .onAppear(perform: load)
        .onChange(of: vault.revision) { _, _ in load() }
        .onChange(of: vault.state) { _, _ in if Vault.isLocked { preview = nil; pdf = nil } }
    }

    @ViewBuilder private var previewPane: some View {
        if let pdf {
            PDFPreview(document: pdf)
        } else if let preview {
            Image(nsImage: preview).resizable().scaledToFit().padding(24)
        } else if let doc = documents.first(where: { $0.id == selected }) {
            VStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(for: doc.utType ?? .data)).resizable().frame(width: 64, height: 64)
                Text(doc.name).font(.system(size: 14, weight: .semibold))
                Text(opening ? "Opening…" : unopened ? "It couldn’t be opened just now." : "No preview for this kind of file.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                ToolButton(title: "Save a Copy…", symbol: "square.and.arrow.down") { saveCopy(doc) }
            }
        } else {
            ToolEmpty(symbol: "eye", title: "Pick a Document", text: "Pictures and PDFs show here, without leaving The Vault.")
        }
    }

    private func load() {
        AutofillWork.run({ Vault.isLocked ? [] : VaultDocuments.all() }) { found in
            documents = found
            if let selected, !found.contains(where: { $0.id == selected }) { self.selected = nil; preview = nil; pdf = nil }
        }
    }

    private func open(_ doc: VaultDocument) {
        selected = doc.id
        preview = nil
        pdf = nil
        opening = true
        unopened = false
        AutofillWork.run({ VaultDocuments.contents(of: doc) }) { data in
            guard selected == doc.id else { return }
            opening = false
            guard let data else { unopened = true; return }
            if doc.isPDF { pdf = PDFDocument(data: data) } else if doc.isImage { preview = NSImage(data: data) }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "A copy of each file is sealed in The Vault. The originals are left where they are."
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(add)
    }

    private func add(_ url: URL) {
        AutofillWork.run({ () -> String? in
            do { _ = try VaultDocuments.add(contentsOf: url); return nil }
            catch VaultDocuments.Problem.tooLarge { return "\(url.lastPathComponent) is over 50 MB, too big for The Vault." }
            catch VaultDocuments.Problem.locked { return "The Vault locked before \(url.lastPathComponent) could be added." }
            catch { return "\(url.lastPathComponent) couldn’t be added." }
        }) { failure in
            if let failure { problem = failure } else { TheVault.shared.changed() }
        }
    }

    private func saveCopy(_ doc: VaultDocument) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = doc.name
        panel.message = "The copy you save is not encrypted."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        AutofillWork.run({ () -> Bool in
            guard let data = VaultDocuments.contents(of: doc) else { return false }
            return (try? data.write(to: url, options: .atomic)) != nil
        }) { ok in if !ok { problem = "The copy couldn’t be saved." } }
    }

    private func confirmDelete(_ doc: VaultDocument) {
        guard let window = NSApp.keyWindow else { return }
        let alert = UfolioAlert()
        alert.symbol = "doc.fill"
        alert.messageText = "Delete \(doc.name)?"
        alert.informativeText = "It’s erased from The Vault for good. Copies elsewhere on your Mac are left alone."
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            AutofillWork.run({ VaultDocuments.delete(doc.id) }) { _ in TheVault.shared.changed() }
        }
    }
}

private struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = .clear
        view.document = document
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) { if view.document !== document { view.document = document } }
}

// MARK: - Throwaway email

private struct VaultEmailView: View {
    private var vault: TheVault { TheVault.shared }
    @State private var aliases: [EmailAlias] = []
    @State private var selected: EmailAlias.ID?
    @State private var messages: [AliasMessage] = []
    @State private var opened: AliasMessage?
    @State private var body_: String = ""
    /// The open email is on its way: one with no words in it said "Opening…" for good.
    @State private var opening = false
    /// The code and confirmation link found in the open email: looked for once when it arrives, not on every redraw.
    @State private var found: (code: String?, link: URL?) = (nil, nil)
    @State private var loadingInbox = false
    @State private var making = false
    @State private var problem: String?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ToolHeader(tool: .email, subtitle: "Addresses for sign-ups, so sites never get yours. From mail.tm.") {
                    ToolButton(title: making ? "Making…" : "New", symbol: "plus") { make() }.disabled(making)
                }
                if aliases.isEmpty {
                    ToolEmpty(symbol: "envelope.badge.shield.half.filled", title: "No Addresses Yet",
                              text: "On a sign-up form, click the email box and choose Use a Throwaway Email. Its inbox shows here. mail.tm deletes inboxes left unused for a long time, so don’t use one for an account you’ll need to recover.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(aliases) { alias in
                                ToolCard(selected: alias.id == selected) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(alias.address).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                        Text((alias.host.isEmpty ? "Made by you" : "For \(alias.host)") + " · " + relative.localizedString(for: alias.created, relativeTo: Date()))
                                            .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                                    }
                                }
                                .onTapGesture { select(alias) }
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(alias.id == selected ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { select(alias) }
                                .contextMenu {
                                    Button("Copy Address") { VaultClipboard.copy(alias.address) }
                                    Divider()
                                    Button("Delete Address…", role: .destructive) { confirmDelete(alias) }
                                }
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.bottom, 22)
                    }
                }
            }
            .frame(width: 340)
            Divider().overlay(Color.white.opacity(0.06))
            inbox.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK", role: .cancel) {} }
        .onAppear(perform: load)
        .onChange(of: vault.revision) { _, _ in load() }
        .onReceive(NotificationCenter.default.publisher(for: EmailAliases.changed)) { _ in load() }
    }

    @ViewBuilder private var inbox: some View {
        if let alias = aliases.first(where: { $0.id == selected }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(alias.address).font(.system(size: 13, weight: .semibold)).textSelection(.enabled)
                    Spacer()
                    Button { refresh(alias) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7)).disabled(loadingInbox)
                        .help("Check for new email").accessibilityLabel("Check for new email")
                }
                .padding(.horizontal, 18).padding(.top, 44).padding(.bottom, 10)
                Divider().overlay(Color.white.opacity(0.06))
                if let opened { message(opened) }
                else if messages.isEmpty {
                    ToolEmpty(symbol: "tray", title: loadingInbox ? "Checking…" : "No Email Yet", text: "Emails sent to this address show here.")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(messages) { m in
                                Button { open(m, in: alias) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(m.fromName.isEmpty ? m.from : m.fromName).font(.system(size: 12.5, weight: m.seen ? .regular : .semibold))
                                            Spacer()
                                            Text(relative.localizedString(for: m.received, relativeTo: Date())).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                                        }
                                        Text(m.subject).font(.system(size: 12.5)).lineLimit(1)
                                        Text(m.intro).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                                    }
                                    .padding(10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Divider().overlay(Color.white.opacity(0.05))
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                }
            }
        } else {
            ToolEmpty(symbol: "tray", title: "Pick an Address", text: "Its inbox shows here.")
        }
    }

    private func message(_ m: AliasMessage) -> some View {
        let (code, link) = found
        return VStack(alignment: .leading, spacing: 10) {
            Button { opened = nil } label: { Label("Inbox", systemImage: "chevron.left") }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
            Text(m.subject).font(.system(size: 15, weight: .semibold))
            Text("From \(m.fromName.isEmpty ? m.from : "\(m.fromName) <\(m.from)>")").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
            if code != nil || link != nil {
                HStack(spacing: 8) {
                    if let code { ToolButton(title: "Copy Code \(code)", symbol: "doc.on.doc", prominent: true) { VaultClipboard.copy(code) } }
                    if let link {
                        ToolButton(title: "Open Confirmation Link", symbol: "arrow.up.forward") { LibraryWindow.open(link, newTab: true) }
                            .help(link.absoluteString)
                    }
                }
            }
            ScrollView { Text(opening ? "Opening…" : body_.isEmpty ? "This email has no text." : body_).font(.system(size: 12.5)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(18)
    }

    private func load() {
        AutofillWork.run({ EmailAliases.all() }) { found in
            aliases = found
            if let selected, !found.contains(where: { $0.id == selected }) { self.selected = nil; messages = []; opened = nil }
        }
    }

    private func select(_ alias: EmailAlias) {
        selected = alias.id
        opened = nil
        messages = []
        refresh(alias)
    }

    private func refresh(_ alias: EmailAlias) {
        loadingInbox = true
        Task { @MainActor in
            // Only its own: another address picked meanwhile is still being checked.
            defer { if selected == alias.id || selected == nil { loadingInbox = false } }
            do {
                let found = try await Task.detached { try await EmailAliases.messages(for: alias) }.value
                if selected == alias.id { messages = found }
            } catch {
                problem = AutofillCenter.aliasProblem(error)
            }
        }
    }

    private func open(_ m: AliasMessage, in alias: EmailAlias) {
        opened = m
        opening = true
        body_ = ""
        found = (nil, nil)
        Task { @MainActor in
            do {
                let text = try await Task.detached { try await EmailAliases.body(of: m, in: alias) }.value
                if opened?.id == m.id { opening = false; body_ = text; found = (EmailAliases.confirmationCode(in: text), EmailAliases.confirmLink(in: text)) }
            } catch {
                if opened?.id == m.id { opened = nil }   // back to the inbox, to try again
                problem = AutofillCenter.aliasProblem(error)
            }
        }
    }

    private func make() {
        making = true
        Task { @MainActor in
            defer { making = false }
            do {
                let alias = try await Task.detached { try await EmailAliases.makeAlias(for: "") }.value
                VaultClipboard.copy(alias.address)
                TheVault.shared.changed()
                // Its own, empty inbox: the last address's emails stayed under the new one's name.
                opened = nil
                messages = []
                loadingInbox = false
                selected = alias.id
            } catch {
                problem = AutofillCenter.aliasProblem(error)
            }
        }
    }

    private func confirmDelete(_ alias: EmailAlias) {
        guard let window = NSApp.keyWindow else { return }
        let alert = UfolioAlert()
        alert.symbol = "envelope.badge.shield.half.filled.fill"
        alert.messageText = "Delete This Address?"
        alert.informativeText = "\(alias.address) and its inbox are deleted at mail.tm. Any account that uses it won’t get email any more."
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                do { try await Task.detached { try await EmailAliases.remove(alias) }.value; TheVault.shared.changed() }
                catch { problem = AutofillCenter.aliasProblem(error) }
            }
        }
    }
}

// MARK: - Import

/// Importing from another browser or password manager: pick the export, see what's in it, import.
struct VaultImportSheet: View {
    let done: () -> Void
    @State private var file: URL?
    @State private var plan: VaultImport.Plan?
    @State private var problem: String?
    @State private var imported = false
    /// Being saved: Return pressed twice brought everything in twice.
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.on.square.fill").font(.system(size: 20)).foregroundStyle(VaultLight.open.color)
                Text(imported ? "Imported" : "Import Passwords").font(.system(size: 16, weight: .bold))
            }
            if imported, let file {
                Text("Everything’s in The Vault. The export you imported from still holds every password unencrypted. Move it to the Bin?")
                    .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Keep It") { done() }
                    Button("Move to Bin") {
                        NSWorkspace.shared.recycle([file]) { _, _ in }
                        done()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            } else if let plan {
                Text("From \(plan.source.title): \(file?.lastPathComponent ?? "")").font(.system(size: 12)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text(plan.summary).font(.system(size: 14, weight: .semibold))
                    if plan.alreadySaved > 0 { Text("\(plan.alreadySaved) already in The Vault, kept as saved.").font(.system(size: 12)).foregroundStyle(.secondary) }
                    if !plan.conflicts.isEmpty {
                        Text("\(plan.conflicts.count) differ from what’s saved: the newer password of each is kept.").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    if plan.skipped > 0 { Text("\(plan.skipped) skipped (app sign-ins or empty rows).").font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                // A save that failed said nothing here, so Import seemed to do nothing.
                if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(VaultLight.wrong.color).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Button("Choose Another…") { choose() }
                    Spacer()
                    Button("Cancel") { done() }.keyboardShortcut(.cancelAction)
                    Button("Import") { apply(plan) }.keyboardShortcut(.defaultAction).disabled(plan.isEmpty || saving)
                }
            } else {
                Text("Export your passwords from the other app, then choose the file here.")
                    .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    instruction("Chrome, Edge, Brave, Arc", "Settings › Passwords › Export passwords")
                    instruction("Safari or Passwords", "File › Export All Passwords (brings two-factor codes too)")
                    instruction("Firefox", "Passwords › ⋯ › Export Passwords")
                    instruction("1Password", "File › Export › CSV")
                    instruction("Bitwarden", "Tools › Export Vault › .json (brings cards and notes too)")
                }
                if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(VaultLight.wrong.color).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Spacer()
                    Button("Cancel") { done() }.keyboardShortcut(.cancelAction)
                    Button("Choose File…") { choose() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 460)
    }

    private func instruction(_ app: String, _ how: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(app).font(.system(size: 12, weight: .semibold)).frame(width: 150, alignment: .leading)
            Text(how).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .json, UTType(filenameExtension: "1pux") ?? .data, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = url
        problem = nil
        AutofillWork.run({ () -> Result<VaultImport.Plan, Error> in
            Result { try VaultImport.plan(file: url, existing: Vault.read()) }
        }) { result in
            switch result {
            case .success(let found): plan = found
            case .failure(VaultImport.Problem.unsupported(let why)): plan = nil; problem = why
            case .failure(VaultImport.Problem.noPasswords): plan = nil; problem = "No passwords were found in that file. Is it a password export?"
            case .failure: plan = nil; problem = "That file couldn’t be read."
            }
        }
    }

    private func apply(_ plan: VaultImport.Plan) {
        guard !saving else { return }
        saving = true
        AutofillWork.run({ VaultImport.apply(plan) }) { ok in
            saving = false
            if ok { imported = true; TheVault.shared.changed() } else { problem = "The Vault couldn’t save the import. Is it still unlocked?" }
        }
    }
}
