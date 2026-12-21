import CryptoKit
import AppKit
import Contacts
import LocalAuthentication
import SwiftUI
import WebKit

// MARK: - Unlocking

extension UserAuth {
    /// The last time you unlocked (Touch ID or the Mac's password): reveal and copy go by this alone.
    private static var lastSuccess: Date?
    /// The last time a password was filled in: keeps "After 15 minutes away" unlocked while you
    /// sign in to things, but never lets a fill stand in for unlocking to reveal or copy one.
    private static var lastFill: Date?
    private static var unlockedThisSession = false
    private static var observing = false

    /// Asks for Touch ID or the Mac's password, unless Settings › Passwords says filling needn't
    /// (or you answered in the last minute). `completion` runs on the main thread.
    static func confirm(_ reason: String, for purpose: Purpose = .reveal, completion: @escaping (Bool) -> Void) {
        startObserving()
        if purpose == .fill {
            switch FillLock.current {
            case .never: completion(true); return
            case .session: if unlockedThisSession { completion(true); return }
            case .quarterHour:
                // Fifteen minutes since you last used it, not since you last unlocked: it used to
                // ask again every 15 minutes even while you were signing in to things.
                if let last = [lastFill, lastSuccess].compactMap({ $0 }).max(), within(15 * 60, of: last) {
                    lastFill = Date(); completion(true); return
                }
            case .always: if let last = [lastFill, lastSuccess].compactMap({ $0 }).max(), within(60, of: last) { completion(true); return }
            }
        } else if purpose == .reveal, let last = lastSuccess, within(60, of: last) {
            completion(true)
            return
        }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            NSLog("Ufolio: this Mac can't ask for Touch ID or its password (\(error?.localizedDescription ?? "no reason given"))")
            completion(false)
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            // Cancelling is an answer, not an error: nothing to log.
            DispatchQueue.main.async {
                if ok {
                    unlockedThisSession = true
                    // Touch ID to fill a password on a site doesn't also open every password in Settings for a
                    // minute: only asking to see or copy one does.
                    if purpose == .fill { lastFill = Date() } else if purpose == .reveal { lastSuccess = Date() }
                }
                completion(ok)
            }
        }
    }

    static func lock() { lastSuccess = nil; lastFill = nil }

    /// Less than `seconds` ago, and not after now: with the clock set back, "since" came out negative, and a password
    /// could be shown, copied or filled without asking for as long as the clock had gone back (a day, a year).
    private static func within(_ seconds: TimeInterval, of time: Date) -> Bool {
        let since = Date().timeIntervalSince(time)
        return since >= 0 && since < seconds
    }

    /// "Once each time Ufolio opens" also locks again when your Mac sleeps or its screen locks.
    private static func startObserving() {
        guard !observing else { return }
        observing = true
        let reset: (Notification) -> Void = { _ in unlockedThisSession = false; lastSuccess = nil; lastFill = nil }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: reset)
        ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: reset)
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"),
                                                            object: nil, queue: .main, using: reset)
    }
}

// MARK: - Your contact card

enum MyCard {
    /// Whether Ufolio may read your contact card. Asking macOS takes a round trip to its privacy
    /// service (about 0.2 s), so the answer is kept: worked out in the background at launch and
    /// whenever you come back to Ufolio (you may have changed it in System Settings).
    static var status: CNAuthorizationStatus {
        lock.lock(); let known = cached; lock.unlock()
        if let known { return known }
        let fresh = CNContactStore.authorizationStatus(for: .contacts)
        lock.lock(); cached = fresh; lock.unlock()
        return fresh
    }
    private static let lock = NSLock()
    private static var cached: CNAuthorizationStatus?

    /// Looks the answer up again, off the main thread.
    static func refreshStatus() {
        _ = activeWatch
        DispatchQueue.global(qos: .utility).async {
            let fresh = CNContactStore.authorizationStatus(for: .contacts)
            lock.lock(); cached = fresh; lock.unlock()
        }
    }
    private static let activeWatch: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in refreshStatus() }

    static func requestAccess(_ completion: @escaping (Bool) -> Void) {
        CNContactStore().requestAccess(for: .contacts) { ok, error in
            if let error { NSLog("Ufolio: no access to your contact card (\(error.localizedDescription))") }
            let fresh = CNContactStore.authorizationStatus(for: .contacts)
            lock.lock(); cached = fresh; lock.unlock()
            DispatchQueue.main.async { completion(ok) }
        }
    }

    private static let keys: [CNKeyDescriptor] = [
        CNContactGivenNameKey, CNContactFamilyNameKey, CNContactMiddleNameKey, CNContactOrganizationNameKey,
        CNContactEmailAddressesKey, CNContactPhoneNumbersKey, CNContactPostalAddressesKey,
    ].map { $0 as CNKeyDescriptor }

    /// Your "Me" card from Contacts, as form-field values keyed by HTML autocomplete names.
    /// Reads Contacts: call it off the main thread.
    static func fields() -> [String: String]? {
        guard status == .authorized else { return nil }
        let me: CNContact
        do { me = try CNContactStore().unifiedMeContactWithKeys(toFetch: keys) } catch {
            NSLog("Ufolio: your contact card couldn't be read (\(error.localizedDescription))")
            return nil
        }
        var f: [String: String] = [:]
        f["given-name"] = me.givenName
        f["family-name"] = me.familyName
        f["additional-name"] = me.middleName
        f["name"] = [me.givenName, me.familyName].filter { !$0.isEmpty }.joined(separator: " ")
        f["organization"] = me.organizationName
        f["email"] = me.emailAddresses.first?.value as String?
        f["tel"] = me.phoneNumbers.first?.value.stringValue
        f["tel-national"] = f["tel"]
        if let address = me.postalAddresses.first?.value {
            let lines = address.street.components(separatedBy: .newlines)
            f["street-address"] = address.street.replacingOccurrences(of: "\n", with: ", ")
            f["address-line1"] = lines.first
            f["address-line2"] = lines.dropFirst().joined(separator: ", ")
            f["address-level2"] = address.city
            f["address-level1"] = address.state
            f["postal-code"] = address.postalCode
            f["country-name"] = address.country
            f["country"] = address.isoCountryCode.uppercased()
        }
        return f.filter { !$0.value.isEmpty }
    }

    static var displayName: String? {
        guard let f = fields() else { return nil }
        return f["name"] ?? f["email"]
    }
}

/// Work that reads the vault, the keychain or Contacts: done off the main thread, with the
/// answer handed back on it (any of them can be slow, and the keychain can ask a question).
enum AutofillWork {
    static func run<T>(_ work: @escaping () -> T, then done: @escaping @MainActor (T) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let value = work()
            DispatchQueue.main.async { MainActor.assumeIsolated { done(value) } }
        }
    }
}

// MARK: - The page side

/// Routes AutoFill messages from pages to the right window, and fills in what you pick.
/// The page script (Blocker/AutofillScript.swift) runs in WebKit's isolated "client" world:
/// pages can't see it, call it, or fake its messages.
@MainActor
final class AutofillCenter: NSObject, WKScriptMessageHandler, NSPopoverDelegate {
    static let shared = AutofillCenter()

    /// What AutoFill needs to know about a page's web view.
    private final class Page {
        weak var window: BrowserWindowController?
        let isPrivate: Bool
        init(window: BrowserWindowController, isPrivate: Bool) { self.window = window; self.isPrivate = isPrivate }
    }

    private let pages = NSMapTable<WKWebView, Page>.weakToStrongObjects()
    private let registered = NSHashTable<WKUserContentController>.weakObjects()
    private var popover: NSPopover?
    /// The pop-up's rows hold a two-factor code's secret: kept in the closed pop-up, it stayed in memory after The Vault
    /// locked, until the next box was offered something.
    private var menuHoldsSecret = false
    /// When: the Mac's running time (by the clock, set back, the same sign-in was never offered again until it caught up).
    private var lastSaveOffer: (key: String, at: TimeInterval)?
    /// The window with a "Save this card/these details?" box up: a password's offer from the same form waits its turn.
    private weak var keepAskedOver: NSWindow?
    /// Strong passwords Ufolio filled in this session (kept in memory only).
    /// (Oldest first: trimming a set dropped one at random, sometimes the one just made, which
    /// then couldn't be saved from a Stealth window.)
    private var generatedPasswords: [String] = []
    /// By the Mac's running time: by the clock, set back after a pick, no box was offered anything until it caught up.
    private var quietUntil: TimeInterval = 0
    /// Counts the boxes offered for (see offer).
    private var offerSerial = 0
    /// The box you were in when you chose to unlock The Vault, to offer its suggestions once it's open.
    private var pendingOffer: PendingOffer?
    /// The tab's web view held weakly: held strongly, a tab closed without unlocking The Vault stayed in memory, page
    /// and all.
    private struct PendingOffer {
        let kind: String, rect: [Double], host: String
        weak var webView: WKWebView?
    }

    /// At launch: the Contacts permission is worked out in the background (it takes macOS a
    /// moment), the vault is read ahead of the first sign-in form, and look-alike warnings learn
    /// the sites you have passwords for.
    static func launch() {
        MyCard.refreshStatus()
        Lookalike.extraSites = { Vault.loadedHosts() }
        _ = TheVault.shared   // starts watching for sleep, the screen locking and 15 minutes away
        DispatchQueue.global(qos: .utility).async { if !Vault.isLocked { _ = Vault.read() } }
    }

    /// Connects a tab's web view (each new one, and each woken from sleep).
    func register(_ webView: WKWebView, in window: BrowserWindowController) {
        let isPrivate = window.isPrivate || !webView.configuration.websiteDataStore.isPersistent
        let isNew = pages.object(forKey: webView) == nil
        pages.setObject(Page(window: window, isPrivate: isPrivate), forKey: webView)
        let controller = webView.configuration.userContentController
        if !registered.contains(controller) {
            registered.add(controller)
            controller.add(self, contentWorld: .defaultClient, name: AutofillScript.handlerName)
        }
        PasskeyCenter.shared.register(webView)
        // A page loaded ahead (Head Start) asked whether to watch for its sign-in form before anyone was listening:
        // asked again now it's in a tab (its saved login never filled in by itself).
        if isNew, let url = webView.url, let host = url.host,
           let site = PasswordVault.site(host: host, port: url.port ?? 0, secure: url.scheme == "https") {
            autoFillCheck(host: site, in: webView)
        }
    }

    /// UFOLIO_AUTOFILL_TRACE: notes each step of offering to save (test builds only).
    private static let trace = TestHooks.value("UFOLIO_AUTOFILL_TRACE") != nil
    /// Written only when tracing: the line was built (the message's body read, its web view looked up) for every
    /// message from every page, focus and all, whether or not anyone was tracing.
    static func note(_ text: @autoclosure () -> String) { if trace { FileHandle.standardError.write(Data(("autofill: " + text() + "\n").utf8)) } }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        Self.note("message \((message.body as? [String: Any])?["type"] ?? "?") main=\(message.frameInfo.isMainFrame) known=\(message.webView.flatMap { pages.object(forKey: $0) } != nil)")
        guard message.frameInfo.isMainFrame,
              let webView = message.webView,
              let page = pages.object(forKey: webView),
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        // Trust the origin WebKit reports, never anything the page says about itself.
        let origin = message.frameInfo.securityOrigin
        guard let host = PasswordVault.site(host: origin.host, port: origin.port, secure: origin.protocol == "https") else { return }

        switch type {
        case "focus":
            // Picking a suggestion hands focus back to the page, which asks again: not offered then.
            guard ProcessInfo.processInfo.systemUptime > quietUntil, let kind = body["kind"] as? String,
                  let rect = body["rect"] as? [Double], rect.count == 4, rect.allSatisfy(\.isFinite) else { return }
            // What a new password's box says the site accepts (only ever narrows what's made).
            let rules = PasswordRules.forField(host: host, attribute: (body["rules"] as? String).map { String($0.prefix(500)) },
                                               fieldMaxLength: (body["maxLength"] as? Int).flatMap { $0 > 0 ? $0 : nil })
            offer(kind: kind, rect: rect, host: host, rules: rules, in: webView)
        case "signInCheck":
            autoFillCheck(host: host, in: webView)
        case "signInForm":
            autoFill(step: body["step"] as? String ?? "password", username: String((body["username"] as? String ?? "").prefix(256)),
                     hint: String((body["hint"] as? String ?? "").prefix(256)), host: host, in: webView)
        case "submit":
            // Stealth windows promise not to remember what you type, so they don't offer to save,
            // except a strong password Ufolio made for you there (or it would be lost for good).
            guard Prefs.bool(Prefs.autofillPasswords),
                  let password = body["password"] as? String, !password.isEmpty, password.count <= 512,
                  !page.isPrivate || generatedPasswords.contains(password) else { return }
            let username = String((body["username"] as? String ?? "").prefix(256))
            Self.note("submit for \(host), offering to save")
            offerToSave(username: username, password: password, host: host, in: webView)
        case "card":
            // A card you typed into a checkout and sent: offered to The Vault (never from a Private window).
            guard Prefs.bool(Prefs.autofillCards), Vault.isSetUp, !page.isPrivate,
                  let raw = body["card"] as? [String: Any], let card = Self.card(from: raw) else { return }
            offerToKeep(card: card, in: webView)
        case "details":
            guard Prefs.bool(Prefs.autofillContact), Vault.isSetUp, !page.isPrivate,
                  let raw = body["fields"] as? [String: Any] else { return }
            var fields: [String: String] = [:]
            for (key, value) in raw.prefix(30) { if let v = value as? String, !v.isEmpty { fields[String(key.prefix(40))] = String(v.prefix(200)) } }
            guard !fields.isEmpty else { return }
            offerToKeep(details: fields, in: webView)
        default:
            break
        }
    }

    /// Whether the web view still shows a secure page on `host` (it may have moved on while the
    /// vault was read or Touch ID was up).
    private func stillOn(_ host: String, _ webView: WKWebView) -> Bool {
        guard let url = webView.url, let current = url.host else { return false }
        return PasswordVault.site(host: current, port: url.port ?? 0, secure: url.scheme == "https") == host
    }

    // MARK: Filling in by itself

    /// The page has (or now shows) a form: if there's a saved login for this site, it's told to
    /// watch for the sign-in box, which then fills in by itself (Settings › Passwords; the most
    /// recently used one if you have several). Only from Ufolio's own vault (never a keychain
    /// prompt), and not when you've chosen to be asked before filling: then clicking into the
    /// box offers it.
    private func autoFillCheck(host: String, in webView: WKWebView) {
        guard Prefs.bool(Prefs.autofillPasswords), Self.fillsByItself else { return }
        AutofillWork.run({ Vault.read().logins.contains { $0.host == host } }) { [weak self, weak webView] saved in
            guard saved, let self, let webView, self.stillOn(host, webView) else { return }
            webView.evaluateJavaScript("window.__hushWatchSignIn && window.__hushWatchSignIn()", in: nil, in: .defaultClient) { result in
                if case .failure(let error) = result { Self.note("watch failed: \(error.localizedDescription)") }
            }
        }
    }

    /// `username`: what the sign-in form already has in it. That login's password or none: with two accounts on a site,
    /// the latest one's was filled in under the other's name. `hint`: the name a two-step sign-in's first step left in a
    /// hidden box, which picks between several (some sites keep an id of their own there, so a site's only login ignores it).
    private func autoFill(step: String, username: String, hint: String, host: String, in webView: WKWebView) {
        guard Prefs.bool(Prefs.autofillPasswords), Self.fillsByItself else { return }
        AutofillWork.run({ () -> (login: Vault.Login, sole: Bool)? in
            let logins = Vault.read().logins.filter { $0.host == host }
            // The site's only login, saved with no username: it goes with whatever name is in the form (it stopped filling
            // as soon as there was one).
            if logins.count == 1, logins[0].account.isEmpty { return (login: logins[0], sole: true) }
            let name = username.isEmpty && logins.count > 1 ? hint : username
            let found = name.isEmpty ? logins.max { $0.modified < $1.modified } : logins.first { $0.account.caseInsensitiveCompare(name) == .orderedSame }
            return found.map { (login: $0, sole: false) }
        }) { [weak self, weak webView] found in
            guard let found, let self, let webView else { return }
            let login = found.login
            var data: [String: String] = ["auto": "1", "username": login.account]
            if found.sole { data["any"] = "1" }
            if step == "password" { data["password"] = login.password }
            self.send(kind: "login", data: data, host: host, to: webView)
        }
    }

    /// Whether a saved password may fill in by itself: with The Vault, only while it's unlocked;
    /// before it, as Settings › Passwords says.
    private static var fillsByItself: Bool {
        // A time that's up locks it first (it filled by itself however long you'd been away, till the next check).
        if Vault.isSetUp { TheVault.shared.checkAway() }
        return Vault.isSetUp ? !Vault.isLocked : UserAuth.FillLock.current == .never
    }

    /// Asks before filling: with The Vault, unlocking it is the asking (it opens to ask if it's locked);
    /// before it, Touch ID as Settings › Passwords says.
    private func whenAllowed(_ reason: String, host: String, _ go: @escaping @MainActor () -> Void) {
        if Vault.isSetUp {
            TheVault.shared.whenOpenForFill(reason: reason, host: host, go)
        } else {
            UserAuth.confirm(reason, for: .fill) { ok in if ok { MainActor.assumeIsolated { go() } } }
        }
    }

    // MARK: Offering to fill

    private enum Option: Identifiable {
        case generate(String)
        case oneTimeCode(OneTimeCode)
        case throwawayEmail
        case login(SavedLogin)
        case card(CardVault.Summary)
        case contact(String?)
        case identity(UUID, String)
        case unlock


        var id: String {
            switch self {
            case .generate: return "generate"
            case .oneTimeCode(let c): return "o" + c.id.uuidString
            case .throwawayEmail: return "throwaway"
            case .login(let l): return "l" + l.id
            case .card(let c): return "c" + c.id.uuidString
            case .contact: return "me"
            case .identity(let id, _): return "i" + id.uuidString
            case .unlock: return "unlock"
            }
        }
    }

    private func offer(kind: String, rect: [Double], host: String, rules: PasswordRules = PasswordRules(), in webView: WKWebView) {
        // The newest box asked about is the one answered: a slow look-up for the box before (the keychain) arrived after
        // you'd moved on to the next, and its suggestions replaced that box's, hanging under a box you'd left.
        offerSerial += 1
        let serial = offerSerial
        // Saved logins and cards may come from the keychain, which can be slow: looked up in the
        // background so clicking into a form never stalls the window.
        func lookUp(_ lookup: @escaping () -> [Option]) {
            AutofillWork.run(lookup) { [weak self, weak webView] found in
                guard let self, let webView, !found.isEmpty, self.offerSerial == serial else { return }
                self.show(found, at: rect, host: host, in: webView)
            }
        }
        // The Vault is locked: one row, to open it; once it is, the suggestions come up here again.
        // (Reopened just for a fill: this box's own suggestions, once.)
        if Vault.isLocked, !(Vault.canRead && TheVault.shared.fillCredit > 0 && TheVault.shared.creditHost == host), ["login", "card", "contact", "onetimecode"].contains(kind) {
            let wanted = ((kind == "login" || kind == "onetimecode") && Prefs.bool(Prefs.autofillPasswords)) || (kind == "card" && Prefs.bool(Prefs.autofillCards))
                || (kind == "contact" && Prefs.bool(Prefs.autofillContact))
            guard wanted else { return }
            pendingOffer = PendingOffer(kind: kind, rect: rect, host: host, webView: webView)
            // Like Safari: your logins listed straight away when The Vault only locked itself for
            // being left alone (site and username, never a password); picking one asks the Mac.
            if kind == "login" {
                let kept = Vault.loginsKeptForFilling(for: host)
                if !kept.isEmpty { show(kept.map(Option.login), at: rect, host: host, in: webView); return }
            }
            // Your contact card never waits for The Vault: it's offered with the row to open it. Its name is read in
            // the background, as below (read here, Contacts held up the page you'd clicked into).
            if kind == "contact" {
                let status = MyCard.status
                if status != .denied, status != .restricted {
                    lookUp { [.contact(status == .authorized ? MyCard.displayName : nil), .unlock] }
                    return
                }
            }
            show([.unlock], at: rect, host: host, in: webView)
            return
        }
        switch kind {
        case "login":
            guard Prefs.bool(Prefs.autofillPasswords) else { return }
            lookUp { PasswordVault.logins(for: host).map(Option.login) }
        case "newpassword":
            guard Prefs.bool(Prefs.autofillPasswords) else { return }
            show([.generate(PasswordGenerator.make(following: rules))], at: rect, host: host, in: webView)
        case "onetimecode":
            // The two-factor codes kept for this site (none: nothing offered, the box is left to you).
            guard Prefs.bool(Prefs.autofillPasswords) else { return }
            lookUp { OneTimeCodes.codes(for: host).map(Option.oneTimeCode) }
        case "signupemail":
            // A throwaway address first, then your own details, as for any email box.
            let throwaway: [Option] = [.throwawayEmail]   // kept outside The Vault: no unlocking for it
            guard Prefs.bool(Prefs.autofillContact) else {
                if !throwaway.isEmpty { show(throwaway, at: rect, host: host, in: webView) }
                return
            }
            lookUp {
                let kept = VaultItems.identities().prefix(5).map { item in
                    Option.identity(item.id, item.title.isEmpty ? (item.value(for: "name") ?? "Address") : item.title)
                }
                let status = MyCard.status
                guard status != .denied, status != .restricted else { return throwaway + Array(kept) }
                return throwaway + Array(kept) + [.contact(status == .authorized ? MyCard.displayName : nil)]
            }
        case "card":
            guard Prefs.bool(Prefs.autofillCards) else { return }
            lookUp { CardVault.list().map(Option.card) }
        case "contact":
            // Your card is read in the background too (a Contacts look-up stalled the page
            // you were typing in).
            guard Prefs.bool(Prefs.autofillContact) else { return }
            lookUp {
                // Your addresses and details in The Vault first, then your contact card.
                let kept = VaultItems.identities().prefix(5).map { item in
                    Option.identity(item.id, item.title.isEmpty ? (item.value(for: "name") ?? "Address") : item.title)
                }
                let status = MyCard.status
                guard status != .denied, status != .restricted else { return Array(kept) }
                return Array(kept) + [.contact(status == .authorized ? MyCard.displayName : nil)]
            }
        default:
            return
        }
    }

    private var shownAt: TimeInterval = 0

    private func show(_ options: [Option], at rect: [Double], host: String, in webView: WKWebView) {
        popover?.close()
        // Only for the page in front: a pop-up attached to a page that isn't in a window (a
        // background tab) makes macOS raise an exception. Results looked up in the background can
        // arrive after the tab moves on: another site's options are never shown.
        guard webView.window != nil, !webView.isHiddenOrHasHiddenAncestor, let page = pages.object(forKey: webView),
              page.window?.frontWebView === webView, stillOn(host, webView) else { return }
        let scale = webView.pageZoom * webView.magnification
        let h = rect[3] * scale
        let top = rect[1] * scale
        var anchor = NSRect(x: rect[0] * scale, y: top, width: max(rect[2] * scale, 1), height: max(h, 1))
        if !webView.isFlipped { anchor.origin.y = webView.bounds.height - top - h }
        guard webView.bounds.intersects(anchor) else { return }

        // One pop-up, made once and given each field's choices (a new one each time opened at the
        // standard 320 × 320 and then shrank to fit, jumping as it appeared). setSwiftUI measures
        // the choices before it opens, so it opens at its own size, under the field.
        let pop = popover ?? NSPopover()
        pop.behavior = .transient
        pop.animates = !Motion.contentStill
        pop.setSwiftUI(AutofillMenu(
            rows: options.map { option in
                switch option {
                case .generate(let password):
                    return AutofillMenu.Row(id: option.id, symbol: "wand.and.stars", title: "Use Strong Password",
                                            subtitle: password)
                case .oneTimeCode(let code):
                    // No code or countdown in the row: drawn once, both went stale while it stayed open (and the
                    // code filled is always the current one).
                    // With the site it was saved for, so a look-alike page shows someone else's name.
                    return AutofillMenu.Row(id: option.id, symbol: "number.square.fill", title: "Fill Two-Factor Code",
                                            subtitle: [code.issuer.isEmpty ? code.account : code.issuer, code.host].filter { !$0.isEmpty }.joined(separator: " · "))
                case .throwawayEmail:
                    return AutofillMenu.Row(id: option.id, symbol: "envelope.badge.shield.half.filled.fill", title: "Use a Throwaway Email",
                                            // Its inbox left The Vault for the ⋯ menu's slide-out: this still sent you to The Vault.
                                            subtitle: "A new address; its inbox is in ⋯ › Throwaway Email")
                case .login(let login):
                    // One saved for the site's usual port, offered on another (a different server there): said so.
                    return AutofillMenu.Row(id: option.id, symbol: "key.fill", title: login.account.isEmpty ? "(no username)" : login.account,
                                            subtitle: login.host == host ? "Password for \(login.host)" : "Saved for \(login.host), not this port")
                case .card(let card):
                    return AutofillMenu.Row(id: option.id, symbol: "creditcard.fill", title: card.label, subtitle: "Fill card details")
                case .contact(let name):
                    return AutofillMenu.Row(id: option.id, symbol: "person.crop.circle.fill",
                                            title: name.map { "Fill with \($0)" } ?? "Fill with My Card…",
                                            subtitle: "From your contact card")
                case .identity(_, let name):
                    return AutofillMenu.Row(id: option.id, symbol: "person.text.rectangle.fill", title: "Fill with \(name)",
                                            subtitle: "From The Vault")
                case .unlock:
                    let quick = Vault.touchIDIsOn ? ("touchid", "Unlock with Touch ID…") : (Vault.canReopenFromMemory || Vault.isRememberedOnThisMac)
                        ? ("lock.open.fill", "Unlock to Fill…") : ("lock.fill", "Unlock The Vault…")
                    return AutofillMenu.Row(id: option.id, symbol: quick.0, title: quick.1,
                                            subtitle: "To fill in what you keep there")
                }
            },
            onPick: { [weak self, weak webView] id in
                guard let self else { return }
                // Not in its first half-second: a click the page timed to land as it appeared (focusing a box under your
                // pointer) picked whatever was on top.
                guard ProcessInfo.processInfo.systemUptime - self.shownAt > 0.5 else { return }
                self.quietUntil = ProcessInfo.processInfo.systemUptime + 1.5
                self.popover?.close()
                guard let webView, let option = options.first(where: { $0.id == id }) else { return }
                self.fill(option, host: host, in: webView)
            },
            onManage: { [weak self] in
                self?.popover?.close()
                if Vault.isSetUp { VaultWindow.show() } else { SettingsWindow.show(.passwords) }
            }))
        popover = pop
        pop.delegate = self
        menuHoldsSecret = options.contains { if case .oneTimeCode = $0 { return true } else { return false } }
        shownAt = ProcessInfo.processInfo.systemUptime
        pop.show(relativeTo: anchor, of: webView, preferredEdge: webView.isFlipped ? .maxY : .minY)
    }

    /// Closed with a two-factor secret in its rows: the pop-up goes, and its rows with it (made again next time).
    func popoverDidClose(_ notification: Notification) {
        guard menuHoldsSecret, let pop = notification.object as? NSPopover, pop === popover, !pop.isShown else { return }
        popover = nil
        menuHoldsSecret = false
    }

    private func fill(_ option: Option, host: String, in webView: WKWebView) {
        switch option {
        case .generate(let password):
            // Filled into every new-password box; Ufolio offers to save it when the form is sent.
            generatedPasswords.removeAll { $0 == password }
            generatedPasswords.append(password)
            if generatedPasswords.count > 20 { generatedPasswords.removeFirst() }
            send(kind: "newpassword", data: ["password": password], host: host, to: webView)
        case .oneTimeCode(let code):
            whenAllowed("fill your two-factor code for \(host)", host: host) { [weak self, weak webView] in
                guard let self, let webView else { return }
                // Made at the moment it's filled: one made when the menu opened could have just changed.
                self.send(kind: "onetimecode", data: ["code": code.code()], host: host, to: webView)
            }
        case .throwawayEmail:
            Task { @MainActor [weak self, weak webView] in
                do {
                    let alias = try await Task.detached { try await EmailAliases.makeAlias(for: host) }.value
                    guard let self, let webView else { return }
                    self.send(kind: "email", data: ["email": alias.address], host: host, to: webView)
                } catch {
                    guard let window = webView?.window else { return }
                    let alert = UfolioAlert()
                    alert.symbol = "envelope.badge.shield.half.filled.fill"
                    alert.messageText = "Couldn’t Make a Throwaway Email"
                    alert.informativeText = Self.aliasProblem(error)
                    alert.beginSheetModal(for: window, completionHandler: nil)
                }
            }
        case .login(let login):
            whenAllowed("fill your password for \(host)", host: host) { [weak self, weak webView] in
                AutofillWork.run({ PasswordVault.password(for: login) }) { password in
                    guard let password, let self, let webView else { return }
                    self.send(kind: "login", data: ["username": login.account, "password": password], host: host, to: webView)
                }
            }
        case .card(let summary):
            whenAllowed("fill your card details", host: host) { [weak self, weak webView] in
                // Read in the background, like passwords: an older card still in the keychain is
                // slow to read (or asks for your Mac password), and that froze the window.
                AutofillWork.run({ CardVault.card(summary.id) }) { card in
                    guard let card, let self, let webView else { return }
                    // A card saved without an expiry leaves those boxes alone (it filled in January, 00/00).
                    let dated = (1...12).contains(card.expMonth) && card.expYear > 0
                    let month2 = dated ? String(format: "%02d", card.expMonth) : ""
                    let monthName = dated ? DateFormatter().monthSymbols[card.expMonth - 1] : ""
                    self.send(kind: "card", data: [
                        "number": card.digits, "name": card.name, "exp": dated ? card.expiry : "",
                        "month2": month2, "month": dated ? String(card.expMonth) : "", "monthName": monthName,
                        "year": dated ? String(card.expYear) : "", "year2": dated ? String(format: "%02d", card.expYear % 100) : "",
                    ], host: host, to: webView)
                }
            }
        case .contact:
            let go = { [weak self, weak webView] in
                AutofillWork.run({ MyCard.fields() }) { fields in
                    guard let fields, let self, let webView else { return }
                    self.send(kind: "contact", data: fields, host: host, to: webView)
                }
            }
            if MyCard.status == .authorized { go() } else { MyCard.requestAccess { if $0 { go() } } }
        case .identity(let id, _):
            whenAllowed("fill your details", host: host) { [weak self, weak webView] in
                AutofillWork.run({ VaultItems.all().first { $0.id == id }?.formFields }) { fields in
                    guard let fields, !fields.isEmpty, let self, let webView else { return }
                    self.send(kind: "contact", data: fields, host: host, to: webView)
                }
            }
        case .unlock:
            // Unlocked, the suggestions for the box you were in come up again.
            TheVault.shared.whenOpenForFill(reason: "fill in what you keep in The Vault", host: pendingOffer?.host, offersAfter: true) { [weak self] in
                guard let self, let pending = self.pendingOffer, let webView = pending.webView else { return }
                self.pendingOffer = nil
                webView.window?.makeKeyAndOrderFront(nil)
                // A moment for the page's window to take the keyboard back (it waited almost half a second).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.offer(kind: pending.kind, rect: pending.rect, host: pending.host, in: webView)
                }
            }
        }
    }

    /// What went wrong making a throwaway address, in words.
    static func aliasProblem(_ error: Error) -> String {
        switch error as? EmailAliases.Problem {
        case .busy?: return "The throwaway email service is busy. Try again in a few seconds."
        case .unavailable(let why)?: return why
        case .gone?: return "This address no longer exists at mail.tm. It may have been removed after a long time unused."
        case nil: return "Couldn’t reach the throwaway email service. Check your connection and try again."
        }
    }

    /// Hands values to the page script. They travel as arguments, never pasted into code, and
    /// only to the top-level page, if it's still a secure page on the same site.
    private func send(kind: String, data: [String: String], host: String, to webView: WKWebView) {
        guard stillOn(host, webView) else { return }
        webView.callAsyncJavaScript("return window.__hushFill(kind, data);",
                                    arguments: ["kind": kind, "data": data],
                                    in: nil, in: .defaultClient) { result in
            if case .failure(let error) = result { NSLog("Ufolio: AutoFill couldn't fill this page (\(error.localizedDescription))") }
        }
    }

    // MARK: Offering to save

    private func offerToSave(username: String, password: String, host: String, in webView: WKWebView) {
        guard !PasswordVault.neverSave.contains(host) else { return }
        // Remembered as a digest only: the password itself isn't kept once the offer is made.
        let key = SHA256.hash(data: Data((host + "\u{0}" + username + "\u{0}" + password).utf8)).map { String(format: "%02x", $0) }.joined()
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastSaveOffer, last.key == key, now - last.at < 60 { return }
        lastSaveOffer = (key, now)

        // The Vault is locked: what's saved can't be compared, so it's offered, and checked once it's open.
        if Vault.isLocked {
            showSaveOffer(existing: nil, username: username, password: password, host: host, in: webView)
            return
        }
        // Only Ufolio's own vault is checked (in the background): comparing with an older keychain
        // copy would make macOS ask for your Mac password in the middle of signing in.
        AutofillWork.run({ () -> (existing: SavedLogin?, unchanged: Bool) in
            let logins = Vault.read().logins.filter { $0.host == host }
            // No username (a page left without signing in, or a form that hides it): any saved
            // login here with this password is the same one, not a new one to offer.
            if username.isEmpty, logins.contains(where: { $0.password == password }) { return (nil, true) }
            // A change-password page with no username box: the site's one login is the one changed (it was saved beside
            // it as a second login with no name, and the old password kept filling).
            let saved = logins.first { $0.account == username } ?? (username.isEmpty && logins.count == 1 ? logins[0] : nil)
            return (saved.map { SavedLogin(host: $0.host, account: $0.account, modified: $0.modified) }, saved?.password == password)
        }) { [weak self, weak webView] found in
            guard let self, let webView, !found.unchanged else { return }
            self.showSaveOffer(existing: found.existing, username: username, password: password, host: host, in: webView)
        }
    }

    private func showSaveOffer(existing: SavedLogin?, username: String, password: String, host: String, in webView: WKWebView) {
        Self.note("show offer: window=\(webView.window != nil) busy=\(webView.window?.attachedSheet != nil)")
        // Not shown (the tab went, or another sheet is up): signing in again offers it again.
        guard let window = webView.window, !webView.isHiddenOrHasHiddenAncestor, window.attachedSheet == nil,
              // Behind Ufolio's own question about the same form's address or card, it waits its turn (boxes queue): a
              // sign-up with an address asked about that, and the strong password just made was never offered.
              !UfolioAlert.isShowing(over: window) || keepAskedOver === window else { lastSaveOffer = nil; return }

        let username = existing?.account ?? username
        let who = username.isEmpty ? "" : " for “\(PasswordVault.shownName(username))”"
        let alert = UfolioAlert()
        alert.symbol = "key.fill"
        alert.subtitle = host
        alert.messageText = existing == nil ? "Save this password?" : "Update your saved password?"
        if Vault.isSetUp, existing == nil { alert.messageText = "Save this password in The Vault?" }
        alert.informativeText = existing == nil
            ? (Vault.isSetUp
               ? "The Vault can keep the password\(who) on \(host) and fill it in for you next time, only ever on this site.\(Vault.isLocked ? " You’ll unlock The Vault to save it." : "")"
               : "Ufolio can keep the password\(who) on \(host) encrypted on this Mac and fill it in for you next time. It’s only ever filled in on this site.")
            : "The password\(who) on \(host) has changed. Update your saved password?"
        alert.addButton(withTitle: existing == nil ? "Save Password" : "Update Password")
        alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
        // Not from a private window: the list is kept on disk, and named the site after the window had gone.
        let isPrivate = pages.object(forKey: webView)?.isPrivate ?? true
        if existing == nil, !isPrivate { alert.addButton(withTitle: "Never for This Website") }
        if let icon = Favicons.shared.icon(for: webView.url) { alert.icon = icon }
        alert.beginSheetModal(for: window) { [weak self, weak webView] response in
            MainActor.assumeIsolated {
                switch response {
                case .alertFirstButtonReturn:
                    let save = {
                        AutofillWork.run({ () -> Bool in
                            var account = username
                            // Offered while The Vault was locked, with no username: looked up now, as offerToSave does when
                            // it's open (the same password was saved again as a second login with no name, which then filled).
                            if existing == nil, username.isEmpty {
                                let logins = Vault.read().logins.filter { $0.host == host }
                                if logins.contains(where: { $0.password == password }) { return true }
                                if logins.count == 1 { account = logins[0].account }
                            }
                            return PasswordVault.save(host: host, account: account, password: password)
                        }) { saved in
                            if saved { TheVault.shared.changed(); return }
                            NSLog("Ufolio: a password couldn't be saved")   // no site named: it may be a private window's
                            self?.lastSaveOffer = nil   // signing in again offers it again
                            self?.couldNotSave("password", in: webView)
                        }
                    }
                    if Vault.isSetUp {
                        // The Vault's window closed without unlocking: said, and it can be offered again at once.
                        TheVault.shared.whenOpen(onCancel: {
                            self?.lastSaveOffer = nil
                            self?.couldNotSave("password", in: webView)
                        }, save)
                    } else { save() }
                case .alertThirdButtonReturn where !isPrivate:
                    PasswordVault.neverSave = PasswordVault.neverSave + [host]
                default:
                    break
                }
            }
        }
    }
}

// MARK: - Keeping cards and details

extension AutofillCenter {
    /// Something you chose to save that wasn't: said (it was only logged, and a strong password just made was lost).
    private func couldNotSave(_ what: String, in webView: WKWebView?) {
        guard let window = webView?.window else { return }
        let alert = UfolioAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t Save the \(what.capitalized)"
        alert.informativeText = Vault.isSetUp ? "Your \(what) wasn’t saved. Check The Vault is still unlocked, then try again." : "Your \(what) wasn’t saved. Try again."
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window, completionHandler: nil)
    }

    /// A card as the page sent it, made whole: digits passing the check, a month and a year.
    static func card(from raw: [String: Any]) -> SavedCard? {
        let digits = (raw["number"] as? String ?? "").filter { $0.isASCII && $0.isNumber }
        guard SavedCard.isValidNumber(digits) else { return nil }
        var month = Int((raw["month"] as? String ?? "").filter(\.isNumber)) ?? 0
        var year = Int((raw["year"] as? String ?? "").filter(\.isNumber)) ?? 0
        if let exp = raw["exp"] as? String {
            let parts = exp.split(whereSeparator: { !($0.isASCII && $0.isNumber) }).map(String.init)
            if parts.count >= 2 {
                // "12/27", or "2027-12" from a browser's own month box.
                let yearFirst = parts[0].count == 4
                month = Int(parts[yearFirst ? 1 : 0]) ?? 0
                year = Int(parts[yearFirst ? 0 : 1]) ?? 0
            } else if let only = parts.first, only.count == 4 || only.count == 6 {
                // "0327" or "032027", read as text: as a number, January to September lost their leading zero.
                month = Int(only.prefix(2)) ?? 0
                year = Int(only.dropFirst(2)) ?? 0
            }
        }
        if year > 0, year < 100 { year += 2000 }
        guard (1...12).contains(month), (2000...2100).contains(year) else { return nil }
        let name = String((raw["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        return SavedCard(name: name, number: digits, expMonth: month, expYear: year)
    }

    /// Offers to keep a card you've just used, unless it's in The Vault already.
    func offerToKeep(card: SavedCard, in webView: WKWebView) {
        let ask = { [weak self, weak webView] in
            guard let self, let webView else { return }
            self.askToKeep(title: "Save this card in The Vault?",
                           text: "\(card.label), expiring \(card.expiry). The Vault can fill it in for you at checkouts.\(Vault.isLocked ? " You’ll unlock The Vault to save it." : "")",
                           symbol: "creditcard.fill", in: webView) {
                TheVault.shared.whenOpen { [weak webView] in
                    AutofillWork.run({ () -> Bool in
                        if Vault.read().cards.contains(where: { $0.digits == card.digits && $0.expMonth == card.expMonth && $0.expYear == card.expYear }) { return true }
                        return CardVault.save(card)
                    }) { ok in if ok { TheVault.shared.changed() } else { self.couldNotSave("card", in: webView) } }
                }
            }
        }
        guard !Vault.isLocked else { ask(); return }
        AutofillWork.run({ Vault.read().cards.contains { $0.digits == card.digits && $0.expMonth == card.expMonth && $0.expYear == card.expYear } }) { known in
            if !known { ask() }
        }
    }

    /// Offers to keep an address and details you've just typed into a form, unless they're kept already.
    func offerToKeep(details: [String: String], in webView: WKWebView) {
        var item = VaultItem(kind: .identity)
        for i in item.fields.indices { if let key = item.fields[i].key, let value = details[key] { item.fields[i].value = value } }
        // A box for the country marked "country" rather than "country-name": it was left out of what's kept.
        if item.value(for: "country-name") == nil, let country = details["country"],
           let i = item.fields.firstIndex(where: { $0.key == "country-name" }) { item.fields[i].value = country }
        if item.value(for: "name") == nil, details["given-name"] != nil || details["family-name"] != nil {
            let full = [details["given-name"], details["family-name"]].compactMap { $0 }.joined(separator: " ")
            if let i = item.fields.firstIndex(where: { $0.key == "name" }) { item.fields[i].value = full }
        }
        if item.value(for: "address-line1") == nil, let street = details["street-address"],
           let i = item.fields.firstIndex(where: { $0.key == "address-line1" }) { item.fields[i].value = street }
        item.title = item.value(for: "name") ?? "Address"
        let summary = [item.value(for: "address-line1"), item.value(for: "postal-code")].compactMap { $0 }.joined(separator: ", ")
        let settled = item   // the check below reads a copy, not the var it captured
        let same: @Sendable ([VaultItem]) -> Bool = { kept in
            kept.contains { k in
                ["name", "address-line1", "postal-code", "email"].allSatisfy { key in
                    (k.value(for: key) ?? "").lowercased() == (settled.value(for: key) ?? "").lowercased()
                }
            }
        }
        let ask = { [weak self, weak webView] in
            guard let self, let webView else { return }
            self.askToKeep(title: "Save these details in The Vault?",
                           text: "\(item.title)\(summary.isEmpty ? "" : ", " + summary). The Vault can fill them into forms for you.\(Vault.isLocked ? " You’ll unlock The Vault to save them." : "")",
                           symbol: "person.text.rectangle.fill", in: webView) {
                TheVault.shared.whenOpen { [weak webView] in
                    AutofillWork.run({ same(VaultItems.identities()) ? true : VaultItems.save(item) }) { ok in if ok { TheVault.shared.changed() } else { self.couldNotSave("details", in: webView) } }
                }
            }
        }
        guard !Vault.isLocked else { ask(); return }
        AutofillWork.run({ same(VaultItems.identities()) }) { known in if !known { ask() } }
    }

    private func askToKeep(title: String, text: String, symbol: String, in webView: WKWebView, save: @escaping @MainActor () -> Void) {
        guard let window = webView.window, !webView.isHiddenOrHasHiddenAncestor, window.attachedSheet == nil, !UfolioAlert.isShowing(over: window) else { return }
        let alert = UfolioAlert()
        alert.symbol = symbol
        alert.subtitle = webView.url?.host
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
        if let icon = Favicons.shared.icon(for: webView.url) { alert.icon = icon }
        keepAskedOver = window
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                self?.keepAskedOver = nil
                if response == .alertFirstButtonReturn { save() }
            }
        }
    }
}

// MARK: - The suggestions under a field

/// The little menu that appears under a login, card or address field.
private struct AutofillMenu: View {
    struct Row: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let subtitle: String
    }

    let rows: [Row]
    let onPick: (String) -> Void
    let onManage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows) { row in
                AutofillRow(row: row) { onPick(row.id) }
            }
            Divider().padding(.vertical, 4)
            Button(action: onManage) {
                Text(Vault.isSetUp ? "Open The Vault…" : "Passwords Settings…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(6)
        .frame(width: 280)
    }
}

private struct AutofillRow: View {
    let row: AutofillMenu.Row
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: row.symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(hovering ? AnyShapeStyle(Color(nsColor: Brand.onAccent)) : AnyShapeStyle(.secondary))
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(row.subtitle).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(hovering ? Color(nsColor: Brand.onAccent).opacity(0.85) : Color.secondary)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovering ? Color(nsColor: Brand.onAccent) : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? AnyShapeStyle(Color(nsColor: Brand.accent)) : AnyShapeStyle(Color.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.title), \(row.subtitle)")
    }
}
