import Foundation

/// Names for downloaded files.
enum DownloadNames {
    /// The site's name for the file, with nothing that could reach outside the Downloads folder
    /// or hide it ("../", "/", ":", a leading dot), and never empty.
    static func safe(_ suggested: String) -> String {
        var name = (suggested as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = "Download" }
        // Long names: keep the end (the extension) and stay within what the disk allows.
        if name.utf8.count > 200 {
            let ext = (name as NSString).pathExtension
            let stem = String((name as NSString).deletingPathExtension.prefix(150))
            name = ext.isEmpty ? stem : "\(stem).\(ext)"
        }
        return name
    }

    /// "report.pdf", then "report 2.pdf", "report 3.pdf"… as the Finder numbers copies.
    static func free(_ name: String, in folder: URL, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let first = folder.appending(path: name)
        guard exists(first) else { return first }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for n in 2...9_999 {
            let candidate = folder.appending(path: ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            if !exists(candidate) { return candidate }
        }
        return folder.appending(path: "\(UUID().uuidString)-\(name)")
    }
}
