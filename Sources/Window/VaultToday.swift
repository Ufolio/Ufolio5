import SwiftUI

/// The Vault's first page: what needs you, each with the button that sees to it, and what you used lately.
struct VaultTodayView: View {
    let model: VaultContents
    let show: (VaultEntry) -> Void
    /// Password Health.
    let fix: () -> Void
    let copy: (VaultEntry, @escaping @MainActor (Bool) -> Void) -> Void
    let search: () -> Void
    /// The one just copied, for a moment.
    @State private var copied: VaultEntry.ID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.system(size: 24, weight: .bold)).tracking(-0.4).accessibilityAddTraits(.isHeader)
                        Text(detail).font(.system(size: 13)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button(action: search) { Label("Search", systemImage: "magnifyingglass") }
                        .buttonStyle(UfolioButtonStyle(size: .large, dark: true))
                        .fixedSize()
                        .disabled(model.entries.isEmpty)
                }
                if let needs = model.needs, !needs.isEmpty {
                    VStack(spacing: 8) { ForEach(needs) { need($0) } }
                }
                if !model.lately.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Used lately").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).accessibilityAddTraits(.isHeader)
                        ForEach(model.lately) { lately($0) }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 44)
            .padding(.bottom, 28)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { copied = nil }
        }
    }

    private var title: String {
        if model.unreadable { return "The Vault couldn’t be read" }
        guard let needs = model.needs else { return "Opening…" }
        if model.entries.isEmpty { return "The Vault is empty" }
        return needs.isEmpty ? "Nothing needs you" : needs.count == 1 ? "1 thing needs you" : "\(needs.count) things need you"
    }
    private var detail: String {
        if model.unreadable {
            return "Its file is damaged, or can’t be read just now. It’s left exactly as it is, and nothing new can be saved. Lock The Vault and try again, or restore TheVault.sealed from a backup."
        }
        guard let needs = model.needs else { return " " }
        if model.entries.isEmpty { return "Passwords and cards you save as you browse appear here. Open a place on the left to add anything else." }
        return needs.isEmpty ? "No trial is about to charge, there’s nothing to send back this week, and no password stands out as risky." : "Everything else looks fine."
    }

    private func need(_ need: VaultNeed) -> some View {
        row(title: need.title, detail: need.detail) {
            Image(systemName: need.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(tint(need))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint(need).opacity(0.16)))
        } button: {
            switch need {
            case .trial(let item, _), .returns(let item, _): Button("Open") { show(.item(item)) }
            case .passwords: Button("Fix", action: fix)
            }
        }
    }

    private func tint(_ need: VaultNeed) -> Color {
        switch need {
        case .trial: VaultCategory.trials.tint
        case .returns: VaultCategory.receipts.tint
        case .passwords(let issue, _): issue == .breached ? VaultLight.wrong.color : VaultLight.working.color
        }
    }

    private func lately(_ entry: VaultEntry) -> some View {
        row(title: entry.title, detail: entry.subtitle) {
            VaultIcon(entry: entry).frame(width: 34, height: 34)
        } button: {
            if case .item = entry {
                Button("Open") { show(entry) }
            } else {
                Button(copied == entry.id ? "Copied" : "Copy") { copy(entry) { if $0 { copied = entry.id } } }
                    .help({ if case .card = entry { "Copy the card number" } else { "Copy the password" } }())
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { show(entry) }
        .accessibilityAction(named: "Open") { show(entry) }
    }

    private func row<Icon: View, Action: View>(title: String, detail: String, @ViewBuilder icon: () -> Icon, @ViewBuilder button: () -> Action) -> some View {
        HStack(spacing: 12) {
            icon()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .medium)).lineLimit(2)
                if !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength: 8)
            button().buttonStyle(UfolioButtonStyle(size: .large, dark: true)).fixedSize()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous).fill(Color.white.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
    }
}
