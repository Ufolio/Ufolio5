import SwiftUI

/// The setup guide's picture: the mothership from the top of ufoliobrowser.com, beaming ads and trackers up into
/// its hull. The same scene as the Force Field pop-up's (MothershipScene), so the guide, the pop-up and the website
/// are one picture: the website's still frame, mid-abduction, drawn once and kept (see StillArt).
/// Ufolio's saucer everywhere it's shown (the guide, Force Field's slide-out, Settings): `on` false, its beam is
/// out, as Force Field is.
struct SetupMothership: View {
    var on = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        StillArt(on ? "setup.mothership" : "setup.mothership.off") {
            MothershipScene(on: on, t: nil, light: scheme == .light)
        }
        .aspectRatio(384.0 / 448.0, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
