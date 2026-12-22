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
                    // Its Info.plist read as it is now: Bundle(url:) hands back the bundle it made the first time, with
                    // that time's Info.plist, so an app updated since Settings first looked was listed as it had been.
                    guard let info = NSDictionary(contentsOf: appex.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
                          let point = (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String,
                          let id = info["CFBundleIdentifier"] as? String else { continue }
                    let kind: SafariExtensionInfo.Kind
                    switch point {
                    case "com.apple.Safari.web-extension": kind = .webExtension
                    case "com.apple.Safari.content-blocker": kind = .contentBlocker
                    default: continue
                    }
                    let name = ExtensionName.shown((info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String),
                                                   or: appex.deletingPathExtension().lastPathComponent)
                    found.append(SafariExtensionInfo(bundleID: id, name: name, appName: app.deletingPathExtension().lastPathComponent,
                                                     appURL: app, appexURL: appex, kind: kind))
                }
            }
        }
        return found.sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }
}

// MARK: - Chrome extensions on this Mac

/// A Chrome Web Store extension already added to Chrome (or Brave, Arc, Edge, Vivaldi, Chromium) on this Mac.
/// Ufolio adds it afresh from the Web Store by its ID, signed and up to date, rather than copying the other
/// browser's files.
struct ChromeExtensionInfo: Identifiable {
    let id: String
    let name: String
    /// Which browsers have it ("Chrome", "Chrome and Arc").
    var browsers: [String]
    /// Its icon, as PNG (its manifest's largest).
    let icon: Data?
}

enum ChromeExtensionFinder {
    /// Where each browser keeps its profiles, under ~/Library/Application Support.
    private static let browsers: [(name: String, path: String)] = [
        ("Chrome", "Google/Chrome"), ("Brave", "BraveSoftware/Brave-Browser"), ("Arc", "Arc/User Data"),
        ("Edge", "Microsoft Edge"), ("Vivaldi", "Vivaldi"), ("Chromium", "Chromium"),
    ]

    static func find() -> [ChromeExtensionInfo] {
        let fm = FileManager.default
        let support = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        var found: [String: ChromeExtensionInfo] = [:]
        for browser in browsers {
            let root = support.appendingPathComponent(browser.path)
            guard let profiles = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for profile in profiles where profile == "Default" || profile.hasPrefix("Profile ") {
                let folder = root.appendingPathComponent(profile).appendingPathComponent("Extensions")
                guard let ids = try? fm.contentsOfDirectory(atPath: folder.path) else { continue }
                for id in ids where WebStoreLink.isID(id) {
                    if found[id] != nil {
                        if !found[id]!.browsers.contains(browser.name) { found[id]!.browsers.append(browser.name) }
                        continue
                    }
                    // Its newest version's folder (an update leaves the last one for a while).
                    let versions = ((try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent(id).path)) ?? [])
                        .filter { !$0.hasPrefix(".") }
                    guard let version = versions.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else { continue }
                    let files = folder.appendingPathComponent(id).appendingPathComponent(version)
                    guard let data = try? Data(contentsOf: files.appendingPathComponent("manifest.json")),
                          let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          // From the Chrome Web Store only: Chrome's own built-in parts, ones added from a folder and
                          // Edge's own store can't be fetched from it. Nor themes, which Ufolio doesn't use.
                          (manifest["update_url"] as? String)?.contains("clients2.google.com") == true,
                          manifest["theme"] == nil else { continue }
                    let raw = localized(manifest["name"] as? String ?? "", in: files, locale: manifest["default_locale"] as? String)
                    let name = ExtensionName.shown(raw, or: "")
                    guard !name.isEmpty else { continue }
                    found[id] = ChromeExtensionInfo(id: id, name: name, browsers: [browser.name], icon: icon(manifest, in: files))
                }
            }
        }
        return found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A manifest's "__MSG_name__", in the extension's own words (English first, then its default language).
    private static func localized(_ text: String, in files: URL, locale: String?) -> String {
        guard text.hasPrefix("__MSG_"), text.hasSuffix("__"), text.count > 8 else { return text }
        let key = String(text.dropFirst(6).dropLast(2)).lowercased()
        for language in ["en_GB", "en", "en_US"] + [locale].compactMap({ $0 }) {
            let file = files.appendingPathComponent("_locales").appendingPathComponent(language).appendingPathComponent("messages.json")
            guard let data = try? Data(contentsOf: file),
                  let messages = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (name, value) in messages where name.lowercased() == key {
                if let message = (value as? [String: Any])?["message"] as? String, !message.isEmpty { return message }
            }
        }
        return ""
    }

    /// The largest of a manifest's icons, as PNG (no bigger than 512 KB: it's shown at 26 points).
    private static func icon(_ manifest: [String: Any], in files: URL) -> Data? {
        guard let icons = manifest["icons"] as? [String: String],
              let path = icons.max(by: { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) })?.value,
              !path.contains("..") else { return nil }
        let file = files.appendingPathComponent(path.hasPrefix("/") ? String(path.dropFirst()) : path)
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 512_000 else { return nil }
        return try? Data(contentsOf: file)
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
    /// Something was added (a tick); not "wasn't added", which had one too.
    private(set) var statusIsAdded = false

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

    /// One at a time. And not while the list can't be saved: it said "Added", and the extension was gone at the next launch.
    @MainActor
    private func canInstall() -> Bool {
        guard !isWorking else { return false }
        if unreadable { report("Ufolio couldn’t open its list of extensions. Quit and reopen Ufolio, then try again.", error: true) }
        return !unreadable
    }

    @MainActor
    func install(fromWebStore text: String) async {
        // Checked first, so an error below can't mark a running install as done.
        guard canInstall() else { return }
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
            // With no cookies kept: through URLSession.shared, Google's were kept in a jar of Ufolio's own that no
            // Shred, Forget or Reset clears, and sent with every extension added after.
            // Given 10 minutes at most: one that dripped in left "Downloading…" up, and every other Add refused, for days.
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 600
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            let (file, response) = try await session.download(from: components.url!)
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
        guard canInstall() else { return }
        guard #available(macOS 15.4, *) else { report("Extensions need macOS 15.4 or later.", error: true); return }
        guard let bundle = Bundle(url: info.appexURL) else { report("Couldn’t open \(info.appName)’s extension.", error: true); return }
        isWorking = true
        status = "Adding…"   // the last install's message stayed up while this one ran
        statusIsError = false
        do {
            let ext = try await WKWebExtension(appExtensionBundle: bundle)
            let name = ExtensionName.shown(ext.displayName, or: ExtensionName.shown(info.name, or: info.appName))
            guard await ExtensionManager.shared.confirmInstall(ext, name: name) else {
                report("“\(name)” wasn’t added.", error: false, added: false)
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
            // Added, but it couldn't be started: said so, not "Added" for one that never appears.
            if let problem = ExtensionManager.shared.problems[record.id] {
                report("“\(name)” was added, but it couldn’t be started: \(problem)", error: true)
                return
            }
            report("Added “\(name)” from \(info.appName).", error: false)
        } catch {
            report("Ufolio couldn’t load this Safari extension: \(error.localizedDescription)", error: true)
        }
    }

    /// Installs an unpacked extension folder (for developers, or extensions from elsewhere).
    @MainActor
    func install(fromFolder url: URL) async {
        guard canInstall() else { return }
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

    /// Adds a Chrome extension saved as a file: a .crx (as the Web Store sends them) or a .zip of its folder.
    @MainActor
    func install(fromFile url: URL) async {
        guard canInstall() else { return }
        isWorking = true
        status = "Adding…"
        statusIsError = false
        do {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size < 200_000_000 else { throw ExtensionError("This extension is too large to add.") }
            let zip = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                return url.pathExtension.lowercased() == "crx" ? try Self.zipData(fromCRX: data) : data
            }.value
            let staging = try await Self.unpack(zip: zip)
            // Named for the file, so adding a newer copy of the same file updates the one already added.
            let path = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
            await finishInstall(from: staging, id: "file-" + path.prefix(12), source: nil)
        } catch {
            report("Couldn’t add that file: \(error.localizedDescription)", error: true)
        }
    }

    /// Where an unpacked extension's manifest.json is: at the top, or in the one folder a .zip often wraps it in.
    private static func manifestFolder(in staging: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: staging.appendingPathComponent("manifest.json").path) { return staging }
        let inside = ((try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX" }
        guard inside.count == 1, fm.fileExists(atPath: inside[0].appendingPathComponent("manifest.json").path) else { return nil }
        return inside[0]
    }

    @MainActor
    private func finishInstall(from unpacked: URL, id: String, source: String?) async {
        defer { Self.discard(unpacked) }
        guard let staging = Self.manifestFolder(in: unpacked) else {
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
            let name = ExtensionName.shown(ext.displayName, or: "Extension")
            guard await ExtensionManager.shared.confirmInstall(ext, name: name) else {
                report("“\(name)” wasn’t added.", error: false, added: false)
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
            // A copy that stops part way (the disk full) is deleted, not left in the extensions folder until the next launch.
            try await Task.detached(priority: .userInitiated) {
                do { try FileManager.default.copyItem(at: staging, to: incoming) }
                catch { try? FileManager.default.removeItem(at: incoming); throw error }
            }.value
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
                report("“\(name)” was removed, so it wasn’t updated.", error: false, added: false)
                return
            }
            if let previous { record.enabled = installed[previous].enabled }
            if let previous { installed[previous] = record } else { installed.append(record) }
            save()
            if record.enabled { await ExtensionManager.shared.load(record) }
            // Added, but it couldn't be started: said so, not "Added" for one that never appears.
            if let problem = ExtensionManager.shared.problems[record.id] {
                report("“\(name)” was added, but it couldn’t be started: \(problem)", error: true)
                return
            }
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
        // A total too big for an Int (a zip64 entry claiming exabytes) is too large too: read as nil, it skipped the check.
        if let match = totals.range(of: #"[0-9]+ bytes uncompressed"#, options: .regularExpression),
           (Int(totals[match].prefix { $0.isNumber }) ?? .max) > 500_000_000 {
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
    private func report(_ message: String, error: Bool, added: Bool = true) {
        isWorking = false
        statusIsAdded = added && !error
        status = message
        statusIsError = error
        // "Added …" goes after a while (it stayed under the list for good); a problem stays until the next try.
        guard !error else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if let self, self.status == message, !self.isWorking { self.status = nil }
        }
    }
}

/// An extension's name as Ufolio shows it (Add Extension's question, the access prompts, Settings and the toolbar's
/// menu): one line of at most 60 characters, without control characters or the marks that turn text round. The name is
/// the extension's own words: one with line breaks wrote a paragraph of its own into Add Extension's question (“…
/// doesn’t ask for any special access.”), pushing what it really asked for down out of sight, and one with a
/// right-to-left mark read as something else.
enum ExtensionName {
    private static let turning: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]
    /// The joiners stay: they hold emoji and the letters of many scripts together.
    private static let joiners: Set<UInt32> = [0x200C, 0x200D]

    static func shown(_ raw: String?, or fallback: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in (raw ?? "").unicodeScalars where !turning.contains(scalar.value) {
            let hidden = CharacterSet.controlCharacters.contains(scalar) && !joiners.contains(scalar.value)
            scalars.append(hidden || CharacterSet.newlines.contains(scalar) ? " " : scalar)
        }
        let name = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty else { return fallback }
        return name.count > 60 ? String(name.prefix(59)) + "…" : name
    }
}

struct ExtensionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

