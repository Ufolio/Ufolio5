import AppKit
import WebKit

// Trial Alarm and Receipts in the window: a page that says a trial has started or an order has gone through is offered
// to The Vault, with what was found put in front of you to check first. Nothing is saved, or leaves this Mac, by itself.

extension BrowserWindowController {
    /// What's been offered since Ufolio opened: each once.
    private static var offered = Set<String>()

    /// The words on the page, the site's own name, and links that look like where a subscription is cancelled.
    private static let read = """
    (() => {
      const links = [...document.links].slice(0, 3000).map(a => {
        const words = ((a.innerText || a.getAttribute('aria-label') || '') + ' ' + a.pathname).toLowerCase();
        if (a.protocol !== 'https:' || /polic|terms|privacy/.test(words)) return null;
        const rank = /cancel/.test(words) ? 0 : /(manage|your|my).{0,14}(subscription|membership|plan|trial)/.test(words) ? 1
          : /subscriptions?\\b|billing/.test(words) ? 2 : 9;
        return rank < 9 ? [rank, a.href] : null;
      }).filter(Boolean).sort((a, b) => a[0] - b[0]).slice(0, 8).map(l => l[1]);
      const name = document.querySelector('meta[property="og:site_name"]');
      return { text: (document.body ? document.body.innerText : '').slice(0, 30000), site: name ? String(name.content || '').slice(0, 200) : '', links };
    })()
    """

    /// As a page finishes, or moves on without loading: its address and title say whether it's worth reading, and
    /// nearly every page stops there.
    func lookForPurchase(_ webView: WKWebView) {
        guard !isPrivate, Prefs.bool(Prefs.offerTrials) || Prefs.bool(Prefs.offerReceipts), webView === selectedWebView,
              let url = webView.url, PurchaseSpotter.worthReading(url, title: webView.title ?? "") else { return }
        // Once it's had time to fill itself in, and again for a slow one.
        for delay in [1.2, 4.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                guard let self, let webView, webView.url == url, webView === self.selectedWebView else { return }
                self.readForPurchase(webView, url, last: delay > 2)
            }
        }
    }

    private func readForPurchase(_ webView: WKWebView, _ url: URL, last: Bool) {
        let trials = Prefs.bool(Prefs.offerTrials), receipts = Prefs.bool(Prefs.offerReceipts)
        webView.evaluateJavaScript(Self.read, in: nil, in: .defaultClient) { [weak self, weak webView] result in
            guard let found = (try? result.get()) as? [String: Any], let text = found["text"] as? String else { return }
            let page = PurchaseSpotter.Page(url: url, title: webView?.title ?? "", siteName: found["site"] as? String ?? "", text: text,
                                            cancelLinks: (found["links"] as? [String] ?? []).compactMap(URL.init(string:)))
            Task.detached(priority: .utility) {
                guard let finding = PurchaseSpotter.look(at: page, trials: trials, receipts: receipts) else { return }
                // Half filled in: each is offered once, so it waits for the second look rather than miss the day or the total.
                if !last {
                    switch finding {
                    case .trial(let trial): if trial.ends == nil { return }
                    // (Nor its number: offered without it, then with it, the same order was kept twice.)
                    case .receipt(let receipt): if receipt.total == nil || receipt.order == nil { return }
                    }
                }
                await MainActor.run {
                    guard let self, let webView, webView.url == url, webView === self.selectedWebView else { return }
                    self.offer(finding, from: url)
                }
            }
        }
    }

    private func offer(_ finding: PurchaseSpotter.Finding, from url: URL, tries: Int = 0) {
        // Another notice is up (a reminder, a tab just back): this waits its turn, while you're still on the page.
        if notices.isPassing {
            guard tries < 12 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, self.selectedWebView?.url == url else { return }
                self.offer(finding, from: url, tries: tries + 1)
            }
            return
        }
        let site = Domains.site(url.host ?? "")
        switch finding {
        case .trial(let trial):
            guard Prefs.bool(Prefs.offerTrials), Self.offered.insert("trial " + site).inserted,
                  // One you've already set a reminder for.
                  !Reminders.shared.items.contains(where: { $0.kind == .trial && $0.link?.host.map(Domains.site) == site }) else { return }
            let ends = trial.ends.map { "It ends on \($0.formatted(.dateTime.weekday(.wide).day().month(.wide)))." } ?? "It’ll charge you when it ends."
            notices.show(.feature("trial", symbol: "bell.fill", title: "Remind you before this trial charges?",
                                  detail: "\(trial.name): \(ends) Ufolio can remind you in time to cancel."),
                         buttons: [NoticeButton(title: "Remind Me…", prominent: true) { [weak self] in self?.addTrial(trial, from: url) }], stays: 20)
        case .receipt(let receipt):
            guard Prefs.bool(Prefs.offerReceipts), Self.offered.insert("receipt \(site) \(receipt.order ?? url.path)").inserted,
                  // One you've kept, its page opened again another day.
                  !Reminders.shared.items.contains(where: { $0.kind == .returns && $0.link == Reminders.plainLink(url) }) else { return }
            let total = receipt.total.map { ", \($0)" } ?? ""
            notices.show(.feature("receipt", symbol: "bag.fill", title: "Keep this receipt?",
                                  detail: "\(receipt.shop)\(total). Kept in The Vault, with the last day to return it."),
                         buttons: [NoticeButton(title: "Keep…", prominent: true) { [weak self] in self?.addReceipt(receipt, from: url) }], stays: 20)
        }
    }

    // MARK: By hand

    /// Window › Add a Trial Reminder…: whatever the page in front says, or nothing but the site's name.
    @objc func addTrialReminder(_ sender: Any?) { readFront(for: .trial) { [weak self] finding, url in
        if case .trial(let trial)? = finding { self?.addTrial(trial, from: url) }
        else { self?.addTrial(.init(name: url?.host?.strippingWWW ?? ""), from: url) }
    } }
    @objc func addReceiptByHand(_ sender: Any?) { readFront(for: .receipt) { [weak self] finding, url in
        if case .receipt(let receipt)? = finding { self?.addReceipt(receipt, from: url) }
        else { self?.addReceipt(.init(shop: url?.host?.strippingWWW ?? ""), from: url) }
    } }

    /// Only what was asked for: an order's page that mentions a trial gave Keep a Receipt… an empty form.
    private func readFront(for wanted: VaultItem.Record, _ done: @escaping @MainActor (PurchaseSpotter.Finding?, URL?) -> Void) {
        guard let webView = selectedWebView, let url = shownURL(webView), ["http", "https"].contains(url.scheme ?? "") else { done(nil, nil); return }
        var answered = false
        // (Worked out only if it's still wanted: a page answering after the form was up was read for nothing.)
        let finish: @MainActor (() -> PurchaseSpotter.Finding?) -> Void = { if !answered { answered = true; done($0(), url) } }
        webView.evaluateJavaScript(Self.read, in: nil, in: .defaultClient) { result in
            let found = (try? result.get()) as? [String: Any]
            finish {
                PurchaseSpotter.look(at: .init(url: url, siteName: found?["site"] as? String ?? "", text: found?["text"] as? String ?? "",
                                               cancelLinks: (found?["links"] as? [String] ?? []).compactMap(URL.init(string:))),
                                     trials: wanted == .trial, receipts: wanted == .receipt)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { finish { nil } }   // a hung page
    }

    // MARK: Checking what was found

    private func addTrial(_ trial: PurchaseSpotter.Trial, from url: URL?) {
        guard let window else { return }
        let form = RecordForm()
        let name = form.text("Trial", trial.name, placeholder: "What it’s for")
        let ends = form.date("Ends", trial.ends ?? Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date())
        let price = form.text("Then costs", trial.price ?? "", placeholder: "Optional")
        let home = url.flatMap { u in u.host.map { "https://\($0)/" } } ?? ""
        let cancel = form.text("Cancel page", trial.cancel?.absoluteString ?? home, placeholder: "example.com/account")
        let alert = form.alert(title: "Remind Me Before It Charges", symbol: "bell.fill", button: "Remind Me")
        alert.informativeText = trial.ends == nil ? "Check the day it ends: Ufolio couldn’t find it on this page. You’ll be reminded two days before."
            : "Check these are right. You’ll be reminded " + ((trial.ends?.timeIntervalSinceNow ?? 0) > 2 * 86_400 ? "two days before it ends." : "before it ends.")
        alert.beginSheetModal(for: window) { [weak self] answer in
            MainActor.assumeIsolated {
                guard answer == .alertFirstButtonReturn else { return }
                var item = VaultItem(record: .trial, title: name.stringValue.trimmingCharacters(in: .whitespaces))
                if item.title.isEmpty { item.title = item.kindTitle }
                item.set(VaultItem.Key.trialEnds, date: ends.dateValue)
                item.set(VaultItem.Key.trialPrice, price.stringValue)
                item.set(VaultItem.Key.trialCancel, cancel.stringValue)
                // The reminder first, whatever happens with The Vault: it's the part that saves you money.
                let reminder = Reminders.shared.follow(item)
                self?.keep(item) { kept in
                    guard let self else { return }
                    let when = reminder.map { Self.whenReminded($0) }
                        ?? "That day has already gone, so there’s no reminder."
                    // Never "set" when it couldn't be written down: it went as Ufolio quit, and the trial charged.
                    let lost = reminder.map { !Reminders.shared.landed($0.id) } ?? false
                    self.notices.show(.feature("trialKept", symbol: "bell.fill", title: reminder == nil ? "No reminder set" : lost ? "Reminder not saved" : "Reminder set",
                                               detail: (lost ? "Ufolio couldn’t save it, so it may be lost when you quit. Check your disk isn’t full." : when)
                                                   + (kept ? "" : " Its details couldn’t be kept in The Vault.")))
                }
            }
        }
    }

    private func addReceipt(_ receipt: PurchaseSpotter.Receipt, from url: URL?) {
        guard let window else { return }
        let form = RecordForm()
        let shop = form.text("Shop", receipt.shop, placeholder: "Where you bought it")
        let total = form.text("Total", receipt.total ?? "", placeholder: "Optional")
        let order = form.text("Order number", receipt.order ?? "", placeholder: "Optional")
        let (returns, by) = form.optionalDate("Return by", receipt.returnBy)
        let alert = form.alert(title: "Keep This Receipt", symbol: "bag.fill", button: "Keep")
        alert.informativeText = receipt.returnDays.map { "The page mentions \($0) days to return it, counted here from today. Check these are right." }
            ?? (receipt.returnBy == nil ? "The page doesn’t say how long you have to return it. Tick Return by to add a day." : "Check these are right.")
        alert.beginSheetModal(for: window) { [weak self] answer in
            MainActor.assumeIsolated {
                guard answer == .alertFirstButtonReturn else { return }
                let name = shop.stringValue.trimmingCharacters(in: .whitespaces)
                var item = VaultItem(record: .receipt, title: name.isEmpty ? "Receipt" : name)
                item.set(VaultItem.Key.shop, name)
                item.set(VaultItem.Key.total, total.stringValue)
                item.set(VaultItem.Key.order, order.stringValue)
                item.set(VaultItem.Key.bought, date: Date())
                item.set(VaultItem.Key.returnBy, date: returns.state == .on ? by.dateValue : nil)
                item.set(VaultItem.Key.page, url?.absoluteString)
                self?.keep(item) { kept in
                    let reminder = kept ? Reminders.shared.follow(item) : nil   // whether or not this window is still open
                    guard let self else { return }
                    self.notices.show(.feature("receiptKept", symbol: "bag.fill", title: kept ? "Receipt kept" : "Receipt not kept",
                                               detail: !kept ? "It couldn’t be put in The Vault, so nothing was saved."
                                                   : "It’s in The Vault." + (reminder.map { " " + Self.whenReminded($0) } ?? "")),
                                      buttons: kept ? [NoticeButton(title: "Show") { VaultWindow.show() }] : [])
                }
            }
        }
    }

    private static func whenReminded(_ reminder: Reminders.Item) -> String {
        guard reminder.remind <= Date() else { return "Ufolio will remind you \(BoomerangTimes.said(reminder.remind))." }
        return reminder.kind == .trial ? "It ends so soon that Ufolio will remind you now." : "The last day is so soon that Ufolio will remind you now."
    }

    /// Into The Vault, unlocking it first if need be. Before it's set up it's kept as saved passwords are, and moves in
    /// with them.
    private func keep(_ item: VaultItem, then done: @escaping @MainActor (Bool) -> Void) {
        let save: @MainActor () -> Void = {
            AutofillWork.run({ VaultItems.save(item) }) { ok in
                if ok { TheVault.shared.changed() }
                done(ok)
            }
        }
        if TheVault.shared.state == .notSetUp { save(); return }
        TheVault.shared.whenOpenForFill(reason: "keep this in The Vault", saves: true, onCancel: { done(false) }, save)
    }
}

extension VaultItem {
    /// A new one added in The Vault by hand: a trial ending in a week, a receipt from today, each to change.
    static func starting(_ record: Record) -> VaultItem {
        var item = VaultItem(record: record)
        if record == .trial { item.set(Key.trialEnds, date: Calendar.current.date(byAdding: .day, value: 7, to: Date())) }
        else { item.set(Key.bought, date: Date()) }
        return item
    }
}

extension AppDelegate {
    /// A trial's or receipt's page, from The Vault: a new tab in the window in front (or a new window).
    func openFromVault(_ url: URL) {
        guard let front = frontNormalWindow else { openWindow([url]); return }
        front.openTab(url, select: true)
        front.window?.makeKeyAndOrderFront(nil)
    }
}

/// The boxes to check, one labelled row each.
@MainActor
private final class RecordForm {
    private var rows: [[NSView]] = []
    private var firstField: NSView?

    private func add(_ label: NSView, _ field: NSView) {
        rows.append([label, field])
        if firstField == nil { firstField = field }
    }
    func text(_ label: String, _ value: String, placeholder: String) -> NSTextField {
        let field = NSTextField(string: value)
        field.placeholderString = placeholder
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(label)
        field.widthAnchor.constraint(equalToConstant: 230).isActive = true
        add(NSTextField(labelWithString: label), field)
        return field
    }
    private func picker(_ value: Date, _ label: String) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .yearMonthDay
        picker.dateValue = value
        picker.setAccessibilityLabel(label)
        return picker
    }
    func date(_ label: String, _ value: Date) -> NSDatePicker {
        let picker = picker(value, label)
        add(NSTextField(labelWithString: label), picker)
        return picker
    }
    /// A day that may not be known: its tick box turns it on.
    func optionalDate(_ label: String, _ value: Date?) -> (NSButton, NSDatePicker) {
        let picker = picker(value ?? Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date(), label)
        let tick = NSButton(checkboxWithTitle: label, target: picker, action: nil)
        tick.state = value == nil ? .off : .on
        picker.isEnabled = value != nil
        tick.target = self
        tick.action = #selector(ticked)
        pairs.append((tick, picker))
        add(tick, picker)
        return (tick, picker)
    }
    private var pairs: [(NSButton, NSDatePicker)] = []
    @objc private func ticked(_ sender: NSButton) { for (tick, picker) in pairs where tick === sender { picker.isEnabled = tick.state == .on } }

    func alert(title: String, symbol: String, button: String) -> UfolioAlert {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = Design.Space.s
        grid.columnSpacing = Design.Space.s
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame.size = grid.fittingSize
        objc_setAssociatedObject(grid, &Self.kept, self, .OBJC_ASSOCIATION_RETAIN)   // the tick box's target, for as long as it's shown
        let alert = UfolioAlert()
        alert.symbol = symbol
        alert.messageText = title
        alert.accessoryView = grid
        alert.window.initialFirstResponder = firstField
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert
    }
    private static var kept: UInt8 = 0
}
