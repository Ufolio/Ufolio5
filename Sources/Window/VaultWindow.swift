import AppKit
import SwiftUI

/// The Vault's own window (Window › The Vault, ⌥⌘V), the same size as Settings. Shut, it's the
/// door: a dial with Ufolio's saucer on it, over the boxes for your code and password; unlocked, the
/// dial turns, its saucer lights up, and it lifts away to everything inside.
@MainActor
enum VaultWindow {
    private static var controller: NSWindowController?
    /// Opened to unlock for AutoFill: it gets out of the way again once you're in.
    static var closesWhenUnlocked = false

    static func show(closingWhenUnlocked: Bool = false) {
        // Only a window opened for this: one you opened yourself stays.
        if !isVisible {
            closesWhenUnlocked = closingWhenUnlocked && TheVault.shared.state == .locked
            TheVault.shared.windowOpening()
        }
        if controller == nil {
            let hosting = NSHostingController(rootView: VaultRoot().buttonStyle(UfolioButtonStyle(dark: true)))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.title = "The Vault"
            window.appearance = NSAppearance(named: .darkAqua)   // the start page's night, whatever the Mac's appearance
            window.backgroundColor = .black
            window.isRestorable = false
            window.minSize = NSSize(width: 700, height: 520)
            window.setContentSize(NSSize(width: 780, height: 640))
            if !window.setFrameUsingName("The Vault") { window.center() }
            FrameSaver.remember(window, as: "The Vault")   // once a move or resize ends, not at every step
            // Kept out of screenshots and screen sharing by other apps, as password managers do.
            window.sharingType = .none
            let windowController = VaultWindowController(window: window)
            window.delegate = windowController
            controller = windowController
        }
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    static func close() { controller?.window?.performClose(nil) }

    static var isVisible: Bool { controller?.window?.isVisible == true }

    /// As The Vault locks with its window closed: the window goes, and what was read into it with it. Kept, a closed
    /// window isn't redrawn, so everything inside (cards, notes) could stay in memory after locking until it was next opened.
    static func dropIfClosed() {
        // Not while Ufolio is hidden (⌘H): every window says it isn't visible then, and an open Vault window was let go,
        // coming back as an orphan or not at all.
        guard let window = controller?.window, !window.isVisible, !window.isMiniaturized, !NSApp.isHidden else { return }
        controller = nil
    }

    /// Every sheet on The Vault's window is put away (each answered "cancel"), sheets on sheets first.
    static func endSheets() {
        guard let window = controller?.window else { return }
        // Ufolio's own boxes too (a delete asked about in Two-Factor Codes, Passkeys or Documents): they're windows over
        // it, not sheets, and stayed up over the locked door.
        UfolioAlert.cancelAll(over: window)
        func end(_ parent: NSWindow) {
            var left = 8   // a sheet that doesn't come off at once would have kept this going for ever
            while left > 0, let sheet = parent.attachedSheet {
                left -= 1
                end(sheet)
                parent.endSheet(sheet, returnCode: .abort)
                sheet.orderOut(nil)
            }
        }
        end(window)
    }
}

final class VaultWindowController: NSWindowController, NSWindowDelegate {
    /// ⌘W closes it, as in every Mac app.
    @objc func closeCurrentTab(_ sender: Any?) { window?.performClose(sender) }

    func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            VaultWindow.closesWhenUnlocked = false
            // The next time it opens, its door asks for Touch ID again.
            TheVault.shared.quickAskedThisShowing = false
            // Closed without unlocking: a fill waiting for it is dropped, not done some time later.
            TheVault.shared.forgetWaiting()
            TheVault.shared.windowClosed()
        }
    }

    /// A sheet is a window of its own, so it's kept out of screenshots and screen sharing too: a card's number being
    /// edited, a password shown in its editor, or a new recovery key showed to anyone watching.
    func windowWillBeginSheet(_ notification: Notification) {
        hideSheet()
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.hideSheet() } }
    }

    private func hideSheet() { window?.attachedSheet?.sharingType = .none }
}

// MARK: - The window's contents

struct VaultRoot: View {
    private var vault: TheVault { TheVault.shared }
    /// The door has swung out of the way (only once it's open and the recovery key's been seen).
    @State private var doorAway = TheVault.shared.state == .open && TheVault.shared.shownRecoveryKey == nil
    @State private var wheel: Double = 0
    /// How far the door has lifted away, 0 to 1.
    @State private var swing: Double = 0
    @State private var doorFade: Double = 1

    /// Content's light motion (the dial turning, the door lifting away): still with Reduce Motion.
    private var reduceMotion: Bool { Motion.contentStill }

    var body: some View {
        ZStack {
            VaultHallway()
            if vault.state == .open {
                VaultInterior()
                    .opacity(doorAway ? 1 : 0)
                    .allowsHitTesting(doorAway)
            }
            if !doorAway {
                DoorScene(wheel: wheel)
                    .scaleEffect(1 + 0.03 * swing)
                    .offset(y: -28 * swing)
                    .opacity(doorFade)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .onChange(of: vault.state) { _, state in
            if state == .open, vault.shownRecoveryKey == nil { openDoor() }
            if state != .open { closeDoor() }
        }
        .onChange(of: vault.shownRecoveryKey) { _, key in
            if key == nil, vault.state == .open { openDoor() }
        }
        .onChange(of: vault.busy) { _, busy in
            // The dial turns a little as the key is worked out: something's happening, and it isn't stuck.
            guard busy, !reduceMotion else { return }
            withAnimation(Motion.contentSpring) { wheel -= 50 }
        }
    }

    private func openDoor() {
        guard !doorAway else { return }
        if reduceMotion {
            withAnimation(nil) { doorAway = true }
            finishOpening()
            return
        }
        // The dial turns home as its saucer lights up, then the door lifts away onto what's inside.
        withAnimation(.smooth(duration: 0.45)) { wheel += 110 }
        // Locked again mid-swing (the Mac slept, Lock was chosen): the door stays shut and in sight. It was swung
        // away regardless, leaving an empty hallway with no door to unlock until the window was closed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard vault.state == .open else { wheel = 0; return }
            withAnimation(.easeIn(duration: 0.3)) { swing = 1; doorFade = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard vault.state == .open else { wheel = 0; swing = 0; doorFade = 1; return }
                withAnimation(.easeOut(duration: 0.25)) { doorAway = true }
                swing = 0; doorFade = 1
                finishOpening()
            }
        }
    }

    private func finishOpening() {
        if VaultWindow.closesWhenUnlocked {
            VaultWindow.closesWhenUnlocked = false
            // At once: there's no door to watch swing open any more (it waited a third of a second for it).
            DispatchQueue.main.async { VaultWindow.close() }
        }
    }

    private func closeDoor() {
        guard doorAway else { return }
        wheel = 0; swing = 0; doorFade = 1
        withAnimation(nil) { doorAway = false }
    }
}

/// The dial, the headline and the panel below it, with what keeps it shut along the foot. The dial is as big as
/// the window has room for over the panel (whichever panel is up), and goes in a window too short for it.
private struct DoorScene: View {
    let wheel: Double
    private var vault: TheVault { TheVault.shared }
    @State private var panelHeight: CGFloat = 300

    var body: some View {
        GeometryReader { geo in
            // Room for the title bar, the headline, the gaps and the stamp along the foot.
            let room = geo.size.height - panelHeight - 190
            let dial = min(150, room)
            VStack(spacing: 16) {
                if dial >= 72 { VaultDoorArt(wheel: wheel, light: light, size: dial) }
                GuideHeadline(pieces: [("The ", false), ("Vault", true)])
                Group {
                    // The recovery key only while it's open: locked for being left alone, the key that opens it stayed
                    // on the door for whoever came by next. It's shown again once you've unlocked.
                    if vault.state == .notSetUp || (vault.shownRecoveryKey != nil && vault.state == .open) {
                        SetUpPanel()
                    } else {
                        UnlockPanel()
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .padding(.top, 14)
        }
        .overlay(alignment: .bottom) {
            // What keeps it shut, quietly along the foot.
            Text(VaultCrypto.summary)
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.35))
                .textSelection(.enabled)
                .padding(.bottom, 14)
                .accessibilityLabel("Encryption: AES-256-GCM and ChaCha20-Poly1305, keys from PBKDF2-HMAC-SHA512 with a million rounds")
        }
    }

    private var light: VaultLight {
        if vault.busy { return .working }
        if vault.problem != nil { return .wrong }
        return vault.state == .open ? .open : .idle
    }
}

// MARK: - Unlocking

private struct UnlockPanel: View {
    private var vault: TheVault { TheVault.shared }
    @State private var pin = ""
    @State private var password = ""
    @State private var recovering = false
    @State private var shake: CGFloat = 0
    @FocusState private var focus: VaultField?

    var body: some View {
        Group {
            if recovering {
                // "That recovery key isn't right" goes with it (it stayed up beside the code and password).
                RecoverPanel(back: { vault.problem = nil; withAnimation(nil) { recovering = false } })
                    .transition(.opacity)
            } else {
                VaultPanel {
                    VaultHeading(title: nil, subtitle: "Enter your code and password.")
                    PINBoxes(pin: $pin, focused: $focus, onComplete: { focus = .password })
                    VaultSecureField(title: "Password", text: $password, focused: $focus, field: .password, onSubmit: unlock)
                    status
                    Button(action: unlock) {
                        if vault.busy {
                            HStack(spacing: 8) { ProgressView().controlSize(.small).tint(.white); Text("Unlocking…") }
                        } else {
                            Text("Unlock")
                        }
                    }
                    .buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true))
                    .disabled(!ready)
                    .keyboardShortcut(.defaultAction)
                    if let quick = vault.quickUnlockTitle {
                        Button { vault.quickUnlock() } label: {
                            Label(quick, systemImage: Vault.touchIDIsOn ? "touchid" : "lock.open.laptopcomputer")
                        }
                        .buttonStyle(UfolioButtonStyle(size: .large, dark: true))
                        .disabled(vault.busy)
                    }
                    Button("Forgot your code or password?") {
                        vault.problem = nil
                        withAnimation(nil) { recovering = true }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
                }
                .offset(x: shake)
                .transition(.opacity)
            }
        }
        // Touch ID asks as the door opens, as 1Password and Safari do: the codes stay there to type instead.
        .onAppear(perform: doorOpening)
        // The window back after being closed (its door was kept, so it needn't appear again): asked again too.
        .onChange(of: vault.windowOpenings) { _, _ in doorOpening() }
        .modifier(WaitEnds(tick: $waitTick))
        // The window closed: what was typed isn't kept for the next time it opens, and it opens on the codes again
        // (closed mid-recovery, it came back on the recovery key's boxes).
        .onChange(of: vault.windowClosings) { _, _ in pin = ""; password = ""; recovering = false }
    }

    private func doorOpening() {
        focus = .pin
        guard !vault.quickAskedThisShowing else { return }
        vault.quickAskedThisShowing = true
        if Vault.touchIDIsOn { vault.quickUnlock() }
    }

    /// Bumped as a wait for another try ends, so Unlock comes back on by itself.
    @State private var waitTick = 0

    private var ready: Bool {
        _ = waitTick
        return VaultCrypto.isValidPIN(pin) && !password.isEmpty && !vault.busy && vault.secondsToWait == nil
    }

    @ViewBuilder private var status: some View {
        if vault.secondsToWait != nil {
            // Counts down while it's shown (the only thing on the door that ticks, and only then).
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(vault.secondsToWait.map { "Too many wrong tries. Try again in \(TheVault.describe($0))." } ?? "You can try again now.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(VaultLight.wrong.color)
                    .multilineTextAlignment(.center)
            }
        } else if let problem = vault.problem {
            Text(problem)
                .font(.system(size: 11.5))
                .foregroundStyle(VaultLight.wrong.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func unlock() {
        guard ready else { return }
        vault.unlock(pin: pin, password: password) { ok in
            if ok {
                pin = ""; password = ""
            } else {
                pin = ""; password = ""   // the code too: it stayed in its box after a wrong try
                focus = .pin
                guard !Motion.contentStill else { return }
                withAnimation(.linear(duration: 0.06)) { shake = 9 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.3)) { shake = 0 }
                }
            }
        }
    }
}

/// Forgotten codes: the recovery key, and new codes.
private struct RecoverPanel: View {
    let back: () -> Void
    private var vault: TheVault { TheVault.shared }
    @State private var recovery = ""
    @State private var pin = ""
    @State private var confirmPIN = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var erasing = false
    @FocusState private var focus: VaultField?

    var body: some View {
        VaultPanel(width: 340) {
            VaultHeading(title: "Recovery", subtitle: "Enter the recovery key you were given when you set up The Vault, then choose a new code and password.")
            TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", text: $recovery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(.white)
                .focused($focus, equals: .recovery)
                .autocorrectionDisabled()
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous).fill(Color.white.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous).strokeBorder(Color.white.opacity(0.16)))
                .accessibilityLabel("Recovery key")
            Text("New 4-digit code").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            PINBoxes(pin: $pin, focused: $focus, field: .newPIN, onComplete: { focus = .confirmPIN }, label: "New 4-digit code")
            PINBoxes(pin: $confirmPIN, focused: $focus, field: .confirmPIN, onComplete: { focus = .newPassword }, label: "New 4-digit code again")
            VaultSecureField(title: "New password", text: $password, focused: $focus, field: .newPassword)
            VaultSecureField(title: "Password again", text: $confirm, focused: $focus, field: .confirm, onSubmit: go)
            PasswordChecklist(password: password).frame(maxWidth: .infinity, alignment: .leading)
            // Checking it against the Mac's own would count as a failed Mac sign-in each time, so it's said instead.
            Text("Not your Mac’s login password: anyone who knows that should still need this.")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
            if let problem = vault.problem ?? mismatch {
                Text(problem).font(.system(size: 11.5)).foregroundStyle(VaultLight.wrong.color).multilineTextAlignment(.center)
            }
            Button(action: go) { Text(vault.busy ? "Unlocking…" : "Unlock with Recovery Key") }
                .buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true))
                .disabled(!ready)
            HStack {
                Button("Back", action: back)
                Spacer()
                Button("I don’t have it…") { erasing = true }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.55))
        }
        .onAppear { focus = .recovery }
        .modifier(WaitEnds(tick: $waitTick))
        .onChange(of: vault.windowClosings) { _, _ in recovery = ""; pin = ""; confirmPIN = ""; password = ""; confirm = "" }
        .ask($erasing) {
            .delete("Erase The Vault?", "Without your code and password or your recovery key, nothing in The Vault can ever be opened, by anyone. Erasing it removes everything in it for good, and you can set up a new, empty Vault.",
                    button: "Erase Everything") {
                // The Mac's password or Touch ID first: anyone at the Mac could erase it with two clicks.
                UserAuth.confirm("erase The Vault", for: .erase) { ok in if ok { MainActor.assumeIsolated { TheVault.shared.eraseEverything() } } }
            }
        }
    }

    private var mismatch: String? {
        if confirmPIN.count == 4, pin.count == 4, confirmPIN != pin { return "The two codes aren’t the same." }
        return !confirm.isEmpty && confirm != password && confirm.count >= password.count ? "The two passwords aren’t the same." : nil
    }

    @State private var waitTick = 0

    private var ready: Bool {
        _ = waitTick
        return VaultCrypto.parseRecoveryKey(recovery) != nil && VaultCrypto.isValidPIN(pin) && pin == confirmPIN
            && VaultCrypto.passwordNeeds(password).isEmpty && password == confirm && !vault.busy && vault.secondsToWait == nil
    }

    private func go() {
        guard ready else { return }
        vault.recover(recoveryKey: recovery, pin: pin, password: password) { ok in
            if ok { recovery = ""; pin = ""; confirmPIN = ""; password = ""; confirm = "" }
        }
    }
}

/// When a wait for another try runs out, the door says so and its button comes back on (it stayed greyed out, still
/// saying "Try again in 1 minute", until you typed something).
private struct WaitEnds: ViewModifier {
    @Binding var tick: Int
    func body(content: Content) -> some View {
        content.task(id: TheVault.shared.waitUntil) {
            guard let until = TheVault.shared.waitUntil else { return }
            let left = until.timeIntervalSinceNow
            // No wait is longer than an hour: a damaged setting's huge one crashed Ufolio here, made a whole number.
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64((min(left, 3600) + 0.05) * 1_000_000_000)) }
            guard !Task.isCancelled, TheVault.shared.secondsToWait == nil else { return }
            if TheVault.shared.problem?.contains("Try again in") == true { TheVault.shared.problem = nil }
            tick += 1
        }
    }
}

// MARK: - Setting up

private struct SetUpPanel: View {
    private var vault: TheVault { TheVault.shared }
    private enum Step { case welcome, codes }
    @State private var step = Step.welcome
    @State private var pin = ""
    @State private var confirmPIN = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var kept = false
    @State private var copied = false
    @FocusState private var focus: VaultField?

    var body: some View {
        Group {
            if let key = vault.shownRecoveryKey {
                recoveryStep(key)
            } else if step == .welcome {
                welcome
            } else {
                codes
            }
        }
        .transition(.opacity)
        .animation(nil, value: step)
        .onChange(of: vault.windowClosings) { _, _ in pin = ""; confirmPIN = ""; password = ""; confirm = "" }
    }

    private var welcome: some View {
        VaultPanel(width: 330) {
            VaultHeading(title: nil, subtitle: "One place for everything you keep safe: passwords, cards, bank details, addresses, PINs and notes.")
            VStack(alignment: .leading, spacing: 7) {
                bullet("key.fill", "Your saved passwords and cards move in.")
                bullet("lock.fill", "Only your 4-digit code and your password open it.")
                // As Settings › Passwords has it: with a set time chosen there first, it doesn't lock as the Mac sleeps.
                bullet("clock.fill", VaultUnlockPeriod.current.duration == nil
                       ? "It locks after 15 minutes away, or when your Mac sleeps."
                       : "It stays unlocked \(VaultUnlockPeriod.current.label.lowercased()) after you unlock it, as set in Settings.")
                bullet("doc.text.fill", "You’ll get a recovery key, in case you forget them.")
                // Ones saved before The Vault were kept with their key beside them, and backups have both.
                if Vault.hasOlderStore {
                    bullet("clock.arrow.circlepath", "Passwords saved before now may still be in older backups (Time Machine). Change the important ones once they’re in.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Set Up The Vault") { vault.problem = nil; step = .codes; DispatchQueue.main.async { focus = .pin } }
                .buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true))
                .keyboardShortcut(.defaultAction)
            // Kept aside for a week after erasing, still sealed: put back, it opens with the codes it had.
            let erased = TheVault.shared.erasedCopies
            if erased.count == 1, let only = erased.first {
                Button("Restore The Vault Erased \(only.on.formatted(date: .abbreviated, time: .shortened))") { TheVault.shared.restoreErased(only.url) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
            } else if erased.count > 1 {
                Menu("Restore an Erased Vault") {
                    ForEach(erased, id: \.url) { copy in
                        Button("Erased \(copy.on.formatted(date: .abbreviated, time: .shortened))") { TheVault.shared.restoreErased(copy.url) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.55))
            }
            // An erased Vault that couldn't be put back said nothing here.
            if let problem = vault.problem {
                Text(problem).font(.system(size: 11.5)).foregroundStyle(VaultLight.wrong.color)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func bullet(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 10.5)).foregroundStyle(VaultLight.idle.color).frame(width: 14)
            Text(text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var codes: some View {
        VaultPanel(width: 330) {
            VaultHeading(title: "Choose Your Codes", subtitle: nil)
            Text("A 4-digit code").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            PINBoxes(pin: $pin, focused: $focus, onComplete: { focus = .confirmPIN })
            Text("The same code again").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            PINBoxes(pin: $confirmPIN, focused: $focus, field: .confirmPIN, onComplete: { focus = .password }, label: "4-digit code again")
            VaultSecureField(title: "Password", text: $password, focused: $focus, field: .password)
            VaultSecureField(title: "Password again", text: $confirm, focused: $focus, field: .confirm, onSubmit: setUp)
            PasswordChecklist(password: password).frame(maxWidth: .infinity, alignment: .leading)
            // Checking it against the Mac's own would count as a failed Mac sign-in each time, so it's said instead.
            Text("Not your Mac’s login password: anyone who knows that should still need this.")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
            if let problem = vault.problem ?? mismatch {
                Text(problem).font(.system(size: 11.5)).foregroundStyle(VaultLight.wrong.color)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            Button(action: setUp) {
                if vault.busy {
                    HStack(spacing: 8) { ProgressView().controlSize(.small).tint(.white); Text("Sealing…") }
                } else {
                    Text("Seal The Vault")
                }
            }
            .buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true))
            .disabled(!ready)
            Button("Back") { step = .welcome; vault.problem = nil }
                .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55))
        }
    }

    private var mismatch: String? {
        if confirmPIN.count == 4, pin.count == 4, confirmPIN != pin { return "The two codes aren’t the same." }
        if !confirm.isEmpty, confirm.count >= password.count, confirm != password { return "The two passwords aren’t the same." }
        return nil
    }

    private var ready: Bool {
        VaultCrypto.isValidPIN(pin) && pin == confirmPIN && VaultCrypto.passwordNeeds(password).isEmpty && password == confirm && !vault.busy
    }

    private func setUp() {
        guard ready else { return }
        vault.setUp(pin: pin, password: password) { key in
            if key != nil { pin = ""; confirmPIN = ""; password = ""; confirm = "" }
        }
    }

    private func recoveryStep(_ key: String) -> some View {
        VaultPanel(width: 360) {
            VaultHeading(title: "Your Recovery Key", subtitle: "If you ever forget your code or password, this is the only way back in. Write it down and keep it somewhere safe, away from your Mac. It won’t be shown again.")
            Text(key)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.vertical, 10).padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous).fill(Color.white.opacity(0.07)))
                .accessibilityLabel("Recovery key: \(key.map { String($0) }.joined(separator: " "))")
            HStack {
                Button(copied ? "Copied" : "Copy") { VaultClipboard.copy(key); copied = true }
                    .buttonStyle(UfolioButtonStyle(size: .large, dark: true))
                Button("Print…") { RecoveryPrint.print(key) }
                    .buttonStyle(UfolioButtonStyle(size: .large, dark: true))
            }
            Toggle(isOn: $kept) {
                Text("I’ve written it down somewhere safe").font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
            }
            .toggleStyle(.checkbox)
            Button("Open The Vault") { vault.shownRecoveryKey = nil }
                .buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true))
                .disabled(!kept)
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// Prints the recovery key on a page of its own (nothing else from The Vault).
@MainActor
enum RecoveryPrint {
    static func print(_ key: String) {
        let text = NSMutableAttributedString(string: "Ufolio · The Vault\n\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 18)])
        text.append(NSAttributedString(string: "Recovery key\n", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        text.append(NSAttributedString(string: key + "\n\n", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 16, weight: .semibold)]))
        let date = DateFormatter.localizedString(from: Date(), dateStyle: .long, timeStyle: .none)
        text.append(NSAttributedString(string: "Made \(date). Keep this somewhere safe, away from your Mac. With it, anyone who also has your Mac could open The Vault.",
                                       attributes: [.font: NSFont.systemFont(ofSize: 11)]))
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 468, height: 300))
        view.textStorage?.setAttributedString(text)
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.horizontalPagination = .fit
        let operation = NSPrintOperation(view: view, printInfo: info)
        // A sheet on The Vault (or its own sheet), kept out of screenshots and screen sharing like them: run as a window of
        // its own, the print panel's preview showed the recovery key to anyone watching.
        guard let window = NSApp.keyWindow else { operation.run(); return }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        window.attachedSheet?.sharingType = .none
        DispatchQueue.main.async { MainActor.assumeIsolated { window.attachedSheet?.sharingType = .none } }
    }
}

extension AppDelegate {
    /// Window › The Vault (⌥⌘V).
    @objc func showTheVault(_ sender: Any?) { VaultWindow.show() }
}
