import SwiftUI

/// What the shield button shows: the Force Field scene, this page's count, and the switch for this site.
struct ForceFieldPanel: View {
    let host: String?
    @ObservedObject var page: PageBlockCount
    let onToggle: (Bool) -> Void
    @State private var shieldsUp: Bool
    @Environment(\.colorScheme) private var scheme

    init(host: String?, page: PageBlockCount, onToggle: @escaping (Bool) -> Void) {
        self.host = host
        self.page = page
        self.onToggle = onToggle
        _shieldsUp = State(initialValue: !(host.map(ContentBlocker.shared.isShieldsDown) ?? false))
    }

    var body: some View {
        VStack(spacing: 12) {
            GuardIllustration(on: shieldsUp, blocked: page.count)
                .frame(height: 170)
                .background {
                    let haze = scheme == .dark ? GuardPalette.night : Color(red: 0.42, green: 0.38, blue: 0.70)
                    let depth = scheme == .dark ? (0.92, 0.6) : (0.62, 0.30)
                    ZStack {
                        EllipticalGradient(stops: [.init(color: haze.opacity(depth.0), location: 0),
                                                   .init(color: haze.opacity(depth.1), location: 0.45),
                                                   .init(color: haze.opacity(0), location: 1)],
                                           center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                        EllipticalGradient(colors: [GuardPalette.violet.opacity(shieldsUp ? 0.22 : 0.06), .clear],
                                           center: .init(x: 0.5, y: 0.38), startRadiusFraction: 0, endRadiusFraction: 0.42)
                    }
                    .padding(.horizontal, -20).padding(.vertical, -20)
                    .allowsHitTesting(false)
                }
                .accessibilityLabel(shieldsUp ? "Force Field on" : "Force Field off")

            VStack(spacing: 2) {
                Text(shieldsUp ? page.count.formatted() : "Off")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(shieldsUp ? (page.count == 1 ? "ad or tracker blocked on this page" : "ads and trackers blocked on this page")
                               : "Blocking is off for this site")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let host {
                Toggle(isOn: $shieldsUp) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Force Field")
                        Text(Domains.site(host)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .onChange(of: shieldsUp) { _, up in onToggle(up) }
                .padding(.horizontal, 4)
            }
        }
        .padding(16)
        .frame(width: 320)
        .animation(.smooth(duration: 0.26), value: shieldsUp)
    }
}

/// A tab's blocked count for the page it shows, gathered and shown at most four times a second.
@MainActor
final class PageBlockCount: ObservableObject {
    @Published private(set) var count = 0
    private var pending = 0
    private var flushScheduled = false

    func reset() { pending = 0; if count != 0 { count = 0 } }

    /// Returns the running total, counting the one just noted.
    @discardableResult
    func note() -> Int {
        pending += 1
        if !flushScheduled {
            flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                self.flushScheduled = false
                self.count += self.pending
                self.pending = 0
            }
        }
        return count + pending
    }
}
