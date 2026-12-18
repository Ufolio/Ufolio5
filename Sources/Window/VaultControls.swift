import AppKit
import SwiftUI

// MARK: - The 4-digit code

/// Four boxes for the 4-digit code. One real field underneath takes the typing (and pasting),
/// digits only; the boxes show a dot for each digit and a lit edge on the next one.
struct PINBoxes: View {
    @Binding var pin: String
    var focused: FocusState<VaultField?>.Binding
    var field: VaultField = .pin
    /// Runs once the fourth digit is in.
    var onComplete: () -> Void = {}
    var accent = VaultLight.idle.color

    var body: some View {
        ZStack {
            TextField("", text: $pin)
                .textFieldStyle(.plain)
                .font(.system(size: 1))
                .foregroundStyle(.clear)
                .tint(.clear)
                .focused(focused, equals: field)
                .opacity(0.02)
                .accessibilityLabel("4-digit code")
                .onChange(of: pin) { old, new in
                    let clean = { (s: String) in String(s.filter { $0.isASCII && $0.isNumber }.prefix(4)) }
                    let digits = clean(new)
                    if digits != new { pin = digits }
                    // Only as the fourth digit arrives: a key pressed in a full box (tidied away again) moved the
                    // keyboard on to the next box, and a paste of more than four did so twice.
                    if digits.count == 4, clean(old) != digits { onComplete() }
                }
            HStack(spacing: 10) {
                ForEach(0..<4, id: \.self) { i in
                    let filled = i < pin.count
                    let current = focused.wrappedValue == field && i == min(pin.count, 3) && !(pin.count == 4)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(current ? accent : Color.white.opacity(0.18), lineWidth: current ? 1.5 : 1))
                        .overlay(Circle().fill(Color.white).frame(width: 10, height: 10).opacity(filled ? 1 : 0).scaleEffect(filled ? 1 : 0.3))
                        .frame(width: 44, height: 50)
                        .shadow(color: current ? accent.opacity(0.45) : .clear, radius: 6)
                        .animation(nil, value: filled)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { focused.wrappedValue = field }
            .accessibilityHidden(true)
        }
        .frame(height: 52)
    }
}

/// Which box on the door has the keyboard.
enum VaultField: Hashable { case pin, password, confirmPIN, confirm, recovery, newPIN, newPassword, current, currentPIN }

// MARK: - Password boxes

/// A password box for the door: dark, with an eye to show what's typed.
struct VaultSecureField: View {
    let title: String
    @Binding var text: String
    var focused: FocusState<VaultField?>.Binding
    let field: VaultField
    var onSubmit: () -> Void = {}
    @State private var shown = false

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if shown {
                    TextField(title, text: $text)
                } else {
                    SecureField(title, text: $text)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(.white)
            // Shown, it's an ordinary field: the Mac's autocorrect changed what was typed (a new password saved
            // as something you never typed).
            .autocorrectionDisabled()
            .focused(focused, equals: field)
            .onSubmit(onSubmit)
            Button { shown.toggle(); focused.wrappedValue = field } label: {
                Image(systemName: shown ? "eye.slash" : "eye").foregroundStyle(.white.opacity(0.55))
            }
            .buttonStyle(.plain)
            .help(shown ? "Hide Password" : "Show Password")
            .accessibilityLabel(shown ? "Hide password" : "Show password")
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(focused.wrappedValue == field ? VaultLight.idle.color.opacity(0.8) : Color.white.opacity(0.16), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}

/// The rules for a new password, each ticked as it's met.
struct PasswordChecklist: View {
    let password: String
    var body: some View {
        let rules: [(String, Bool)] = [
            ("14 or more characters", password.count >= 14),
            ("A capital letter", password.contains { $0.isUppercase }),
            ("A number", password.contains { $0.isNumber }),
            ("A symbol, like ! or #", password.contains { !$0.isLetter && !$0.isNumber && !$0.isWhitespace }),
        ]
        VStack(alignment: .leading, spacing: 3) {
            ForEach(rules, id: \.0) { rule in
                HStack(spacing: 6) {
                    Image(systemName: rule.1 ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(rule.1 ? VaultLight.open.color : Color.white.opacity(0.35))
                        .font(.system(size: 11))
                    Text(rule.0).font(.system(size: 11)).foregroundStyle(.white.opacity(rule.1 ? 0.85 : 0.55))
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(rule.0): \(rule.1 ? "done" : "not yet")")
            }
        }
        .animation(nil, value: password)
    }
}

/// The door's big button.
struct VaultButtonStyle: ButtonStyle {
    var prominent = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(prominent ? Color.black : Color.white)
            .padding(.horizontal, 18)
            .frame(height: 34)
            .frame(maxWidth: prominent ? .infinity : nil)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(prominent ? AnyShapeStyle(VaultLight.open.color) : AnyShapeStyle(Color.white.opacity(0.1))))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(nil, value: configuration.isPressed)
    }
}

/// The glass panel in the middle of the door that the boxes sit on.
struct VaultPanel<Content: View>: View {
    var width: CGFloat = 300
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 12) { content }
            .padding(20)
            .frame(width: width)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.78)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LinearGradient(colors: [VaultLight.idle.color.opacity(0.45), Color.white.opacity(0.08)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .shadow(color: .black.opacity(0.7), radius: 18, y: 8)
            .environment(\.colorScheme, .dark)
    }
}

/// The small heading at the top of the panel.
struct VaultHeading: View {
    let title: String
    let subtitle: String?
    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .heavy, design: .monospaced))
                .tracking(2.5)
                .foregroundStyle(VaultLight.idle.color)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Copying

/// Copies something secret: other apps' clipboard histories are told not to keep it, it stays on
/// this Mac, and it's cleared again after 90 seconds (or as Ufolio quits), if it's still there.
@MainActor
enum VaultClipboard {
    private static var quitWatch: NSObjectProtocol?
    private static var copiedCount: Int?

    static func copy(_ value: String) {
        let board = NSPasteboard.general
        // This Mac only: Universal Clipboard handed it to your iPhone and iPad, where clearing it here never reached.
        _ = board.prepareForNewContents(with: .currentHostOnly)
        board.setString(value, forType: .string)
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let change = board.changeCount
        copiedCount = change
        if quitWatch == nil {
            quitWatch = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { clearIfOurs() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
            if NSPasteboard.general.changeCount == change { NSPasteboard.general.clearContents() }
        }
    }

    /// Also as The Vault locks: what you copied from it doesn't outlive it being open.
    static func clearIfOurs() {
        if let copiedCount, NSPasteboard.general.changeCount == copiedCount { NSPasteboard.general.clearContents() }
    }
}
