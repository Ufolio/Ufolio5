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
    /// A notice of ours has until then to be read before the next is said.
    private var quietUntil = Date.distantPast
    /// The last reminder said may still be up: its window behind another, its time stands still.
    private var mayStillBeUp = false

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
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main).sink(receiveValue: look).store(in: &watches)
        NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification).sink(receiveValue: look).store(in: &watches)
        // In front again (from another app, or a box put away): reminders wait for that.
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification).sink { [weak self] _ in
            guard let self else { return }
            if self.mayStillBeUp { self.quietUntil = max(self.quietUntil, Date().addingTimeInterval(12)) }
            self.checkSoon()
        }.store(in: &watches)
        // Planned again: quitting before macOS had your answer about notifications, or before the plan was done, left a
        // reminder that was never sent. (Not with none: the file may just not have opened, and what's planned stands.)
        if !Reminders.shared.items.isEmpty { ReminderAlerts.shared.plan() }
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

    /// The window a reminder can be read in now: yours in front, not a private one, nor with a box over it.
    private var readableWindow: BrowserWindowController? {
        guard NSApp.isActive, let window = AppDelegate.shared?.frontNormalWindow, window.window?.isKeyWindow == true else { return nil }
        return window
    }
    /// Whether Ufolio's own notice will say it (a macOS notification does otherwise).
    var canSay: Bool { readableWindow != nil }

    func check(now: Date = Date()) {
        guard started else { return }
        // Every time, not only as Ufolio opens: left open, a trial that was over "ended today" again every morning.
        Reminders.shared.tidy(now: now)
        if quietUntil.timeIntervalSince(now) > 60 { quietUntil = now }   // the clock has been put back
        let due = Boomerang.shared.due(by: now)
        if !due.isEmpty, bringBack(due, select: false) { quietUntil = max(quietUntil, now.addingTimeInterval(12)) }
        // One at a time, and only where it can be read: said to a window behind, each took the place of the one before,
        // and all but the last were put off to the next day unseen (for good, if that was the day).
        if now >= quietUntil, let reminder = Reminders.shared.due(by: now).first, let window = readableWindow {
            if !window.notices.isPassing { mayStillBeUp = false }   // its time ran out: no longer holding reminders back
            if window.notices.isPassing {
                quietUntil = now.addingTimeInterval(5)   // "Keep this receipt?" was taken away, and not asked again until Ufolio reopened
            } else {
                say(reminder, in: window)
                Reminders.shared.said(reminder.id, now: now)
            }
        }
        setTimer(now: now)
    }

    private func setTimer(now: Date = Date()) {
        timer?.invalidate()
        timer = nil
        var dates: [Date] = []
        // Overdue with no window to come back to: waits for one (didBecomeMain), not for a timer.
        if let due = Boomerang.shared.items.first?.due {
            if due > now { dates.append(due) } else if AppDelegate.shared?.frontNormalWindow != nil { dates.append(now.addingTimeInterval(12)) }
        }
        // Likewise a reminder with no window in front to say it.
        let reminds = Reminders.shared.items.filter { !$0.done }.map(\.remind)
        if let next = reminds.filter({ $0 > now }).min() { dates.append(next) }
        if canSay, reminds.contains(where: { $0 <= now }) { dates.append(max(quietUntil, now.addingTimeInterval(1))) }
        guard let next = dates.min() else { return }
        let timer = Timer(timeInterval: max(1, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The notice was answered or closed: the next needn't wait for it.
    private func noticeGone() {
        mayStillBeUp = false
        quietUntil = Date().addingTimeInterval(1)
        setTimer()
    }

    /// Each to its own profile's window (one opens behind if it has none). False with no window open at all: they wait.
    @discardableResult
    func bringBack(_ items: [Boomerang.Item], select: Bool) -> Bool {
        guard let app = AppDelegate.shared, select || app.frontNormalWindow != nil else { return false }
        // Only those still away: one could come back by itself while its menu was open, and then came back twice.
        let items = items.filter { item in Boomerang.shared.items.contains { $0.id == item.id } }
        guard !items.isEmpty else { return false }
        var first: (window: BrowserWindowController, tab: TabID)?
        for item in items {
            // A profile that's gone, or Profiles switched off: Personal, as the last session's windows come back.
            let profile = Prefs.bool(Prefs.profilesEnabled) && Profiles.profile(item.profile) != nil ? item.profile : Profiles.personalID
            let window = app.frontNormalWindow(in: profile) ?? app.openWindow([nil], inFront: select, profile: profile)
            let id = window.catchBoomerang(item, select: select)
            if first == nil { first = (window, id) }
        }
        guard let first else { return false }
        if select { Self.bringForward(first.window); return true }
        let one = items.count == 1 ? items[0] : nil
        let notice = Notice.feature("boomerangBack", symbol: "arrow.uturn.left",
                                    // By its site when thrown with no title (an error page's), and tidied: it said "“” is back".
                                    title: one.map { "“\(MenuFiller.shortened(StartPageModel.named($0.title, or: TileIcons.host($0.url)), limit: 40))” is back" } ?? "\(items.count) tabs are back",
                                    detail: one.map { "You threw it \(BoomerangTimes.said($0.thrown))." } ?? "They’re at the end of your tabs.")
        var buttons = [NoticeButton(title: "Show", prominent: true) { [weak window = first.window] in
            guard let window, window.tab(first.tab) != nil else { NSSound.beep(); return }   // its tab closed meanwhile
            Self.bringForward(window)
            window.select(first.tab)
        }]
        if one != nil {
            // Tomorrow from when it's pressed: left up overnight, it was thrown until a time already past, and came straight back.
            buttons.append(NoticeButton(title: "Throw Again", help: "Back tomorrow morning") { [weak window = first.window] in
                guard let window, let tomorrow = BoomerangTimes.choices(now: Date()).first(where: { $0.title.hasPrefix("Tomorrow") }) else { return }
                window.throwTab(first.tab, until: tomorrow.date)
            })
        }
        (app.frontNormalWindow ?? first.window).notices.show(notice, buttons: buttons)
        return true
    }

    /// Out of the Dock too, where it stayed if it had been minimised.
    private static func bringForward(_ controller: BrowserWindowController) {
        guard let window = controller.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func say(_ reminder: Reminders.Item, in window: BrowserWindowController) {
        quietUntil = Date().addingTimeInterval(32)   // its 30 seconds
        mayStillBeUp = true
        let words = Reminders.words(reminder)
        var buttons: [NoticeButton] = []
        if let link = reminder.link {
            let title = reminder.kind == .returns ? "Open Order" : link.path.count > 1 ? "Open Cancel Page" : "Open Site"
            buttons.append(NoticeButton(title: title, prominent: true, help: link.absoluteString) { [weak window] in window?.openTab(link, select: true) })
        }
        buttons.append(NoticeButton(title: "Done", help: "Don’t remind me again") { [weak self] in
            Reminders.shared.finish(reminder.id)
            self?.noticeGone()
        })
        window.notices.show(.feature("reminder:\(reminder.id)", symbol: reminder.kind == .trial ? "bell.fill" : "shippingbox.fill",
                                     title: words.title, detail: words.detail), buttons: buttons, stays: 30,
                            onDismiss: { [weak self] in self?.noticeGone() },
                            // Taken over at once by another notice (Save4Later, a tab back): said again once that's gone,
                            // rather than put off to tomorrow unread (for good, on its last day).
                            onReplaced: { [weak self] in
                                Reminders.shared.sayAgain(reminder.id)
                                self?.mayStillBeUp = false
                                self?.quietUntil = Date().addingTimeInterval(5)
                                self?.setTimer()
                            })
    }
}

/// The same reminders as macOS notifications, so a trial about to charge is mentioned even with Ufolio closed. Asked
/// for the first time you set one; turned down, Ufolio's own notices carry on alone.
@MainActor
final class ReminderAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReminderAlerts()
    private static let prefix = "ufolio.reminder."

    func start() { UNUserNotificationCenter.current().delegate = self }

    /// The plan now wanted, and the one at work: one after another. Two at once, one held up by macOS asking you, put
    /// back a reminder you'd seen to or deleted meanwhile.
    private var wanted = 0
    private var work: Task<Void, Never>?

    func plan() {
        wanted += 1
        let mine = wanted, before = work
        work = Task {
            await before?.value
            guard mine == wanted else { return }
            let center = UNUserNotificationCenter.current()
            await Self.clear(center, keeping: Set(Reminders.shared.items.filter { !$0.done }.map { Self.prefix + $0.id.uuidString }))
            let items = Reminders.shared.items.filter { Reminders.sends($0) }
            guard !items.isEmpty, (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            for item in items {
                guard mine == wanted else { return }
                // With its date, never "tomorrow": one sent while the Mac slept is seen the next day.
                let words = Reminders.words(item, now: item.remind, dated: true)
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

    /// What's still to be sent is planned afresh; one already sent stays only while it's still to be seen to (`keeping`):
    /// cancelled or deleted, it went on saying "Cancel before then" in Notification Centre.
    private static func clear(_ center: UNUserNotificationCenter, keeping: Set<String>) async {
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: old)
        let sent = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) && !keeping.contains($0) }
        if !sent.isEmpty { center.removeDeliveredNotifications(withIdentifiers: sent) }
    }
    /// Reset Ufolio, or The Vault erased.
    func forgetAll() {
        wanted += 1   // one still being planned stops
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    /// Ufolio in front: its own notice says it. Not with a private window, Settings or a box in front, where no notice
    /// shows: the reminder was then said nowhere.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { DueClock.shared.canSay } ? [] : [.banner, .list, .sound]
    }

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
            if item.remind <= Date() { Reminders.shared.said(item.id) }   // said now: not again in a moment
        }
    }
}
