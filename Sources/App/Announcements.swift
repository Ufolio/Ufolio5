import AppKit

/// PushQuick's announcements (live/live.json › announcements): each shown once on this Mac, in the front browser
/// window, as a notice that stays until it's put away, with the one button the pack gives it. They arrive a few
/// seconds after launch and whenever a new pack comes in. See LivePack.announcements(…) for who sees which.
@MainActor
enum Announcements {
    private static let seenKey = "pushQuick.announcementsSeen"
    private static var watch: NSObjectProtocol?

    static func start() {
        guard watch == nil else { return }
        watch = NotificationCenter.default.addObserver(forName: LivePack.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { showNext() }
        }
        // Once the windows are back (a notice needs one), and the saved pack is read.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { showNext() }
    }

    /// The first announcement this Mac hasn't seen, in the front browser window. One at a time: the next waits for
    /// the next launch or pack, so they never pile up.
    static func showNext() {
        guard Live.isOn("announcements") else { return }   // PushQuick can hush them all
        guard let window = NSApp.orderedWindows.lazy.compactMap({ $0.windowController as? BrowserWindowController }).first
        else { return }
        // One standing notice at a time: shown over another, it replaced it at once (an announcement marked seen and
        // never seen, or an update’s countdown gone). It waits for the next look: the next rules pack, or the next launch.
        guard !window.notices.hasStanding else { return }
        var seen = UserDefaults.standard.stringArray(forKey: seenKey) ?? []
        let due = LivePack.shared.announcements(version: Updater.shared.currentVersion, beta: Updater.channel == .beta)
        guard let item = due.first(where: { !seen.contains($0.id ?? "") }), let id = item.id,
              let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines),
              let detail = item.detail?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        seen.append(id)
        UserDefaults.standard.set(Array(seen.suffix(200)), forKey: seenKey)

        // A symbol this Mac doesn't have (newer than its macOS, or a typo) draws nothing: the megaphone instead.
        var symbol = LivePack.symbol(item.symbol)
        if NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil { symbol = "megaphone.fill" }
        var buttons: [NoticeButton] = []
        if let button = item.button, let label = button.title, let action = button.action.flatMap(LivePack.Action.init) {
            buttons.append(NoticeButton(title: label, prominent: true) { [weak window] in perform(action, in: window) })
        }
        window.notices.show(.feature("announcement:\(id)", symbol: symbol, title: title, detail: detail),
                            buttons: buttons, standing: true)
    }

    private static func perform(_ action: LivePack.Action, in window: BrowserWindowController?) {
        switch action {
        case .open(let url):
            _ = window?.openTab(url, select: true)
        case .settings(let name):
            SettingsWindow.show(SettingsPane(rawValue: name))
        case .checkForUpdates:
            SettingsWindow.show(.updates)
            Task { await Updater.shared.check(userInitiated: true) }
        case .followBeta:
            // Your click on "Switch to Beta" is the choice, as choosing Beta in Settings is.
            Updater.channel = .beta
            SettingsWindow.show(.updates)
            // As Settings › Updates switches channel: a look already under way (for Stable) is followed by one for
            // Beta. A plain check returned at once while another ran, and Beta wasn't looked at for up to 6 hours.
            Updater.shared.channelChanged()
            Task { await UpdateGate.shared.check() }
        }
    }
}
