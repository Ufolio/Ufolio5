import AppKit
import SwiftUI

/// The little thank-you in the Force Field pop-up once a broken-site report has gone off to your
/// browser: the saucer picks up an envelope, zips off up and to the right with it, and comes back
/// without it, settling with a touch of give. About 1.5 seconds, run by SwiftUI's keyframes, so
/// nothing keeps ticking once it's done or once the pop-up has gone.
///
/// With Reduce Motion nothing flies: an envelope with a tick fades in beside the saucer, stays a
/// moment and fades away.
struct SaucerFlight {
    /// Where the saucer is, from home, in points.
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    /// Smaller as it heads off into the distance.
    var scale: CGFloat = 1
    /// Its lean, in degrees: back as it gathers itself, forwards as it goes.
    var tilt: Double = 0
    var opacity: Double = 1
    /// The envelope hanging under it: 0 gone, 1 there.
    var envelope: Double = 0
    /// The envelope's sway on its tether, in degrees, trailing the saucer's moves.
    var swing: Double = 0
    /// Reduce Motion's still version: the envelope and tick beside the saucer.
    var receipt: Double = 0

    /// Away from home: the scene's beams wait, rather than firing from a saucer that isn't there.
    var away: Bool { opacity < 0.999 || abs(dx) > 0.5 || abs(dy) > 0.5 }

    // MARK: Drawing (in the Force Field scene's own Canvas)

    /// The envelope on a short tether under the saucer, in the saucer's own coordinates (its
    /// centre at 0, 0). `belly` is where the tether starts; `light`, on a light panel.
    static func drawEnvelope(_ ctx: GraphicsContext, belly: CGFloat, swing: Double, alpha: Double, light: Bool) {
        guard alpha > 0.001 else { return }
        var hang = ctx
        hang.opacity *= alpha
        hang.translateBy(x: 0, y: belly)
        hang.rotate(by: .degrees(swing))
        var tether = Path()
        tether.move(to: .zero)
        tether.addLine(to: CGPoint(x: 0, y: 12))
        hang.stroke(tether, with: .color(laser.opacity(0.85)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
        let card = CGRect(x: -11, y: 12, width: 22, height: 16)
        hang.fill(Path(ellipseIn: card.insetBy(dx: -6, dy: -6)),
                  with: .radialGradient(Gradient(colors: [laser.opacity(0.28), .clear]),
                                        center: CGPoint(x: card.midX, y: card.midY), startRadius: 0, endRadius: 17))
        hang.draw(symbol(hang, "envelope.fill", paper(light)), in: card)
    }

    /// Reduce Motion's receipt: an envelope with a green tick, beside the saucer at `point`.
    static func drawReceipt(_ ctx: GraphicsContext, at point: CGPoint, alpha: Double, light: Bool) {
        guard alpha > 0.001 else { return }
        var still = ctx
        still.opacity *= alpha
        let card = CGRect(x: point.x - 13, y: point.y - 9, width: 26, height: 18)
        still.draw(symbol(still, "envelope.fill", paper(light)), in: card)
        let tick = CGRect(x: card.maxX - 7, y: card.maxY - 8, width: 12, height: 12)
        // White behind the tick, so its check reads white on green over the envelope's corner.
        still.fill(Path(ellipseIn: tick.insetBy(dx: 2, dy: 2)), with: .color(.white))
        still.draw(symbol(still, "checkmark.circle.fill", Color(red: 0.42, green: 0.86, blue: 0.36)), in: tick)
    }

    private static let laser = Color(red: 0.55, green: 1.0, blue: 0.55)
    /// The envelope: white against the dark, the craft's deep violet against a light panel.
    private static func paper(_ light: Bool) -> Color { light ? Color(red: 0x5b / 255, green: 0x53 / 255, blue: 0x90 / 255) : .white }

    private static func symbol(_ ctx: GraphicsContext, _ name: String, _ color: Color) -> GraphicsContext.ResolvedImage {
        var image = ctx.resolve(Image(systemName: name))
        image.shading = .color(color)
        return image
    }
}

/// Runs a SaucerFlight each time `trigger` goes up, handing its frames to `content`.
struct SaucerFlightAnimator<Content: View>: View {
    let trigger: Int
    let reduced: Bool
    @ViewBuilder let content: (SaucerFlight) -> Content

    // Phases, in seconds: it gathers itself, zips off, is gone a beat (delivering), then comes back.
    private let gather = 0.16, zip = 0.42, gone = 0.14, back = 0.78
    /// Off it goes: quicker and quicker, like something launched.
    private let launch = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.55, y: 0), endControlPoint: UnitPoint(x: 0.9, y: 0.45))
    /// Home with a little overshoot, then settled.
    private let settle = Spring(response: 0.42, dampingRatio: 0.62)

    var body: some View {
        KeyframeAnimator(initialValue: SaucerFlight(), trigger: trigger, content: content) { _ in
            KeyframeTrack(\.dx) {
                if reduced { LinearKeyframe(0, duration: 0.01) } else {
                    SpringKeyframe(-6, duration: gather, spring: .snappy)
                    LinearKeyframe(140, duration: zip, timingCurve: launch)
                    LinearKeyframe(140, duration: gone)
                    SpringKeyframe(0, duration: back, spring: settle)
                }
            }
            KeyframeTrack(\.dy) {
                if reduced { LinearKeyframe(0, duration: 0.01) } else {
                    SpringKeyframe(5, duration: gather, spring: .snappy)
                    LinearKeyframe(-64, duration: zip, timingCurve: launch)
                    LinearKeyframe(-64, duration: gone)
                    SpringKeyframe(0, duration: back, spring: settle)
                }
            }
            KeyframeTrack(\.scale) {
                if reduced { LinearKeyframe(1, duration: 0.01) } else {
                    SpringKeyframe(0.97, duration: gather, spring: .snappy)
                    LinearKeyframe(0.3, duration: zip, timingCurve: launch)
                    LinearKeyframe(0.3, duration: gone)
                    SpringKeyframe(1, duration: back, spring: settle)
                }
            }
            KeyframeTrack(\.tilt) {
                if reduced { LinearKeyframe(0, duration: 0.01) } else {
                    SpringKeyframe(-8, duration: gather, spring: .snappy)
                    LinearKeyframe(14, duration: zip * 0.6, timingCurve: .easeOut)
                    LinearKeyframe(14, duration: zip * 0.4 + gone)
                    SpringKeyframe(0, duration: back, spring: settle)
                }
            }
            KeyframeTrack(\.opacity) {
                if reduced { LinearKeyframe(1, duration: 0.01) } else {
                    // Gone into the distance before it reaches the pop-up's edge, so it never pokes out of it.
                    LinearKeyframe(1, duration: gather + zip * 0.55)
                    LinearKeyframe(0, duration: zip * 0.45, timingCurve: .easeIn)
                    LinearKeyframe(0, duration: gone)
                    LinearKeyframe(1, duration: 0.18, timingCurve: .easeOut)
                }
            }
            KeyframeTrack(\.envelope) {
                if reduced { LinearKeyframe(0, duration: 0.01) } else {
                    LinearKeyframe(1, duration: 0.12, timingCurve: .easeOut)
                    LinearKeyframe(1, duration: gather + zip - 0.12)
                    // Delivered while it's out of sight: it comes back empty-handed.
                    LinearKeyframe(0, duration: 0.01)
                }
            }
            KeyframeTrack(\.swing) {
                if reduced { LinearKeyframe(0, duration: 0.01) } else {
                    SpringKeyframe(10, duration: gather, spring: .snappy)
                    LinearKeyframe(-24, duration: zip, timingCurve: .easeIn)
                    LinearKeyframe(0, duration: 0.01)
                }
            }
            KeyframeTrack(\.receipt) {
                if reduced {
                    // Still, as the rest of Ufolio: there, then gone (it faded in and out).
                    LinearKeyframe(1, duration: 0.01)
                    LinearKeyframe(1, duration: 1.5)
                    LinearKeyframe(0, duration: 0.01)
                } else {
                    LinearKeyframe(0, duration: 0.01)
                }
            }
        }
    }
}

extension BrokenSiteReport {
    /// VoiceOver hears that it worked, as the scene can't say so.
    @MainActor static func announceOpened() {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Report opened in your browser",
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
