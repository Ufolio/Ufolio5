import AppKit
import SwiftUI

// MARK: Delivering them

/// A window's notices, all delivered the same way: one card in the bottom-right corner, clear of
/// the window's edges. A passing notice stays as long as it takes to read, counting only the
/// time you could be reading it: the count stops while the pointer is on it, while the window
/// isn't the one in front, and while you're away from the Mac, and you always get a few seconds
/// more when you come back. A standing one (an update) stays until it's dismissed or acted on, and passing ones show over it.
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
        /// Goes up each time the card arrives from nothing: while anything is shown it's one card,
        /// whose words change, rather than one card leaving as another arrives on top of it.
        @Published var arrival = 0
        /// Goes up when the card on screen gets news (another notice, or the same one again): it
        /// bumps, so you notice without a second card.
        @Published var bump = 0
    }

    private weak var container: NSView?
    private var host: NoticeHost<AnyView>?
    /// The card is gliding away: it no longer takes clicks, and a new notice brings it straight back.
    private var leaving = false
    /// The passing notice's time left on screen, counted down only while it can be read.
    private var remaining: TimeInterval = 0
    private var countdown: Timer?
    /// While the countdown sleeps (its window in the background): what wakes it. Let go with the window too: a window
    /// closed while a notice slept left its two watchers behind for the rest of the session.
    nonisolated(unsafe) private var wakers: [NSObjectProtocol] = []
    deinit { wakers.forEach(NotificationCenter.default.removeObserver) }
    private var lastTick = Date()
    private var hovering = false
    private var wasReadable = true
    private let model = Model()
    private var standing: Model.Entry?
    private var passing: Model.Entry?
    /// The notice last read out to VoiceOver, and when, in any window.
    private static var lastTold: (id: String, at: Date)?

    init(in container: NSView) {
        self.container = container
        if TestHooks.value("UFOLIO_NOTICE_TEST") == "tour" { tour() }
    }

    /// Testing only (UFOLIO_NOTICE_TEST=tour): a notice pops in, another takes its place (the card
    /// bumps and its words change), then the same one again (a bump alone), then it goes.
    private func tour() {
        guard let site = URL(string: "https://www.wikipedia.org") else { return }
        let first = Notice(id: "tour:headStart", kind: .headStart(site), title: "Wikipedia is ready to go",
                           detail: "Ufolio preloaded it because you visit it often. Mute or turn off anytime.")
        let second = Notice(id: "tour:milestone", kind: .milestone(10_000), title: "10,000 ads and trackers blocked",
                            detail: "Force Field has kept them all away.")
        let steps: [(TimeInterval, @MainActor @Sendable () -> Void)] = [
            (2, { [weak self] in self?.show(first, buttons: [NoticeButton(title: "Mute") {}, NoticeButton(title: "Turn Off") {}]) }),
            (6, { [weak self] in self?.show(second) }),
            (9, { [weak self] in self?.show(second) }),
        ]
        for (delay, step) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: step) }
    }

    /// Shows `notice` with its `buttons`. `onDismiss` runs if it's closed with its ×.
    /// A passing notice stays as long as it takes to read, or `stays` if it asks for a time.
    func show(_ notice: Notice, buttons: [NoticeButton] = [], standing isStanding: Bool = false, stays: TimeInterval? = nil, onDismiss: @escaping () -> Void = {}) {
        let entry = Model.Entry(notice: notice, buttons: buttons, onDismiss: onDismiss)
        let again = !isStanding && model.shown?.notice.id == notice.id
        // The same standing notice shown again (the install countdown, each second): not read out again each time.
        let sameStanding = isStanding && standing?.notice.id == notice.id
        if isStanding { standing = entry } else {
            passing = entry
            startCountdown(stays ?? notice.readingTime(buttons: buttons.count))
        }
        present(bump: again)
        // Once, not once a window: an update shows in every window at the same moment, and VoiceOver read it out
        // again for each of them.
        let toldJustNow = Self.lastTold.map { $0.id == notice.id && Date().timeIntervalSince($0.at) < 2 } ?? false
        if !sameStanding, !toldJustNow {
            Self.lastTold = (notice.id, Date())
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "\(notice.title). \(notice.detail)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    /// Takes the standing notice away (the update was dismissed in another window, say).
    func clearStanding() {
        standing = nil
        present()
    }

    private func remove(_ id: String) {
        if standing?.notice.id == id { standing = nil }
        if passing?.notice.id == id { passing = nil; stopCountdown() }
        present()
    }

    // MARK: Smart timing

    private func startCountdown(_ seconds: TimeInterval) {
        remaining = seconds
        lastTick = Date()
        wasReadable = readable
        guard countdown == nil else { return }
        schedule(every: 0.25)
    }

    /// Four times a second is plenty for a count in whole seconds, and costs nothing; every two seconds while you're
    /// away from the Mac, when nothing counts down (it woke the Mac four times a second for as long as you were gone).
    private func schedule(every interval: TimeInterval) {
        countdown?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                // The window closed with a notice up: stop, or it ticks for nothing all session.
                guard let self else { timer.invalidate(); return }
                self.tick()
            }
        }
        timer.tolerance = interval * 0.4
        RunLoop.main.add(timer, forMode: .common)
        countdown = timer
    }

    private func stopCountdown() {
        countdown?.invalidate()
        countdown = nil
    }

    private func sleepUntilFront() {
        stopCountdown()
        guard wakers.isEmpty else { return }
        let wake: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The notice went meanwhile (closed, or another's buttons): nothing to wake for, now or later. The two
                // watchers stayed, running at every window and app switch for as long as the window was open.
                guard self.passing != nil else {
                    self.wakers.forEach(NotificationCenter.default.removeObserver); self.wakers = []
                    return
                }
                guard NSApp.isActive, self.container?.window?.isKeyWindow == true else { return }
                self.wakers.forEach(NotificationCenter.default.removeObserver); self.wakers = []
                self.lastTick = Date()
                self.startCountdown(max(self.remaining, 3))   // a moment to find it before it goes
            }
        }
        let center = NotificationCenter.default
        wakers = [center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: container?.window, queue: .main, using: wake),
                  center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: wake)]
    }

    private func tick() {
        guard passing != nil else { stopCountdown(); return }
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTick)
        lastTick = now
        let canRead = readable
        // Its window behind another, or Ufolio not in front: the timer sleeps until that changes (it used to tick four
        // times a second, all session, for a window you weren't using).
        if !canRead, NSApp.isActive == false || container?.window?.isKeyWindow != true {
            wasReadable = false
            sleepUntilFront()
            return
        }
        if canRead {
            // Back from elsewhere: a moment to find it before it goes.
            if !wasReadable { remaining = max(remaining, 3) }
            remaining -= elapsed
        }
        // Away from the Mac (not the pointer resting on it): a slow look now and then is enough.
        let pace: TimeInterval = canRead || hovering ? 0.25 : 2
        if let countdown, countdown.timeInterval != pace { schedule(every: pace) }
        wasReadable = canRead
        guard remaining <= 0 else { return }
        stopCountdown()
        passing = nil
        present()
    }

    /// The 10 seconds count down only while you could be reading it: not while the pointer is on it, nor while its
    /// window isn't the one in front, nor while you're away from the Mac (a minute without a key or click). It used
    /// to count down regardless, so a notice for a window behind another came and went unseen.
    private var readable: Bool {
        guard !hovering, NSApp.isActive, container?.window?.isKeyWindow == true else { return false }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        return idle < 60
    }

    private func present(bump: Bool = false) {
        let entry = passing ?? standing
        let before = model.shown?.notice.id
        if let entry {
            attach()
            let arriving = before == nil || leaving
            if before == nil { model.arrival += 1 }
            model.shown = entry
            if !arriving, let before, bump || before != entry.notice.id { model.bump += 1 }
            if arriving { arrive() }
        } else if before != nil, !leaving {
            leave()
        }
    }

    // MARK: Motion

    /// How far the card travels: from beyond the window's edge into its corner, as macOS's own
    /// notifications do.
    private var travel: CGFloat { 360 + Design.Space.l + Design.Space.s }

    /// The card springs in from the edge and settles with a hint of give, like a notification on
    /// iPhone. Core Animation runs it, not SwiftUI, so a page busy loading can't make it stutter.
    private func arrive() {
        guard let host, let layer = host.layer else { return }
        leaving = false
        container?.layoutSubtreeIfNeeded()   // laid out first, so its first frame is already the card
        layer.removeAllAnimations()
        guard !Motion.reduced else { return }   // Ufolio is still: the card is simply there
        let slide = CASpringAnimation(keyPath: "transform.translation.x")
        slide.mass = 1
        slide.stiffness = 240
        slide.damping = 24
        slide.fromValue = travel
        slide.toValue = 0
        slide.isAdditive = true
        slide.duration = slide.settlingDuration
        layer.add(slide, forKey: "noticeSlide")
        layer.add(Self.fade(from: 0, to: 1, duration: 0.18), forKey: "noticeFade")
    }

    /// The card glides back out the way it came, quicker than it arrived, then goes.
    private func leave() {
        guard let host, let layer = host.layer else { finishLeaving(); return }
        leaving = true
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.finishLeaving() } }
        layer.removeAllAnimations()
        if !Motion.reduced {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = 0
            slide.toValue = travel
            slide.isAdditive = true
            slide.duration = 0.34
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.85, 0.4)
            slide.fillMode = .forwards
            slide.isRemovedOnCompletion = false
            layer.add(slide, forKey: "noticeSlide")
            let fade = Self.fade(from: 1, to: 0, duration: 0.22)
            fade.beginTime = CACurrentMediaTime() + 0.12
            layer.add(fade, forKey: "noticeFade")
        }
        CATransaction.commit()
    }

    private func finishLeaving() {
        guard leaving else { return }   // a new notice came while it left
        leaving = false
        model.shown = nil
        // Gone from under the pointer, it never hears the pointer leave: still "on it", the next
        // passing notice would never count down.
        hovering = false
        host?.removeFromSuperview()
        host = nil
    }

    private static func fade(from: Float, to: Float, duration: CFTimeInterval) -> CABasicAnimation {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        return fade
    }

    private func attach() {
        guard let container else { return }
        if let host {
            // Above a page added since. Only when one was: moving a view out of the window and
            // back restarts its animations, and the card's arrival stuttered.
            if container.subviews.last !== host { container.addSubview(host, positioned: .above, relativeTo: nil) }
            return
        }
        let view = NoticeHost(rootView: AnyView(WindowNoticesView(
            model: model,
            onCardFrame: { [weak self] in self?.host?.cardFrame = $0 },
            onButton: { [weak self] notice, button in button.action(); self?.remove(notice.id) },
            onClose: { [weak self] entry in entry.onDismiss(); self?.remove(entry.notice.id) },
            onHover: { [weak self] inside in
                guard let self else { return }
                self.hovering = inside
                // Pointer off it: a few seconds more, so it doesn't vanish the moment you look away.
                if !inside, self.passing != nil { self.remaining = max(self.remaining, 3) }
            }).brandTint()))
        view.isShowing = { [weak self] in self?.model.shown != nil && self?.leaving == false }
        view.wantsLayer = true
        view.translatesAutoresizingMaskIntoConstraints = false
        view.clipsToBounds = false   // the card glides in from beyond its own bounds
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Design.Space.l),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Design.Space.l),
            view.widthAnchor.constraint(equalToConstant: 360 + Design.Space.s),   // the close button overhangs
        ])
        host = view
    }
}

/// The notice's own view: a click anywhere on the card is the card's. SwiftUI lets a click through
/// wherever it has nothing to tap (the words, the frosted glass), and the page behind got it.
final class NoticeHost<Content: View>: NSHostingView<Content> {
    var isShowing: () -> Bool = { false }
    /// The card's own outline, in this view (the view is a little bigger than the card).
    var cardFrame: CGRect = .zero

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isShowing() else { return nil }
        if let hit = super.hitTest(point), hit !== self { return hit }   // a button, the close button included
        return cardFrame.contains(convert(point, from: superview)) ? self : nil
    }
}

private struct WindowNoticesView: View {
    @ObservedObject var model: WindowNotices.Model
    let onCardFrame: (CGRect) -> Void
    let onButton: (Notice, NoticeButton) -> Void
    let onClose: (WindowNotices.Model.Entry) -> Void
    let onHover: (Bool) -> Void
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let entry = model.shown {
                NoticeCard(notice: entry.notice, buttons: entry.buttons, bump: model.bump,
                           onButton: { onButton(entry.notice, $0) }, onClose: { onClose(entry) })
                    .onHover(perform: onHover)
                    .id(model.arrival)
                    // Its outline, so a click on it is its own and a click beside it reaches the page.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { onCardFrame($0) }
            }
        }
        .padding(.top, Design.Space.s)   // room for the close button, which overhangs the card's corner
        .frame(maxWidth: .infinity, alignment: .bottomTrailing)
        .coordinateSpace(.named(Self.space))
        // Arriving and leaving are WindowNotices' (Core Animation), so here nothing animates them.
    }

    private static let space = "notices"
}

// MARK: How they look

/// The one notice card, close to macOS's own notifications: flat frosted glass floating over the
/// page (never Liquid Glass, as the rest of Ufolio), the icon, a short title and line, its buttons,
/// and a close button in the corner that appears under the pointer. It lifts a touch under the
/// pointer, and bumps when news arrives while it's showing.
private struct NoticeCard: View {
    let notice: Notice
    let buttons: [NoticeButton]
    let bump: Int
    let onButton: (NoticeButton) -> Void
    let onClose: () -> Void

    @State private var hovering = false
    @State private var hoveringClose = false
    /// Rounder than a panel, like macOS's own alerts and notifications.
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            content
                .id(notice.id)   // another notice's words cross-fade in the same card
                .transition(.opacity)
        }
            // Roomier above and below than at the sides, so the words and the button aren't squeezed against the edge.
            .padding(.horizontal, Design.Space.l)
            .padding(.vertical, Design.Space.xl)
            .frame(width: 360, alignment: .leading)
            .modifier(NoticeGlass(shape: shape, hovering: hovering))
            .scaleEffect(hovering && !Motion.reduced ? 1.012 : 1, anchor: .bottomTrailing)
            .animation(Motion.hover, value: hovering)
            .animation(Motion.smooth, value: notice.id)
            // A bump: up by a hair, then back with a little give. Still with Reduce Motion.
            .keyframeAnimator(initialValue: 1.0, trigger: bump) { view, scale in
                view.scaleEffect(scale, anchor: .bottomTrailing)
            } keyframes: { _ in
                if Motion.reduced {
                    LinearKeyframe(1.0, duration: 0.01)
                } else {
                    SpringKeyframe(1.035, duration: 0.11, spring: .snappy)
                    SpringKeyframe(1.0, duration: 0.42, spring: Spring(response: 0.36, dampingRatio: 0.55))
                }
            }
            .overlay(alignment: .topLeading) { closeButton }
            .onHover { hovering = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(notice.title). \(notice.detail)")
            // Its close button shows only on hover, so VoiceOver couldn't reach it.
            .accessibilityAction(named: "Dismiss") { onClose() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Design.Space.xl) {
            HStack(alignment: .top, spacing: Design.Space.m) {
                NoticeArt(kind: notice.kind)
                VStack(alignment: .leading, spacing: Design.Space.xs) {
                    Text(notice.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text(notice.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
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
    }

    /// macOS's own close button: in the top corner, there when the pointer is over the card.
    private var closeButton: some View {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(hoveringClose ? .primary : .secondary)
                    .frame(width: 18, height: 18)
                    .modifier(CloseGlass())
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
                UfolioLogoTile(size: side)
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
            case .siteForgotten:
                SpaceTile(side: side) { CrumbVacuum(side: side) }
            case .feature(let symbol):
                SpaceTile(side: side) {
                    Image(systemName: symbol)
                        .font(.system(size: side * 0.4, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(y: arrived ? 0 : side * 0.06)
                }
            case .milestone, .extensionStore, .busyPage:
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
            withAnimation(nil) { arrived = true }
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

    // The hover is kept in a view of its own: a button style's own @State is never set up, so it never lit up.
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, prominent: prominent) }

    private struct Styled: View {
        let configuration: Configuration
        let prominent: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.body.weight(prominent ? .semibold : .regular))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(ControlShape(height: 36).fill(Color(nsColor: prominent ? (hovering ? .tertiaryLabelColor : .quaternaryLabelColor)
                                                                                    : (hovering ? .systemFill : .secondarySystemFill))))
                .contentShape(ControlShape(height: 36))
                .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.96 : 1)
                .animation(Motion.hover, value: configuration.isPressed)
                .animation(Motion.hover, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}


/// Notices are Liquid Glass on macOS 26, the owner's choice for them alone (everything else in
/// Ufolio stays flat frosted glass): it lights up and follows the pointer, like a notification on
/// iPhone. Earlier Macs keep the flat frosted card: a pale wash (a touch brighter under the
/// pointer) over the material, and a hairline edge that shows on a white page and a dark one alike.
private struct NoticeGlass: ViewModifier {
    let shape: RoundedRectangle
    let hovering: Bool
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(shape.fill(Color.white.opacity(hovering ? 0.15 : 0.10)))
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                .overlay(shape.inset(by: -0.5).strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5))
        }
    }
}

/// The close button's little circle, glass to match its card.
private struct CloseGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(Circle().fill(.regularMaterial))
                .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
    }
}
