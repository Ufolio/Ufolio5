import Foundation

/// Settings › Performance: how Ufolio balances speed against battery and memory. Three modes,
/// each a set of choices the rest of Ufolio reads. Whenever the Mac's Low Power Mode is on,
/// Ufolio glides.
enum PerformanceMode: String, CaseIterable, Identifiable {
    /// The fastest: pages draw at up to 120 Hz, more tabs stay awake, more memory is used.
    case warp
    /// The everyday balance.
    case cruise
    /// The longest battery life and a cooler, quieter Mac.
    case glide

    var id: String { rawValue }

    static func effective(chosen: String, lowPower: Bool) -> PerformanceMode {
        lowPower ? .glide : PerformanceMode(rawValue: chosen) ?? .cruise
    }

    /// The mode in effect now (your choice, or Glide in Low Power Mode).
    static var current: PerformanceMode {
        effective(chosen: Prefs.string(Prefs.performanceMode), lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    var title: String {
        switch self {
        case .warp: "Warp"
        case .cruise: "Cruise"
        case .glide: "Glide"
        }
    }
    /// Settings › Performance shows each mode as a card: its symbol, a one-word promise and what to expect.
    var symbol: String {
        switch self {
        case .warp: "bolt.fill"
        case .cruise: "gauge.with.dots.needle.67percent"
        case .glide: "leaf.fill"
        }
    }
    var tagline: String {
        switch self {
        case .warp: "Fastest"
        case .cruise: "Balanced"
        case .glide: "Longest battery"
        }
    }
    var expectations: [String] {
        switch self {
        case .warp: ["Scrolling at up to 120 Hz", "20 tabs kept ready", "Uses more battery and memory"]
        case .cruise: ["Pages start loading early", "10 tabs kept ready", "Fast, and light on battery"]
        case .glide: ["Tabs rest after 15 minutes", "Background media pauses", "Head Start is off", "A cooler, quieter Mac"]
        }
    }

    // MARK: What each mode chooses

    /// Your most recent tabs kept awake before others sleep or open asleep.
    var keepAwake: Int {
        switch self { case .warp: 20; case .cruise: 10; case .glide: 4 }
    }
    /// Pages you were just on kept in the window, hidden, so going back to one is instant (putting a page back into a
    /// window makes WebKit wait on the main thread for its process to draw, up to a quarter of a second). Each one kept
    /// hears about every change of the window's state, so not every awake tab: the last few you visited.
    var keptInWindow: Int {
        switch self { case .warp: 10; case .cruise: 8; case .glide: 3 }
    }
    /// Light Sleep: how long a background tab is left alone before it gives back memory.
    var lightSleepAfter: TimeInterval {
        switch self { case .warp: 3600; case .cruise: 1800; case .glide: 600 }
    }
    /// The automatic memory limit is this Mac's memory divided by this.
    var memoryShare: UInt64 {
        switch self { case .warp: 3; case .cruise: 4; case .glide: 5 }
    }
    /// Head Start loads pages ahead (and warms your usual sites at launch).
    var headStart: Bool { self != .glide }
    /// Sound and video stop when you leave their tab.
    var pausesBackgroundMedia: Bool { self == .glide }
    /// Pages may draw at up to 120 Hz on ProMotion displays (WebKit's usual is 60): Apple silicon MacBook Pros scroll
    /// and animate at their screen's full rate in Cruise too (it was Warp alone). Glide, and Low Power Mode, keep 60.
    var fullFrameRate: Bool { self != .glide }
    /// Link addresses are looked up, and pages fetch what they say comes next, before you click.
    var prefetches: Bool { self != .glide }
    /// 3D graphics on the energy-saving graphics chip, and background pages' timers slowing the
    /// longer they're hidden.
    var savesEnergy: Bool { self == .glide }

    /// Minutes before a background tab sleeps: your choice, sooner in Glide (Never stays never).
    func sleepAfter(minutes: Double) -> Double {
        self == .glide && minutes > 0 ? min(minutes, 15) : minutes
    }
}
