import SwiftUI

/// The setup guide's picture: the mothership from the top of ufoliobrowser.com, beaming ads and trackers up into
/// its hull. The same scene as the Force Field pop-up's (MothershipScene), so the guide, the pop-up and the website
/// are one animation. Still, mid-abduction, with Reduce Motion.
struct SetupMothership: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: Motion.reduced)) { context in
            MothershipScene(on: true, t: Motion.reduced ? nil : context.date.timeIntervalSinceReferenceDate, light: scheme == .light)
        }
        .aspectRatio(384.0 / 448.0, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
