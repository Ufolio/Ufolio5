import Foundation
import WebKit

@MainActor
enum UserStyleSheet {
    /// Settings › Advanced › Style sheet: your own CSS file on every page.
    /// Read from the file once, and again only when you choose another or edit it.
    private static var sheetCache: (key: String, script: WKUserScript?)?

    static func script() -> WKUserScript? {
        let path = Prefs.string(Prefs.styleSheet)
        guard !path.isEmpty else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)|\(modified)"
        if let sheetCache, sheetCache.key == key { return sheetCache.script }
        let script = makeStyleSheet(path)
        sheetCache = (key, script)
        return script
    }

    private static func makeStyleSheet(_ path: String) -> WKUserScript? {
        guard let css = try? String(contentsOfFile: path, encoding: .utf8),
              let json = try? JSONSerialization.data(withJSONObject: [css]),
              let literal = String(data: json, encoding: .utf8) else { return nil }
        let source = "(()=>{const s=document.createElement('style');s.textContent=\(literal)[0];(document.head||document.documentElement).appendChild(s)})()"
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }
}
