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
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Design.Space.l),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Design.Space.l),
            view.widthAnchor.constraint(equalToConstant: 360 + Design.Space.s),   // the close button overhangs
        ])
        host = view
    }
}

private struct WindowNoticesView: View {
    @ObservedObject var model: WindowNotices.Model
    let onButton: (Notice, NoticeButton) -> Void
    let onClose: (WindowNotices.Model.Entry) -> Void
    let onHover: (Bool) -> Void
    private var still: Bool { Motion.reduced }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let entry = model.shown {
                NoticeCard(notice: entry.notice, buttons: entry.buttons,
                           onButton: { onButton(entry.notice, $0) }, onClose: { onClose(entry) })
                    .onHover(perform: onHover)
                    .id(entry.notice.id)
                    // Arrives with a pop out of the corner, and leaves by settling back into it.
                    .transition(still ? .opacity : .asymmetric(
                        insertion: .scale(scale: 0.86, anchor: .bottomTrailing)
                            .combined(with: .offset(y: 10)).combined(with: .opacity),
                        removal: .scale(scale: 0.95, anchor: .bottomTrailing).combined(with: .opacity)))
            }
        }
        .padding(.top, Design.Space.s)   // room for the close button, which overhangs the card's corner
        .frame(maxWidth: .infinity, alignment: .bottomTrailing)
        // A spring a little under critical: it overshoots by a hair, then settles.
        .animation(still ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.72), value: model.shown?.notice.id)
    }
}

// MARK: How they look

/// The one notice card, close to macOS's own notifications: Liquid Glass floating over the page
/// on macOS 26 (frosted material on 15), the icon, a short title and line, its buttons, and a
/// close button in the corner that appears under the pointer.
private struct NoticeCard: View {
    let notice: Notice
    let buttons: [NoticeButton]
    let onButton: (NoticeButton) -> Void
    let onClose: () -> Void

    @State private var hovering = false
    @State private var hoveringClose = false
    /// Rounder than a panel, like macOS's own alerts and notifications.
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.l) {
            HStack(alignment: .top, spacing: Design.Space.m) {
                NoticeArt(kind: notice.kind)
                VStack(alignment: .leading, spacing: 3) {
                    Text(notice.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text(notice.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            // Side by side and the same width, as in a macOS alert.
            if !buttons.isEmpty {
                HStack(spacing: Design.Space.s) {
                    ForEach(buttons.indices, id: \.self) { i in
                        Button(buttons[i].title) { onButton(buttons[i]) }
                            .buttonStyle(NoticeButtonStyle(prominent: buttons[i].prominent))
                            .help(buttons[i].help ?? "")
                    }
                }
            }
        }
        .padding(Design.Space.l)
        .frame(width: 360, alignment: .leading)
        .modifier(NoticeSurface(shape: shape))
        // macOS's own close button: in the top corner, there when the pointer is over the card.
        .overlay(alignment: .topLeading) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(hoveringClose ? .primary : .secondary)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(.regularMaterial))
                    .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.pop)
            .onHover { hoveringClose = $0 }
            .offset(x: -6, y: -6)
            .opacity(hovering ? 1 : 0)
            .animation(Motion.hover, value: hovering)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(notice.title). \(notice.detail)")
    }
}

/// Liquid Glass on macOS 26 (the card floats over the page, the layer glass is meant for); the
/// frosted material with a hairline edge on 15.
private struct NoticeSurface: ViewModifier {
    let shape: RoundedRectangle
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(.regularMaterial))
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
    }
}

/// Each notice's little illustration, in Ufolio's deep-space tile: the saucer beaming up the site
/// Head Start preloaded, a little green man celebrating a milestone, the logo with a tick for an
/// update. The saucer and the alien bob gently once as it arrives (still with Reduce Motion).
private struct NoticeArt: View {
    let kind: Notice.Kind
    private let side: CGFloat = 48
    @State private var arrived = false

    var body: some View {
        Group {
            switch kind {
            case .update:
                HushLogoTile(size: side)
                    .overlay(alignment: .bottomTrailing) {
                        badge(Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)), color: .green)
                    }
            case .headStart(let url):
                SpaceTile(side: side) {
                    // The site, being lifted in the beam.
                    siteIcon(url)
                        .frame(width: side * 0.36, height: side * 0.36)
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.09, style: .continuous))
                        .offset(y: side * (arrived ? 0.22 : 0.27))
                    SaucerArt()
                        .frame(width: side * 0.78, height: side * 0.78)
                        .offset(y: -side * (arrived ? 0.16 : 0.12))
                }
            case .milestone:
                SpaceTile(side: side) {
                    Alien()
                        .frame(width: side * 0.44, height: side * 0.46)
                        .offset(y: side * (arrived ? 0.06 : 0.12))
                    Sparkle().frame(width: side * 0.16).offset(x: side * 0.26, y: -side * 0.22)
                        .opacity(arrived ? 1 : 0)
                    Sparkle().frame(width: side * 0.1).offset(x: -side * 0.28, y: -side * 0.08)
                        .opacity(arrived ? 0.8 : 0)
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
        .onAppear {
            guard !Motion.reduced else { arrived = true; return }
            withAnimation(.spring(response: 0.5, dampingFraction: 0.55).delay(0.15)) { arrived = true }
        }
    }

    @ViewBuilder private func siteIcon(_ url: URL) -> some View {
        if let image = TileIcons.shared.icon(for: url) {
            Image(nsImage: image).resizable().interpolation(.high).padding(2).background(Color.white)
        } else {
            Image(systemName: "globe").resizable().scaledToFit().padding(3)
                .foregroundStyle(.white).background(Color.white.opacity(0.2))
        }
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

/// Ufolio's deep-space tile (the app icon's), with two stars, holding a little scene.
private struct SpaceTile<Content: View>: View {
    let side: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.42, green: 0.25, blue: 0.80),
                                              Color(red: 0.20, green: 0.12, blue: 0.45),
                                              Color(red: 0.05, green: 0.06, blue: 0.20)],
                                     startPoint: .topTrailing, endPoint: .bottomLeading))
            Circle().fill(.white.opacity(0.9)).frame(width: side * 0.04).offset(x: side * 0.32, y: -side * 0.34)
            Circle().fill(.white.opacity(0.6)).frame(width: side * 0.03).offset(x: -side * 0.34, y: -side * 0.26)
            content
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.225, style: .continuous))
    }
}

/// A four-pointed twinkle.
private struct Sparkle: View {
    var body: some View {
        Image(systemName: "sparkle").resizable().scaledToFit()
            .foregroundStyle(Color(red: 1.0, green: 0.86, blue: 0.4))
    }
}

private struct NoticeButtonStyle: ButtonStyle {
    let prominent: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(prominent ? .semibold : .regular))
            .foregroundStyle(prominent ? Color(nsColor: Brand.onAccent) : Color.primary)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(Capsule().fill(prominent ? AnyShapeStyle(Color(nsColor: Brand.accent).opacity(hovering ? 0.88 : 1))
                                                 : AnyShapeStyle(Color(nsColor: hovering ? .systemFill : .secondarySystemFill))))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.96 : 1)
            .animation(Motion.hover, value: configuration.isPressed)
            .animation(Motion.hover, value: hovering)
            .onHover { hovering = $0 }
    }
}
