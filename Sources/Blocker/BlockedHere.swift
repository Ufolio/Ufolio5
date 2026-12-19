import SwiftUI
import WebKit

// MARK: - What was blocked on the page

/// The companies a tab's page was stopped from loading, by site ("doubleclick.net"), gathered as
/// WebKit reports each blocked request and shown at most four times a second (as PageBlockCount).
/// Forgotten as the tab starts its next page.
@MainActor
final class PageBlockedDomains: ObservableObject {
    struct Entry: Equatable {
        let domain: String
        var count = 0
        var ads = 0
        /// Stopped by a filter list you added: those lists can't be told to let it through.
        var viaFilterList = false
    }

    /// A page that loads from hundreds of companies keeps the first hundred: the list is for
    /// picking out the one that broke the page, not for an audit, and it stays small to redraw.
    nonisolated static let limit = 100

    @Published private(set) var entries: [Entry] = []
    /// The last few addresses stopped, newest first, for the pop-up's Just Now list.
    struct Recent: Equatable, Identifiable {
        let host: String
        let ad: Bool
        var id: String { host }
    }
    @Published private(set) var recent: [Recent] = []
    private var table: [String: Entry] = [:]
    private var pending: [(host: String, identifier: String)] = []
    private var flushScheduled = false

    func reset() {
        pending.removeAll()
        table.removeAll()
        if !entries.isEmpty { entries = [] }
        if !recent.isEmpty { recent = [] }
    }

    /// A request to `host` was blocked by the rule list `identifier`.
    func note(_ host: String?, by identifier: String) {
        guard let host, !host.isEmpty else { return }
        pending.append((host, identifier))
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            var latest = self.recent
            for (host, identifier) in self.pending {
                Self.add(host, by: identifier, to: &self.table)   // in place: the table was copied for every block
                latest.removeAll { $0.host == host }
                latest.insert(Recent(host: host, ad: BuiltInRules.category(of: identifier) == .ads), at: 0)
            }
            if latest.count > 4 { latest.removeLast(latest.count - 4) }
            if latest != self.recent { self.recent = latest }
            self.pending.removeAll()
            // Only when it changed (a full table leaves new sites out): the same list was published again.
            let entries = Self.sorted(self.table)
            if entries != self.entries { self.entries = entries }
        }
    }

    /// One more blocked request, counted against its site; a new site once the table is full is left out.
    nonisolated static func adding(_ host: String, by identifier: String, to table: [String: Entry], limit: Int = limit) -> [String: Entry] {
        var t = table
        add(host, by: identifier, to: &t, limit: limit)
        return t
    }

    nonisolated static func add(_ host: String, by identifier: String, to table: inout [String: Entry], limit: Int = limit) {
        let domain = Domains.site(host)
        guard table[domain] != nil || table.count < limit else { return }
        var entry = table[domain] ?? Entry(domain: domain)
        entry.count += 1
        let category = BuiltInRules.category(of: identifier)
        if category == .ads { entry.ads += 1 }
        if category == .lists { entry.viaFilterList = true }
        table[domain] = entry
    }

    nonisolated static func sorted(_ table: [String: Entry]) -> [Entry] {
        table.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.domain < $1.domain }
    }
}

// MARK: - Who they are

/// The companies behind the best-known ad and tracking sites, so the list reads "Google" rather
/// than "doubleclick.net". Anything not here is shown by its own site name.
enum TrackerCompanies {
    static let names: [String: String] = [
        "doubleclick.net": "Google", "googlesyndication.com": "Google", "googleadservices.com": "Google",
        "googletagservices.com": "Google", "google-analytics.com": "Google", "googletagmanager.com": "Google",
        "googleoptimize.com": "Google", "googleapis.com": "Google", "admob.com": "Google",
        // adservice.google.com, blocked by Force Field's own ad list: without it Google showed twice, once by name
        // and once as "google.com", and allowing Google left that half blocked.
        "google.com": "Google",
        "facebook.net": "Meta", "facebook.com": "Meta",
        "bing.com": "Microsoft", "clarity.ms": "Microsoft", "adnxs.com": "Microsoft (Xandr)",
        "amazon-adsystem.com": "Amazon",
        "twitter.com": "X", "x.com": "X", "ads-twitter.com": "X",
        "linkedin.com": "LinkedIn", "licdn.com": "LinkedIn",
        "pinterest.com": "Pinterest", "pinimg.com": "Pinterest",
        "tiktok.com": "TikTok", "snapchat.com": "Snap", "sc-static.net": "Snap",
        "yahoo.com": "Yahoo",
        "demdex.net": "Adobe", "omtrdc.net": "Adobe", "everesttech.net": "Adobe",
        "bluekai.com": "Oracle", "moatads.com": "Oracle",
        "criteo.com": "Criteo", "criteo.net": "Criteo",
        "taboola.com": "Taboola", "outbrain.com": "Outbrain", "zemanta.com": "Outbrain",
        "adsrvr.org": "The Trade Desk", "rubiconproject.com": "Magnite", "pubmatic.com": "PubMatic",
        "openx.net": "OpenX", "casalemedia.com": "Index Exchange", "indexww.com": "Index Exchange",
        "scorecardresearch.com": "Comscore", "quantserve.com": "Quantcast", "quantcount.com": "Quantcast",
        "doubleverify.com": "DoubleVerify", "adsafeprotected.com": "Integral Ad Science",
        "hotjar.com": "Hotjar", "mixpanel.com": "Mixpanel", "mxpnl.com": "Mixpanel",
        "segment.io": "Segment", "segment.com": "Segment", "amplitude.com": "Amplitude",
        "heap.io": "Heap", "heapanalytics.com": "Heap", "fullstory.com": "FullStory",
        "chartbeat.com": "Chartbeat", "chartbeat.net": "Chartbeat", "parsely.com": "Parse.ly",
        "nr-data.net": "New Relic", "newrelic.com": "New Relic", "sentry.io": "Sentry",
        "hs-analytics.net": "HubSpot", "optimizely.com": "Optimizely",
        "intercom.io": "Intercom", "intercomcdn.com": "Intercom", "onesignal.com": "OneSignal",
        "liadm.com": "LiveIntent", "id5-sync.com": "ID5", "rlcdn.com": "LiveRamp",
        "tapad.com": "Tapad", "krxd.net": "Salesforce", "addthis.com": "Oracle", "sharethis.com": "ShareThis",
    ]

    static func name(for domain: String) -> String? { names[domain] }
}

// MARK: - Letting one through on a site

/// Companies you let through on particular sites ("Allow" in Blocked on This Page), by site, so
/// news.example.com and www.example.com share example.com's. Saved; a private window's are kept
/// until Ufolio quits only, never written down (as ShieldSettings keeps its site changes).
final class SiteAllowances: ObservableObject {
    static let shared = SiteAllowances()
    static let key = "forceFieldAllowed"

    @Published private(set) var saved: [String: [String]]
    @Published private(set) var session: [String: [String]] = [:]

    private init() {
        saved = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
    }

    /// The companies (by site) let through on `host`'s site. `privately`: for a private window, whose own choice wins
    /// while it lasts; a normal window only ever gets what's saved.
    func domains(for host: String?, privately: Bool = false) -> Set<String> {
        guard let host, !host.isEmpty else { return [] }
        let site = Domains.site(host)
        return Set((privately ? session[site] : nil) ?? saved[site] ?? [])
    }

    func set(_ domains: [String], allowed: Bool, on host: String, privately: Bool) {
        let site = Domains.site(host)
        // A normal window's change starts from what's saved: from what's in force, a private
        // window's companies (which win while it lasts) were written down with it.
        var now = privately ? self.domains(for: host, privately: true) : Set(saved[site] ?? [])
        if allowed { now.formUnion(domains) } else { now.subtract(domains) }
        let list = now.sorted()
        if privately {
            session[site] = list
        } else {
            // What's saved only: a private window's own choices for the site were wiped too.
            saved[site] = list.isEmpty ? nil : list
            UserDefaults.standard.set(saved, forKey: Self.key)
        }
        applied(to: site, privately: privately)
    }

    /// The last Stealth window closed: what it let through goes with it.
    func stealthEnded() {
        guard !session.isEmpty else { return }
        session = [:]
        // Once, and private tabs only: each site's tabs in every window were set up again, a site at a time.
        AllowRules.shared.prune(keeping: inUse)
        ContentBlocker.shared.reconfigure { _, privately in privately }
    }

    /// Every set of companies some site lets through, in any window.
    var inUse: Set<Set<String>> {
        Set(saved.keys.map { domains(for: $0) } + session.keys.map { domains(for: $0, privately: true) })
    }

    private func applied(to site: String, privately: Bool) {
        AllowRules.shared.prune(keeping: inUse)
        // The site's tabs get their rules again now; the page itself loads again once the
        // pop-up closes (as with the site's other switches). From a private window, its own tabs only: a normal
        // window never reads what it chose, and its tabs on the site were set up again for nothing.
        ContentBlocker.shared.reconfigure { host, isPrivate in host.map(Domains.site) == site && (isPrivate || !privately) }
    }
}

/// WebKit rule lists can't let something through that another list blocks ("ignore previous
/// rules" only reaches back within its own list), so a site with companies let through gets its
/// own copies of Force Field's ad and tracker lists, each ending in an exception for them. Those
/// lists are small, so a copy compiles in moments, made the first time a tab needs it.
///
/// The copies name the companies only, never the site (any site that lets the same ones through
/// shares them), and they're kept in a folder of their own that's emptied at every launch, so
/// nothing in them records where you've been, a private window's sites included.
/// Filter lists you added are big (a HaGeZi list is tens of megabytes) and aren't copied: what
/// they block stays blocked, and the panel says so.
final class AllowRules: @unchecked Sendable {
    static let shared = AllowRules()

    private var lists: [String: WKContentRuleList] = [:]
    private var setOf: [String: Set<String>] = [:]
    /// The list each copy was made from.
    private var baseOf: [String: String] = [:]
    private var compiling: Set<String> = []
    /// Copies WebKit wouldn't compile: not tried again on every page until Ufolio opens again.
    private var failed: Set<String> = []
    private var reconfigureScheduled = false

    private lazy var store: WKContentRuleListStore? = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("UfolioAllowRules", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return WKContentRuleListStore(url: folder)
    }()

    /// Lists whose blocks a site can let through: Force Field's own ads and trackers, and the
    /// rules pack's. Not cookies or https upgrades (nothing blocked), nor filter lists you added.
    static func exempts(_ identifier: String) -> Bool {
        let category = BuiltInRules.category(of: identifier)
        return category == .ads || category == .trackers
    }

    static func variantID(of base: String, letting domains: Set<String>) -> String {
        // The base list's name stays in it, so its blocks are still counted as ads or trackers.
        "ufolio-allow-" + base + "-" + BuiltInRules.fingerprint(base + "|" + domains.sorted().joined(separator: ","))
    }

    /// A list's rules with an exception at the end for each company let through: any load from
    /// it (or its subdomains) is let past every rule before.
    static func merged(_ json: String, letting domains: Set<String>) -> String? {
        guard var rules = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [Any] else { return nil }
        // Their widgets are shown too: let through, Taboola's and Outbrain's recommendations (and Google's ad slots)
        // still loaded, but the list's element hiding kept them out of sight.
        let marks = Set(domains.flatMap { widgetMarks[$0] ?? [] })
        if !marks.isEmpty {
            rules = rules.compactMap { rule in
                guard var dict = rule as? [String: Any], var action = dict["action"] as? [String: Any],
                      action["type"] as? String == "css-display-none", let selector = action["selector"] as? String else { return rule }
                let kept = Self.selectorParts(selector).filter { part in !marks.contains { part.lowercased().contains($0) } }
                if kept.isEmpty { return nil }
                action["selector"] = kept.joined(separator: ", ")
                dict["action"] = action
                return dict
            }
        }
        let exceptions: [Any] = domains.sorted().map { domain in
            ["trigger": ["url-filter": FilterConverter.domainFilter(domain)], "action": ["type": "ignore-previous-rules"]]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules + exceptions, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// What marks a company's widgets in element-hiding selectors (lower case).
    static let widgetMarks: [String: [String]] = {
        let google = ["adsbygoogle", "google_ads", "div-gpt-ad", "data-google-query-id"]
        return ["taboola.com": ["taboola"], "outbrain.com": ["outbrain"], "zemanta.com": ["outbrain"],
                "doubleclick.net": google, "googlesyndication.com": google, "googleadservices.com": google,
                "googletagservices.com": google]
    }()

    /// A selector list's selectors, split at the commas between them (not those inside brackets, brackets'
    /// quotes or :not(…)).
    static func selectorParts(_ selector: String) -> [String] {
        var parts: [String] = [], current = "", depth = 0, quote: Character?
        for ch in selector {
            if let q = quote { current.append(ch); if ch == q { quote = nil }; continue }
            switch ch {
            case "\"", "'": quote = ch
            case "(", "[": depth += 1
            case ")", "]": depth = max(0, depth - 1)
            case "," where depth == 0:
                parts.append(current.trimmingCharacters(in: .whitespaces)); current = ""; continue
            default: break
            }
            current.append(ch)
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts.filter { !$0.isEmpty }
    }

    /// The copy of `identifier` a page on `host` should get, if it lets anything through and the
    /// copy is ready (until then the usual list applies, and the tab is set up again once it is).
    func list(replacing identifier: String, host: String?, privately: Bool = false) -> WKContentRuleList? {
        guard Self.exempts(identifier) else { return nil }
        let domains = SiteAllowances.shared.domains(for: host, privately: privately)
        guard !domains.isEmpty else { return nil }
        let id = Self.variantID(of: identifier, letting: domains)
        if let list = lists[id] { return list }
        compile(id, from: identifier, letting: domains)
        return nil
    }

    private func compile(_ id: String, from base: String, letting domains: Set<String>) {
        guard !compiling.contains(id), !failed.contains(id), let store else { return }
        // Which list, found here; a built-in list's rules are written out away from the main thread too (they were
        // built here, as the page started). The rules pack's are read here, where it's kept.
        let builtIn = BuiltInRules.allCases.first { $0.identifier == base }
        let remote = builtIn == nil && base.hasPrefix("ufolio-remote-") ? RemoteRules.shared.ruleJSON : nil
        guard builtIn != nil || remote != nil else { return }
        compiling.insert(id)
        // The list is read and written out again away from the main thread: it was done there, as the page started.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let baseJSON = builtIn?.json ?? remote, let json = Self.merged(baseJSON, letting: domains) else {
                DispatchQueue.main.async { self?.compiling.remove(id); self?.failed.insert(id) }
                return
            }
            DispatchQueue.main.async { self?.compile(id, json: json, base: base, domains: domains, in: store) }   // WebKit's store on the main thread, as elsewhere
        }
    }

    private func compile(_ id: String, json: String, base: String, domains: Set<String>, in store: WKContentRuleListStore) {
        store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { [weak self] list, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.compiling.remove(id)
                // As an argument, not the format: a "%" in WebKit's message was read as one.
                if let error { NSLog("%@", "Ufolio: couldn't compile an allowed-companies list: \(error)") }
                guard let list else { self.failed.insert(id); return }
                // Done after it stopped being wanted (the company was blocked again meanwhile): thrown away.
                guard SiteAllowances.shared.inUse.contains(domains) else {
                    self.store?.removeContentRuleList(forIdentifier: id) { _ in }
                    return
                }
                self.lists[id] = list
                self.setOf[id] = domains
                self.baseOf[id] = base
                self.scheduleReconfigure()
            }
        }
    }

    /// Several copies finish together (one per list): the tabs are set up again once, not once each.
    private func scheduleReconfigure() {
        guard !reconfigureScheduled else { return }
        reconfigureScheduled = true
        DispatchQueue.main.async {
            self.reconfigureScheduled = false
            ContentBlocker.shared.reconfigure { host, privately in !SiteAllowances.shared.domains(for: host, privately: privately).isEmpty }
        }
    }

    /// Copies for companies no site lets through any more are thrown away, and (`currentPack`) copies of a rules
    /// pack that has since been replaced.
    func prune(keeping sets: Set<Set<String>>, currentPack: String? = nil) {
        for (id, domains) in setOf {
            let base = baseOf[id] ?? ""
            let oldPack = currentPack != nil && base.hasPrefix("ufolio-remote-") && base != currentPack
            guard !sets.contains(domains) || oldPack else { continue }
            lists[id] = nil
            setOf[id] = nil
            baseOf[id] = nil
            store?.removeContentRuleList(forIdentifier: id) { _ in }
        }
    }
}

// MARK: - The panel's list

/// One row of Blocked on This Page: a company and every one of its sites stopped here.
struct BlockedCompany: Identifiable, Equatable {
    let name: String
    var domains: [String]
    var count: Int
    var ads: Int
    var viaFilterList: Bool
    /// Every one of its sites is let through on this site.
    var allowed: Bool
    var id: String { name }

    /// The page's blocked sites grouped by company, plus any let through here that, being let
    /// through, no longer show up as blocked (so they can be blocked again). Most blocked first.
    static func rows(_ entries: [PageBlockedDomains.Entry], allowed: Set<String>) -> [BlockedCompany] {
        var byName: [String: BlockedCompany] = [:]
        func add(_ domain: String, count: Int, ads: Int, lists: Bool) {
            let name = TrackerCompanies.name(for: domain) ?? domain
            var row = byName[name] ?? BlockedCompany(name: name, domains: [], count: 0, ads: 0, viaFilterList: false, allowed: true)
            if !row.domains.contains(domain) { row.domains.append(domain) }
            row.count += count
            row.ads += ads
            row.viaFilterList = row.viaFilterList || lists
            row.allowed = row.allowed && allowed.contains(domain)
            byName[name] = row
        }
        for e in entries { add(e.domain, count: e.count, ads: e.ads, lists: e.viaFilterList) }
        for domain in allowed where !entries.contains(where: { $0.domain == domain }) { add(domain, count: 0, ads: 0, lists: false) }
        return byName.values
            .map { var r = $0; r.domains.sort(); return r }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// "Blocked on this page": a disclosure like This Site's, listing each company stopped here with
/// a switch to let it through on this site only.
struct BlockedHereDisclosure: View {
    let host: String
    @ObservedObject var page: PageBlockedDomains
    var isPrivate = false
    /// False with Force Field off or lowered here: nothing will be blocked, so it doesn't say "yet".
    var blocking = true
    let onChange: () -> Void
    @ObservedObject private var allowances = SiteAllowances.shared
    @State private var open = false

    private var site: String { Domains.site(host) }
    private var rows: [BlockedCompany] { BlockedCompany.rows(page.entries, allowed: allowances.domains(for: host, privately: isPrivate)) }
    private let rowHeight: CGFloat = 46

    var body: some View {
        let rows = rows
        let blocked = rows.filter { $0.count > 0 }.count
        VStack(spacing: 8) {
            Button { withAnimation(Motion.contentSmooth) { open.toggle() } } label: {
                HStack(spacing: 10) {
                    SymbolTile(symbol: "hand.raised.slash.fill", tint: .red)
                    Text("Blocked on this page").font(.headline)
                    Spacer()
                    if blocked > 0 {
                        Text(blocked == 1 ? "1 company" : "\(blocked.formatted()) companies")
                            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 10)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .guardCard()
            .accessibilityLabel(blocked == 0 ? "Blocked on this page" : "Blocked on this page, \(blocked) \(blocked == 1 ? "company" : "companies")")
            .accessibilityHint(open ? "Hides what was blocked" : "Shows what was blocked, and lets you allow a company on this site")
            if open { Group {
                if rows.isEmpty {
                    Text(blocking ? "Nothing blocked on this page yet." : "Force Field is off here, so nothing is blocked.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                } else {
                    list(rows)
                    Text("Allowing a company lets it load on \(site) only. The page loads again when you close this.")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
                }
            }.transition(.unfold) }
        }
    }

    /// Up to five rows show at once; more scroll inside the card, so the pop-up never outgrows the screen.
    private func list(_ rows: [BlockedCompany]) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    if i > 0 { Divider().padding(.leading, 48) }
                    rowView(row)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        // The hairlines between rows too: without them the last row was cut off by a few points.
        .frame(height: min(CGFloat(rows.count), 5.5) * rowHeight + CGFloat(max(0, min(rows.count, 6) - 1)))
        .guardCard()
        .transition(.unfold)
    }

    private func rowView(_ row: BlockedCompany) -> some View {
        let isAd = row.ads * 2 >= row.count && row.count > 0
        return HStack(spacing: 10) {
            // A symbol, not the company's icon: fetching it would mean contacting the very tracker
            // you just blocked.
            HStack(spacing: 10) {
                SymbolTile(symbol: isAd ? "megaphone.fill" : "eye.slash.fill", tint: isAd ? .orange : .indigo, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                    Text(detail(row)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText(row, isAd: isAd))
            Spacer(minLength: 6)
            if row.count > 0 {
                Text(row.count.formatted())
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                    .contentTransition(.numericText())
                    .accessibilityHidden(true)
            }
            Toggle("Allow", isOn: Binding(get: { row.allowed }, set: { allow in
                SiteAllowances.shared.set(row.domains, allowed: allow, on: host, privately: isPrivate)
                onChange()
            }))
            .toggleStyle(.switch)
            .switchTint()
            .controlSize(.small)
            .labelsHidden()
            .accessibilityLabel("Allow \(row.name) on \(site)")
            .help(row.allowed ? "Block \(row.name) on \(site) again" : "Let \(row.name) load on \(site) if the page doesn’t work without it")
        }
        .padding(.horizontal, 12)
        .frame(height: rowHeight)
    }

    private func detail(_ row: BlockedCompany) -> String {
        let domains = row.domains.joined(separator: ", ")
        let what = row.name == domains ? (row.ads * 2 >= row.count && row.count > 0 ? "Ads" : "Tracking") : domains
        if row.allowed && row.viaFilterList { return "Allowed · your filter lists still block it" }
        if row.allowed { return row.count > 0 ? "Allowed · \(what)" : "Allowed here" }
        return what
    }

    private func accessibilityText(_ row: BlockedCompany, isAd: Bool) -> String {
        var parts = [row.name, isAd ? "ads" : "tracking"]
        if row.count > 0 { parts.append("\(row.count) blocked") }
        if row.allowed { parts.append(row.viaFilterList ? "allowed, but your filter lists still block it" : "allowed on this site") }
        return parts.joined(separator: ", ")
    }
}
