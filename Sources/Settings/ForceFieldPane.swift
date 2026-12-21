import AppKit
import SwiftUI

/// Force Field: how hard it blocks, what it hides, extra lists, and the defaults every site gets.
struct ForceFieldPane: View {
    @ObservedObject private var blocker = ContentBlocker.shared
    @AppStorage(Prefs.blockingMode) private var mode = BlockingMode.strict.rawValue
    @AppStorage(Prefs.adBlockEnabled) private var ads = true
    @AppStorage(Prefs.milestoneNotices) private var milestoneNotices = true
    @AppStorage(Prefs.trackerBlockEnabled) private var trackers = true
    @AppStorage(Prefs.collapseAdSpace) private var collapse = true
    @AppStorage(Prefs.autoRejectCookies) private var autoReject = true
    @AppStorage(Prefs.hideCookieBanners) private var hideBanners = true
    @AppStorage(Prefs.blockAnnoyances) private var annoyances = true
    @AppStorage(Prefs.blockChatWidgets) private var chatWidgets = false
    @AppStorage(Prefs.autoUpdateLists) private var keepUpdated = true
    @AppStorage(Prefs.scriptPolicy) private var scripts = ScriptPolicy.allow.rawValue
    /// Until it's first chosen, what's really in force: the older on/off setting's choice.
    @AppStorage(Prefs.fingerprintMode) private var fingerprint = (Prefs.bool(Prefs.fingerprintProtection) ? FingerprintLevel.strict : .off).rawValue
    /// Until it's first chosen, what's really in force: Privacy's cross-site tracking switch.
    @AppStorage(Prefs.cookiePolicy) private var cookies = (Prefs.bool(Prefs.blockThirdPartyCookies) ? CookiePolicy.blockThirdParty : .allowAll).rawValue
    @AppStorage(Prefs.javaScript) private var javaScript = true
    @AppStorage(Prefs.forgetOnClose) private var forget = false
    @AppStorage(Prefs.autoShredOnQuit) private var shredOnQuit = false
    @AppStorage(Prefs.forgetAfter) private var forgetAfter = ForgetPolicy.defaultDelay
    @AppStorage(Prefs.adWallRemover) private var adWalls = true
    @AppStorage(Prefs.hideAppBanners) private var appBanners = true
    @AppStorage(Prefs.blockMiners) private var miners = true
    @AppStorage(Prefs.heavyPageWarning) private var busyTabs = true
    @AppStorage(Prefs.siteForgottenNotices) private var forgottenNotices = true
    @AppStorage(Prefs.autoplayWaits) private var autoplayWaits = false
    @ObservedObject private var hidden = HiddenElements.shared
    @ObservedObject private var siteShields = ShieldSettings.shared
    @State private var kept: [String] = KeptSites.all().sorted()
    @AppStorage("hagezi.level") private var hagezi = "none"
    // Off until chosen, as HaGeZi.isWanted reads it, so the switch shows what's in force.
    @AppStorage("hagezi.popupAds") private var popupAds = false
    @State private var webAddress = ""
    @State private var askingAddress = false
    /// A filter list waiting for "Remove" to be confirmed.
    @State private var removingList: FilterList?

    var body: some View {
        SettingsPage(pane: .forceField) {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(BlockingMode.allCases) { option in
                        ChoiceCard(title: option.label, detail: option.detail, symbol: symbol(option), color: color(option),
                                   // As BlockingMode.current reads it: an unknown stored value had no card chosen.
                                   selected: (BlockingMode(rawValue: mode) ?? .strict) == option) { mode = option.rawValue }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
            } header: { PaneHeading("Protection level") }
            Section("Stopped so far") { BlockTotals().padding(.vertical, 4) }
            Section("Built-in protection") {
                SettingToggle(title: "Block ads", detail: "Stops ads before they load, so pages open faster.",
                              symbol: "megaphone.fill", color: .red, isOn: $ads)
                SettingToggle(title: "Block trackers", detail: "Stops sites and ad companies following you from page to page.",
                              symbol: "antenna.radiowaves.left.and.right.slash", color: .indigo, isOn: $trackers)
                SettingToggle(title: "Collapse empty ad spaces", detail: "Closes the gaps and “Advertisement” labels blocked ads leave behind.",
                              symbol: "arrow.up.and.down.and.arrow.left.and.right", color: .purple, isOn: $collapse)
                SettingToggle(title: "Reject cookie banners automatically", detail: "Clicks “Reject all” on cookie pop-ups for you.",
                              symbol: "xmark.seal.fill", color: .pink, isOn: $autoReject)
                SettingToggle(title: "Hide cookie banners", detail: "Hides common “accept cookies” pop-ups without accepting anything.",
                              symbol: "eye.slash.fill", color: .gray, isOn: $hideBanners)
                SettingToggle(title: "Block annoyances", detail: "“Sign in with Google” pop-ups, push-notification prompts and newsletter pop-ups.",
                              symbol: "bell.slash.fill", color: .orange, isOn: $annoyances)
                SettingToggle(title: "Block chat widgets", detail: "Hides the support-chat bubbles many sites show in the corner.",
                              symbol: "bubble.left.and.bubble.right.fill", color: .blue, isOn: $chatWidgets)
                SettingToggle(title: "Remove ad walls", detail: "Takes away “turn off your ad blocker” pop-ups that cover the page, and lets it scroll again.",
                              symbol: "rectangle.slash.fill", color: .teal, isOn: $adWalls)
                SettingToggle(title: "Hide “Open in app” banners", detail: "Hides the bars and pop-ups that ask you to open a site in its app instead.",
                              symbol: "iphone.slash", color: .cyan, isOn: $appBanners)
                SettingToggle(title: "Block crypto-miners", detail: "Stops sites secretly using your Mac to mine cryptocurrency.",
                              symbol: "cpu.fill", color: .brown, isOn: $miners)
                SettingToggle(title: "Videos wait for a click", detail: "Videos and sounds don’t start until you click them. You can change it for a single site from the Force Field pop-up.",
                              symbol: "play.slash.fill", color: .mint, isOn: $autoplayWaits)
            }
            Section("Notices") {
                SettingToggle(title: "Milestone notices", detail: "A notice in the corner when Force Field passes 1,000, 10,000 and more ads and trackers. Mute one to pause them for a day.",
                              symbol: "bell.badge.fill", color: .red, isOn: $milestoneNotices)
                SettingToggle(title: "Busy tab notices", detail: "A notice when a tab you’re not looking at keeps your Mac working hard, so you can put it to sleep.",
                              symbol: "gauge.with.dots.needle.67percent", color: .orange, isOn: $busyTabs)
                SettingToggle(title: "Site forgotten notices", detail: "A notice when a site you closed has its cookies and website data cleared, as you chose with Forget on Close.",
                              symbol: "eraser.fill", color: .teal, isOn: $forgottenNotices)
            }
            Section {
                // An id this version doesn't know is no list at all (as HaGeZi.isWanted reads it): None, not a blank picker.
                Picker(selection: Binding(get: { HaGeZi.levels.contains { $0.id == hagezi } ? hagezi : "none" }, set: { id in HaGeZi.choose(HaGeZi.levels.first { $0.id == id }) })) {
                    Text("None").tag("none")
                    ForEach(HaGeZi.levels, id: \.id) { Text($0.name).tag($0.id) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("HaGeZi block list")
                        Text(HaGeZi.levels.first { $0.id == hagezi }?.detail ?? "Off. Force Field’s own protection is still on.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                SettingToggle(title: "Block pop-up ads", detail: HaGeZi.popupAds.detail,
                              isOn: Binding(get: { popupAds }, set: { HaGeZi.setPopupAds($0) }))
            } header: {
                Text("Extra block list")
            } footer: {
                Text("Lists by HaGeZi, downloaded from GitHub. Bigger lists block more but take a little longer to set up.")
                    .foregroundStyle(.secondary)
            }
            UBlockSection(blocker: blocker)
            UpdatesSection()
            Section {
                // Only the lists Extra Block List looks after are left out: another HaGeZi list you added yourself
                // (tif.txt, say) was in force but listed nowhere, so it couldn't be switched off or removed.
                ForEach(blocker.lists.filter { !HaGeZi.isManaged($0) && !UBlockOrigin.isManaged($0.sourceURL) }) { list in
                    // Kept in the lists' own file, not settings: "Saved" is told itself.
                    Toggle(isOn: Binding(get: { list.enabled }, set: { blocker.setEnabled(list, $0); SettingsWindow.model.saved += 1 })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(list.name)
                            Text("\(list.ruleCount.formatted()) \(list.ruleCount == 1 ? "rule" : "rules")").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .switchTint()
                    .controlSize(.small)
                    // Asked first: a right-click deleted the list and its rules at once, with no way back.
                    .contextMenu { Button("Remove List…", role: .destructive) { removingList = list } }
                    .accessibilityAction(named: "Remove List") { removingList = list }   // the right-click menu alone was hard to reach
                }
                HStack {
                    Button("Import from File…") { importFile() }
                    Button("Add from the Web…") { askingAddress = true }
                    Spacer()
                    if blocker.isWorking { ProgressView().controlSize(.small).accessibilityLabel("Updating filter lists") }
                }
                if let status = blocker.status {
                    Text(status).font(.callout).foregroundStyle(blocker.statusIsError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
                SettingToggle(title: "Keep lists up to date", detail: "Refreshes every web list daily in the background, and uBlock Origin’s Quick fixes every 3 hours.",
                              symbol: "arrow.triangle.2.circlepath", color: .green, isOn: $keepUpdated)
                BlockListStatusRow(blocker: blocker)   // last updated, rules in force, Update Now
            } header: {
                Text("Your filter lists")
            } footer: {
                Text("Add EasyList, a hosts file or any Adblock Plus–style list. Works with Adblock Plus and uBlock Origin lists, hosts files and Safari content-blocker JSON.")
                    .foregroundStyle(.secondary)
            }
            Section {
                // With JavaScript off in Privacy & Security no script runs anywhere, so the picker says so.
                // Each as ShieldSettings.defaults reads it: a value this version doesn't know (synced from a newer one)
                // left the picker blank.
                Picker("Scripts", selection: javaScript ? Binding<String>(get: { ScriptPolicy(rawValue: scripts)?.rawValue ?? ScriptPolicy.allow.rawValue },
                                                                  set: { scripts = $0 })
                                                        : .constant(ScriptPolicy.blockAll.rawValue)) {
                    ForEach(ScriptPolicy.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .disabled(!javaScript)
                Picker("Fingerprinting protection", selection: Binding(
                    get: { FingerprintLevel(rawValue: fingerprint)?.rawValue ?? (Prefs.bool(Prefs.fingerprintProtection) ? FingerprintLevel.strict : .off).rawValue },
                    set: { fingerprint = $0 })) { ForEach(FingerprintLevel.allCases) { Text($0.label).tag($0.rawValue) } }
                Picker("Cookies", selection: Binding(
                    get: { CookiePolicy(rawValue: cookies)?.rawValue ?? (Prefs.bool(Prefs.blockThirdPartyCookies) ? CookiePolicy.blockThirdParty : .allowAll).rawValue },
                    set: { cookies = $0 })) { ForEach(CookiePolicy.allCases) { Text($0.label).tag($0.rawValue) } }
            } header: {
                Text("Defaults for every site")
            } footer: {
                Text("Each site can be set differently from the Force Field button in the toolbar. Blocking scripts or all cookies makes many sites stop working, so they’re best chosen for single sites.")
                    .foregroundStyle(.secondary)
            }
            Section {
                SettingToggle(title: "Shred a site when I close it",
                              detail: "A site’s cookies and website data are cleared a while after its last tab closes. Sites you keep, and the accounts you sign in to them with, are never touched.",
                              symbol: "xmark.bin.fill", color: .orange, isOn: $forget)
                // Also when only single sites are set to forget (from their Force Field settings): it's when they go too.
                if forget || siteShields.sites.values.contains(where: { $0.forgetOnClose == "on" }) {
                    // As ForgetPolicy reads it: an unknown stored value showed a blank choice.
                    Picker("When to shred", selection: Binding(get: { ForgetPolicy.choices.contains(forgetAfter) ? forgetAfter : ForgetPolicy.defaultDelay },
                                                               set: { forgetAfter = $0 })) {
                        Text("After 1 minute").tag(60.0)
                        Text("After 10 minutes").tag(600.0)
                        Text("After 1 hour").tag(3600.0)
                        Text("When Ufolio quits").tag(-1.0)
                    }
                    .accessibilityHint("How long after a site’s last tab closes its data is cleared")
                }
                SettingToggle(title: "Shred all sites when Ufolio quits",
                              detail: "Every site except the ones you keep forgets you when you quit, and Ufolio starts with a new window.",
                              symbol: "flame.fill", color: .red, isOn: $shredOnQuit)
                ForEach(kept, id: \.self) { site in
                    LabeledContent(site) {
                        Button("Don’t Keep") { KeptSites.set(site, kept: false); kept = KeptSites.all().sorted() }
                            .buttonStyle(.link)
                            .accessibilityLabel("Don’t keep \(site)")   // every row's button was read alike
                    }
                }
                LabeledContent("Cookies and data saved by websites") {
                    Button("Shred Site Data…") { Shredder.confirmShredAll(in: NSApp.keyWindow) }
                }
            } header: {
                Text("Shred")
            } footer: {
                Text(kept.isEmpty
                     ? "Shredding clears cookies and website data, so sites sign you out and forget you. History and bookmarks stay. To stay signed in to a site, turn on “Keep data when shredding” in its Force Field settings."
                     : "Shredding clears cookies and website data, so sites sign you out and forget you. History and bookmarks stay, and so do the sites listed above.")
                    .foregroundStyle(.secondary)
            }
            Section {
                if hidden.sites.isEmpty {
                    EmptyNote("Use View › Hide an Element… to hide a banner, a sticky video or anything else on a page, on every page of that site.")
                } else {
                    ForEach(hidden.sites.keys.sorted(), id: \.self) { site in
                        DisclosureGroup {
                            ForEach(hidden.selectors(for: site), id: \.self) { selector in
                                LabeledContent {
                                    Button("Show") { hidden.remove(selector, site: site) }.buttonStyle(.link)
                                        .accessibilityLabel("Show \(selector) on \(site) again")   // read as a bare "Show" on every row
                                } label: {
                                    Text(selector).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                }
                            }
                        } label: {
                            LabeledContent(site) {
                                Text("\(hidden.selectors(for: site).count) hidden").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("Hidden elements")
            }
        }
        .onAppear { kept = KeptSites.all().sorted() }
        .onChange(of: SettingsWindow.model.isOpen) { _, open in if open { kept = KeptSites.all().sorted() } }   // kept or let go while closed
        // A site kept or let go from its Force Field panel shows up here without reopening the pane.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            // Not with Settings closed (its panes stay alive): block counts are saved several times a second as you browse.
            guard SettingsWindow.model.isOpen else { return }
            let now = KeptSites.all().sorted()
            if now != kept { kept = now }
        }
        .ask(about: $removingList) { list in
            .delete("Remove “\(list.name)”?", list.sourceURL == nil ? "Its rules stop blocking. To use it again, import the file again."
                                                                   : "Its rules stop blocking. You can add it again from its web address.",
                    button: "Remove") { blocker.remove(list) }
        }
        .ask($askingAddress) {
            Ask(title: "Add a filter list from the web",
                message: "Paste the address of an Adblock Plus–style list or hosts file.",
                symbol: "shield.fill",
                field: .init(placeholder: "https://…", text: $webAddress),
                answers: [.init(title: "Add") { addFromWeb(); webAddress = "" }],
                cancelled: { webAddress = "" })
        }
    }

    private func symbol(_ mode: BlockingMode) -> String {
        switch mode { case .standard: "shield.lefthalf.filled"; case .strict: "shield.fill"; case .off: "shield.slash" }
    }
    private func color(_ mode: BlockingMode) -> Color {
        switch mode { case .standard: .purple; case .strict: .red; case .off: .gray }
    }

    /// An address typed without its scheme gets https://; anything that still isn't a web address
    /// says so, rather than the button doing nothing.
    private func addFromWeb() {
        var text = webAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, host.contains(".") || host == "localhost" else {
            blocker.status = "That isn’t a web address. It should start with https://"
            blocker.statusIsError = true
            return
        }
        blocker.importFromWeb(url)
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        if panel.runModal() == .OK, let url = panel.url { blocker.importFile(url) }
    }
}


/// uBlock Origin's lists and scriptlets, from its GitHub, with one switch.
private struct UBlockSection: View {
    @ObservedObject var blocker: ContentBlocker
    @ObservedObject private var ublock = UBlockOrigin.shared
    @AppStorage(Prefs.uBlockOrigin) private var on = true

    var body: some View {
        Section {
            SettingToggle(title: "uBlock Origin",
                          detail: "Its filter lists and scriptlets, straight from its GitHub: what keeps YouTube’s and other sites’ newest ad tricks covered within hours.",
                          symbol: "hand.raised.fill", color: .red,
                          isOn: Binding(get: { on }, set: { value in
                              on = value
                              UBlockOrigin.shared.keepListsInPlace()
                              if value { UpdateCenter.shared.checkNow() }
                          }))
            if on {
                let lists = blocker.lists.filter { UBlockOrigin.isManaged($0.sourceURL) }
                let rules = lists.reduce(0) { $0 + $1.ruleCount }
                LabeledContent("In force") {
                    Text(lists.isEmpty ? "Downloading…"
                         // "1 lists" and "1 rules" while only one had come in.
                         : "\(lists.count) \(lists.count == 1 ? "list" : "lists") · \(rules.formatted()) \(rules == 1 ? "rule" : "rules") · \(ublock.filterCount.formatted()) scriptlet \(ublock.filterCount == 1 ? "filter" : "filters")")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("uBlock Origin")
        } footer: {
            Text("uBlock Origin is by Raymond Hill and contributors (GPLv3). Its scriptlets run inside the pages its lists name, before the page’s own code.")
                .foregroundStyle(.secondary)
        }
    }
}

extension UpdateCenter.Source {
    /// Switched off (Keep lists up to date, uBlock Origin or Block ads), so nothing is checked: a problem it had before
    /// is old news. Settings' home page said "Updates need a look" for good after one was switched off mid-failure.
    @MainActor var isSwitchedOff: Bool {
        (id == "filter-lists" && !Prefs.bool(Prefs.autoUpdateLists)) || (id == "ublock-scriptlets" && !Prefs.bool(Prefs.uBlockOrigin))
            || (id == "youtube" && !Prefs.bool(Prefs.adBlockEnabled))
    }
}

/// The Update Center: each source, when it was last checked and last changed, and Check Now.
private struct UpdatesSection: View {
    @ObservedObject private var center = UpdateCenter.shared
    @AppStorage(Prefs.autoUpdateLists) private var keepListsUpdated = true
    @AppStorage(Prefs.uBlockOrigin) private var uBlockOn = true
    @AppStorage(Prefs.adBlockEnabled) private var adsOn = true

    var body: some View {
        Section {
            ForEach(center.sources) { source in
                let record = center.records[source.id]
                // With Keep lists up to date off, the lists aren't refreshed: it still said "Checked just now".
                let off = (source.id == "filter-lists" && !keepListsUpdated) || (source.id == "ublock-scriptlets" && !uBlockOn)
                    || (source.id == "youtube" && !adsOn)   // switched off: nothing is checked, so no time to show
                // Redrawn each minute, so "5 minutes ago" stays true while the pane is open.
                TimelineView(.everyMinute) { _ in
                SettingRow(symbol: source.symbol, color: .indigo, title: source.name, detail: off ? "Off" : line(for: record)) {
                    if off {
                        EmptyView()
                    } else if center.running.contains(source.id) {
                        ProgressView().controlSize(.small).accessibilityLabel("Checking \(source.name)")
                    } else if record?.problem != nil {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .help(record?.problem ?? "").accessibilityLabel("Couldn’t check: \(record?.problem ?? "")")
                    }
                }
                }
                .help(source.detail)
            }
        } header: {
            // Check Now beside the heading, small as the pane's switches are (in a row of its own it looked heavy).
            HStack {
                Text("Updates")
                Spacer()
                Button(center.running.isEmpty ? "Check Now" : "Checking…") { center.checkNow() }
                    .controlSize(.small)
                    .disabled(!center.running.isEmpty)
                    .textCase(nil)
            }
        } footer: {
            Text("Ufolio keeps Force Field up to date by itself, in the background. Nothing here needs an app update.")
                .foregroundStyle(.secondary)
        }
    }

    private func line(for record: UpdateCenter.Record?) -> String {
        // A problem first: one that has never checked successfully said only "Not checked yet".
        if let problem = record?.problem { return "Couldn’t check: \(problem)" }
        guard let record, let checked = record.checked else { return "Not checked yet" }
        var parts = ["Checked \(Self.ago(checked))"]
        if let changed = record.changed { parts.append("updated \(Self.ago(changed))") }
        return parts.joined(separator: " · ")
    }
    /// "just now" for the last minute (rather than "in 0 seconds"), then "5 minutes ago" and so on.
    private static func ago(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 60 ? "just now" : relative.localizedString(for: date, relativeTo: Date())
    }
    private static let relative: RelativeDateTimeFormatter = { let f = RelativeDateTimeFormatter(); f.unitsStyle = .full; return f }()
}
