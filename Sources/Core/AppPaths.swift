import Foundation

/// Where Ufolio keeps its files: Ufolio2's folder, so an update finds everything where it was.
/// A copy with a different bundle ID (a test build) gets its own folder and never touches real data.
enum AppPaths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let id = Bundle.main.bundleIdentifier ?? ""
        let name = id == "com.danxharvard.hushbrowser" || id.isEmpty ? "Hush Browser" : "Hush Browser (\(id))"
        let folder = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// Reads a saved JSON file. If it exists but can't be read, a copy is kept beside it first,
    /// so a damaged file never quietly costs anyone their data.
    static func load<T: Decodable>(_ type: T.Type, from file: URL, decoder: JSONDecoder = JSONDecoder()) -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let value = try? decoder.decode(type, from: data) { return value }
        let backup = file.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.copyItem(at: file, to: backup)
        NSLog("Ufolio: \(file.lastPathComponent) couldn't be read; a copy was kept at \(backup.path)")
        return nil
    }
}
