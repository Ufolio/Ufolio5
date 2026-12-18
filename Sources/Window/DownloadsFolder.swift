import AppKit
import Combine

/// Settings › General › Save downloads to: where DownloadCenter puts a new download. The
/// Downloads folder, a folder you chose (its path: Ufolio isn't sandboxed, so no security-scoped
/// bookmark is needed), or a save panel for each one.
@MainActor
enum DownloadsFolder {
    /// The Mac's Downloads folder.
    static var systemDownloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads")
    }

    static var location: DownloadLocation { DownloadLocation(stored: Prefs.string(Prefs.downloadsFolder)) }

    /// The folder you chose while it's there (a disk that's been ejected isn't), else Downloads.
    static var folder: URL {
        if case .folder(let path) = location, isFolder(path) { return URL(fileURLWithPath: path, isDirectory: true) }
        return systemDownloads
    }

    static func isFolder(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    /// Where a download named `name` (already made safe) goes, or nil if you cancelled the save
    /// panel (the download then stops).
    /// `shown`: whether the tab the download came from is the one on screen.
    static func destination(for name: String, window: NSWindow?, shown: Bool = true) async -> URL? {
        DownloadAutoRemover.start()
        // Nor a name a download under way has taken: two of "report.pdf" started together both picked "report.pdf"
        // (the file isn't there until it starts writing), and the second failed.
        // Nor a stopped or failed one's, which still owns its name: Clear bins its part-file by that name, and
        // binned a new, whole "report.pdf" that had taken it once the part-file had gone.
        let taken = Set(DownloadCenter.shared.items.filter { $0.state != .done }.compactMap { $0.file.map(key) })
        guard location == .ask else {
            return DownloadNames.free(name, in: folder) { FileManager.default.fileExists(atPath: $0.path) || taken.contains(key($0)) }
        }
        // A tab in the background doesn't put a save box over the page you're on (it read as that site asking:
        // "Statement.pdf.command" over your bank). It stops instead, and Resume in Downloads asks again.
        guard shown else { return nil }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = systemDownloads
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let answer: NSApplication.ModalResponse
        if let window, window.isVisible, window.attachedSheet == nil {
            answer = await withCheckedContinuation { done in panel.beginSheetModal(for: window) { done.resume(returning: $0) } }
        } else {
            answer = panel.runModal()
        }
        guard answer == .OK, let url = panel.url else { return nil }
        // Read again now you've answered: a download saved from another window while this box was up holds its name
        // too, and Replace binned the file it had started writing.
        let takenNow = Set(DownloadCenter.shared.items.filter { $0.state != .done }.compactMap { $0.file.map(key) })
        let free = {
            DownloadNames.free(url.lastPathComponent, in: url.deletingLastPathComponent()) {
                FileManager.default.fileExists(atPath: $0.path) || takenNow.contains(key($0))
            }
        }
        // A name another download in the list holds (one still writing, or stopped): never replaced, a
        // number added instead. Replacing binned a file WebKit was still writing.
        if takenNow.contains(key(url)) { return free() }
        // The panel asked whether to replace a file already there: it goes to the Bin (never
        // deleted outright), as WebKit won't write over it. A disk with no Bin (a network drive, a stick):
        // saved under a free name instead (the download failed).
        if FileManager.default.fileExists(atPath: url.path) {
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch { return free() }
        }
        return url
    }

    /// A file's path as the Mac's disks compare names: "Report.pdf" and "report.pdf" (or an accent written either
    /// way) are one file, and two downloads given them both wrote to it.
    private static func key(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Settings' "Other…": a folder chosen in an open panel, or nil if cancelled.
    static func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where Ufolio saves downloads."
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.standardizedFileURL.path
    }
}

/// Settings › General › Remove download items: finished downloads leave the list (their files
/// stay) a day after they ended, or as Ufolio quits. Manually leaves them until you click Clear.
/// Starts with the first download, as there's nothing to remove before it.
@MainActor
enum DownloadAutoRemover {
    private static var started = false
    /// When each item was first seen ended (DownloadItem doesn't keep the time).
    private static var endedAt: [UUID: Date] = [:]
    private static var watch: AnyCancellable?
    private static var timer: Timer?
    private static var quitWatch: NSObjectProtocol?

    static func start() {
        guard !started else { return }
        started = true
        watch = DownloadCenter.shared.$items.receive(on: DispatchQueue.main).sink { _ in
            MainActor.assumeIsolated { DispatchQueue.main.async { tidy() } }   // once the list has changed
        }
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in MainActor.assumeIsolated { tidy() } }
        timer?.tolerance = 120
        quitWatch = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                DownloadCenter.shared.quitting()
                guard DownloadAutoRemove.current() == .quit else { return }
                // Finished ones only: removing a stopped or failed one binned the part-file it could resume from.
                DownloadCenter.shared.items.filter { $0.state == .done }.forEach(DownloadCenter.shared.remove)
            }
        }
    }

    /// Notes when items ended, and removes the ones a day old (After one day only).
    static func tidy(now: Date = Date()) {
        let center = DownloadCenter.shared
        let ids = Set(center.items.map(\.id))
        endedAt = endedAt.filter { ids.contains($0.key) }
        for item in center.items where item.state != .running && endedAt[item.id] == nil { endedAt[item.id] = now }
        for item in center.items where item.state == .running { endedAt[item.id] = nil }   // resumed
        let policy = DownloadAutoRemove.current()
        // Finished ones only, as Settings says: a stopped or failed one left the list with its part-file
        // binned, and couldn't be resumed.
        let due = center.items.filter { item in
            item.state == .done && endedAt[item.id].map { policy.isDue(endedAt: $0, now: now) } == true
        }
        // remove() only cancels a download that's running, so these just leave the list.
        due.forEach(center.remove)
    }
}
