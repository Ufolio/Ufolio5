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
        if case .found(let value) = read(type, from: file, decoder: decoder) { return value }
        return nil
    }

    /// What reading a saved file found.
    enum Saved<T> {
        /// No file yet.
        case none
        case found(T)
        /// It read but made no sense; a copy was kept, so it's safe to write over.
        case damaged
        /// It's there but couldn't be opened (locked, iCloud not ready…): don't write over it.
        case unreadable
    }

    /// As `load`, but tells "no file yet" from "a file that couldn't be opened", so a store never
    /// saves an empty list over data it just failed to read. A failed read is tried a few times.
    static func read<T: Decodable>(_ type: T.Type, from file: URL, decoder: JSONDecoder = JSONDecoder()) -> Saved<T> {
        var data: Data?
        for attempt in 0..<3 {
            if let read = try? Data(contentsOf: file) { data = read; break }
            guard FileManager.default.fileExists(atPath: file.path) else { return .none }
            // Waited for only away from the main thread: there it held every window up.
            if attempt < 2, !Thread.isMainThread { Thread.sleep(forTimeInterval: 0.05) }
        }
        guard let data else {
            NSLog("Ufolio: \(file.lastPathComponent) is there but couldn't be opened; it won't be written over")
            return .unreadable
        }
        if let value = try? decoder.decode(type, from: data) { return .found(value) }
        // Kept already, just as it is: a damaged file nothing has written over since was copied again at every launch.
        let folder = file.deletingLastPathComponent(), copies = file.deletingPathExtension().lastPathComponent + ".damaged-"
        let present = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        if present.contains(where: { $0.hasPrefix(copies) && (try? Data(contentsOf: folder.appendingPathComponent($0))) == data }) { return .damaged }
        // Its own name each time: two damaged reads in the same second named the same copy, and the second version was lost.
        let backup = file.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json")
        // No copy, no writing over it: when the copy couldn't be made (a full disk, say), the file was still
        // reported safe to replace, and the next save threw away the only copy there was.
        do { try FileManager.default.copyItem(at: file, to: backup) } catch {
            guard FileManager.default.fileExists(atPath: backup.path) else {
                NSLog("Ufolio: \(file.lastPathComponent) couldn't be read, nor a copy of it kept; it won't be written over")
                return .unreadable
            }
        }
        NSLog("Ufolio: \(file.lastPathComponent) couldn't be read; a copy was kept at \(backup.path)")
        return .damaged
    }
}
