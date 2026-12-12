import AppKit
import SwiftUI

/// "Opened instantly with Head Start": a glass card in the window's bottom-right corner, there
/// for 10 seconds (held while the pointer is on it). A spark runs once round its edge as it
/// arrives. Mute stops it for that site; Turn Off stops it everywhere.
@MainActor
final class HeadStartToast {
    private weak var container: NSView?
    private var host: NSView?
    private var hide: DispatchWorkItem?
    private let model = Model()

    final class Model: ObservableObject { @Published var notice: StartNotice? }

    static let shownFor: TimeInterval = 10

    init(in container: NSView) { self.container = container }

    func show(_ notice: StartNotice, onMute: @escaping () -> Void, onTurnOff: @escaping () -> Void) {
        guard let container else { return }
        if host == nil {
            let view = NSHostingView(rootView: HeadStartToastView(
                model: model,
                onMute: { [weak self] in onMute(); self?.dismiss() },
                onTurnOff: { [weak self] in onTurnOff(); self?.dismiss() },
                onDismiss: { [weak self] in self?.dismiss() },
                onHover: { [weak self] inside in inside ? self?.hide?.cancel() : self?.dismiss(after: 4) }).brandTint())
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16),
                view.widthAnchor.constraint(equalToConstant: 380),
            ])
            host = view
        } else if let host {
            container.addSubview(host, positioned: .above, relativeTo: nil)   // above a page added since
        }
        model.notice = notice
        dismiss(after: Self.shownFor)
    }

    /// Puts the card away after `delay`. The pointer on the card holds it; once the pointer
    /// leaves, it stays a few seconds more.
    private func dismiss(after delay: TimeInterval) {
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func dismiss() {
        hide?.cancel()
        hide = nil
        model.notice = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in   // gone once it has slid away
            guard let self, self.model.notice == nil else { return }
            self.host?.removeFromSuperview()
            self.host = nil
        }
    }
}

private struct HeadStartToastView: View {
    @ObservedObject var model: HeadStartToast.Model
    let onMute: () -> Void
    let onTurnOff: () -> Void
    let onDismiss: () -> Void
    let onHover: (Bool) -> Void
    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let notice = model.notice {
                HeadStartCard(notice: notice, onMute: onMute, onTurnOff: onTurnOff, onDismiss: onDismiss)
                    .onHover(perform: onHover)
                    .id(notice.id)
                    .transition(still ? .opacity : .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .scale(scale: 0.96, anchor: .bottomTrailing).combined(with: .opacity)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottomTrailing)
        .padding(.top, 24)   // room for its shadow
        .animation(still ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.82), value: model.notice?.id)
    }
}

private struct HeadStartCard: View {
    let notice: StartNotice
    let onMute: () -> Void
    let onTurnOff: () -> Void
    let onDismiss: () -> Void

    @State private var hoveringClose = false
    /// When the spark's lap round the edge begins (nil: no lap, nothing drawn or ticking).
    @State private var sparkStart: Date?
    @Environment(\.colorScheme) private var scheme
    private static let corner: CGFloat = 22
    private static let lap: TimeInterval = 2.0
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Self.corner, style: .continuous) }
    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NoticeIcon(notice: notice)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(notice.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Mute for This Site", action: onMute)
                    Button("Turn Off", action: onTurnOff)
                }
                .buttonStyle(ToastButtonStyle())
                .padding(.top, 7)
            }
            Spacer(minLength: 0)
            Button(action: onDismiss) {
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
        .modifier(GlassCard(shape: shape, scheme: scheme))
        .overlay {
            if let sparkStart {
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSince(sparkStart) / Self.lap
                    EdgeSpark(corner: Self.corner, head: t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2)
                        .opacity(t <= 0 || t >= 1 ? 0 : min(1, min(t, 1 - t) * 8))   // fades in and out at the ends
                }
                .allowsHitTesting(false)
            }
        }
        .onAppear {
            guard !still else { return }
            let start = Date().addingTimeInterval(0.4)   // once the card has slid in
            sparkStart = start
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + Self.lap + 0.1) {
                if sparkStart == start { sparkStart = nil }   // the clock stops with the lap
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(notice.title). \(notice.detail)")
    }
}

/// Liquid Glass on macOS 26; frosted glass with a hairline edge before it.
private struct GlassCard: ViewModifier {
    let shape: RoundedRectangle
    let scheme: ColorScheme

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: shape)
                .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.12), radius: 16, y: 6)
        } else {
            content
                .background(shape.fill(.regularMaterial))
                .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 16, y: 6)
        }
    }
}

/// A spark running along the card's edge: a glowing head with a tail that fades behind it.
/// `head` is how far round it is (0 to 1), starting at the top left.
private struct EdgeSpark: View {
    let corner: CGFloat
    let head: Double
    private var tint: Color { Color(nsColor: Brand.accent) }

    var body: some View {
        GeometryReader { geo in
            let rim = RoundedRectangle(cornerRadius: corner, style: .continuous)
                .path(in: CGRect(origin: .zero, size: geo.size).insetBy(dx: 0.75, dy: 0.75))
            let tip = rim.trimmedPath(from: 0, to: max(head, 0.0001)).currentPoint ?? .zero
            ZStack {
                tail(rim, length: 0.22).stroke(tint.opacity(0.35), style: StrokeStyle(lineWidth: 5, lineCap: .round)).blur(radius: 5)
                tail(rim, length: 0.12).stroke(tint.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                tail(rim, length: 0.035).stroke(Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                Circle().fill(Color.white).frame(width: 14, height: 14).blur(radius: 5).position(tip)
                Image(systemName: "sparkle")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: tint, radius: 3)
                    .rotationEffect(.degrees(head * 540))
                    .position(tip)
            }
        }
    }

    /// The last `length` of the rim behind the head, across the top-left join when it wraps.
    private func tail(_ rim: Path, length: Double) -> Path {
        let from = head - length
        guard from < 0 else { return rim.trimmedPath(from: from, to: head) }
        var path = rim.trimmedPath(from: 1 + from, to: 1)
        path.addPath(rim.trimmedPath(from: 0, to: head))
        return path
    }
}

private struct ToastButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 11)
            .frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(hovering ? 0.14 : 0.08)))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}
