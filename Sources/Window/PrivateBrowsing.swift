import AppKit
import SwiftUI

/// Private Browsing's colours: a deep night purple laid over the dark frosted window, so a
/// private window is obvious at a glance.
enum PrivateChrome {
    static let tint = NSColor(srgbRed: 0.36, green: 0.22, blue: 0.80, alpha: 0.26)
    static let lavender = Color(red: 0.78, green: 0.70, blue: 1.0)

    /// The toolbar's mark in a private window: the Ufolio saucer, greyed out.
    @MainActor static let cloakedMark: NSImage? = {
        let renderer = ImageRenderer(content: SaucerArt(beam: 0).saturation(0).opacity(0.75).frame(width: 18, height: 18))
        // Drawn once, so for a Retina screen whichever screen the first window was on: made on a non-Retina one,
        // it stayed blurry on Retina screens from then on.
        renderer.scale = max(NSScreen.screens.map(\.backingScaleFactor).max() ?? 2, 2)
        let image = renderer.nsImage
        image?.accessibilityDescription = "Cloaked"
        return image
    }()
}

/// What an empty tab shows in a private window: what Private Browsing does and doesn't do.
struct PrivateStartPage: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                CloakedSaucer().frame(width: 150, height: 120)
                Text("Private Browsing")
                    .font(.system(size: 34, weight: .semibold)).tracking(-0.8)
                    .foregroundStyle(.white)
                Text("Ufolio won’t remember the pages you visit, what you search for or what you type in this window. Cookies and website data are kept in memory only and vanish when you close it.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                VStack(alignment: .leading, spacing: 10) {
                    PrivateFact(symbol: "clock.arrow.circlepath", text: "No history, recently closed tabs or Sync")
                    PrivateFact(symbol: "magnifyingglass", text: "Suggestions come from this Mac only: nothing you type is sent to your search engine")
                    PrivateFact(symbol: "shield.lefthalf.filled", text: "Force Field keeps blocking ads and trackers")
                    PrivateFact(symbol: "puzzlepiece.extension.fill", text: "Extensions are switched off here")
                    PrivateFact(symbol: "info.circle.fill", text: "Downloads and bookmarks you make are kept. Your internet provider and the sites you visit can still see your visits.")
                }
                .padding(18)
                .frame(maxWidth: 460, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
            }
            .padding(40)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background {
            // Night purple glowing up from below, over the dark page.
            LinearGradient(colors: [Color(nsColor: PrivateChrome.tint).opacity(0.55), Color(nsColor: PrivateChrome.tint)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct PrivateFact: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(PrivateChrome.lavender).frame(width: 18)
            Text(text).font(.callout).foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The private start page's emblem: the saucer in its cloaking field. A still picture.
struct CloakedSaucer: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [PrivateChrome.lavender.opacity(0.28), .clear], center: .center, startRadius: 0, endRadius: 70))
                .frame(width: 140, height: 140)
            ForEach(0..<2) { i in
                Ellipse()
                    .strokeBorder(PrivateChrome.lavender.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                    .frame(width: 130 + CGFloat(i) * 26, height: 54 + CGFloat(i) * 12)
                    .offset(y: 14)
            }
            SaucerArt(beam: 0)
                .frame(width: 104, height: 104)
                .opacity(0.95)
        }
        .accessibilityHidden(true)
    }
}
