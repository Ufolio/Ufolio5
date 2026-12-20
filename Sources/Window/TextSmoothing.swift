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
        // Kept as Force Field sets the tab up again. Left out while Smooth Text is on: its
        // `!important` rule overrode that setting on every page.
        ContentBlocker.keep(userScript, in: controller, unless: Prefs.smoothText)
    }
    private static let userScript = WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    /// Every element, but no `::before`/`::after` rule: a universal pseudo-element rule made the
    /// first style pass work out a ::before and ::after style for every element on the page
    /// (and in every frame) as it loaded. Pseudo-elements inherit their element's smoothing, so
    /// the text looks the same; only a site rule aimed at a pseudo-element itself keeps its own.
    private static let script = """
    (() => {
      const style = document.createElement("style");
      style.textContent = "* { -webkit-font-smoothing: auto !important; }";
      const root = document.head || document.documentElement;   // a frame can have neither yet
      if (root) root.appendChild(style);
    })();
    """
}
