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
              let asking = Self.url(of: frame.securityOrigin) ?? Self.url(of: origin),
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
            let isNew = permissionQueue.enqueue(tab: id.raw, requester: requester, kinds: undecided, token: decisionHandler)
            updateCapture(id)   // its tab shows what's being asked
            if isNew, tabs.selectedID == id { showPermissionBar(for: id) }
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
        for handler in permissionQueue.resolve(tab: id.raw) { handler(allow ? .grant : .deny) }
        showPermissionBar(for: id)
        updateCapture(id)
    }

    /// Don't Allow for everything waiting on a tab: its page is going (and what it was let use goes with it).
    func denyPendingPermissions(tab id: TabID) {
        permissionGrants.forget(tab: id.raw)
        let handlers = permissionQueue.drain(tab: id.raw)
        guard !handlers.isEmpty else { return }
        handlers.forEach { $0(.deny) }
        if tabs.selectedID == id { hidePermissionBar() }
        updateCapture(id)
    }

    func denyPendingPermissions(in webView: WKWebView) {
        if let id = tabID(of: webView) { denyPendingPermissions(tab: id) }
    }

    /// The window is closing: Don't Allow for every request still waiting, on every tab.
    func denyAllPendingPermissions() {
        permissionQueue.drainAll().forEach { $0(.deny) }
    }

    /// Shows the request waiting on `id` (the selected tab), or takes the bar away.
    func showPermissionBar(for id: TabID) {
        guard tabs.selectedID == id, let (requester, kinds) = permissionQueue.current(tab: id.raw) else {
            hidePermissionBar()
            return
        }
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
        if tabs.selectedID == id { captureCapsule.show(capture) }
    }

    /// The tab in front changed: the capsule follows it.
    func updateCaptureCapsule() {
        captureCapsule.show(tabs.tabs.first { $0.id == tabs.selectedID }?.capture ?? .none)
    }

    /// The capsule's menu: who is using what, Stop for each, and Always Deny for the site (the
    /// frames actually let in, an embedded call included).
    private func showStopMenu(under capsule: CaptureCapsule) {
        guard let webView = selectedWebView, let id = tabs.selectedID else { return }
        let cameraOn = webView.cameraCaptureState != .none, microphoneOn = webView.microphoneCaptureState != .none
        guard cameraOn || microphoneOn else { return }
        let granted = permissionGrants.requesters(tab: id.raw)
        let denying = granted.isEmpty ? webView.url.flatMap { PermissionRequester.make(frame: $0, top: nil) }.map { [$0] } ?? [] : granted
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
        // Hangs just under the capsule (its view isn't flipped: y 0 is its bottom edge).
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: capsule)
    }

    /// A security origin as a URL (WebKit gives the asking frame's origin, not its address).
    private static func url(of origin: WKSecurityOrigin) -> URL? {
        var parts = URLComponents()
        parts.scheme = origin.protocol
        parts.host = origin.host
        if origin.port != 0 { parts.port = origin.port }
        return parts.url
    }
}
