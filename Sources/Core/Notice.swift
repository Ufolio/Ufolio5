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
        /// An extension's page in the Chrome Web Store: add it to Ufolio from here.
        case extensionStore(String)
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
    /// What it does, shown under the pointer ("No more Head Start notices for bbc.co.uk").
    var help: String? = nil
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
    var readyUpdate: Update? { Self.ready(update, dismissed: updateDismissed) }

    /// The same, from values a `$update`/`$updateDismissed` subscriber is handed: @Published
    /// announces a change before storing it, so reading `readyUpdate` there gives the old answer.
    nonisolated static func ready(_ update: Update?, dismissed: Bool) -> Update? {
        guard let update, update.progress >= 1, !dismissed else { return nil }
        return update
    }

    /// Testing only (UFOLIO_NOTICE_TEST=update): a pretend update is ready a second later, and
    /// stays until dismissed (the updater's own reports don't clear it).
    private(set) var showingSample = false

    func showSampleIfAsked() {
        guard TestHooks.value("UFOLIO_NOTICE_TEST") == "update", !showingSample else { return }
        showingSample = true
        update = Update(version: "5.1", progress: 0.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.update = Update(version: "5.1", progress: 1) }
    }
}
