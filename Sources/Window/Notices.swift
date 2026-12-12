import AppKit
import SwiftUI

// MARK: Delivering them

/// A window's notices, all delivered the same way: one card in the bottom-right corner, clear of
/// the window's edges. A passing notice stays 10 seconds (held while the pointer is on it); a
/// standing one (an update) stays until it's dismissed or acted on, and passing ones show over it.
/// The card's view exists only while something is shown, and is only as big as the card, so the
/// page stays clickable all round it.
@MainActor
final class WindowNotices {
    final class Model: ObservableObject {
        struct Entry {
            let notice: Notice
            let buttons: [NoticeButton]
            let onDismiss: () -> Void
        }
        @Published var shown: Entry?
    }

    static let shownFor: TimeInterval = 10
    private weak var container: NSView?
    private var host: NSView?
    private var hide: DispatchWorkItem?
    private let model = Model()
    private var standing: Model.Entry?
    private var passing: Model.Entry?

    init(in container: NSView) { self.container = container }

    /// Shows `notice` with its `buttons`. `onDismiss` runs if it's closed with its ×.
    func show(_ notice: Notice, buttons: [NoticeButton] = [], standing isStanding: Bool = false, onDismiss: @escaping () -> Void = {}) {
        let entry = Model.Entry(notice: notice, buttons: buttons, onDismiss: onDismiss)
        if isStanding { standing = entry } else { passing = entry; putAway(after: Self.shownFor) }
        present()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: notice.title, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// Takes the standing notice away (the update was dismissed in another window, say).
    func clearStanding() {
        standing = nil
        present()
    }

    private func remove(_ id: String) {
        if standing?.notice.id == id { standing = nil }
        if passing?.notice.id == id { passing = nil; hide?.cancel() }
        present()
    }

    /// The passing notice goes after `delay`; with the pointer on it, it waits.
    private func putAway(after delay: TimeInterval) {
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.passing = nil
            self?.present()
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func present() {
        let entry = passing ?? standing
        if entry != nil { attach() }
        model.shown = entry
        guard entry == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in   // gone once it has slid away
            guard let self, self.model.shown == nil else { return }
            self.host?.removeFromSuperview()
            self.host = nil
        }
    }

    private func attach() {
        guard let container else { return }
        if let host {
            container.addSubview(host, positioned: .above, relativeTo: nil)   // above a page added since
            return
        }
        let view = NSHostingView(rootView: WindowNoticesView(
            model: model,
            onButton: { [weak self] notice, button in button.action(); self?.remove(notice.id) },
            onClose: { [weak self] entry in entry.onDismiss(); self?.remove(entry.notice.id) },
            onHover: { [weak self] inside in
                guard let self, self.passing != nil else { return }
                if inside { self.hide?.cancel() } else { self.putAway(after: 4) }
            }).brandTint())
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -28),
            view.widthAnchor.constraint(equalToConstant: 380),
        ])
        host = view
    }
}

private struct WindowNoticesView: View {
    @ObservedObject var model: WindowNotices.Model
    let onButton: (Notice, NoticeButton) -> Void
    let onClose: (WindowNotices.Model.Entry) -> Void
    let onHover: (Bool) -> Void
    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let entry = model.shown {
                NoticeCard(notice: entry.notice, buttons: entry.buttons,
                           onButton: { onButton(entry.notice, $0) }, onClose: { onClose(entry) })
                    .onHover(perform: onHover)
                    .id(entry.notice.id)
                    .transition(still ? .opacity : .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .scale(scale: 0.96, anchor: .bottomTrailing).combined(with: .opacity)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottomTrailing)
        .animation(still ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.82), value: model.shown?.notice.id)
    }
}

// MARK: How they look

/// The one notice card: flat and frosted, the page softly showing through, edged with a hairline.
/// No glass bevel and no drop shadow.
private struct NoticeCard: View {
    let notice: Notice
    let buttons: [NoticeButton]
    let onButton: (NoticeButton) -> Void
    let onClose: () -> Void

    @State private var hoveringClose = false
    @Environment(\.colorScheme) private var scheme
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NoticeIcon(kind: notice.kind)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(notice.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !buttons.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(buttons.indices, id: \.self) { i in
                            Button(buttons[i].title) { onButton(buttons[i]) }
                                .buttonStyle(NoticeButtonStyle(prominent: buttons[i].prominent))
                        }
                    }
                    .padding(.top, 7)
                }
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(hoveringClose ? .primary : .secondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.primary.opacity(hoveringClose ? 0.14 : 0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringClose = $0 }
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(14)
        .background(shape.fill(.regularMaterial))
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.14 : 0.1), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(notice.title). \(notice.detail)")
    }
}

/// The card's icon: Ufolio's tile (with a tick for an update ready to install), or the site's own
/// icon with a lightning badge for Head Start.
private struct NoticeIcon: View {
    let kind: Notice.Kind
    @State private var bounce = 0

    var body: some View {
        Group {
            switch kind {
            case .update:
                HushLogoTile(size: 40)
                    .overlay(alignment: .bottomTrailing) {
                        badge(Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)), color: .green)
                    }
            case .headStart(let url):
                Group {
                    if let image = TileIcons.shared.icon(for: url) {
                        Image(nsImage: image).resizable().interpolation(.high).background(Color.white)
                    } else {
                        Image(systemName: "globe").font(.system(size: 20)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
                    }
                }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    badge(Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold)).symbolEffect(.bounce, value: bounce),
                          color: .blue)
                }
                .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { bounce += 1 } }
            case .milestone:
                HushLogoTile(size: 40)
            }
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }

    private func badge(_ symbol: some View, color: Color) -> some View {
        symbol
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Circle().fill(color))
            .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
            .offset(x: 5, y: 5)
    }
}

private struct NoticeButtonStyle: ButtonStyle {
    let prominent: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 11)
            .frame(height: 24)
            .background(Capsule().fill(prominent ? Color(nsColor: Brand.accent).opacity(hovering ? 0.88 : 1)
                                                 : Color.primary.opacity(hovering ? 0.14 : 0.08)))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}
