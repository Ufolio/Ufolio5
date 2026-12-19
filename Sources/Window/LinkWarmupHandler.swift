import WebKit

/// Opens the connections LinkWarmup's page script asks for (see LinkWarmup), through the tab's own network session.
@MainActor
final class LinkWarmupHandler: NSObject, WKScriptMessageHandler {
    static let shared = LinkWarmupHandler()
    private let attached = NSHashTable<WKUserContentController>.weakObjects()
    private static let preconnect = NSSelectorFromString("_preconnectToServer:")
    /// A page asking far more often than a pointer moves gets no more: at most 10 a second, everywhere.
    private var recent: [Date] = []

    func attach(_ controller: WKUserContentController) {
        guard !attached.contains(controller) else { return }
        attached.add(controller)
        controller.add(self, contentWorld: .defaultClient, name: LinkWarmup.handlerName)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard LinkWarmup.isOn, message.frameInfo.isMainFrame, let webView = message.webView,
              let text = message.body as? String, text.count <= 300,
              let url = URL(string: text), url.scheme == "https", let host = url.host, !host.isEmpty,
              host.lowercased() != webView.url?.host?.lowercased(),
              webView.responds(to: Self.preconnect) else { return }
        let now = Date()
        recent.removeAll { now.timeIntervalSince($0) > 1 }
        guard recent.count < 10 else { return }
        recent.append(now)
        webView.perform(Self.preconnect, with: url as NSURL)
    }
}
