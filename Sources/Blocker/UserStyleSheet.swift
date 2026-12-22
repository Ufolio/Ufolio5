import Foundation
import WebKit

@MainActor
enum UserStyleSheet {
    /// Settings › Advanced › Style sheet: your own CSS file on every page.
    /// Read from the file once, and again only when you choose another or edit it.
    private static var sheetCache: (key: String, script: WKUserScript?)?
    /// The file looked at for changes at most every 2 seconds: every tab is set up again at once now and then (a
    /// setting changed, a list updated), and each one asked the disk for the file's date on the main thread (a file
    /// on a network or iCloud drive can take seconds to answer).
    private static var lookedAt: (path: String, at: TimeInterval)?

    static func script() -> WKUserScript? {
        let path = Prefs.string(Prefs.styleSheet)
        guard !path.isEmpty else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        if let sheetCache, let lookedAt, lookedAt.path == path, now - lookedAt.at < 2 { return sheetCache.script }
        lookedAt = (path, now)
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        if let sheetCache, sheetCache.key == key { return sheetCache.script }
        let script = makeStyleSheet(path)
        sheetCache = (key, script)
        return script
    }

    /// Settings › Advanced › Smooth text on websites: web text drawn with thin grayscale smoothing (as Apple's
    /// own sites ask for), instead of the heavier "font smoothing" stroke. One CSS property set
    /// once as the page starts, inherited by everything: nothing runs afterwards, so it costs
    /// nothing while you scroll. A site that sets its own smoothing keeps it (its rules come later).
    /// A frame with no document element yet (one being written by its page) is left alone: the script threw there,
    /// an error in the page's own console.
    static let smoothText = WKUserScript(
        source: "(()=>{const r=document.documentElement;if(!r)return;const s=document.createElement('style');s.id='ufolio-smooth-text';s.textContent='html{-webkit-font-smoothing:antialiased;-moz-osx-font-smoothing:grayscale}';r.appendChild(s)})()",
        injectionTime: .atDocumentStart, forMainFrameOnly: false)

    private static func makeStyleSheet(_ path: String) -> WKUserScript? {
        // Not every editor saves as UTF-8: one accented letter in a comment, and the whole sheet was silently not used.
        guard let css = (try? String(contentsOfFile: path, encoding: .utf8)) ?? (try? String(contentsOfFile: path, encoding: .isoLatin1)),
              let json = try? JSONSerialization.data(withJSONObject: [css]),
              let literal = String(data: json, encoding: .utf8) else { return nil }
        // A site that allows no styles written in a page left the element without a sheet: it's then given one made by script.
        let source = "(()=>{const r=document.head||document.documentElement;if(!r)return;const s=document.createElement('style');s.textContent=\(literal)[0];r.appendChild(s);if(!s.sheet)try{const c=new CSSStyleSheet();c.replaceSync(s.textContent);document.adoptedStyleSheets=[...document.adoptedStyleSheets,c]}catch(e){}})()"
        // At the start, so your style is there for the first paint (at the end it flashed in after the page was drawn).
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }
}
