import AppKit
import SwiftUI

/// "example.com forgotten": the notice once Forget on Close has really cleared a closed site's
/// cookies and website data. Sites cleared together (closed together, so their waits end together)
/// share one notice, and a clear while it's still up joins it rather than stacking another
/// (ForgottenSites). Clears owed from last time, made as Ufolio opens, are never announced.
@MainActor
enum SiteForgottenNotice {
    private static var group = ForgottenSites()
    /// Sites cleared in the last moment, gathered so a handful finishing one after another make one notice.
    private static var gathering: [String] = []
    private static var gather: DispatchWorkItem?

    static func cleared(_ site: String) {
        guard Prefs.siteForgottenNoticesOn else { return }
        gathering.append(site)
        gather?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { tell() } }
        gather = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private static func tell() {
        gather = nil
        let sites = group.add(gathering, at: Date())
        gathering = []
        guard !sites.isEmpty, Prefs.siteForgottenNoticesOn, let window = target else { return }
        window.tellSitesForgotten(.sitesForgotten(sites)) { group.reset() }
    }

    /// The window in front, unless it's private: a site from your ordinary browsing isn't named there.
    private static var target: BrowserWindowController? {
        guard let front = AppDelegate.shared?.frontWindow else { return nil }
        return front.isPrivate ? AppDelegate.shared?.allWindows.last { !$0.isPrivate } : front
    }
}

/// The forgotten-site notice's picture: cookie crumbs drawn up the saucer's beam and swallowed,
/// twice over, then the beam dims and it rests. It only runs while the notice is on screen (the
/// view goes with the card), and stops itself after that, so nothing ticks on. With Reduce Motion,
/// a still: the saucer, its beam and a few crumbs on their way up.
struct CrumbVacuum: View {
    let side: CGFloat
    @State private var start = Date()
    @State private var resting = false

    /// One trip up the beam for every crumb; it plays twice.
    private static let cycle: TimeInterval = 1.7
    /// A beat for the card to slide in before the first crumb lifts.
    private static let lead: TimeInterval = 0.35
    private static let loops = 2.0
    /// The beam's dimming once the crumbs are gone.
    private static let dim: TimeInterval = 0.5
    private static var playTime: TimeInterval { lead + cycle * loops + dim }

    var body: some View {
        let still = Motion.reduced
        TimelineView(.animation(paused: still || resting)) { context in
            let elapsed = still ? 0 : context.date.timeIntervalSince(start)
            let size = CGSize(width: side * 0.84, height: side * 0.84 * DownloadSaucerArt.canvas.height / DownloadSaucerArt.canvas.width)
            ZStack {
                DownloadSaucerArt(parts: .beam)
                    .opacity(still ? 1 : Self.beam(elapsed))
                Canvas { ctx, size in
                    ctx.scaleBy(x: size.width / DownloadSaucerArt.canvas.width, y: size.height / DownloadSaucerArt.canvas.height)
                    Self.drawCrumbs(ctx, elapsed: elapsed, still: still)
                }
                DownloadSaucerArt(parts: .saucer)
            }
            .frame(width: size.width, height: size.height)
            .offset(y: side * 0.04)
        }
        .onAppear { start = Date() }
        // The play's end: the timeline stops for good. A task, so it goes with the card if that
        // leaves first.
        .task {
            guard !Motion.reduced else { return }
            try? await Task.sleep(for: .seconds(Self.playTime))
            resting = true
        }
    }

    /// The beam full on while it hoovers, easing down to a soft glow at rest.
    private static func beam(_ elapsed: TimeInterval) -> Double {
        let end = lead + cycle * loops
        guard elapsed > end else { return 1 }
        let k = min(1, (elapsed - end) / dim)
        return 1 - 0.65 * (k * k * (3 - 2 * k))
    }

    // MARK: The crumbs

    private struct Crumb {
        let x: CGFloat        // where it lies, in the saucer drawing's 40-point width
        let size: CGFloat
        let delay: Double     // into each trip, as a share of it
        let shape: Int        // 0 round, 1 a chipped wedge, 2 a chocolate chip
        let spin: Double
        let stillLift: Double // how far up it is in the still picture
    }

    private static let crumbs: [Crumb] = [
        Crumb(x: 14.0, size: 3.4, delay: 0.00, shape: 1, spin: 2.2, stillLift: 0.62),
        Crumb(x: 24.5, size: 2.8, delay: 0.12, shape: 0, spin: -1.6, stillLift: 0.30),
        Crumb(x: 19.0, size: 2.2, delay: 0.24, shape: 2, spin: 1.2, stillLift: 0.45),
        Crumb(x: 28.0, size: 2.0, delay: 0.34, shape: 1, spin: -2.6, stillLift: 0.0),
        Crumb(x: 11.5, size: 1.8, delay: 0.42, shape: 0, spin: 1.8, stillLift: 0.0),
    ]

    private static let dough = Color(red: 0.86, green: 0.64, blue: 0.38)
    private static let crust = Color(red: 0.66, green: 0.43, blue: 0.22)
    private static let chip = Color(red: 0.32, green: 0.19, blue: 0.11)
    /// The foot of the beam, where crumbs lie, and its top, where they vanish into the saucer.
    private static let ground: CGFloat = 31, mouth: CGFloat = 14.5

    private static func drawCrumbs(_ ctx: GraphicsContext, elapsed: TimeInterval, still: Bool) {
        for (i, crumb) in crumbs.enumerated() {
            let lift: Double, alpha: Double
            if still {
                lift = crumb.stillLift
                alpha = 1
            } else {
                let played = elapsed - lead
                guard played < cycle * loops else { continue }   // all hoovered up: at rest
                let loop = max(0, played) / cycle
                let phase = loop.truncatingRemainder(dividingBy: 1)
                // Each trip, the crumbs are back on the floor (fading in after the first) until their turn.
                let appear = loop < 1 ? 1 : min(1, phase / 0.08)
                let u = max(0, min(1, (phase - crumb.delay) / 0.5))
                lift = u
                alpha = appear * (u > 0.8 ? (1 - u) / 0.2 : 1)
                if alpha <= 0.001 { continue }
            }
            // Faster as the beam takes hold, drawn in towards the middle, smaller with height.
            let rise = lift * lift
            let pull = lift * lift * (3 - 2 * lift)
            let wobble = sin(lift * .pi * 2 + Double(i)) * 1.0 * (1 - lift)
            let x = crumb.x + (20 - crumb.x) * CGFloat(pull) + CGFloat(wobble)
            let y = ground - (ground - mouth) * CGFloat(rise)
            let scale = CGFloat(1 - 0.55 * lift)
            var c = ctx
            c.opacity = alpha
            c.translateBy(x: x, y: y)
            c.rotate(by: .radians(crumb.spin * lift * 3))
            c.scaleBy(x: scale, y: scale)
            drawCrumb(c, crumb)
        }
    }

    private static func drawCrumb(_ ctx: GraphicsContext, _ crumb: Crumb) {
        let r = crumb.size / 2
        switch crumb.shape {
        case 2:
            ctx.fill(Path(roundedRect: CGRect(x: -r, y: -r * 0.8, width: r * 2, height: r * 1.6), cornerRadius: r * 0.6), with: .color(chip))
        case 1:
            var wedge = Path()
            wedge.move(to: CGPoint(x: -r, y: r * 0.7))
            wedge.addQuadCurve(to: CGPoint(x: r * 0.2, y: -r), control: CGPoint(x: -r * 0.9, y: -r * 0.6))
            wedge.addLine(to: CGPoint(x: r, y: r * 0.5))
            wedge.closeSubpath()
            ctx.fill(wedge, with: .linearGradient(Gradient(colors: [dough, crust]), startPoint: CGPoint(x: 0, y: -r), endPoint: CGPoint(x: 0, y: r)))
            ctx.fill(Path(ellipseIn: CGRect(x: -r * 0.2, y: r * 0.05, width: r * 0.55, height: r * 0.45)), with: .color(chip))
        default:
            ctx.fill(Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)),
                     with: .linearGradient(Gradient(colors: [dough, crust]), startPoint: CGPoint(x: 0, y: -r), endPoint: CGPoint(x: 0, y: r)))
        }
    }
}
