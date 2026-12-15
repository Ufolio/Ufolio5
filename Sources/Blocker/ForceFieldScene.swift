import SwiftUI

// The Force Field scene: the website's mothership (see MothershipScene), slowly lifting ADS, CRYPTO and SCAMS tags.

enum GuardPalette {
    static let violet = Color(red: 0.55, green: 0.42, blue: 1.0)
    /// The animation's tile: a flat, deep night blue in Day and Night alike.
    static let night = Color(red: 0.07, green: 0.07, blue: 0.13)

}

/// The Force Field animation: the mothership hovering over its beam, slowly lifting an endless
/// procession of ADS, CRYPTO and SCAMS tags (with Force Field off it's grey and beamless), drawn up to 60 times a second while the panel is on screen and
/// in front. With Reduce Motion it's a still: the craft, its beam and a few ads part way up.
struct GuardIllustration: View {
    let on: Bool
    /// Goes up each time a broken-site report is sent: the saucer flies it off (see SaucerFlight).
    var reportsSent = 0
    @AppStorage(Prefs.reduceMotion) private var ufolioStill = false
    @Environment(\.accessibilityReduceMotion) private var macStill
    private var reduceMotion: Bool { ufolioStill || macStill }
    /// Still once the panel's window is behind another, rather than drawing on unseen.
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorScheme) private var scheme
    /// The scene's time zero: when it last came on screen.
    @State private var since = Date()

    var body: some View {
        SaucerFlightAnimator(trigger: reportsSent, reduced: reduceMotion) { flight in
            TimelineView(.animation(minimumInterval: 1.0 / PerformanceMode.current.animationRate, paused: reduceMotion || activeState == .inactive)) { context in
                let t = context.date.timeIntervalSince(since)
                MothershipScene(on: on, t: reduceMotion ? nil : t, ads: reduceMotion ? stillAds : (on ? AbductionLoop.flying(at: t) : []),
                                light: scheme == .light, flight: flight)
            }
        }
        // Each time it's shown, the procession starts again from the first tag.
        .onAppear { since = Date() }
    }

    /// Reduce Motion's ads: ADS, CRYPTO and SCAMS, frozen part way up the beam.
    private var stillAds: [(ad: Int, progress: Double)] {
        on ? [(0, 0.3), (1, 0.52), (2, 0.72)] : []
    }
}
