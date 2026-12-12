import AppKit
import Combine

// MARK: What a notice says

/// Something Ufolio tells you: an update ready to install, a page Head Start opened instantly,
/// an ad-blocking milestone. Every notice is delivered by `WindowNotices` and looks the same.
struct Notice: Identifiable, Equatable {
    enum Kind: Equatable {
        case update(version: String)
        /// The page Head Start loaded ahead, now open.
        case headStart(URL)
        /// Force Field passed 1,000 (10,000…) ads and trackers blocked.
        case milestone(Int)
    }
    let id: String
    let kind: Kind
    let title: String
    let detail: String

    static func update(version: String) -> Notice {
        Notice(id: "update:\(version)", kind: .update(version: version),
               title: "Ufolio \(version) is ready to install",
               detail: "Downloaded and checked. Restart to finish: your tabs come back just as they were.")
    }
}

/// A button on a notice. Pressing it also puts the notice away.
struct NoticeButton {
    let title: String
    var prominent = false
    let action: () -> Void
}

/// News for every window rather than one: today, a software update. The updater sets `update`
/// as it downloads and once it's ready, and `install` to restart into it.
@MainActor
final class NoticeBoard: ObservableObject {
    static let shared = NoticeBoard()

    struct Update: Equatable {
        var version: String
        var progress: Double   // 1 = downloaded, checked and ready
    }

    @Published var update: Update?
    /// Restarts into the new version (set by the updater).
    var install: () -> Void = { NSSound.beep() }
    /// Dismissed until the next launch (it comes back then, as macOS's own update notices do).
    @Published private(set) var updateDismissed = false

    func dismissUpdate() { updateDismissed = true }

    /// The update to tell you about: downloaded, checked, and not dismissed.
    var readyUpdate: Update? {
        guard let update, update.progress >= 1, !updateDismissed else { return nil }
        return update
    }

    /// Testing only (UFOLIO_NOTICE_TEST=update): a pretend update downloads, then is ready.
    func showSampleIfAsked() {
        guard ProcessInfo.processInfo.environment["UFOLIO_NOTICE_TEST"] == "update", update == nil else { return }
        update = Update(version: "5.1", progress: 0)
        var step = 0
        Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { timer in
            MainActor.assumeIsolated {
                step += 1
                self.update?.progress = min(1, Double(step) / 50)
                if step >= 50 { timer.invalidate() }
            }
        }
    }
}
