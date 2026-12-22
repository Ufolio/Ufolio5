import AppKit
import WebKit

/// Camera and microphone: WebKit asks the window, the window answers from what you've decided
/// (Settings › Websites) or asks you in the frosted bar over the page. Every request WebKit
/// hands over is answered exactly once: by you, by a saved answer, or with Don't Allow when its
/// page goes (it navigated, its tab closed or went to sleep).
extension BrowserWindowController {
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        // WebKit hands over the top page's origin; the frame that asked is the requester, so a
        // camera request from an embedded frame isn't shown, or remembered, as the page's own.
        guard let id = tabID(of: webView),
              // A sandboxed frame has no origin of its own: it's refused (it was taken for the page, and got the
              // camera you'd allowed the page).
              let asking = frame.securityOrigin.address,
              // A frame in a page with no address (a pop-up a script wrote) isn't its site asking on its own.
              frame.isMainFrame || committedURL(webView) != nil,
              let requester = PermissionRequester.make(frame: asking, top: committedURL(webView)) else {
            decisionHandler(.deny)
            return
        }
        let kinds: Set<PermissionKind> = switch type {
        case .camera: [.camera]
        case .microphone: [.microphone]
        case .cameraAndMicrophone: [.camera, .microphone]
        @unknown default: []
        }
        guard !kinds.isEmpty else { decisionHandler(.deny); return }
        switch permissionStore.decide(kinds, for: requester).checked(kinds: kinds, macDenied: PermissionBarHost.macDenied(kinds)) {
        case .allow:
            permissionGrants.record(tab: id.raw, requester)
            decisionHandler(.grant)
        case .deny: decisionHandler(.deny)
        case .ask(let undecided):
            if refusedOnPage(tab: id, requester) { decisionHandler(.deny); return }
            guard let isNew = enqueuePermission(tab: id, requester: requester, kinds: undecided, token: decisionHandler) else { return }
            updateCapture(id)   // its tab shows what's being asked
            if isNew, frontID == id { showPermissionBar(for: id) }
        }
    }

    /// How many WebKit answers a tab may have waiting on the bar; past it a page asking in a loop
    /// is refused straight away rather than piling up handlers (and memory) until you answer.
    private static let permissionWaitLimit = 16
    private static var permissionsWaiting: [UUID: Int] = [:]

    /// Queues `token` behind the bar, counted per tab; nil once the tab is at the limit, when it's answered at once
    /// (`refused`, or Don't Allow). The count drops when the token is answered, however that happens.
    func enqueuePermission(tab id: TabID, requester: PermissionRequester, kinds: Set<PermissionKind>,
                           refused: (@MainActor () -> Void)? = nil,
                           token: @escaping @MainActor (WKPermissionDecision) -> Void) -> Bool? {
        let tab = id.raw
        guard Self.permissionsWaiting[tab, default: 0] < Self.permissionWaitLimit else {
            if let refused { refused() } else { token(.deny) }
            return nil
        }
        Self.permissionsWaiting[tab, default: 0] += 1
        return permissionQueue.enqueue(tab: tab, requester: requester, kinds: kinds) { decision in
            let left = (Self.permissionsWaiting[tab] ?? 1) - 1
            Self.permissionsWaiting[tab] = left > 0 ? left : nil
            token(decision)
        }
    }

    /// Your answer to the request showing on a tab. Remembered for the site when `remember`,
    /// otherwise only this request gets it. Then the next request waiting there, if any.
    func answerPermission(tab id: TabID, allow: Bool, remember: Bool) {
        guard let (requester, kinds) = permissionQueue.current(tab: id.raw) else { return }
        if remember {
            for kind in kinds { permissionStore.set(allow ? .allow : .deny, kind, for: requester) }
        }
        if allow { permissionGrants.record(tab: id.raw, requester) }
        // Turned down just for now (Esc, or Remember off): not asked again by this page. Its script asking again at once
        // put the bar straight back after every Don't Allow, for as long as you stayed. (Not when it was macOS saying no:
        // turned on in System Settings, the page's next ask should come to you.)
        if !allow, !remember, PermissionBarHost.macDenied(kinds).isEmpty { Self.refusals[id.raw, default: []].insert(requester) }
        for handler in permissionQueue.resolve(tab: id.raw) { handler(allow ? .grant : .deny) }
        // Remembered: what else that covers isn't asked again (camera and microphone, then the microphone alone).
        while remember, let (next, asked) = permissionQueue.current(tab: id.raw) {
            let verdict = permissionStore.decide(asked, for: next).checked(kinds: asked, macDenied: PermissionBarHost.macDenied(asked))
            guard verdict == .allow || verdict == .deny else { break }
            if verdict == .allow { permissionGrants.record(tab: id.raw, next) }
            for handler in permissionQueue.resolve(tab: id.raw) { handler(verdict == .allow ? .grant : .deny) }
        }
        showPermissionBar(for: id)
        updateCapture(id)
    }

    /// Don't Allow for everything waiting on a tab: its page is going (and what it was let use goes with it).
    func denyPendingPermissions(tab id: TabID) {
        permissionGrants.forget(tab: id.raw)
        Self.refusals[id.raw] = nil   // a new page (or none) asks afresh
        let handlers = permissionQueue.drain(tab: id.raw)
        guard !handlers.isEmpty else { return }
        handlers.forEach { $0(.deny) }
        if frontID == id { hidePermissionBar() }
        updateCapture(id)
    }

    func denyPendingPermissions(in webView: WKWebView) {
        if let id = tabID(of: webView) { denyPendingPermissions(tab: id) }
    }

    /// The window is closing: Don't Allow for every request still waiting, on every tab.
    func denyAllPendingPermissions() {
        permissionQueue.drainAll().forEach { $0(.deny) }
        for tab in tabs.tabs { Self.refusals[tab.id.raw] = nil }
    }

    /// Who you've said Don't Allow to (just for now) on each tab's current page.
    private static var refusals: [UUID: Set<PermissionRequester>] = [:]

    /// Turned down on this page already: refused without asking again.
    func refusedOnPage(tab id: TabID, _ requester: PermissionRequester) -> Bool {
        Self.refusals[id.raw]?.contains(requester) == true
    }

    /// Shows the request waiting on `id` (the page in front), or takes the bar away.
    func showPermissionBar(for id: TabID) {
        guard frontID == id, let (requester, kinds) = permissionQueue.current(tab: id.raw) else {
            hidePermissionBar()
            return
        }
        _ = notices   // made first: it passes on how much of each side a panel has
        permissionBar.keepClear(left: container.roomOnLeft, right: container.roomOnRight)
        permissionBar.show(requester, kinds: kinds)
    }

    func hidePermissionBar() {
        permissionBar.hide()
    }

    // MARK: In use

    /// The red capsule in the address field, for the tab in front.
    func makeCaptureCapsule() -> CaptureCapsule {
        let capsule = CaptureCapsule()
        capsule.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([capsule.heightAnchor.constraint(equalToConstant: CaptureCapsule.height), capsule.width])
        capsule.onClick = { [weak self] capsule in self?.showStopMenu(under: capsule) }
        return capsule
    }

    /// What a tab is using or asking for, on its tab and (in front) in the address field.
    func updateCapture(_ id: TabID) {
        let webView = container.webView(for: id)
        let capture = TabCapture.mark(cameraOn: webView.map { $0.cameraCaptureState != .none } ?? false,
                                      microphoneOn: webView.map { $0.microphoneCaptureState != .none } ?? false,
                                      asking: permissionQueue.current(tab: id.raw)?.1 ?? [])
        if tabs.tabs.first(where: { $0.id == id })?.capture != capture {
            tabs.update(id) { $0.capture = capture }
            refreshTabUI(id)
        }
        if frontID == id { captureCapsule.show(capture) }
    }

    /// The tab in front changed: the capsule follows it.
    func updateCaptureCapsule() {
        captureCapsule.show(tabs.tabs.first { $0.id == frontID }?.capture ?? .none)
    }

    /// The capsule's menu: who is using what, Stop for each, and Always Deny for the site (the
    /// frames actually let in, an embedded call included).
    private func showStopMenu(under capsule: CaptureCapsule) {
        guard let webView = frontWebView, let id = frontID else { return }
        let cameraOn = webView.cameraCaptureState != .none, microphoneOn = webView.microphoneCaptureState != .none
        guard cameraOn || microphoneOn else { return }
        let granted = permissionGrants.requesters(tab: id.raw)
        let denying = granted.isEmpty ? committedURL(webView).flatMap { PermissionRequester.make(frame: $0, top: nil) }.map { [$0] } ?? [] : granted
        let menu = NSMenu()
        if let who = denying.first?.displayName,
           let using = TabCapture.mark(cameraOn: cameraOn, microphoneOn: microphoneOn, asking: []).label {
            let header = NSMenuItem(title: "\(who) is \(using.prefix(1).lowercased())\(using.dropFirst())", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(.separator())
        }
        if cameraOn { menu.addItem(ActionMenuItem(title: "Stop Camera") { webView.setCameraCaptureState(.none) }) }
        if microphoneOn { menu.addItem(ActionMenuItem(title: "Stop Microphone") { webView.setMicrophoneCaptureState(.none) }) }
        if !denying.isEmpty {
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem(title: "Always Deny for This Site") { [weak self] in
                for requester in denying {
                    for kind in [PermissionKind.camera, .microphone] { self?.permissionStore.set(.deny, kind, for: requester) }
                }
                webView.setCameraCaptureState(.none)
                webView.setMicrophoneCaptureState(.none)
            })
        }
        GlideMenu.show(menu, from: capsule)
    }
}
