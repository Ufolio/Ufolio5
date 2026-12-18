import AppKit
import CryptoKit
import SwiftUI
import WebKit

// MARK: - Safari extensions on this Mac

/// A Safari extension found inside an installed app (Safari extensions ship inside Mac apps,
/// usually from the Mac App Store).
struct SafariExtensionInfo: Identifiable {
    enum Kind { case webExtension, contentBlocker }
    let bundleID: String
    let name: String
    let appName: String
    let appURL: URL
    let appexURL: URL
    let kind: Kind
    var id: String { bundleID }
}

enum SafariExtensionFinder {
    static func find() -> [SafariExtensionInfo] {
        let fm = FileManager.default
        let folders = [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        var found: [SafariExtensionInfo] = []
        for folder in folders {
            guard let apps = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for app in apps where app.pathExtension == "app" {
                let plugins = app.appendingPathComponent("Contents/PlugIns")
                guard let appexes = try? fm.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) else { continue }
                for appex in appexes where appex.pathExtension == "appex" {
                    guard let bundle = Bundle(url: appex), let info = bundle.infoDictionary,
                          let point = (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String,
                          let id = bundle.bundleIdentifier else { continue }
                    let kind: SafariExtensionInfo.Kind
                    switch point {
                    case "com.apple.Safari.web-extension": kind = .webExtension
                    case "com.apple.Safari.content-blocker": kind = .contentBlocker
                    default: continue
                    }
                    let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? appex.deletingPathExtension().lastPathComponent
                    found.append(SafariExtensionInfo(bundleID: id, name: name, appName: app.deletingPathExtension().lastPathComponent,
                                                     appURL: app, appexURL: appex, kind: kind))
                }
            }
        }
        return found.sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }
}

// MARK: - Installed extensions (any macOS)

struct InstalledExtension: Codable, Identifiable, Equatable {
    var id: String          // Chrome Web Store ID, "safari-<bundle id>", or generated for unpacked folders
    var name: String
    var version: String
    var enabled = true
    var source: String?     // the Chrome Web Store page, or "safari:<path to the .appex>"
    /// What you agreed to when you added it (WebKit's permission names and match patterns). Only
    /// these are granted when it loads, so an update can't quietly take more. nil: added before
    /// this was kept; filled in with what it asks for the first time it loads.
    var grantedPermissions: [String]?
    var grantedMatchPatterns: [String]?

    var isSafari: Bool { source?.hasPrefix("safari:") == true }
    var safariBundleURL: URL? { isSafari ? URL(fileURLWithPath: String(source!.dropFirst(7))) : nil }
}

/// Keeps track of installed extensions and installs new ones from the Chrome Web Store or a
/// folder. Running them needs WebKit's extension system, which arrived in macOS 15.4.
final class ExtensionStore: ObservableObject {
    static let shared = ExtensionStore()

    @Published private(set) var installed: [InstalledExtension] = []
    @Published private(set) var isWorking = false
    @Published var status: String?
    @Published var statusIsError = false

    let folder: URL
    private var listFile: URL { folder.appendingPathComponent("extensions.json") }

    static var isSupported: Bool {
        if #available(macOS 15.4, *) { return true }
        return false
    }

    private init() {
        folder = AppPaths.support.appendingPathComponent("Extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var readProperly = true
        switch AppPaths.read([InstalledExtension].self, from: listFile) {
        case .found(let saved): installed = saved
        case .none: break
        case .damaged: readProperly = false
        // There but couldn't be opened (locked, iCloud not ready): never written over. Adding one extension
        // saved a one-item list over the real one, and the next launch then deleted every other extension.
        case .unreadable: readProperly = false; unreadable = true
        }
        // Files of extensions that are no longer installed (left behind otherwise). Only when the
        // list was read properly, so a damaged list can never cost you your extensions.
        if readProperly {
            let ids = Set(installed.map(\.id))
            for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && !ids.contains(item.lastPathComponent) {
                Self.discard(item)   // away from the main thread: one left half-deleted at quit is thousands of files
            }
        }
    }

    func directory(for ext: InstalledExtension) -> URL {
        folder.appendingPathComponent(ext.id, isDirectory: true)
    }

    /// The list on disk couldn't be opened at launch: it's left as it is until Ufolio opens again.
    private var unreadable = false

    private func save() {
        guard !unreadable else { return }
        if let data = try? JSONEncoder().encode(installed) { try? data.write(to: listFile, options: .atomic) }
    }

    // MARK: Installing

    @MainActor
    func install(fromWebStore text: String) async {
        // One at a time (checked first, so an error below can't mark a running install as done).
        guard !isWorking else { return }
        guard let id = WebStoreLink.id(from: text) else {
            report("That doesn’t look like a Chrome Web Store link. Open the extension’s page in the Web Store and copy its address.", error: true)
            return
        }
        isWorking = true
        status = "Downloading…"
        statusIsError = false
        do {
            var components = URLComponents(string: "https://clients2.google.com/service/update2/crx")!
            components.queryItems = [
                .init(name: "response", value: "redirect"),
                .init(name: "prodversion", value: "143.0"),   // 131 turned away extensions that need a newer Chrome
                .init(name: "acceptformat", value: "crx2,crx3"),
                .init(name: "x", value: "id=\(id)&uc"),
            ]
            // To disk, then its size checked: read into memory, the whole download was held before the check.
            let (file, response) = try await URLSession.shared.download(from: components.url!)
            defer { try? FileManager.default.removeItem(at: file) }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard (response as? HTTPURLResponse)?.statusCode == 200, size > 0 else {
                throw ExtensionError("The Chrome Web Store didn’t provide this extension.")
            }
            guard size < 200_000_000 else { throw ExtensionError("This extension is too large to add.") }
            // Off the main thread: an extension can be tens of megabytes.
            let zip = try await Task.detached(priority: .userInitiated) {
                try Self.zipData(fromCRX: Data(contentsOf: file, options: .mappedIfSafe))
            }.value
            let staging = try await Self.unpack(zip: zip)
            // Always link to the store page itself, never to whatever text was pasted.
            await finishInstall(from: staging, id: id, source: "https://chromewebstore.google.com/detail/\(id)")
        } catch {
            report(error.localizedDescription, error: true)
        }
    }

    /// Adds a Safari web extension. It keeps running from inside its own app.
    @MainActor
    func install(safari info: SafariExtensionInfo) async {
        guard !isWorking else { return }
        guard #available(macOS 15.4, *) else { report("Extensions need macOS 15.4 or later.", error: true); return }
        guard let bundle = Bundle(url: info.appexURL) else { report("Couldn’t open \(info.appName)’s extension.", error: true); return }
        isWorking = true
        status = "Adding…"   // the last install's message stayed up while this one ran
        statusIsError = false
        do {
            let ext = try await WKWebExtension(appExtensionBundle: bundle)
            let name = ext.displayName ?? info.name
            guard await ExtensionManager.shared.confirmInstall(ext, name: name) else {
                report("“\(name)” wasn’t added.", error: false)
                return
            }
            var record = InstalledExtension(id: "safari-" + info.bundleID, name: name,
                                            version: ext.displayVersion ?? ext.version ?? "",
                                            source: "safari:" + info.appexURL.path)
            // What you just agreed to (confirmInstall showed it).
            record.grantedPermissions = ext.requestedPermissions.map(\.rawValue).sorted()
            record.grantedMatchPatterns = ext.allRequestedMatchPatterns.map(\.string).sorted()
            // Added again: it keeps its place and its on/off choice (as other extensions do), rather
            // than coming back switched on, at the end.
            if let previous = installed.firstIndex(where: { $0.id == record.id }) {
                record.enabled = installed[previous].enabled
                installed[previous] = record
            } else {
                installed.append(record)
            }
            save()
            // A newer copy replaces the running one; one switched off stays off.
            ExtensionManager.shared.unload(record.id)
            if record.enabled { await ExtensionManager.shared.load(record) }
            report("Added “\(name)” from \(info.appName).", error: false)
        } catch {
            report("Ufolio couldn’t load this Safari extension: \(error.localizedDescription)", error: true)
        }
    }

    /// Installs an unpacked extension folder (for developers, or extensions from elsewhere).
    @MainActor
    func install(fromFolder url: URL) async {
        guard !isWorking else { return }
        isWorking = true
        status = "Adding…"
        statusIsError = false
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("hush-ext-\(UUID().uuidString)")
        do {
            // Checked before it's copied: choosing a big folder (Downloads, say) copied gigabytes first.
            try await Task.detached(priority: .userInitiated) {
                try FolderSafety.check(url)
                try FileManager.default.copyItem(at: url, to: staging)
            }.value
            // Named for its folder, so adding the same folder again (after changing it) updates the one
            // already added, keeping its place and switch, rather than adding a second copy.
            let path = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
            await finishInstall(from: staging, id: "local-" + path.prefix(12), source: nil)
        } catch {
            try? FileManager.default.removeItem(at: staging)   // a copy that stopped part way was left in the temporary folder
            report("Couldn’t read that folder: \(error.localizedDescription)", error: true)
        }
    }

    @MainActor
    private func finishInstall(from staging: URL, id: String, source: String?) async {
        defer { Self.discard(staging) }
        guard FileManager.default.fileExists(atPath: staging.appendingPathComponent("manifest.json").path) else {
            report("That isn’t a browser extension (it has no manifest.json).", error: true)
            return
        }
        guard #available(macOS 15.4, *) else {
            report("Extensions need macOS 15.4 or later.", error: true)
            return
        }
        do {
            // The files are checked, copied and swapped in off the main thread, so a large
            // extension never stalls the windows.
            try await Task.detached(priority: .userInitiated) { try FolderSafety.check(staging) }.value
            let ext = try await WKWebExtension(resourceBaseURL: staging)
            let name = ext.displayName ?? "Extension"
            guard await ExtensionManager.shared.confirmInstall(ext, name: name) else {
                report("“\(name)” wasn’t added.", error: false)
                return
            }
            var record = InstalledExtension(id: id, name: name, version: ext.displayVersion ?? ext.version ?? "",
                                            source: source)
            // What you just agreed to (confirmInstall showed it).
            record.grantedPermissions = ext.requestedPermissions.map(\.rawValue).sorted()
            record.grantedMatchPatterns = ext.allRequestedMatchPatterns.map(\.string).sorted()
            // An update keeps your choices: switched off stays off, and it keeps its place (the
            // first three are the toolbar's). It used to come back switched on, at the end.
            // Only whether it was there is kept across the awaits below: the list can change while
            // files are copied, so its index and on/off state are read again afterwards.
            let wasInstalled = installed.contains { $0.id == id }
            let destination = directory(for: record)
            // The new files are copied in beside the old ones first: if that fails, the old copy
            // is still there and still works (it used to be deleted first, leaving it broken).
            let incoming = folder.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: true)
            try await Task.detached(priority: .userInitiated) { try FileManager.default.copyItem(at: staging, to: incoming) }.value
            // Updating one that's running: stop the old copy first (it used to keep running from
            // files that had just been deleted, and broke until Ufolio restarted).
            ExtensionManager.shared.unload(id)
            do {
                try await Task.detached(priority: .userInitiated) {
                    if FileManager.default.fileExists(atPath: destination.path) {
                        _ = try FileManager.default.replaceItemAt(destination, withItemAt: incoming)
                    } else {
                        try FileManager.default.moveItem(at: incoming, to: destination)
                    }
                }.value
            } catch {
                try? FileManager.default.removeItem(at: incoming)
                // Looked up again: the old index may no longer point at this extension.
                if let old = installed.first(where: { $0.id == id }), old.enabled { await ExtensionManager.shared.load(old) }
                throw error
            }
            // Read the list as it is now, after the last await.
            let previous = installed.firstIndex { $0.id == id }
            if wasInstalled && previous == nil {
                // It was removed while this update ran: don't bring it back, and don't leave its
                // freshly copied files behind.
                Self.discard(destination)
                report("“\(name)” was removed, so it wasn’t updated.", error: false)
                return
            }
            if let previous { record.enabled = installed[previous].enabled }
            if let previous { installed[previous] = record } else { installed.append(record) }
            save()
            if record.enabled { await ExtensionManager.shared.load(record) }
            report("Added “\(name)”.", error: false)
        } catch {
            report("Ufolio couldn’t load this extension: \(error.localizedDescription)", error: true)
        }
    }

    /// Chrome extensions come as .crx: a small signed header followed by an ordinary zip.
    static func zipData(fromCRX data: Data) throws -> Data {
        // Read in place (no copy of the whole download), counted from the start of the data.
        let bytes = data[...], base = data.startIndex
        func byte(_ offset: Int) -> UInt8 { bytes[base + offset] }
        func le32(_ offset: Int) -> Int {
            Int(byte(offset)) | Int(byte(offset + 1)) << 8 | Int(byte(offset + 2)) << 16 | Int(byte(offset + 3)) << 24
        }
        if bytes.count > 4, byte(0) == 0x50, byte(1) == 0x4B { return data } // already a zip
        guard bytes.count > 16, byte(0) == 0x43, byte(1) == 0x72, byte(2) == 0x32, byte(3) == 0x34 else { // "Cr24"
            throw ExtensionError("The download wasn’t a Chrome extension.")
        }
        let start: Int
        switch le32(4) {
        case 3: start = 12 + le32(8)
        case 2: start = 16 + le32(8) + le32(12)
        default: throw ExtensionError("This extension uses a format Ufolio doesn’t recognise.")
        }
        guard start >= 0, start < bytes.count else { throw ExtensionError("The extension download was damaged.") }
        return Data(data[(base + start)...])
    }

    private static func unpack(zip: Data) async throws -> URL {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("hush-ext-\(UUID().uuidString)")
        let zipFile = temp.appendingPathExtension("zip")
        try zip.write(to: zipFile)
        defer { try? FileManager.default.removeItem(at: zipFile) }
        // Refuse archives with entries that would land outside the folder ("zip slip").
        let listing = try await ProcessRunner.run("/usr/bin/zipinfo", ["-1", zipFile.path])
        guard listing.succeeded else { throw ExtensionError("The extension couldn’t be unpacked.") }
        let names = listing.output.split(whereSeparator: \.isNewline)
        guard names.count < 50_000, !names.contains(where: { name in
            name.hasPrefix("/") || name.hasPrefix("~") || name.split(separator: "/").contains("..") || name.contains("\\")
        }) else { throw ExtensionError("This extension’s files are packed in an unsafe way, so Ufolio didn’t add it.") }
        // Nor links: a link to somewhere else on your Mac, followed by a file "inside" it, would
        // write outside the folder too. Extensions never need them.
        let details = try await ProcessRunner.run("/usr/bin/zipinfo", [zipFile.path])
        guard details.succeeded, !details.output.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("l") }) else {
            throw ExtensionError("This extension’s files are packed in an unsafe way, so Ufolio didn’t add it.")
        }
        // Nor one that unpacks far larger than it downloads ("…, 123456 bytes uncompressed, …" ends the listing):
        // it was only measured once unpacked, by which time it could have filled the disk.
        // Read from the totals line, the listing's last: the first match could be an entry named "1 bytes uncompressed".
        let totals = details.output.split(whereSeparator: \.isNewline).last { $0.contains(" bytes uncompressed") } ?? ""
        if let match = totals.range(of: #"[0-9]+ bytes uncompressed"#, options: .regularExpression),
           let unpacked = Int(totals[match].prefix { $0.isNumber }), unpacked > 500_000_000 {
            throw ExtensionError("This extension is too large to add.")
        }
        let unzip = try await ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", zipFile.path, temp.path])
        guard unzip.succeeded else {
            try? FileManager.default.removeItem(at: temp)   // half-unpacked files were left behind in the temporary folder
            throw ExtensionError("The extension couldn’t be unpacked.")
        }
        // Chrome's signature metadata isn't used by WebKit.
        try? FileManager.default.removeItem(at: temp.appendingPathComponent("_metadata"))
        return temp
    }

    // MARK: Managing

    /// The access you agreed to for an installed extension. One added before this was kept gets
    /// what it asks for now (`requested`), recorded once, as it was granted until now.
    @MainActor
    func grantedAccess(for id: String, requested: (permissions: [String], patterns: [String])) -> (permissions: Set<String>, patterns: Set<String>) {
        guard let i = installed.firstIndex(where: { $0.id == id }) else { return ([], []) }
        if installed[i].grantedPermissions == nil || installed[i].grantedMatchPatterns == nil {
            installed[i].grantedPermissions = installed[i].grantedPermissions ?? requested.permissions.sorted()
            installed[i].grantedMatchPatterns = installed[i].grantedMatchPatterns ?? requested.patterns.sorted()
            save()
        }
        return (Set(installed[i].grantedPermissions ?? []), Set(installed[i].grantedMatchPatterns ?? []))
    }

    /// More access you agreed to later (asked when an update wanted more).
    @MainActor
    func addGrantedAccess(for id: String, permissions: [String], patterns: [String]) {
        guard let i = installed.firstIndex(where: { $0.id == id }) else { return }
        installed[i].grantedPermissions = Array(Set(installed[i].grantedPermissions ?? []).union(permissions)).sorted()
        installed[i].grantedMatchPatterns = Array(Set(installed[i].grantedMatchPatterns ?? []).union(patterns)).sorted()
        save()
    }

    @MainActor
    func setEnabled(_ ext: InstalledExtension, _ enabled: Bool) {
        guard let i = installed.firstIndex(where: { $0.id == ext.id }) else { return }
        installed[i].enabled = enabled
        save()
        if #available(macOS 15.4, *) {
            let record = installed[i]   // captured now: the list may change before the task runs
            if enabled { Task { await ExtensionManager.shared.load(record) } } else { ExtensionManager.shared.unload(ext.id) }
        }
    }

    @MainActor
    func remove(_ ext: InstalledExtension) {
        if #available(macOS 15.4, *) { ExtensionManager.shared.unload(ext.id); ExtensionManager.shared.forgetData(of: ext.id) }
        installed.removeAll { $0.id == ext.id }
        save()
        // Safari extensions live inside their own app: never delete that.
        if !ext.isSafari { Self.discard(directory(for: ext)) }
    }

    /// Deletes a folder away from the main thread (an extension can be thousands of files, and
    /// Remove stalled the window while they went). Renamed out of the way first, at once, so
    /// adding the same extension again straight after can't have its new files deleted.
    private static func discard(_ folder: URL) {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return }
        let aside = folder.deletingLastPathComponent().appendingPathComponent(".removing-\(UUID().uuidString)", isDirectory: true)
        let target = (try? manager.moveItem(at: folder, to: aside)) != nil ? aside : folder
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: target) }
    }

    @MainActor
    private func report(_ message: String, error: Bool) {
        isWorking = false
        status = message
        statusIsError = error
    }
}

struct ExtensionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

