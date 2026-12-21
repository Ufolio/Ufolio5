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
        /// A background tab keeping its page process busy (see HeavyPageGuard), by site.
        case busyPage(String)
        /// Closed sites' cookies and website data cleared (see ForgetOnClose), counted.
        case siteForgotten(count: Int)
        /// One of Ufolio's own features telling you how it went (Reader, Translate, Save4Later): its symbol.
        case feature(symbol: String)
    }
    let id: String
    let kind: Kind
    let title: String
    let detail: String

    /// How long a passing notice stays on screen while you can see it: 10 seconds for every notice (the owner's
    /// choice), however long its words or many its buttons.
    func readingTime(buttons: Int) -> TimeInterval { 10 }

    /// A feature's short word: what happened, or why it couldn't.
    static func feature(_ id: String, symbol: String, title: String, detail: String) -> Notice {
        Notice(id: "feature:\(id)", kind: .feature(symbol: symbol), title: title, detail: detail)
    }

    /// `installsOn`: when it installs by itself, if it will.
    static func update(version: String, installsOn: Date?) -> Notice {
        let detail = installsOn.map { date in
            let day = date.formatted(.dateTime.weekday(.wide).day().month(.wide))
            return Live.text("notice.update.detailDated", "It installs by itself on \(day), or now if you like. Your tabs come back just as they were.", ["day": day])
        } ?? Live.text("notice.update.detail", "Downloaded and checked. Install it when you like: your tabs come back just as they were.")
        return Notice(id: "update:\(version)", kind: .update(version: version),
                      title: Live.text("notice.update.title", "Ufolio \(version) is ready to install", ["version": version]),
                      detail: detail)
    }

    /// An update installing now: Ufolio restarts in `seconds`.
    static func installing(version: String, seconds: Int) -> Notice {
        Notice(id: "update:installing:\(version)", kind: .update(version: version),
               title: Live.text("notice.update.installingTitle", "Ufolio is updating to \(version)", ["version": version]),
               detail: Live.text("notice.update.installingDetail", "Restarting in \(counted(seconds, "second")). Your tabs come back just as they were.", ["seconds": "\(seconds)"]))
    }

    /// The page Head Start loaded ahead, now open: `often` when you visit the site a lot.
    static func headStart(_ url: URL, name: String, often: Bool) -> Notice {
        Notice(id: "headStart:\(url.absoluteString)", kind: .headStart(url),
               title: Live.text("notice.headStart.title", "Head Start"),
               detail: often
                   ? Live.text("notice.headStart.often", "\(name) is ready to go. Ufolio preloaded it because you visit it often. Mute or turn off any time.", ["site": name])
                   : Live.text("notice.headStart.ahead", "\(name) is ready to go. Ufolio preloaded it before you clicked. Mute or turn off any time.", ["site": name]))
    }

    /// Force Field passed a milestone (1,000, 10,000…).
    static func milestone(_ milestone: Int) -> Notice {
        let message = AbductionMilestones.message(milestone)
        return Notice(id: "milestone:\(milestone)", kind: .milestone(milestone), title: message.title, detail: message.detail)
    }

    /// An extension's page in the Chrome Web Store: add it to Ufolio from here (`name` empty
    /// until the store's page names it).
    static func extensionOffer(_ id: String, name: String) -> Notice {
        Notice(id: "extension:\(id)", kind: .extensionStore(id),
               title: name.isEmpty ? Live.text("notice.extension.offerUnnamed", "Add this extension to Ufolio?")
                                   : Live.text("notice.extension.offer", "Add “\(name)” to Ufolio?", ["name": name]),
               detail: Live.text("notice.extension.detail", "Chrome extensions work in Ufolio. Manage them any time in Settings › Extensions."))
    }

    /// Downloading and checking it, after Add to Ufolio (nothing showed until it was done, or asked).
    static func extensionAdding(_ id: String) -> Notice {
        Notice(id: "extension-adding:\(id)", kind: .extensionStore(id),
               title: Live.text("notice.extension.adding.title", "Adding to Ufolio…"),
               detail: Live.text("notice.extension.adding.detail", "Downloading it from the Chrome Web Store. You’ll see what it can do before it’s added."))
    }

    /// Another extension is still being added: this one waits its turn.
    static func extensionBusy(_ id: String) -> Notice {
        Notice(id: "extension-busy:\(id)", kind: .extensionStore(id),
               title: Live.text("notice.extension.busy.title", "Another extension is being added"),
               detail: Live.text("notice.extension.busy.detail", "Try again in a moment, once it’s done."))
    }

    /// How adding it went. `status` is the store's own report, when it has one; not added because
    /// you said no to its permissions isn't a failure.
    static func extensionDone(_ id: String, added: Bool, failed: Bool, status: String?) -> Notice {
        Notice(id: "extension-done:\(id)", kind: .extensionStore(id),
               title: added ? Live.text("notice.extension.added", "Added to Ufolio")
                   : failed ? Live.text("notice.extension.failed", "Couldn’t add it")
                   : Live.text("notice.extension.notAdded", "Not added"),
               detail: status ?? (added ? Live.text("notice.extension.addedDetail", "It’s ready in the toolbar.")
                                        : Live.text("notice.extension.retryDetail", "Try again from Settings › Extensions.")))
    }
}

/// The words on notices' buttons and their help tags, here so PushQuick can change them too.
enum NoticeWords {
    static var mute: String { Live.text("notice.button.mute", "Mute") }
    static var turnOff: String { Live.text("notice.button.turnOff", "Turn Off") }
    static var installNow: String { Live.text("notice.button.installNow", "Install Now") }
    static var muteForAWeek: String { Live.text("notice.button.muteUpdate", "Mute for 7 Days") }
    static var addToUfolio: String { Live.text("notice.button.addExtension", "Add to Ufolio") }
    static func headStartMuteHelp(_ site: String) -> String {
        Live.text("notice.headStart.muteHelp", "No more Head Start notices for \(site)", ["site": site])
    }
    static var headStartTurnOffHelp: String {
        Live.text("notice.headStart.turnOffHelp", "Turn Head Start notices back on in Settings › Performance")
    }
    static var milestoneMuteHelp: String { Live.text("notice.milestone.muteHelp", "No milestone notices for a day") }
    static var milestoneTurnOffHelp: String {
        Live.text("notice.milestone.turnOffHelp", "Turn milestone notices back on in Settings › Force Field")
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

    @Published var update: Update? { didSet { if update?.version != oldValue?.version { refreshDismissed() } } }
    /// Restarts into the new version (set by the updater).
    var install: () -> Void = { NSSound.beep() }
    /// When the ready update installs by itself (nil: when you choose).
    @Published var installsOn: Date?
    /// An update installing now: the seconds until Ufolio restarts.
    @Published var installingIn: Int?
    /// Muted for 7 days (Mute for 7 Days), or closed until the next launch (its ×).
    @Published private(set) var updateDismissed = false
    static let mutedKey = "updates.mutedUntil"

    /// The version closed with ×: a newer one is still told about.
    private var dismissedVersion: String?
    private var muteEnds: Timer?

    init() { refreshDismissed() }

    func dismissUpdate() { dismissedVersion = update?.version; updateDismissed = true }

    func muteUpdate() {
        UserDefaults.standard.set(Date().addingTimeInterval(7 * 86_400), forKey: Self.mutedKey)
        refreshDismissed()
    }

    /// Muted until the date passes (it used to last until Ufolio quit, however long it stayed open), or this version closed.
    private func refreshDismissed() {
        let until = UserDefaults.standard.object(forKey: Self.mutedKey) as? Date ?? .distantPast
        // Never more than the 7 days asked for: muted while the clock was set ahead, it lasted until that date came.
        let muted = until > Date() && until.timeIntervalSinceNow <= 7 * 86_400 + 60
        let closed = dismissedVersion != nil && dismissedVersion == update?.version
        if updateDismissed != (muted || closed) { updateDismissed = muted || closed }
        muteEnds?.invalidate(); muteEnds = nil
        if muted {
            muteEnds = Timer.scheduledTimer(withTimeInterval: until.timeIntervalSinceNow + 1, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDismissed() }
            }
            muteEnds?.tolerance = 60
        }
    }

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
