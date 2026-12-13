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
        guard let id = tabID(of: webView),
              let asking = Self.url(of: origin),
              let requester = PermissionRequester.make(frame: asking, top: webView.url) else {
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
        switch permissionStore.decide(kinds, for: requester) {
        case .allow: decisionHandler(.grant)
        case .deny: decisionHandler(.deny)
        case .ask(let undecided):
            let isNew = permissionQueue.enqueue(tab: id.raw, requester: requester, kinds: undecided, token: decisionHandler)
            refreshTabUI(id)   // its tab shows what's being asked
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
        for handler in permissionQueue.resolve(tab: id.raw) { handler(allow ? .grant : .deny) }
        showPermissionBar(for: id)
        refreshTabUI(id)
    }

    /// Don't Allow for everything waiting on a tab: its page is going.
    func denyPendingPermissions(tab id: TabID) {
        let handlers = permissionQueue.drain(tab: id.raw)
        guard !handlers.isEmpty else { return }
        handlers.forEach { $0(.deny) }
        if tabs.selectedID == id { hidePermissionBar() }
        refreshTabUI(id)
    }

    func denyPendingPermissions(in webView: WKWebView) {
        if let id = tabID(of: webView) { denyPendingPermissions(tab: id) }
    }

    /// The tabs with a request waiting.
    var permissionsAsking: Set<TabID> {
        Set(tabs.tabs.map(\.id).filter { permissionQueue.tabs.contains($0.raw) })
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

    /// A security origin as a URL (WebKit gives the asking frame's origin, not its address).
    private static func url(of origin: WKSecurityOrigin) -> URL? {
        var parts = URLComponents()
        parts.scheme = origin.protocol
        parts.host = origin.host
        if origin.port != 0 { parts.port = origin.port }
        return parts.url
    }
}
