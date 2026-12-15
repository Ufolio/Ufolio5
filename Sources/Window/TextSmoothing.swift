import WebKit

/// Text keeps the Mac's own smoothing on every page. Many sites ask for thinner text on Macs
/// (`-webkit-font-smoothing: antialiased`), which turns off the Mac's smoothing and leaves text
/// grey and wispy; Ufolio sets it back, as the Mac would draw it. One small style, added as each
/// page starts (frames too), out of the page's own scripts' reach.
@MainActor
enum TextSmoothing {
    private static let attached = NSHashTable<WKUserContentController>.weakObjects()

    static func attach(_ controller: WKUserContentController) {
        guard !attached.contains(controller) else { return }
        attached.add(controller)
        ContentBlocker.keep(userScript, in: controller)   // kept as Force Field sets the tab up again
    }
    private static let userScript = WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    private static let script = """
    (() => {
      const style = document.createElement("style");
      style.textContent = "*, *::before, *::after { -webkit-font-smoothing: auto !important; }";
      (document.head || document.documentElement).appendChild(style);
    })();
    """
}
