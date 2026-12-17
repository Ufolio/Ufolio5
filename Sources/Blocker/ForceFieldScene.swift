import SwiftUI

// The Force Field scene: the website's mothership (see MothershipScene), lifting ads, a cookie, crypto, a bell, scams
// and a pop-up up its beam.

enum GuardPalette {
    static let violet = Color(red: 0.55, green: 0.42, blue: 1.0)
    /// The animation's tile: a flat, deep night blue in Day and Night alike.
    static let night = Color(red: 0.07, green: 0.07, blue: 0.13)

}

/// ufoliobrowser.com's mothership (with Force Field off it's grey and beamless). The setup guide plays it, up to 60
/// times a second while on screen and in front; the Force Field pop-up shows the website's still frame, as does Reduce
/// Motion everywhere.
struct GuardIllustration: View {
    let on: Bool
    /// The still frame only, never moving (the Force Field pop-up: it opens at once, and nothing in it redraws).
    var still = false
    /// Goes up each time a broken-site report is sent: the saucer flies it off (see SaucerFlight).
    var reportsSent = 0
    @AppStorage(Prefs.reduceMotion) private var ufolioStill = false
    @Environment(\.accessibilityReduceMotion) private var macStill
    private var reduceMotion: Bool { still || ufolioStill || macStill || Motion.reduced }
    /// Still once the panel's window is behind another, rather than drawing on unseen.
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorScheme) private var scheme
    /// The scene's time zero: when it last came on screen.
    @State private var since = Date()

    var body: some View {
        // In a pop-up, held on its first frame while the pop-up opens (its opening animation gets
        // every frame), then moving on from that same frame (see PopoverSettle).
        WhenSettled { settled, settledAt in
            SaucerFlightAnimator(trigger: reportsSent, reduced: reduceMotion) { flight in
                TimelineView(.animation(minimumInterval: 1.0 / PerformanceMode.current.animationRate,
                                        paused: reduceMotion || !settled || activeState == .inactive)) { context in
                    MothershipScene(on: on, t: reduceMotion ? nil : settled ? max(0, context.date.timeIntervalSince(max(since, settledAt))) : 0,
                                    light: scheme == .light, flight: flight)
                }
            }
        }
        // Each time it's shown, the loop starts again from the first lift.
        .onAppear { since = Date() }
    }
}
