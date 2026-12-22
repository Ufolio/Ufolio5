import AppKit
import WebKit

/// What a page asks of you: choosing files to upload, its alert, confirm and prompt boxes, and a
/// site's own sign-in. Each is a sheet on the window, headed with the site's name so you know who
/// is asking (as Safari's), and each answers the page once, even if the window closes first.
extension BrowserWindowController {
    /// `<input type="file">`: the Mac's open panel.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        guard let window, isShowing(webView) else { return completionHandler(nil) }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        panel.message = "Choose a file for \(Self.asker(frame))"
        DialogGuard.track(panel, for: webView)
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                // Taken down with its tab (as the page's boxes are), the files go nowhere: it stayed up over the next
                // tab, and what you then picked, thinking it was for that site, went to the page that had closed.
                let ours = DialogGuard.untrack(panel, for: webView)
                completionHandler(response == .OK && ours ? panel.urls : nil)
            }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        guard let window, isShowing(webView), !DialogGuard.isSilenced(webView) else { return DialogGuard.unshown(webView) { completionHandler() } }
        let alert = Self.pageAlert(message, from: frame, in: webView)
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window) { _ in
            MainActor.assumeIsolated { DialogGuard.answered(alert, in: webView); completionHandler() }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        guard let window, isShowing(webView), !DialogGuard.isSilenced(webView) else { return DialogGuard.unshown(webView) { completionHandler(false) } }
        let alert = Self.pageAlert(message, from: frame, in: webView)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                DialogGuard.answered(alert, in: webView)
                completionHandler(response == .alertFirstButtonReturn)
            }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        guard let window, isShowing(webView), !DialogGuard.isSilenced(webView) else { return DialogGuard.unshown(webView) { completionHandler(nil) } }
        let alert = Self.pageAlert(prompt, from: frame, in: webView)
        // Cut short as the message is: a page could hand over millions of characters, and laying them out in the field
        // held up every window.
        let field = NSTextField(string: String((defaultText ?? "").prefix(2_000)))
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                DialogGuard.answered(alert, in: webView)
                completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
            }
        }
    }

    /// A site's own sign-in (a name and password the server asks for): you type them in a sheet.
    /// Everything else (certificates and the like) is left to WebKit, as before.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM].contains(method),
              challenge.previousFailureCount < 3, let window,
              // Only for the page you're looking at: a tab in the background can't put a sign-in
              // over another site.
              isShowing(webView) else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let host = challenge.protectionSpace.host
        let page = webView.url?.host() ?? ""
        // One sign-in at a time: a page asking again and again (or for every picture) stacked
        // sheet on sheet. And something else on the page asks only once per page.
        guard DialogGuard.maySignIn(in: webView, host: host, page: page, retry: challenge.previousFailureCount > 0) else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        let alert = UfolioAlert()
        alert.messageText = "Sign in to \(host)"
        // The page's icon only when it's the page's own sign-in: "Sign in to tracker.example" came with your bank's icon.
        alert.icon = host.lowercased() == page.lowercased() ? Favicons.shared.icon(for: webView.url) : nil
        alert.symbol = "key.fill"
        // Asked for by something else on the page (a picture, a frame): say which site you're on.
        let asking = !page.isEmpty && page != host ? "You’re on \(page). " : ""
        alert.informativeText = asking + (challenge.previousFailureCount > 0
            ? "That name or password wasn’t right. Try again."
            : challenge.protectionSpace.receivesCredentialSecurely
                ? "This site needs your name and password."
                : "This site needs your name and password. Your password will be sent unencrypted.")
        let name = NSTextField(string: challenge.proposedCredential?.user ?? "")
        name.placeholderString = "Name"
        let password = NSSecureTextField(string: "")
        password.placeholderString = "Password"
        let stack = NSStackView(views: [name, password])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 56)
        for field in [name, password] { field.widthAnchor.constraint(equalToConstant: 260).isActive = true }
        alert.accessoryView = stack
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name.stringValue.isEmpty ? name : password
        DialogGuard.track(alert, for: webView)
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                DialogGuard.signInAnswered(alert, in: webView)
                guard response == .alertFirstButtonReturn else { return completionHandler(.cancelAuthenticationChallenge, nil) }
                completionHandler(.useCredential, URLCredential(user: name.stringValue, password: password.stringValue, persistence: .forSession))
            }
        }
    }

    /// A page's first download goes ahead, as you'd expect from a click. If the same page starts
    /// more before you leave it, you're asked once whether that site may download files (as
    /// Safari asks): a page can't fill your Downloads folder by itself. A tab in the background
    /// gets no more than its first.
    func mayDownload(from webView: WKWebView, _ answer: @escaping @MainActor (Bool) -> Void) {
        // The page on screen's, not the file's (or a site it's on its way to): the box named that one, and its yes counted.
        let address = committedURL(webView), site = address?.host() ?? ""
        guard DownloadGate.counts(webView) else { return answer(true) }
        if downloadSites.contains(site) { return answer(true) }
        guard let window, isShowing(webView), window.attachedSheet == nil, !UfolioAlert.isShowing(over: window) else { return answer(false) }
        let alert = UfolioAlert()
        alert.messageText = "Allow more downloads?"
        alert.subtitle = site.isEmpty ? nil : site
        alert.icon = Favicons.shared.icon(for: address)
        alert.symbol = "arrow.down"
        alert.informativeText = "This page is trying to download another file."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don’t Allow")
        DialogGuard.track(alert, for: webView)
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                DialogGuard.untrack(alert, for: webView)
                let yes = response == .alertFirstButtonReturn
                // Not remembered for a page with no site (about:blank, a pop-up written by script): "" stood for every
                // such page, so one yes let them all download freely.
                if yes, !site.isEmpty { self?.downloadSites.insert(site) }
                answer(yes)
            }
        }
    }

    /// Only the page you're looking at may put up a box (a tab in the background answers "no").
    private func isShowing(_ webView: WKWebView) -> Bool {
        guard let id = tabID(of: webView) else { return false }
        return tabs.isOnScreen(id)
    }

    /// Who's asking: the frame's site. One with none (a sandboxed frame, a data: one) is named as the frame
    /// it is: called "this page", a frame of anyone's could speak with the voice of the site you're on.
    private static func asker(_ frame: WKFrameInfo) -> String {
        let host = frame.securityOrigin.host
        return !host.isEmpty ? host : frame.isMainFrame ? "this page" : "a frame on this page"
    }

    private static func pageAlert(_ message: String, from frame: WKFrameInfo, in webView: WKWebView) -> UfolioAlert {
        let alert = UfolioAlert()
        let host = frame.securityOrigin.host
        // The page's icon only beside the page's own words: a frame of another site's (an ad) spoke under your bank's icon.
        let address = DialogGuard.address(of: webView)
        alert.icon = frame.isMainFrame || host == address?.host ? Favicons.shared.icon(for: address) : nil
        alert.symbol = "text.bubble.fill"
        alert.messageText = !host.isEmpty ? "\(host) says" : frame.isMainFrame ? "This page says" : "A frame on this page says"
        alert.informativeText = String(message.prefix(2_000))   // a page can't fill the screen with text
        DialogGuard.offerSilence(on: alert, for: webView)
        DialogGuard.track(alert, for: webView)
        return alert
    }
}

/// How many downloads each page has started since it arrived.
@MainActor
enum DownloadGate {
    private static var started: [ObjectIdentifier: Int] = [:]
    /// When each tab last downloaded something.
    private static var last: [ObjectIdentifier: Date] = [:]
    /// A new page's first download is free only if the tab hasn't downloaded within this long.
    static let cooling: TimeInterval = 60

    /// One more from this page: true if it isn't its first.
    static func counts(_ webView: WKWebView) -> Bool {
        let id = ObjectIdentifier(webView)
        started[id, default: 0] += 1
        last[id] = Date()
        return started[id, default: 0] > 1
    }
    /// A new page in the tab starts its count afresh, unless the tab downloaded only a moment ago: a page that
    /// downloads as it loads and then sends itself on (a redirect, `location = …`, a meta refresh) got a fresh
    /// free download each time round, and filled the Downloads folder without a single question.
    static func arrived(_ webView: WKWebView) {
        let id = ObjectIdentifier(webView)
        if let when = last[id], Date().timeIntervalSince(when) < cooling { return }
        started[id] = nil
    }
    static func forget(_ webView: WKWebView) {
        started[ObjectIdentifier(webView)] = nil
        last[ObjectIdentifier(webView)] = nil
    }
}

/// A page that keeps putting up boxes (an alert in a loop, to hold the window): from the third
/// in a short while, each box offers to stop them, as Safari's does. Stopped, the page's boxes
/// answer themselves until you go to another site.
@MainActor
enum DialogGuard {
    private static var recent: [ObjectIdentifier: [Date]] = [:]
    private static var silenced: [ObjectIdentifier: String] = [:]
    private static let window: TimeInterval = 10

    static func isSilenced(_ webView: WKWebView) -> Bool {
        guard let stopped = silenced[ObjectIdentifier(webView)] else { return false }
        if stopped == site(of: webView) { return true }
        silenced[ObjectIdentifier(webView)] = nil   // you've gone somewhere else
        return false
    }

    static func offerSilence(on alert: UfolioAlert, for webView: WKWebView) {
        let now = Date()
        let times = (recent[ObjectIdentifier(webView)] ?? []).filter { now.timeIntervalSince($0) < window } + [now]
        recent[ObjectIdentifier(webView)] = times
        guard times.count >= 3 else { return }
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t let this page show more messages"
    }

    static func answered(_ alert: UfolioAlert, in webView: WKWebView) {
        untrack(alert, for: webView)
        guard alert.showsSuppressionButton, alert.suppressionButton?.state == .on else { return }
        silenced[ObjectIdentifier(webView)] = site(of: webView)
    }

    /// Each page's boxes, up or waiting their turn.
    private static var boxes: [ObjectIdentifier: [UfolioAlert]] = [:]

    static func track(_ alert: UfolioAlert, for webView: WKWebView) { boxes[ObjectIdentifier(webView), default: []].append(alert) }

    static func untrack(_ alert: UfolioAlert, for webView: WKWebView) {
        boxes[ObjectIdentifier(webView)]?.removeAll { $0 === alert }
        if boxes[ObjectIdentifier(webView)]?.isEmpty == true { boxes[ObjectIdentifier(webView)] = nil }
    }

    /// Each page's file chooser, while it's up.
    private static var panels: [ObjectIdentifier: NSOpenPanel] = [:]

    static func track(_ panel: NSOpenPanel, for webView: WKWebView) { panels[ObjectIdentifier(webView)] = panel }

    /// True when the chooser was still the page's (not taken down as its tab closed).
    @discardableResult
    static func untrack(_ panel: NSOpenPanel, for webView: WKWebView) -> Bool {
        guard panels[ObjectIdentifier(webView)] === panel else { return false }
        panels[ObjectIdentifier(webView)] = nil
        return true
    }

    /// A web view closed. Its boxes go with it, answered no (a box left up from a tab you'd closed, the way out of a
    /// page that keeps asking, stayed over the next tab, and a sign-in or a prompt there seemed to be that tab's).
    static func forget(_ webView: WKWebView) {
        // Those waiting first: the one up, answered first, put the next one up for a moment before it went too.
        let all = boxes.removeValue(forKey: ObjectIdentifier(webView)) ?? []
        for alert in all.filter({ !$0.isUp }) + all.filter(\.isUp) {
            alert.suppressionButton?.state = .off   // not a choice made for some later page
            alert.cancel()
        }
        if let panel = panels.removeValue(forKey: ObjectIdentifier(webView)) {
            panel.sheetParent?.endSheet(panel, returnCode: .cancel)
        }
        recent[ObjectIdentifier(webView)] = nil
        silenced[ObjectIdentifier(webView)] = nil
        unshownTimes[ObjectIdentifier(webView)] = nil
        signingIn.remove(ObjectIdentifier(webView))
        otherSignIn[ObjectIdentifier(webView)] = nil
    }

    /// When each tab's boxes were last answered without being shown.
    private static var unshownTimes: [ObjectIdentifier: [Date]] = [:]

    /// Answers a box that isn't shown (silenced, or a tab out of sight). At once, unless the page
    /// is asking in a loop: then a quarter of a second later, as answering at once let it spin,
    /// keeping Ufolio busy with nothing on screen.
    static func unshown(_ webView: WKWebView, _ reply: @escaping @MainActor () -> Void) {
        let id = ObjectIdentifier(webView), now = Date()
        let times = ((unshownTimes[id] ?? []).filter { now.timeIntervalSince($0) < 2 } + [now]).suffix(20)
        unshownTimes[id] = Array(times)
        guard times.count > 5 else { return reply() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { reply() } }
    }

    /// Tabs with a sign-in sheet up.
    private static var signingIn: Set<ObjectIdentifier> = []
    /// The page on which something other than the page itself last asked you to sign in, and what asked.
    private static var otherSignIn: [ObjectIdentifier: (page: String, host: String)] = [:]

    /// Whether a sign-in may be shown now: not while one is up on the tab, and, for something
    /// else on the page (`host` isn't the page's), only the first time on that page (and its
    /// retries, after a wrong password).
    static func maySignIn(in webView: WKWebView, host: String, page: String, retry: Bool) -> Bool {
        let id = ObjectIdentifier(webView)
        guard !signingIn.contains(id) else { return false }
        if !page.isEmpty, host.lowercased() != page.lowercased() {
            if let asked = otherSignIn[id], asked.page == page, !(retry && asked.host == host) { return false }
            otherSignIn[id] = (page, host)
        }
        signingIn.insert(id)
        return true
    }

    static func signInAnswered(_ alert: UfolioAlert, in webView: WKWebView) {
        signingIn.remove(ObjectIdentifier(webView))
        untrack(alert, for: webView)
    }

    /// The page on screen's address, not one it's on its way to: a page sending itself to your bank spoke under the
    /// bank's icon, and began its messages again once you'd stopped them.
    static func address(of webView: WKWebView) -> URL? {
        BrowserWindowController.owning(webView)?.committedURL(webView) ?? webView.url
    }

    private static func site(of webView: WKWebView) -> String { address(of: webView)?.host() ?? "" }
}
