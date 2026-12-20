import AppKit
import Combine
import UserNotifications

/// One timer for everything that comes due: Boomerangs on their way back, and reminders for trials and returns. Set for
/// the next one only (none at all with nothing waiting), and looked at again as the Mac wakes, its clock changes or a
/// window comes forward.
@MainActor
final class DueClock {
    static let shared = DueClock()
    private var timer: Timer?
    private var started = false
    private var watches: [AnyCancellable] = []
    private var lookAgain = false

    /// Once the windows from last time are back.
    func start() {
        guard !started else { return }
        started = true
        Reminders.shared.tidy()
        ReminderAlerts.shared.start()
        Boomerang.shared.$items.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.setTimer() }.store(in: &watches)
        Reminders.shared.$items.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.setTimer()
            ReminderAlerts.shared.plan()
        }.store(in: &watches)
        let look: (Notification) -> Void = { [weak self] _ in self?.checkSoon() }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).sink(receiveValue: look).store(in: &watches)
        NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: RunLoop.main).sink(receiveValue: look).store(in: &watches)
        NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification).sink(receiveValue: look).store(in: &watches)
        checkSoon()
    }

    /// A moment later, once: waking brings several of these together.
    private func checkSoon() {
        guard !lookAgain else { return }
        lookAgain = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.lookAgain = false
            self?.check()
        }
    }

    func check(now: Date = Date()) {
        guard started else { return }
        let due = Boomerang.shared.due(by: now)
        let back = due.isEmpty ? false : bringBack(due, select: false)
        // One notice at a time: the next is said once this one has been read.
        if !back, let reminder = Reminders.shared.due(by: now).first, let window = AppDelegate.shared?.frontNormalWindow {
            say(reminder, in: window)
            Reminders.shared.said(reminder.id, now: now)
        }
        setTimer(now: now)
    }

    private func setTimer(now: Date = Date()) {
        timer?.invalidate()
        timer = nil
        // Overdue with no window to come back to: waits for one (didBecomeMain), not for a timer.
        let waiting = AppDelegate.shared?.frontNormalWindow == nil
        let dates = [Boomerang.shared.items.first?.due, Reminders.shared.next].compactMap { $0 }.filter { !waiting || $0 > now }
        guard let next = dates.min() else { return }
        let timer = Timer(timeInterval: next <= now ? 12 : max(1, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Each to its own profile's window (one opens behind if it has none). False with no window open at all: they wait.
    @discardableResult
    func bringBack(_ items: [Boomerang.Item], select: Bool) -> Bool {
        guard let app = AppDelegate.shared, select || app.frontNormalWindow != nil else { return false }
        var first: (window: BrowserWindowController, tab: TabID)?
        for item in items {
            let profile = Profiles.profile(item.profile) == nil ? Profiles.personalID : item.profile
            let window = app.frontNormalWindow(in: profile) ?? app.openWindow([nil], inFront: select, profile: profile)
            let id = window.catchBoomerang(item, select: select)
            if first == nil { first = (window, id) }
        }
        guard let first else { return false }
        if select { first.window.window?.makeKeyAndOrderFront(nil); return true }
        let one = items.count == 1 ? items[0] : nil
        let notice = Notice.feature("boomerangBack", symbol: "arrow.uturn.left",
                                    title: one.map { "“\(MenuFiller.shortened($0.title, limit: 40))” is back" } ?? "\(items.count) tabs are back",
                                    detail: one.map { "You threw it \(BoomerangTimes.said($0.thrown))." } ?? "They’re at the end of your tabs.")
        var buttons = [NoticeButton(title: "Show", prominent: true) { [weak window = first.window] in
            window?.window?.makeKeyAndOrderFront(nil)
            window?.select(first.tab)
        }]
        if one != nil, let tomorrow = BoomerangTimes.choices(now: Date()).first(where: { $0.title.hasPrefix("Tomorrow") }) {
            buttons.append(NoticeButton(title: "Throw Again", help: "Back \(BoomerangTimes.said(tomorrow.date))") { [weak window = first.window] in
                window?.throwTab(first.tab, until: tomorrow.date)
            })
        }
        (app.frontNormalWindow ?? first.window).notices.show(notice, buttons: buttons)
        return true
    }

    func say(_ reminder: Reminders.Item, in window: BrowserWindowController) {
        let words = Reminders.words(reminder)
        var buttons: [NoticeButton] = []
        if let link = reminder.link {
            let title = reminder.kind == .returns ? "Open Order" : link.path.count > 1 ? "Open Cancel Page" : "Open Site"
            buttons.append(NoticeButton(title: title, prominent: true, help: link.absoluteString) { [weak window] in window?.openTab(link, select: true) })
        }
        buttons.append(NoticeButton(title: "Done", help: "Don’t remind me again") { Reminders.shared.finish(reminder.id) })
        window.notices.show(.feature("reminder:\(reminder.id)", symbol: reminder.kind == .trial ? "bell.fill" : "shippingbox.fill",
                                     title: words.title, detail: words.detail), buttons: buttons, stays: 30)
    }
}

/// The same reminders as macOS notifications, so a trial about to charge is mentioned even with Ufolio closed. Asked
/// for the first time you set one; turned down, Ufolio's own notices carry on alone.
@MainActor
final class ReminderAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReminderAlerts()
    private static let prefix = "ufolio.reminder."

    func start() { UNUserNotificationCenter.current().delegate = self }

    func plan() {
        let items = Reminders.shared.items.filter { !$0.done && $0.remind > Date() }
        let center = UNUserNotificationCenter.current()
        Task {
            await Self.clear(center)
            guard !items.isEmpty, (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            for item in items {
                // Said as it will be on the day it's shown, not today.
                let words = Reminders.words(item, now: item.remind)
                let content = UNMutableNotificationContent()
                content.title = words.title
                content.body = words.detail
                content.sound = .default
                let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: item.remind)
                try? await center.add(UNNotificationRequest(identifier: Self.prefix + item.id.uuidString, content: content,
                                                            trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
            }
        }
    }

    private static func clear(_ center: UNUserNotificationCenter) async {
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: old)
    }
    /// Reset Ufolio, or The Vault erased.
    func forgetAll() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    /// Ufolio in front: its own notice says it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await MainActor.run {
            guard id.hasPrefix(Self.prefix), let uuid = UUID(uuidString: String(id.dropFirst(Self.prefix.count))),
                  let item = Reminders.shared.items.first(where: { $0.id == uuid }), let app = AppDelegate.shared else { return }
            NSApp.activate()
            if app.frontNormalWindow == nil { app.newWindow(nil) }
            guard let window = app.frontNormalWindow else { return }
            window.window?.makeKeyAndOrderFront(nil)
            DueClock.shared.say(item, in: window)
        }
    }
}
