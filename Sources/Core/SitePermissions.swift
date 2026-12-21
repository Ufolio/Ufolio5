import Combine
import Foundation

/// What a site can ask to use.
enum PermissionKind: String, Codable, CaseIterable, Sendable {
    case camera, microphone, location

    /// "camera", "microphone", "location": after "your".
    var noun: String { rawValue }
}

/// Your answer for one site: Ask (nothing stored), Allow or Deny.
enum PermissionAnswer: String, Codable, Sendable {
    case ask, allow, deny
}

/// Who is asking: the asking frame's origin and, when an embedded frame asks, the page it's
/// embedded in, so an Allow given inside one site doesn't follow that frame into others.
struct PermissionRequester: Hashable, Codable, Sendable {
    /// `scheme://host[:port]`, lowercased, without the default port.
    let origin: String
    /// The top-level page's origin, only when it differs from `origin`.
    let topSite: String?

    static func make(frame: URL, top: URL?) -> PermissionRequester? {
        guard let origin = Self.origin(of: frame) else { return nil }
        let topOrigin = top.flatMap(Self.origin(of:))
        // A top page that isn't a website (about:blank, blob:, data:, a page a script wrote into a pop-up): its frame
        // isn't the site asking on its own, and took your Allow for that site into a page someone else controls.
        if let top, topOrigin == nil, top.absoluteString != origin { return nil }
        return PermissionRequester(origin: origin, topSite: topOrigin == origin ? nil : topOrigin)
    }

    /// An http(s) URL's origin; nil for anything else.
    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let isDefault = url.port == nil || url.port == (scheme == "https" ? 443 : 80)
        // An IPv6 address in brackets, as in the address: without them "http://::1:8080" was no
        // address at all, and this Mac's own [::1] never counted as secure.
        let shownHost = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(shownHost)" + (isDefault ? "" : ":\(url.port!)")
    }

    /// A page that may ask for your location: https, or this Mac itself (as browsers allow).
    var isSecure: Bool {
        guard let url = URL(string: origin), let host = url.host else { return false }
        return url.scheme == "https" || ["localhost", "127.0.0.1", "::1"].contains(host) || host.hasSuffix(".localhost")
    }

    /// The full host, with the scheme when it isn't https (and the port when it isn't the
    /// default); a pair reads "maps.example.com in news.example.org".
    var displayName: String {
        topName.map { "\(frameName) in \($0)" } ?? frameName
    }
    /// The asking frame on its own, and the page it's embedded in (nil when it is the page).
    var frameName: String { Self.display(origin) }
    var topName: String? { topSite.map(Self.display) }

    /// The registrable site of the asking frame, and of the page it's in.
    var site: String { Domains.site(Self.host(origin)) }
    var topSiteKey: String? { topSite.map { Domains.site(Self.host($0)) } }

    private static func display(_ origin: String) -> String {
        origin.hasPrefix("https://") ? String(origin.dropFirst("https://".count)) : origin
    }
    private static func host(_ origin: String) -> String {
        URL(string: origin)?.host ?? origin
    }
}

/// What to do with a request now.
enum PermissionVerdict: Equatable, Sendable {
    case allow, deny
    /// Ask, for only the kinds not yet decided.
    case ask(Set<PermissionKind>)

    /// macOS won't let Ufolio use some of what's asked for: unless you denied the site, the bar
    /// says so (and offers System Settings) instead of the page failing without a word.
    func checked(kinds: Set<PermissionKind>, macDenied: Set<PermissionKind>) -> PermissionVerdict {
        guard self != .deny, !macDenied.isDisjoint(with: kinds) else { return self }
        return .ask(kinds)
    }
}

/// What `forget(site:)` removed, so Undo can put it back.
struct PermissionSnapshot: Sendable {
    fileprivate let removed: [PermissionKind: [PermissionRequester: PermissionAnswer]]
}

/// A profile's answers, kept in `SitePermissions.json` in its folder. A Private window gets a
/// layer over its profile's store: it reads the profile's answers, and keeps its own in memory.
final class SitePermissionStore: ObservableObject {
    /// This store's own answers (a Private layer's are only its own).
    @Published private(set) var answers: [PermissionKind: [PermissionRequester: PermissionAnswer]] = [:]
    /// For sites you haven't answered: Ask or Deny. Missing means Ask.
    @Published var defaults: [PermissionKind: PermissionAnswer] = [:] {
        didSet { save() }
    }

    private let file: URL?
    private let base: SitePermissionStore?
    /// The file is there but couldn't be opened: never saved over, so your answers aren't lost.
    private var unreadable = false

    /// `file` nil keeps everything in memory.
    init(file: URL?) {
        self.file = file
        base = nil
        guard let file else { return }
        switch AppPaths.read(Saved.self, from: file) {
        case .found(let saved):
            answers = saved.answersByKind
            defaults = saved.defaultsByKind
        case .none, .damaged: break   // a damaged file is kept as a copy
        case .unreadable: unreadable = true
        }
    }

    /// A Private window's layer over its profile's store.
    init(privateOver base: SitePermissionStore) {
        file = nil
        self.base = base
    }

    func answer(_ kind: PermissionKind, for requester: PermissionRequester) -> PermissionAnswer {
        if let own = answers[kind]?[requester] { return own }
        if let base { return base.answer(kind, for: requester) }
        return defaultAnswer(kind)
    }

    private func defaultAnswer(_ kind: PermissionKind) -> PermissionAnswer {
        defaults[kind] ?? base?.defaultAnswer(kind) ?? .ask
    }

    /// `.ask` forgets the answer.
    func set(_ answer: PermissionAnswer, _ kind: PermissionKind, for requester: PermissionRequester) {
        answers[kind, default: [:]][requester] = answer == .ask ? nil : answer
        if answers[kind]?.isEmpty == true { answers[kind] = nil }
        save()
    }

    func decide(_ kinds: Set<PermissionKind>, for requester: PermissionRequester) -> PermissionVerdict {
        let found = kinds.map { ($0, answer($0, for: requester)) }
        if found.contains(where: { $0.1 == .deny }) { return .deny }
        let undecided = Set(found.filter { $0.1 == .ask }.map(\.0))
        return undecided.isEmpty ? .allow : .ask(undecided)
    }

    /// Every answer under `site`: its subdomains, and frames embedded in it.
    @discardableResult
    func forget(site: String) -> PermissionSnapshot {
        var removed: [PermissionKind: [PermissionRequester: PermissionAnswer]] = [:]
        for (kind, byRequester) in answers {
            let gone = byRequester.filter { $0.key.site == site || $0.key.topSiteKey == site }
            guard !gone.isEmpty else { continue }
            removed[kind] = gone
            answers[kind] = byRequester.filter { gone[$0.key] == nil }
            if answers[kind]?.isEmpty == true { answers[kind] = nil }
        }
        if !removed.isEmpty { save() }
        return PermissionSnapshot(removed: removed)
    }

    func restore(_ snapshot: PermissionSnapshot) {
        guard !snapshot.removed.isEmpty else { return }
        for (kind, byRequester) in snapshot.removed {
            answers[kind, default: [:]].merge(byRequester) { _, restored in restored }
        }
        save()
    }

    // MARK: Saving

    private struct Saved: Codable {
        struct Row: Codable {
            let origin: String
            let topSite: String?
            let answer: PermissionAnswer
        }
        var defaults: [String: PermissionAnswer]
        var answers: [String: [Row]]

        var answersByKind: [PermissionKind: [PermissionRequester: PermissionAnswer]] {
            var out: [PermissionKind: [PermissionRequester: PermissionAnswer]] = [:]
            for (key, rows) in answers {
                guard let kind = PermissionKind(rawValue: key) else { continue }
                for row in rows where row.answer != .ask {
                    out[kind, default: [:]][PermissionRequester(origin: row.origin, topSite: row.topSite)] = row.answer
                }
            }
            return out
        }
        var defaultsByKind: [PermissionKind: PermissionAnswer] {
            // Never Allow for every site: Settings doesn't offer it, so a file saying so (hand-edited, another build) gave every
            // site your camera, microphone or location without asking, and the setting read Ask.
            Dictionary(uniqueKeysWithValues: defaults.compactMap { key, value in
                value == .allow ? nil : PermissionKind(rawValue: key).map { ($0, value) } })
        }
    }

    private func save() {
        guard let file, !unreadable else { return }
        let saved = Saved(
            defaults: Dictionary(uniqueKeysWithValues: defaults.map { ($0.key.rawValue, $0.value) }),
            answers: Dictionary(uniqueKeysWithValues: answers.map { kind, byRequester in
                (kind.rawValue, byRequester.map { Saved.Row(origin: $0.key.origin, topSite: $0.key.topSite, answer: $0.value) }
                    .sorted { ($0.origin, $0.topSite ?? "") < ($1.origin, $1.topSite ?? "") })
            }))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(saved) else { return }
        do { try data.write(to: file, options: .atomic) }
        catch { NSLog("Ufolio: site permissions couldn't be saved: \(error.localizedDescription)") }
    }
}

/// A window's waiting requests, one queue per tab: a tab shows one at a time, a repeat of what's
/// already waiting joins it, and navigating or closing hands back everything to deny.
final class PermissionQueue<Token> {
    private struct Waiting {
        let requester: PermissionRequester
        let kinds: Set<PermissionKind>
        var tokens: [Token]
    }
    private var byTab: [UUID: [Waiting]] = [:]

    /// False when the same request is already waiting on that tab (`token` joins it).
    func enqueue(tab: UUID, requester: PermissionRequester, kinds: Set<PermissionKind>, token: Token) -> Bool {
        if let i = byTab[tab]?.firstIndex(where: { $0.requester == requester && $0.kinds == kinds }) {
            byTab[tab]![i].tokens.append(token)
            return false
        }
        byTab[tab, default: []].append(Waiting(requester: requester, kinds: kinds, tokens: [token]))
        return true
    }

    func current(tab: UUID) -> (PermissionRequester, Set<PermissionKind>)? {
        byTab[tab]?.first.map { ($0.requester, $0.kinds) }
    }

    /// Answers the request at the front of a tab's queue: every token waiting on it.
    func resolve(tab: UUID) -> [Token] {
        guard var list = byTab[tab], !list.isEmpty else { return [] }
        let first = list.removeFirst()
        byTab[tab] = list.isEmpty ? nil : list
        return first.tokens
    }

    /// Everything waiting on a tab (it navigated, or closed).
    func drain(tab: UUID) -> [Token] {
        let all = byTab[tab]?.flatMap(\.tokens) ?? []
        byTab[tab] = nil
        return all
    }

    /// Everything waiting on every tab (the window is closing).
    func drainAll() -> [Token] {
        let all = byTab.values.flatMap { $0.flatMap(\.tokens) }
        byTab = [:]
        return all
    }
}

/// Who each tab has let use the camera or microphone (by a saved answer or the bar), so Always
/// Deny reaches the frame actually using it, an embedded call included.
struct TabGrants {
    private var byTab: [UUID: [PermissionRequester]] = [:]

    mutating func record(tab: UUID, _ requester: PermissionRequester) {
        if byTab[tab]?.contains(requester) != true { byTab[tab, default: []].append(requester) }
    }

    func requesters(tab: UUID) -> [PermissionRequester] { byTab[tab] ?? [] }

    mutating func forget(tab: UUID) { byTab[tab] = nil }
}
