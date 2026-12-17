import AppKit
import WebKit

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
    private let busy = NSHashTable<WKWebView>.weakObjects()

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
        let origin = message.frameInfo.securityOrigin
        var parts = URLComponents()
        parts.scheme = origin.protocol
        parts.host = origin.host
        if origin.port != 0 { parts.port = origin.port }
        guard let originURL = parts.url, !origin.host.isEmpty else { replyHandler(["error": "SecurityError"], nil); return }
        let rpID = (body["rpId"] as? String).flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? origin.host.lowercased()
        guard PasskeyAuthenticator.mayUse(rpID: rpID, origin: originURL) else { replyHandler(["error": "SecurityError"], nil); return }
        guard !busy.contains(webView) else { replyHandler(["error": "NotAllowedError"], nil); return }

        let reply: @MainActor ([String: Any]) -> Void = { [weak self, weak webView] answer in
            if let webView { self?.busy.remove(webView) }
            replyHandler(answer, nil)
        }
        busy.add(webView)

        // Passkeys live in The Vault: not set up yet, you're told why and can set it up.
        guard Vault.isSetUp else {
            askToSetUp(in: webView.window)
            reply(["error": "NotAllowedError"])
            return
        }
        let request = Request(body: body, origin: originURL, rpID: rpID)
        // Cancelled (the prompt, or The Vault's window closed): the page is told, and the tab can ask again.
        TheVault.shared.whenOpenForFill(reason: "use a passkey for \(rpID)", onCancel: { reply(["error": "NotAllowedError"]) }) { [weak self, weak webView] in
            guard let self, let webView, self.stillOn(originURL, webView) else { reply(["error": "NotAllowedError"]); return }
            switch type {
            case "create": self.create(request, in: webView, reply: reply)
            case "get": self.signIn(request, in: webView, reply: reply)
            default: reply(fallback)
            }
        }
    }

    private struct Request {
        let body: [String: Any]
        let origin: URL
        let rpID: String
        func string(_ key: String) -> String { String((body[key] as? String ?? "").prefix(256)) }
        func data(_ key: String) -> Data? { (body[key] as? String).flatMap(PasskeyAuthenticator.fromBase64url) }
        func ids(_ key: String) -> [Data] { (body[key] as? [String] ?? []).prefix(64).compactMap(PasskeyAuthenticator.fromBase64url) }
    }

    // MARK: Making a passkey

    private func create(_ request: Request, in webView: WKWebView, reply: @escaping @MainActor ([String: Any]) -> Void) {
        guard let challenge = request.data("challenge"), !challenge.isEmpty, let userHandle = request.data("userId"),
              (1...64).contains(userHandle.count) else { reply(["error": "NotAllowedError"]); return }
        let userName = request.string("userName"), displayName = request.string("displayName")
        let algorithms = (request.body["algorithms"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        AutofillWork.run({ PasskeyAuthenticator.all() }) { [weak webView] saved in
            guard let webView, let window = webView.window else { reply(["error": "NotAllowedError"]); return }
            let made: (Passkey, PasskeyAuthenticator.Registration)
            do {
                made = try PasskeyAuthenticator.register(origin: request.origin, rpID: request.rpID, rpName: request.string("rpName"),
                                                         userName: userName, userDisplayName: displayName, userHandle: userHandle,
                                                         challenge: challenge, algorithms: algorithms, excluding: request.ids("exclude"), existing: saved)
            } catch PasskeyAuthenticator.Problem.alreadySaved {
                reply(["error": "InvalidStateError"]); return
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
            let who = displayName.isEmpty ? userName : displayName
            alert.informativeText = (who.isEmpty ? "A passkey for \(request.rpID)" : "A passkey for \(who) on \(request.rpID)")
                + " will be kept in The Vault. You'll sign in with it instead of a password."
            alert.addButton(withTitle: replacing == nil ? "Save Passkey" : "Replace")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated {
                    guard response == .alertFirstButtonReturn else { reply(["error": "NotAllowedError"]); return }
                    let (passkey, registration) = made
                    AutofillWork.run({ () -> Bool in
                        if let replacing { PasskeyAuthenticator.delete(replacing.id) }
                        return PasskeyAuthenticator.save(passkey)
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

    private func signIn(_ request: Request, in webView: WKWebView, reply: @escaping @MainActor ([String: Any]) -> Void) {
        guard let challenge = request.data("challenge"), !challenge.isEmpty else { reply(["error": "NotAllowedError"]); return }
        let allowed = request.ids("allow")
        AutofillWork.run({ PasskeyAuthenticator.candidates(rpID: request.rpID, origin: request.origin, allowed: allowed, in: PasskeyAuthenticator.all()) }) {
            [weak webView] found in
            guard let webView, let window = webView.window else { reply(["error": "NotAllowedError"]); return }
            // None for this site: the page carries on as if Ufolio weren't there (a security key, say).
            guard !found.isEmpty else { reply(["fallback": true]); return }
            let alert = UfolioAlert()
            alert.symbol = "person.badge.key.fill"
            alert.subtitle = request.rpID
            alert.messageText = "Sign In with Your Passkey?"
            var picker: NSPopUpButton?
            if found.count == 1 {
                let who = found[0].userDisplayName.isEmpty ? found[0].userName : found[0].userDisplayName
                alert.informativeText = who.isEmpty ? "Use your passkey to sign in to \(request.rpID)." : "Sign in to \(request.rpID) as \(who)."
            } else {
                alert.informativeText = "Choose the account to sign in to \(request.rpID) with."
                let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
                popup.addItems(withTitles: found.map { $0.userName.isEmpty ? $0.userDisplayName : $0.userName })
                alert.accessoryView = popup
                picker = popup
            }
            alert.addButton(withTitle: "Sign In")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated {
                    guard response == .alertFirstButtonReturn else { reply(["error": "NotAllowedError"]); return }
                    var passkey = found[max(0, min(picker?.indexOfSelectedItem ?? 0, found.count - 1))]
                    guard let assertion = try? PasskeyAuthenticator.assert(with: passkey, origin: request.origin, rpID: request.rpID, challenge: challenge) else {
                        reply(["error": "NotAllowedError"]); return
                    }
                    passkey.lastUsed = Date()
                    AutofillWork.run({ PasskeyAuthenticator.save(passkey) }) { _ in TheVault.shared.changed() }
                    let b = PasskeyAuthenticator.base64url
                    reply(["id": b(assertion.credentialID), "clientDataJSON": b(assertion.clientDataJSON),
                           "authenticatorData": b(assertion.authenticatorData), "signature": b(assertion.signature),
                           "userHandle": b(assertion.userHandle)])
                }
            }
        }
    }

    // MARK: Helpers

    /// Still the same site in the tab (it may have moved on while The Vault was being unlocked).
    private func stillOn(_ origin: URL, _ webView: WKWebView) -> Bool {
        guard let url = webView.url else { return false }
        return url.scheme == origin.scheme && url.host?.lowercased() == origin.host?.lowercased() && url.port == origin.port
    }

    private func askToSetUp(in window: NSWindow?) {
        guard let window else { return }
        let alert = UfolioAlert()
        alert.symbol = "person.badge.key.fill"
        alert.messageText = "Set Up The Vault for Passkeys"
        alert.informativeText = "Ufolio keeps passkeys in The Vault, locked with your code and password. Set it up, then try again."
        alert.addButton(withTitle: "Set Up The Vault")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { if response == .alertFirstButtonReturn { VaultWindow.show() } }
        }
    }
}
