import SwiftUI

/// Whether the pop-up a view is in has finished opening (Project Butter).
///
/// A pop-up's opening animation runs on the main thread, frame by frame. Anything in the pop-up
/// that animates on its own (the Force Field mothership redrawn 60 times a second, a breathing
/// dot) competed with it for those frames, and the pop-up stuttered as it grew. Such views wait,
/// drawn as their first frame, until the pop-up says it's open, then carry on from that frame.
/// They hold again once it closes, so nothing draws in a pop-up no one can see.
@MainActor
final class PopoverSettle: ObservableObject {
    @Published private(set) var settled: Bool
    /// When it last finished opening: animations start from here, so the first moving frame
    /// follows on from the still one with no jump.
    private(set) var settledAt: Date

    init(settled: Bool) {
        self.settled = settled
        settledAt = settled ? .distantPast : Date()
    }

    func set(_ value: Bool) {
        guard settled != value else { return }
        if value { settledAt = Date() }   // before `settled` publishes, so the same update sees both
        settled = value
    }

    /// Outside a pop-up (a window, Settings): always open.
    static let always = PopoverSettle(settled: true)
}

private struct PopoverSettleKey: EnvironmentKey {
    static let defaultValue: PopoverSettle? = nil
}

extension EnvironmentValues {
    /// Set by ToolbarPopover for its content (see NSPopover.setSwiftUI).
    var popoverSettle: PopoverSettle? {
        get { self[PopoverSettleKey.self] }
        set { self[PopoverSettleKey.self] = newValue }
    }
}

/// `content` with whether its pop-up has finished opening, and since when (always open, since
/// long ago, outside a pop-up).
struct WhenSettled<Content: View>: View {
    @Environment(\.popoverSettle) private var settle
    @ViewBuilder let content: (_ settled: Bool, _ since: Date) -> Content

    var body: some View { Reader(settle: settle ?? .always, content: content) }

    private struct Reader: View {
        @ObservedObject var settle: PopoverSettle
        let content: (Bool, Date) -> Content
        var body: some View { content(settle.settled, settle.settledAt) }
    }
}
