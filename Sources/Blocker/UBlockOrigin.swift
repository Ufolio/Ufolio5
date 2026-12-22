import Foundation
import WebKit

/// uBlock Origin's filter lists and scriptlets, straight from its GitHub repositories, kept up to date by the Update
/// Center (see UpdateCenter):
///
/// - Its lists (uBlockOrigin/uAssets: uBlock filters, Privacy, Quick fixes, Badware risks) become Force Field rules
///   like any web list, their "!#include" files put together and their "!#if" lines worked out first.
/// - Its scriptlets (gorhill/uBlock, src/js/resources) are small functions that run inside a page before its own
///   code, defusing ads and anti-adblock from within: the lists say which ones each site gets, and with what. This is
///   what keeps YouTube's newest tricks covered within hours, as uBlock Origin's Quick fixes list is updated.
///
/// Scriptlets run inside the page's own JavaScript (or beside it, for the ones uBlock runs in an isolated world) on
/// the main frame of the sites the lists name, and nowhere else. They come unsigned from uBlock's GitHub, as the owner
/// chose. uBlock Origin is GPLv3, by Raymond Hill and contributors, as Ufolio is.
@MainActor
final class UBlockOrigin: ObservableObject {
    static let shared = UBlockOrigin()

    struct List: Identifiable, Sendable {
        let id: String
        let name: String
        /// Made into Force Field rules (Unbreak is only read for its scriptlet exceptions: WebKit can't let one list's
        /// exceptions undo another's rules).
        let blocks: Bool
        var url: URL { URL(string: "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/\(id).txt")! }
    }

    nonisolated static let lists: [List] = [
        List(id: "filters", name: "uBlock filters", blocks: true),
        List(id: "quick-fixes", name: "uBlock filters – Quick fixes", blocks: true),
        List(id: "privacy", name: "uBlock filters – Privacy", blocks: true),
        List(id: "badware", name: "uBlock filters – Badware risks", blocks: true),
        List(id: "unbreak", name: "uBlock filters – Unbreak", blocks: false),
    ]

    static var isOn: Bool { Prefs.bool(Prefs.uBlockOrigin) }

    /// One of uBlock's lists (by its address on GitHub).
    nonisolated static func isUBlock(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.host == "raw.githubusercontent.com" && url.path.hasPrefix("/uBlockOrigin/uAssets/")
    }
    /// One of the lists this switch looks after. Any other of uBlock's you add yourself is yours (it was in force but
    /// listed nowhere, so it couldn't be removed).
    nonisolated static func isManaged(_ url: URL?) -> Bool { lists.contains { $0.blocks && $0.url == url } }
    /// The list Quick fixes is: uBlock updates it several times a day, so it's fetched far more often.
    nonisolated static func isQuickFixes(_ url: URL?) -> Bool { isUBlock(url) && url?.lastPathComponent == "quick-fixes.txt" }

    // MARK: State

    /// The scriptlets, by name ("json-prune.js", "safe-self.fn"), and the other names they go by.
    private var catalog: [String: UBlockScriptlet] = [:]
    private var aliases: [String: String] = [:]
    private var index = UBlockCore.Index()
    /// Each site's scripts, made once (a page load asks for them as it starts).
    private var made: [String: (signature: String, scripts: [WKUserScript])] = [:]
    /// The newest index being built (see use).
    private var indexGeneration = 0
    @Published private(set) var filterCount = 0

    private let folder = AppPaths.support.appendingPathComponent("uBlock Origin", isDirectory: true)
    private var modulesFolder: URL { folder.appendingPathComponent("scriptlets", isDirectory: true) }
    private var listsFolder: URL { folder.appendingPathComponent("lists", isDirectory: true) }
    private var catalogFile: URL { folder.appendingPathComponent("scriptlets.json") }
    private let world = WKContentWorld.world(name: "ufolio-ublock")

    private init() {
        try? FileManager.default.createDirectory(at: listsFolder, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: modulesFolder, withIntermediateDirectories: true)
    }

    /// What was downloaded last time, read in the background at launch; open tabs on sites with scriptlets are set up
    /// again once it's in.
    func load() {
        let catalogFile = catalogFile, listsFolder = listsFolder
        Task.detached(priority: .utility) {
            let saved = (try? Data(contentsOf: catalogFile)).flatMap { try? JSONDecoder().decode([UBlockScriptlet].self, from: $0) } ?? []
            let texts = Self.lists.compactMap { try? String(contentsOf: listsFolder.appendingPathComponent("\($0.id).txt"), encoding: .utf8) }
            await MainActor.run {
                self.use(catalog: saved, lists: texts)
                // Its lists in Force Field even with "Keep lists up to date" off (added once; kept fresh by updates).
                self.keepListsInPlace(reconfiguring: false)
            }
        }
    }

    private func use(catalog list: [UBlockScriptlet]?, lists texts: [String]?) {
        if let list {
            catalog = Dictionary(list.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            aliases = [:]
            for s in list { for a in s.aliases { aliases[a] = s.name } }
        }
        let aliases = aliases, listsFolder = listsFolder
        // Several of these at once (a list update each, the scriptlets): one started earlier could finish later and
        // put back an older index, so only the newest is taken.
        indexGeneration += 1
        let generation = indexGeneration
        Task.detached(priority: .utility) {
            // Read here, off the main thread: uBlock filters alone is megabytes.
            let texts = texts ?? Self.lists.compactMap { try? String(contentsOf: listsFolder.appendingPathComponent("\($0.id).txt"), encoding: .utf8) }
            let index = UBlockCore.Index(lists: texts, aliases: aliases)
            await MainActor.run {
                guard generation == self.indexGeneration else { return }
                self.index = index
                self.filterCount = index.count
                self.setUpTabsAgain()
            }
        }
    }

    // MARK: Pages

    /// What decides a site's scriptlets: a tab is set up again only when it changes between pages.
    func signature(for host: String?) -> String {
        guard Self.isOn, Prefs.bool(Prefs.adBlockEnabled), let host, !catalog.isEmpty else { return "" }
        return entry(for: host).signature
    }

    /// The scripts for a page on `host` (none with uBlock Origin or ad blocking switched off).
    func scripts(for host: String?) -> [WKUserScript] {
        guard Self.isOn, Prefs.bool(Prefs.adBlockEnabled), let host, !catalog.isEmpty else { return [] }
        return entry(for: host).scripts
    }

    private func entry(for host: String) -> (signature: String, scripts: [WKUserScript]) {
        // "www." kept: the index walks up from the full host itself, and filters written for www.example.com
        // never matched once it was taken off. Only the final dot goes ("example.com." is example.com).
        var host = host.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        if let known = made[host] { return known }
        let calls = index.scriptlets(for: host)
        var scripts: [WKUserScript] = []
        if !calls.isEmpty {
            // uBlock's own lists are the ones it trusts with its "trusted" scriptlets, and they're the only lists here.
            let code = UBlockCore.code(for: calls, catalog: catalog, trusted: true)
            if let main = code.main { scripts.append(WKUserScript(source: main, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)) }
            if let isolated = code.isolated { scripts.append(WKUserScript(source: isolated, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)) }
        }
        let result = (calls.map { $0.joined(separator: "\u{1}") }.joined(separator: "\u{2}"), scripts)
        if made.count > 300 { made.removeAll() }
        made[host] = result
        return result
    }

    // MARK: Lists

    /// The lists in Force Field while uBlock Origin is on (added the first time, or switched back on), and gone
    /// while it's off.
    func keepListsInPlace(reconfiguring: Bool = true) {
        let blocker = ContentBlocker.shared
        for list in Self.lists where list.blocks {
            let installed = blocker.lists.first { $0.sourceURL == list.url }
            if Self.isOn, installed == nil { blocker.importFromWeb(list.url, name: list.name) }
            if !Self.isOn, let installed { blocker.remove(installed) }
        }
        if !Self.isOn { blocker.cancelWaiting { Self.isManaged($0) } }
        if reconfiguring { setUpTabsAgain() }
    }

    /// Only the tabs whose scriptlets may have changed: on sites that have some now, or had some (one whose scriptlets
    /// were all taken out kept running the old ones until it was opened again).
    private func setUpTabsAgain() {
        let had = Set(made.filter { !$0.value.signature.isEmpty }.keys)
        made = [:]
        ContentBlocker.shared.reconfigure { host in
            guard let host else { return false }
            var key = host.lowercased()
            while key.hasSuffix(".") { key.removeLast() }
            return had.contains(key) || !self.signature(for: host).isEmpty
        }
    }

    /// A list's text from GitHub with its "!#include" files put in (beside it, one level) and "!#if" lines worked out,
    /// saved for the scriptlets too. Force Field's own list downloads come here for uBlock's lists.
    nonisolated func fetchList(_ url: URL) async throws -> Data {
        let top = try await Self.download(url, limit: 30_000_000)
        var (text, includes) = UBlockCore.preprocess(top)
        for name in includes {
            let included = try await Self.download(url.deletingLastPathComponent().appendingPathComponent(name), limit: 30_000_000)
            text += "\n" + UBlockCore.preprocess(included).text   // includes don't nest in uBlock's lists
        }
        // Kept (and read for scriptlets) for uBlock's own lists only: another of its files you added yourself, or the
        // same name from another branch, was written over them, and every tab's scriptlets were worked out again.
        guard let list = Self.lists.first(where: { $0.url == url }) else { return Data(text.utf8) }
        let file = AppPaths.support.appendingPathComponent("uBlock Origin/lists/\(list.id).txt")
        let old = try? String(contentsOf: file, encoding: .utf8)
        if old != text {
            try? Data(text.utf8).write(to: file, options: .atomic)
            await MainActor.run { self.use(catalog: nil, lists: nil) }
        }
        return Data(text.utf8)
    }

    /// Five minutes in all for a file to arrive: the request's own minute is only the wait between bytes, so a
    /// connection that trickled kept going for ever, and every filter list waited behind it (ContentBlocker takes
    /// one at a time) until Ufolio quit.
    private nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 5 * 60
        config.urlCache = nil
        // No cookies kept or sent (see ContentBlocker's list downloads).
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    /// The commit of uBlock's newest finished release whose commit is three days old or more (time for a bad one to be
    /// found and pulled), fetched by its hash: a tag moved onto new code kept its release's old date. An older release
    /// while the newest settles: only the newest was looked at, so a Mac new to Ufolio had no scriptlets at all for the
    /// three days after each release.
    private nonisolated static func settledRelease() async throws -> String? {
        let text = try await download(URL(string: "https://api.github.com/repos/gorhill/uBlock/releases?per_page=30")!, limit: 3_000_000)
        let dates = ISO8601DateFormatter()
        let releases = ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [[String: Any]] ?? []).compactMap { release -> (tag: String, published: Date)? in
            guard let tag = release["tag_name"] as? String, release["prerelease"] as? Bool != true, release["draft"] as? Bool != true,
                  tag.range(of: #"^[0-9]+(\.[0-9]+){1,3}$"#, options: .regularExpression) != nil,
                  let published = (release["published_at"] as? String).flatMap({ dates.date(from: $0) }) else { return nil }
            return (tag, published)
        }
        guard !releases.isEmpty else { throw UBlockError("uBlock’s latest release couldn’t be read.") }
        let settled = releases.filter { Date().timeIntervalSince($0.published) >= 3 * 24 * 3600 }.sorted { $0.published > $1.published }
        for release in settled.prefix(3) {
            let info = try await download(URL(string: "https://api.github.com/repos/gorhill/uBlock/commits/\(release.tag)")!, limit: 2_000_000)
            guard let commit = try? JSONSerialization.jsonObject(with: Data(info.utf8)) as? [String: Any],
                  let sha = commit["sha"] as? String, sha.range(of: #"^[0-9a-f]{40}$"#, options: .regularExpression) != nil,
                  let details = commit["commit"] as? [String: Any],
                  let committed = ((details["committer"] as? [String: Any])?["date"] as? String).flatMap({ dates.date(from: $0) }) else {
                throw UBlockError("uBlock’s release couldn’t be read.")
            }
            if Date().timeIntervalSince(committed) >= 3 * 24 * 3600 { return sha }
        }
        return nil
    }

    private nonisolated static func download(_ url: URL, limit: Int) async throws -> String {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UBlockError("GitHub didn’t send \(url.lastPathComponent).") }
        guard data.count < limit else { throw UBlockError("\(url.lastPathComponent) is too large.") }
        guard let text = String(data: data, encoding: .utf8) else { throw UBlockError("\(url.lastPathComponent) isn’t text.") }
        return text
    }

    // MARK: Updating (the Update Center calls these)

    /// The commit and version of Ufolio the saved scriptlets were made from.
    private static let madeFromKey = "uBlock.scriptletsFrom"

    /// uBlock's scriptlet code, fetched again: every module the scriptlets use, from src/js on GitHub. Taken only if
    /// it all runs and holds the scriptlets; otherwise the last good copy stays. True if anything changed.
    func updateScriptlets() async throws -> Bool {
        guard Self.isOn else { return false }
        // From uBlock's newest release that has been out three days, never its work in progress: whatever was on
        // its master branch ran in every page its lists name, before the page's own scripts, able to read a password
        // AutoFill had just put in.
        guard let commit = try await Self.settledRelease() else { return false }
        // The same commit as last time, read by this same Ufolio, comes out the same: all its files (a hundred or so)
        // were downloaded again every four hours to find that out.
        let from = "\(commit) \(BrokenSiteReport.appVersion)"
        if !catalog.isEmpty, UserDefaults.standard.string(forKey: Self.madeFromKey) == from { return false }
        let base = URL(string: "https://raw.githubusercontent.com/gorhill/uBlock/\(commit)/src/js/")!
        var modules: [String: String] = [:]
        var queue = ["resources/scriptlets.js"]
        while let path = queue.popLast() {
            guard modules[path] == nil else { continue }
            guard modules.count < 120 else { throw UBlockError("uBlock’s scriptlets ask for too many files.") }
            let text = try await Self.download(base.appendingPathComponent(path), limit: 2_000_000)
            modules[path] = text
            queue += UBlockCore.imports(of: text, at: path)
        }
        // Encoded, compared with the saved copy and written away from the main thread too (hundreds of kilobytes).
        let catalogFile = catalogFile, fetched = modules
        let list = try await Task.detached(priority: .utility) { () throws -> [UBlockScriptlet]? in
            let list = try UBlockCore.catalog(from: fetched)
            let data = try JSONEncoder().encode(list)
            guard (try? Data(contentsOf: catalogFile)) != data else { return nil }
            try data.write(to: catalogFile, options: .atomic)
            return list
        }.value
        UserDefaults.standard.set(from, forKey: Self.madeFromKey)
        guard let list else { return false }
        use(catalog: list, lists: nil)
        return true
    }

    /// Unbreak: read only for its scriptlet exceptions (the other lists come with Force Field's list updates).
    func updateUnbreak() async throws -> Bool {
        guard Self.isOn, let list = Self.lists.first(where: { !$0.blocks }) else { return false }
        let file = listsFolder.appendingPathComponent("\(list.id).txt")
        // Read away from the main thread, which this runs on: the list was read there twice, at every check.
        func read() async -> Data? { await Task.detached(priority: .utility) { try? Data(contentsOf: file) }.value }
        let before = await read()
        _ = try await fetchList(list.url)
        return await read() != before
    }
}
