import SwiftUI

/// The Updates icon wherever Settings shows it: the plain symbol, until there's a new version. Then its arrow drops out
/// through the bottom of the disc and a fresh one falls in from the top, landing with a small bounce: every few seconds
/// while an update waits, over and over while it downloads. (The owner's call, 22 December 2026: the seventh icon that
/// moves.) Only while Settings is in front, and still with Reduce Motion.
struct UpdateArrow: View {
    /// The disc's width.
    let size: CGFloat
    /// The symbol's weight when there's nothing new (as the icons beside it).
    var weight: Font.Weight = .semibold
    @ObservedObject private var updater = Updater.shared
    @Environment(\.controlActiveState) private var active
    @State private var drops = 0

    private enum News { case none, waiting, downloading }
    private var news: News {
        switch updater.state {
        case .available: .waiting
        // One that couldn't be put in place is a problem, not good news.
        case .ready(let version): updater.installFailed == version && updater.installProblem != nil ? .none : .waiting
        case .downloading: .downloading
        default: .none
        }
    }
    private struct Playing: Equatable { let news: News, front: Bool }

    var body: some View {
        let news = news
        ZStack {
            if news == .none {
                Image(systemName: "arrow.down.circle.fill").resizable().scaledToFit().fontWeight(weight)
            } else {
                KeyframeAnimator(initialValue: Fall(), trigger: drops) { fall in
                    ArrowDisc(size: size, fall: fall)
                } keyframes: { _ in
                    KeyframeTrack(\.arrow) {
                        CubicKeyframe(-0.07, duration: 0.14)   // a breath up first
                        CubicKeyframe(1, duration: 0.22)
                        MoveKeyframe(-1)
                        SpringKeyframe(0, duration: 0.55, spring: .init(response: 0.32, dampingRatio: 0.62))
                    }
                    KeyframeTrack(\.disc) {
                        LinearKeyframe(0, duration: 0.42)
                        CubicKeyframe(0.07, duration: 0.09)   // the landing nudges the disc
                        SpringKeyframe(0, duration: 0.4, spring: .init(response: 0.26, dampingRatio: 0.55))
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .task(id: Playing(news: news, front: active != .inactive)) {
            guard news != .none, active != .inactive else { return }
            try? await Task.sleep(for: .milliseconds(450))   // the pane has arrived
            while !Task.isCancelled {
                if !Motion.contentStill { drops += 1 }
                try? await Task.sleep(for: .seconds(news == .downloading ? 1.15 : 4))
            }
        }
    }
}

/// Where the arrow and its disc are, as parts of the disc's width.
struct Fall { var arrow: CGFloat = 0, disc: CGFloat = 0 }

/// The disc with its arrow cut out of it, as the system's symbol has it, but with the arrow free to move.
struct ArrowDisc: View {
    let size: CGFloat
    let fall: Fall

    var body: some View {
        ZStack {
            Circle()
            Image(systemName: "arrow.down")
                .font(.system(size: size * 0.56, weight: .heavy))
                .offset(y: fall.arrow * size)
                .blendMode(.destinationOut)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .compositingGroup()
        .offset(y: fall.disc * size)
    }
}
