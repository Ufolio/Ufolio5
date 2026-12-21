import Foundation

/// Names for downloaded files.
enum DownloadNames {
    /// The marks that turn text round.
    private static let bidiMarks: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]

    /// The joiners: kept, as they hold emoji (a family, a flag) and the letters of many scripts together.
    private static let joiners: Set<UInt32> = [0x200C, 0x200D]

    /// The site's name for the file, with nothing that could reach outside the Downloads folder
    /// or hide it ("../", "/", ":", a leading dot), and never empty.
    static func safe(_ suggested: String) -> String {
        var scalars = String.UnicodeScalarView()
        // Control and invisible format characters go, but not the joiners (they were taken out too, and split emoji
        // and words in Persian, Hindi and more).
        scalars.append(contentsOf: (suggested as NSString).lastPathComponent.unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) || joiners.contains($0.value) })
        var name = String(scalars)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            // Nor a line or paragraph separator: it put the rest of the name on a line of its own, out of sight where a
            // name gets one line ("photo.jpg\u{2028}.command" read "photo.jpg").
            .components(separatedBy: .newlines).joined(separator: " ")
            // Nor the marks that turn text round: "invoice\u{202E}fdp.exe" showed as "invoiceexe.pdf".
            .filter { !$0.unicodeScalars.contains { bidiMarks.contains($0.value) } }
            // Runs of spaces (of any kind) become one: "invoice.pdf", 80 spaces, ".command" read "invoice.pdf …" where
            // a long name is cut in the middle, the real ending out of sight.
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Space after the dots goes too: ". report.pdf" was saved as " report.pdf".
        while name.hasPrefix(".") { name.removeFirst(); name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        if name.isEmpty { name = "Download" }
        // Long names: keep the end (the extension) and stay within what the disk allows (255 bytes,
        // which Chinese or Japanese names reach in far fewer characters), cut between characters.
        if name.utf8.count > 200 {
            var ext = (name as NSString).pathExtension
            var stem = (name as NSString).deletingPathExtension
            if ext.utf8.count > 20 { ext = ""; stem = name }   // too long to be a real extension
            var kept = "", bytes = 0
            for character in stem {
                bytes += character.utf8.count
                if bytes > 150 - ext.utf8.count { break }
                kept.append(character)
            }
            // A first character longer than the room left (a letter carrying hundreds of accents) left nothing before
            // the dot: the file was saved hidden (".command"), or with no name at all.
            if kept.isEmpty { kept = "Download" }
            name = ext.isEmpty ? kept : "\(kept).\(ext)"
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
