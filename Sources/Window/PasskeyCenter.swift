import AppKit
import WebKit
import LocalAuthentication

/// Answers sites' passkey requests (from PasskeyScript) with passkeys kept in The Vault.
///
/// Nothing the page sends is trusted: the site is the origin WebKit reports for the top-level page,
/// the passkey must be for that site (PasskeyAuthenticator.mayUse), and every passkey made or used
/// is one you said yes to in Ufolio's own box, with The Vault unlocked.
@MainActor
final class PasskeyCenter: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = PasskeyCenter()
    private let registered = NSHashTable<WKUserContentController>.weakObjects()
    /// One request at a time per tab: a page asking over and over gets "not allowed", not a pile of boxes.
    private let turns = NSMapTable<WKWebView, Turn>.weakToStrongObjects()
    /// One request, and whether the page has given up on it.
    /// Main-actor bound like the center (so Touch ID's answer can carry it back safely).
    @MainActor private final class Turn { var over = false }
    /// The Save or Sign In box up for each tab, so the page cancelling its request can take it down.
    private let boxes = NSMapTable<WKWebView, UfolioAlert>.weakToStrongObjects()
    /// When each tab may ask again after you said no: a page asking again the moment you pressed Cancel brought its box
    /// straight back, round and round, and the box kept you from closing the tab. (By the time since the Mac started:
    /// by the clock, setting it back kept passkeys refused in that tab until it caught up.)
    private let declined = NSMapTable<WKWebView, NSNumber>.weakToStrongObjects()

    func register(_ webView: WKWebView) {
        let controller = webView.configuration.userContentController
        guard !registered.contains(controller) else { return }
        registered.add(controller)
        controller.addScriptMessageHandler(self, contentWorld: .page, name: PasskeyScript.handlerName)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        // The page hands back to its own code with nothing from Ufolio (as if Ufolio weren't there).
        let fallback: [String: Any] = ["fallback": true]
        guard PasskeyScript.isEnabled, message.frameInfo.isMainFrame, let webView = message.webView,
              let body = message.body as? [String: Any], let type = body["type"] as? String else { replyHandler(fallback, nil); return }
        // The page gave up waiting (its AbortController): its box goes, answering Cancel, so the tab can ask again.
        if type == "abort" {
            // One still waiting for The Vault to open shows nothing once it has (its box came up for a request long
            // given up on, and the page's next try was refused meanwhile).
            turns.object(forKey: webView)?.over = true
            turns.removeObject(forKey: webView)
            let box = boxes.object(forKey: webView)
            boxes.removeObject(forKey: webView)
            box?.cancel()
            replyHandler(fallback, nil)
            return
        }
        // Only the two requests there are: any other word from the page still brought up The Vault's unlock prompt (for
        // "sign in to" the site), and only then was it turned away.
        guard type == "create" || type == "get" else { replyHandler(fallback, nil); return }
        let origin = message.frameInfo.securityOrigin
        // A sandboxed page (CSP sandbox) has no scheme: setting an empty one stopped Ufolio with a fatal error.
        guard let originURL = origin.address else { replyHandler(["error": "SecurityError"], nil); return }
        let rpID = (body["rpId"] as? String).flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? origin.host.lowercased()
        guard PasskeyAuthenticator.mayUse(rpID: rpID, origin: originURL) else { replyHandler(["error": "SecurityError"], nil); return }
        // Only the page you're looking at, as in Safari: a tab in the background put The Vault's prompt, then its box,
        // over whatever tab you were in.
        guard webView.window != nil, !webView.isHiddenOrHasHiddenAncestor else { replyHandler(["error": "NotAllowedError"], nil); return }
        guard turns.object(forKey: webView) == nil else { replyHandler(["error": "NotAllowedError"], nil); return }
        if let until = declined.object(forKey: webView), until.doubleValue > ProcessInfo.processInfo.systemUptime { replyHandler(["error": "NotAllowedError"], nil); return }

        let turn = Turn()
        let reply: @MainActor ([String: Any]) -> Void = { [weak self, weak webView] answer in
            if let self, let webView, self.turns.object(forKey: webView) === turn { self.turns.removeObject(forKey: webView) }
            replyHandler(answer, nil)
        }
        turns.setObject(turn, forKey: webView)

        // Passkeys live in The Vault: not set up yet (pages loaded before it was), the page carries on without Ufolio.
        // Nor is one made in a private window, whose passkey would outlive it.
        guard Vault.isSetUp, type != "create" || webView.configuration.websiteDataStore.isPersistent else { reply(fallback); return }
        let request = Request(body: body, origin: originURL, rpID: rpID, turn: turn)
        // Unlocking The Vault for this request proves it's you; an open Vault doesn't, so a site that requires it gets
        // Touch ID or your Mac's password first.
        // (A time that's up locks it first: found out only as it was opened, unlocking it didn't count, and a site that
        // requires a check had you asked twice.)
        TheVault.shared.checkAway()
        let unlocksNow = TheVault.shared.state != .open
        let requiresCheck = (body["userVerification"] as? String) == "required"
        let reason = type == "create" ? "save a passkey for \(rpID)" : "sign in to \(rpID) with your passkey"
        // Cancelled (the prompt, or The Vault's window closed): the page is told, and the tab can ask again.
        TheVault.shared.whenOpenForFill(reason: reason, saves: type == "create", onCancel: { [weak self, weak webView] in
            if let webView, !turn.over { self?.saidNo(in: webView) }
            reply(["error": "NotAllowedError"])
        }) { [weak self, weak webView] in
            guard let self, let webView, !turn.over, self.stillOn(originURL, webView) else { reply(["error": "NotAllowedError"]); return }
            let go = { (verified: Bool) in
                if type == "create" { self.create(request, verified: verified, in: webView, reply: reply) }
                else { self.signIn(request, verified: verified, in: webView, reply: reply) }
            }
            if unlocksNow || !requiresCheck { go(unlocksNow); return }
            LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self, weak webView] ok, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if ok { go(true); return }
                        // Cancelled, as Cancel in Ufolio's own boxes is: the tab waits before it may ask again. A page
                        // asking again at once brought Touch ID (or the password box) straight back, round and round.
                        if let webView, !turn.over { self?.saidNo(in: webView) }
                        reply(["error": "NotAllowedError"])
                    }
                }
            }
        }
    }

    private struct Request {
        let body: [String: Any]
        let origin: URL
        let rpID: String
        let turn: Turn
        func string(_ key: String) -> String { String((body[key] as? String ?? "").prefix(256)) }
        func data(_ key: String) -> Data? { (body[key] as? String).flatMap(PasskeyAuthenticator.fromBase64url) }
        func ids(_ key: String) -> [Data] { (body[key] as? [String] ?? []).prefix(64).compactMap(PasskeyAuthenticator.fromBase64url) }
    }

    // MARK: Making a passkey

    private func create(_ request: Request, verified: Bool, in webView: WKWebView, reply: @escaping @MainActor ([String: Any]) -> Void) {
        guard let challenge = request.data("challenge"), !challenge.isEmpty, let userHandle = request.data("userId"),
              (1...64).contains(userHandle.count) else { reply(["error": "NotAllowedError"]); return }
        let userName = request.string("userName"), displayName = request.string("displayName")
        // As the box shows them: no line breaks, direction overrides or invisible characters to dress one name as another.
        let shownUser = PasswordVault.shownName(userName), shownDisplay = PasswordVault.shownName(displayName)
        let algorithms = (request.body["algorithms"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        AutofillWork.run({ PasskeyAuthenticator.all() }) { [weak webView] saved in
            // Still that site's page: the tab could have moved on while the passkeys were read (its box came up over the next site).
            guard let webView, let window = webView.window, !request.turn.over, !webView.isHiddenOrHasHiddenAncestor,
                  self.stillOn(request.origin, webView) else { reply(["error": "NotAllowedError"]); return }
            let made: (Passkey, PasskeyAuthenticator.Registration)
            do {
                made = try PasskeyAuthenticator.register(origin: request.origin, rpID: request.rpID, rpName: request.string("rpName"),
                                                         userName: userName, userDisplayName: displayName, userHandle: userHandle,
                                                         challenge: challenge, algorithms: algorithms, excluding: request.ids("exclude"), existing: saved,
                                                         verified: verified)
            } catch PasskeyAuthenticator.Problem.alreadySaved {
                // Said only once you've seen it, as the standard asks: answered at once, with The Vault open, a site
                // could quietly test which of its accounts' passkeys this Mac holds, and know you after you'd signed out.
                let alert = UfolioAlert()
                alert.symbol = "person.badge.key.fill"
                alert.subtitle = request.rpID
                alert.messageText = "Passkey Already Saved"
                alert.informativeText = "The Vault already has a passkey for this account on \(request.rpID), so there’s no need to save another."
                alert.addButton(withTitle: "OK")
                self.hold(alert, for: webView)
                alert.beginSheetModal(for: window) { [weak self, weak webView] response in
                    MainActor.assumeIsolated {
                        if let webView { self?.answered(alert, in: webView) }
                        // Not when the page took the box down itself, which counts as its one button: a page asking and
                        // giving up at once learnt which passkeys are here without you answering.
                        reply(["error": response == .alertFirstButtonReturn && !request.turn.over ? "InvalidStateError" : "NotAllowedError"])
                    }
                }
                return
            } catch PasskeyAuthenticator.Problem.unsupportedAlgorithm {
                reply(["error": "NotSupportedError"]); return
            } catch {
                reply(["error": "NotAllowedError"]); return
            }
            // A passkey for this account already here (not one the site listed): replaced, once you agree.
            let replacing = saved.first { $0.rpID == request.rpID && $0.userHandle == userHandle }
            let alert = UfolioAlert()
            alert.symbol = "person.badge.key.fill"
            alert.subtitle = request.rpID
            alert.messageText = replacing == nil ? "Save a Passkey?" : "Replace Your Passkey?"
            let who = shownDisplay.isEmpty ? shownUser : shownDisplay
            alert.informativeText = (who.isEmpty ? "A passkey for \(request.rpID)" : "A passkey for \(who) on \(request.rpID)")
                + " will be kept in The Vault. You’ll sign in with it instead of a password."
            alert.addButton(withTitle: replacing == nil ? "Save Passkey" : "Replace")
            alert.addButton(withTitle: "Cancel")
            self.hold(alert, for: webView)
            alert.beginSheetModal(for: window) { [weak self, weak webView] response in
                MainActor.assumeIsolated {
                    if let webView { self?.answered(alert, in: webView) }
                    guard response == .alertFirstButtonReturn else {
                        if let webView, !request.turn.over { self?.saidNo(in: webView) }   // not the page giving up
                        reply(["error": "NotAllowedError"]); return
                    }
                    let (passkey, registration) = made
                    AutofillWork.run({ () -> Bool in
                        // The old one goes only once the new one is safely kept: gone first, a save that failed left neither.
                        guard PasskeyAuthenticator.save(passkey) else { return false }
                        if let replacing { PasskeyAuthenticator.delete(replacing.id) }
                        return true
                    }) { savedOK in
                        guard savedOK else { reply(["error": "NotAllowedError"]); return }
                        TheVault.shared.changed()
                        let b = PasskeyAuthenticator.base64url
                        reply(["id": b(registration.credentialID), "clientDataJSON": b(registration.clientDataJSON),
                               "attestationObject": b(registration.attestationObject), "authenticatorData": b(registration.authenticatorData),
                               "publicKey": b(registration.publicKeyDER)])
                    }
                }
            }
        }
    }

    // MARK: Signing in with one

    private func signIn(_ request: Request, verified: Bool, in webView: WKWebView, reply: @escaping @MainActor ([String: Any]) -> Void) {
        guard let challenge = request.data("challenge"), !challenge.isEmpty else { reply(["error": "NotAllowedError"]); return }
        let allowed = request.ids("allow")
        AutofillWork.run({ PasskeyAuthenticator.candidates(rpID: request.rpID, origin: request.origin, allowed: allowed, in: PasskeyAuthenticator.all()) }) {
            [weak webView] found in
            guard let webView, let window = webView.window, !request.turn.over, !webView.isHiddenOrHasHiddenAncestor,
                  self.stillOn(request.origin, webView) else { reply(["error": "NotAllowedError"]); return }
            // None for this site: the page carries on as if Ufolio weren't there (a security key, say).
            guard !found.isEmpty else { reply(["fallback": true]); return }
            let alert = UfolioAlert()
            alert.symbol = "person.badge.key.fill"
            alert.subtitle = request.rpID
            alert.messageText = "Sign In with Your Passkey?"
            var picker: NSPopUpButton?
            if found.count == 1 {
                let who = Self.shown(found[0], displayFirst: true)
                alert.informativeText = who.isEmpty ? "Use your passkey to sign in to \(request.rpID)." : "Sign in to \(request.rpID) as \(who)."
            } else {
                alert.informativeText = "Choose the account to sign in to \(request.rpID) with."
                let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
                // One item per passkey, tagged with its place: titles alike (or blank) were merged into one, and Sign In
                // could use the wrong account.
                for (index, passkey) in found.enumerated() {
                    let name = Self.shown(passkey, displayFirst: false)
                    let item = NSMenuItem(title: name.isEmpty ? "Account \(index + 1)" : name, action: nil, keyEquivalent: "")
                    item.tag = index
                    popup.menu?.addItem(item)
                }
                alert.accessoryView = popup
                picker = popup
            }
            alert.addButton(withTitle: "Sign In")
            alert.addButton(withTitle: "Cancel")
            self.hold(alert, for: webView)
            alert.beginSheetModal(for: window) { [weak self, weak webView] response in
                MainActor.assumeIsolated {
                    if let webView { self?.answered(alert, in: webView) }
                    guard response == .alertFirstButtonReturn else {
                        if let webView, !request.turn.over { self?.saidNo(in: webView) }   // not the page giving up
                        reply(["error": "NotAllowedError"]); return
                    }
                    let passkey = found[max(0, min(picker?.selectedTag() ?? 0, found.count - 1))]
                    // The Vault locked with the box still up (you stepped away): whoever pressed Sign In was signed in.
                    guard Vault.canRead else { reply(["error": "NotAllowedError"]); return }
                    guard let assertion = try? PasskeyAuthenticator.assert(with: passkey, origin: request.origin, rpID: request.rpID,
                                                                          challenge: challenge, verified: verified) else {
                        reply(["error": "NotAllowedError"]); return
                    }
                    // Not from a private window: when you last signed in there stayed in The Vault after it closed.
                    if webView?.configuration.websiteDataStore.isPersistent == true {
                        AutofillWork.run({ PasskeyAuthenticator.markUsed(passkey.id) }) { _ in TheVault.shared.changed() }
                    }
                    let b = PasskeyAuthenticator.base64url
                    reply(["id": b(assertion.credentialID), "clientDataJSON": b(assertion.clientDataJSON),
                           "authenticatorData": b(assertion.authenticatorData), "signature": b(assertion.signature),
                           "userHandle": b(assertion.userHandle)])
                }
            }
        }
    }

    // MARK: Helpers

    /// You said no to a tab's passkey request: it can't ask again for a few seconds, long enough to close it.
    private func saidNo(in webView: WKWebView) {
        declined.setObject(NSNumber(value: ProcessInfo.processInfo.systemUptime + 10), forKey: webView)
    }

    /// A box up for a tab. Also tracked as the page's own boxes are, so closing the tab takes it down (answered
    /// Cancel): it stayed up over the next tab, asking about a site no longer there.
    private func hold(_ box: UfolioAlert, for webView: WKWebView) {
        boxes.setObject(box, forKey: webView)
        DialogGuard.track(box, for: webView)
    }

    /// A box was answered: it's no longer the tab's (unless a newer one has taken its place).
    private func answered(_ box: UfolioAlert, in webView: WKWebView) {
        DialogGuard.untrack(box, for: webView)
        if boxes.object(forKey: webView) === box { boxes.removeObject(forKey: webView) }
    }

    /// Still the same site in the tab (it may have moved on while The Vault was being unlocked).
    private func stillOn(_ origin: URL, _ webView: WKWebView) -> Bool {
        guard let url = webView.url else { return false }
        // Ports as the origin's are, the scheme's own left out: a page at "https://site.com:443/" was never on its origin
        // (which drops :443), and every passkey there was refused.
        func port(_ url: URL) -> Int? {
            let standard = ["https": 443, "http": 80][url.scheme?.lowercased() ?? ""]
            return url.port == standard ? nil : url.port
        }
        return url.scheme == origin.scheme && url.host?.lowercased() == origin.host?.lowercased() && port(url) == port(origin)
    }

    /// A passkey's account as a box shows it (see PasswordVault.shownName).
    private static func shown(_ passkey: Passkey, displayFirst: Bool) -> String {
        let user = PasswordVault.shownName(passkey.userName), display = PasswordVault.shownName(passkey.userDisplayName)
        return displayFirst ? (display.isEmpty ? user : display) : (user.isEmpty ? display : user)
    }
}
