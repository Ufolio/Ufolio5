import AppKit
import SwiftUI

// MARK: Delivering them

/// A window's notices, all delivered the same way: one slim bar at the foot of the page, in its middle. A passing notice stays 10 seconds, counting only the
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
            /// Another passing notice took its place before it could be read.
            var onReplaced: () -> Void = {}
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
    /// Room taken on the right by Force Field's panel: notices stay over the page, not over its buttons.
    var roomOnRight: CGFloat = 0 { didSet { if roomOnRight != oldValue { centre() } } }
    /// And on the left, by History and Bookmarks.
    var roomOnLeft: CGFloat = 0 { didSet { if roomOnLeft != oldValue { centre() } } }
    private var middle: NSLayoutConstraint?
    private var widest: NSLayoutConstraint?
    private func centre() {
        middle?.constant = (roomOnLeft - roomOnRight) / 2
        widest?.constant = -(roomOnLeft + roomOnRight + Design.Space.l * 2)
    }
    /// The bar's widest; it's only as wide as its words and buttons.
    private static let width: CGFloat = 620   // a little bigger, to read at a glance (580 read as small)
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
    /// The Mac's running time, which stops while it sleeps: by the clock, a notice up as the lid closed had its whole time
    /// taken by the hours asleep, and was gone before you could read it.
    private var lastTick = ProcessInfo.processInfo.systemUptime
    private var hovering = false
    private var wasReadable = true
    private let model = Model()
    private var standing: Model.Entry?
    private var passing: Model.Entry?
    /// A passing notice is up: another would take its place at once.
    var isPassing: Bool { passing != nil }
    /// A standing notice is up (an update, an announcement): another standing one would replace it.
    var hasStanding: Bool { standing != nil }
    /// The notice last read out to VoiceOver, and when (by the Mac's running time: the clock can be set back), in any window.
    private static var lastTold: (id: String, at: TimeInterval)?

    init(in container: NSView) {
        self.container = container
        if TestHooks.value("UFOLIO_NOTICE_TEST") == "tour" { tour() }
    }

    /// Testing only (UFOLIO_NOTICE_TEST=tour): a notice pops in, another takes its place (the card
    /// bumps and its words change), then the same one again (a bump alone), then it goes.
    private func tour() {
        guard let site = URL(string: "https://www.wikipedia.org") else { return }
        let first = Notice(id: "tour:headStart", kind: .headStart(site), title: "Wikipedia is ready to go",
                           detail: "Ufolio preloaded it because you visit it often. Mute or turn off any time.")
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
    /// A passing notice stays 10 seconds, or `stays` if it asks for a time.
    func show(_ notice: Notice, buttons: [NoticeButton] = [], standing isStanding: Bool = false, stays: TimeInterval? = nil,
              onDismiss: @escaping () -> Void = {}, onReplaced: @escaping () -> Void = {}) {
        let entry = Model.Entry(notice: notice, buttons: buttons, onDismiss: onDismiss, onReplaced: onReplaced)
        // The passing notice up now gives way to another: told, so a reminder isn't lost unread.
        if !isStanding, let old = passing, old.notice.id != notice.id { old.onReplaced() }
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
        let toldJustNow = Self.lastTold.map { $0.id == notice.id && ProcessInfo.processInfo.systemUptime - $0.at < 2 } ?? false
        if !sameStanding, !toldJustNow {
            Self.lastTold = (notice.id, ProcessInfo.processInfo.systemUptime)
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
        lastTick = ProcessInfo.processInfo.systemUptime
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
                self.lastTick = ProcessInfo.processInfo.systemUptime
                self.startCountdown(max(self.remaining, 3))   // a moment to find it before it goes
            }
        }
        let center = NotificationCenter.default
        wakers = [center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: container?.window, queue: .main, using: wake),
                  center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: wake)]
    }

    private func tick() {
        guard passing != nil else { stopCountdown(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastTick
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
        // Nor with its ⋯ menu open (the pointer is on the menu, not the bar): it went from under your choice.
        guard !hovering, RunLoop.main.currentMode != .eventTracking, NSApp.isActive, container?.window?.isKeyWindow == true else { return false }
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

    /// How far the bar travels: from just below the window's foot up to its place (down, in the layer's own direction).
    private var travel: CGFloat { (host?.frame.height ?? 60) + Design.Space.l + Design.Space.s }
    private var below: CGFloat { container?.isFlipped == true ? travel : -travel }

    /// The bar springs up from the window's foot and settles with a hint of give, like a notification on
    /// iPhone. Core Animation runs it, not SwiftUI, so a page busy loading can't make it stutter.
    private func arrive() {
        guard let host, let layer = host.layer else { return }
        // Caught mid-fade on its way out: it fades back from there, not from nothing (it blinked).
        let from: Float = leaving ? (layer.presentation()?.opacity ?? 0) : 0
        // And rises from where it had got down to (it dropped to the bottom at once, then sprang back up).
        let lowered = leaving ? (layer.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat) : nil
        leaving = false
        container?.layoutSubtreeIfNeeded()   // laid out first, so its first frame is already the card
        layer.removeAllAnimations()
        if Motion.reduced {   // Reduce Motion: it fades in where it is
            layer.add(Self.fade(from: from, to: 1, duration: 0.2), forKey: "noticeFade")
            return
        }
        let slide = CASpringAnimation(keyPath: "transform.translation.y")
        slide.mass = 1
        slide.stiffness = 240
        slide.damping = 24
        slide.fromValue = lowered ?? below
        slide.toValue = 0
        slide.isAdditive = true
        slide.duration = slide.settlingDuration
        layer.add(slide, forKey: "noticeSlide")
        layer.add(Self.fade(from: from, to: 1, duration: 0.18), forKey: "noticeFade")
    }

    /// The card glides back out the way it came, quicker than it arrived, then goes.
    private func leave() {
        guard let host, let layer = host.layer else { finishLeaving(); return }
        leaving = true
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.finishLeaving() } }
        layer.removeAllAnimations()
        if Motion.reduced {
            layer.add(Self.fade(from: 1, to: 0, duration: 0.2), forKey: "noticeFade")
        } else {
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = 0
            slide.toValue = below
            slide.isAdditive = true
            slide.duration = 0.26
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.85, 0.4)
            slide.fillMode = .forwards
            slide.isRemovedOnCompletion = false
            layer.add(slide, forKey: "noticeSlide")
            let fade = Self.fade(from: 1, to: 0, duration: 0.22)
            fade.beginTime = CACurrentMediaTime() + 0.06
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
        view.clipsToBounds = false   // the bar glides in from beyond its own bounds
        container.addSubview(view)
        let middle = view.centerXAnchor.constraint(equalTo: container.centerXAnchor)
        let widest = view.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor)
        let usual = view.widthAnchor.constraint(equalToConstant: Self.width)
        usual.priority = .defaultHigh
        self.middle = middle
        self.widest = widest
        centre()
        NSLayoutConstraint.activate([middle, widest, usual, view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Design.Space.xl)])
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
        ZStack(alignment: .bottom) {
            if let entry = model.shown {
                NoticeCard(notice: entry.notice, buttons: entry.buttons, bump: model.bump,
                           onButton: { onButton(entry.notice, $0) }, onClose: { onClose(entry) })
                    .onHover(perform: onHover)
                    .id(model.arrival)
                    // Its outline, so a click on it is its own and a click beside it reaches the page.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { onCardFrame($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottom)
        .coordinateSpace(.named(Self.space))
        // Arriving and leaving are WindowNotices' (Core Animation), so here nothing animates them.
    }

    private static let space = "notices"
}

// MARK: How they look

/// The one notice: a slim bar of frosted glass floating over the foot of the page, with a small picture, what happened
/// in a line or two, the button you're likeliest to want (any others are under ⋯) and a ×. It bumps when news arrives
/// while it's showing.
private struct NoticeCard: View {
    let notice: Notice
    let buttons: [NoticeButton]
    let bump: Int
    let onButton: (NoticeButton) -> Void
    let onClose: () -> Void

    @State private var hovering = false
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Design.Radius.panel, style: .continuous) }
    private var first: Int? { buttons.firstIndex(where: \.prominent) ?? buttons.indices.first }

    var body: some View {
        content
            .id(notice.id)   // another notice's words cross-fade in the same bar
            .transition(.opacity)
            .padding(.leading, Design.Space.l)
            .padding(.trailing, Design.Space.m)
            .padding(.vertical, Design.Space.m)
            .modifier(NoticeGlass(shape: shape, hovering: hovering))
            .animation(Motion.hover, value: hovering)
            .animation(Motion.smooth, value: notice.id)
            // A bump: up by a hair, then back with a little give. Still with Reduce Motion.
            .keyframeAnimator(initialValue: 1.0, trigger: bump) { view, scale in
                view.scaleEffect(scale, anchor: .bottom)
            } keyframes: { _ in
                if Motion.reduced {
                    LinearKeyframe(1.0, duration: 0.01)
                } else {
                    SpringKeyframe(1.03, duration: 0.11, spring: .snappy)
                    SpringKeyframe(1.0, duration: 0.42, spring: Spring(response: 0.36, dampingRatio: 0.55))
                }
            }
            .onHover { hovering = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(notice.title). \(notice.detail)")
            .accessibilityAction(named: "Dismiss") { onClose() }
    }

    private var content: some View {
        HStack(spacing: Design.Space.m) {
            NoticeArt(kind: notice.kind)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if !notice.detail.isEmpty {
                    Text(notice.detail).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .help(notice.detail)
            .layoutPriority(-1)   // the buttons keep their words; the line gives way
            if let first {
                Button(buttons[first].title) { onButton(buttons[first]) }
                    .buttonStyle(UfolioButtonStyle(prominent: buttons[first].prominent, size: .large))
                    .fixedSize()
                    .help(buttons[first].help ?? "")
                    .padding(.leading, Design.Space.s)
            }
            HStack(spacing: Design.Space.xxs) {
                if buttons.count > 1 {
                    Menu {
                        ForEach(buttons.indices.filter { $0 != first }, id: \.self) { i in
                            Button(buttons[i].title) { onButton(buttons[i]) }
                        }
                    } label: { glyph("ellipsis") }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        .help("More")
                        .accessibilityLabel("More")
                }
                Button(action: onClose) { glyph("xmark") }
                    .buttonStyle(.pop)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
            }
        }
    }

    private func glyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
    }
}

/// Each notice's little illustration, in a tile like the app icon's: the saucer beaming up the site
/// Head Start preloaded, a little green man celebrating a milestone, the logo with a tick for an
/// update. The saucer and the alien bob gently once as it arrives (still with Reduce Motion).
private struct NoticeArt: View {
    let kind: Notice.Kind
    private let side: CGFloat = 40
    @State private var arrived = false

    var body: some View {
        Group {
            switch kind {
            case .update:
                UfolioLogoTile(size: side)
                    .overlay(alignment: .bottomTrailing) {
                        badge(Image(systemName: "checkmark").font(.system(size: 7, weight: .heavy)), color: .green)
                    }
            case .headStart(let url):
                SpaceTile(side: side) {
                    // The site, being lifted in the beam.
                    siteIcon(url)
                        .frame(width: side * 0.36, height: side * 0.36)
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.09, style: .continuous))
                        .offset(y: side * (arrived ? 0.22 : 0.27))
                    SaucerArt(beam: 0)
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
            .frame(width: 14, height: 14)
            .background(Circle().fill(color))
            .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
            .offset(x: 4, y: 4)
    }
}

/// The app icon's graphite tile, with two stars, holding a little scene.
private struct SpaceTile<Content: View>: View {
    let side: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [UfolioArt.color(0x2b2b2e), UfolioArt.color(0x121214)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: side * 0.225, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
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
