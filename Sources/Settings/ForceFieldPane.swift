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
    @AppStorage(Prefs.cookiePolicy) private var cookies = CookiePolicy.blockThirdParty.rawValue
    @AppStorage(Prefs.forgetOnClose) private var forget = false
    @AppStorage(Prefs.autoShredOnQuit) private var shredOnQuit = false
    @ObservedObject private var hidden = HiddenElements.shared
    @State private var kept: [String] = KeptSites.all().sorted()
    @AppStorage("hagezi.level") private var hagezi = "none"
    @AppStorage("hagezi.popupAds") private var popupAds = true
    @State private var webAddress = ""
    @State private var askingAddress = false

    var body: some View {
        SettingsPage(pane: .forceField) {
            Section("Protection level") {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(BlockingMode.allCases) { option in
                        ChoiceCard(title: option.label, detail: option.detail, symbol: symbol(option), color: color(option),
                                   selected: mode == option.rawValue) { mode = option.rawValue }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
            }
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
                SettingToggle(title: "Milestone notices", detail: "A notice in the corner when Force Field passes 1,000, 10,000 and more ads and trackers. Mute one to pause them for a day.",
                              symbol: "bell.badge.fill", color: .red, isOn: $milestoneNotices)
            }
            Section {
                Picker(selection: Binding(get: { hagezi }, set: { id in HaGeZi.choose(HaGeZi.levels.first { $0.id == id }) })) {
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
                Text("Lists by HaGeZi, downloaded from GitHub and kept up to date every week. Bigger lists block more but take a little longer to set up.")
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(blocker.lists.filter { !HaGeZi.isHaGeZi($0) }) { list in
                    Toggle(isOn: Binding(get: { list.enabled }, set: { blocker.setEnabled(list, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(list.name)
                            Text("\(list.ruleCount.formatted()) rules").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu { Button("Remove List", role: .destructive) { blocker.remove(list) } }
                }
                HStack {
                    Button("Import from File…") { importFile() }
                    Button("Add from the Web…") { askingAddress = true }
                    Spacer()
                    if blocker.isWorking { ProgressView().controlSize(.small) }
                }
                if let status = blocker.status {
                    Text(status).font(.callout).foregroundStyle(blocker.statusIsError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
                SettingToggle(title: "Keep lists up to date", detail: "Refreshes lists added from the web once a week, quietly in the background.",
                              symbol: "arrow.triangle.2.circlepath", color: .green, isOn: $keepUpdated)
            } header: {
                Text("Your filter lists")
            } footer: {
                Text("Add EasyList, a hosts file or any Adblock Plus–style list. Works with Adblock Plus and uBlock Origin lists, hosts files and Safari content-blocker JSON.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Scripts", selection: $scripts) { ForEach(ScriptPolicy.allCases) { Text($0.label).tag($0.rawValue) } }
                Picker("Fingerprinting protection", selection: $fingerprint) { ForEach(FingerprintLevel.allCases) { Text($0.label).tag($0.rawValue) } }
                Picker("Cookies", selection: $cookies) { ForEach(CookiePolicy.allCases) { Text($0.label).tag($0.rawValue) } }
            } header: {
                Text("Defaults for every site")
            } footer: {
                Text("Each site can be set differently from the Force Field button in the toolbar. Blocking scripts or all cookies makes many sites stop working, so they’re best chosen for single sites.")
                    .foregroundStyle(.secondary)
            }
            Section {
                SettingToggle(title: "Shred a site when I close it",
                              detail: "Clears a site’s cookies and data once you close its last tab, so you’re signed out next time.",
                              symbol: "xmark.bin.fill", color: .orange, isOn: $forget)
                SettingToggle(title: "Shred all sites when Ufolio quits",
                              detail: "Every site forgets you each time you quit, except the sites you keep.",
                              symbol: "flame.fill", color: .red, isOn: $shredOnQuit)
                ForEach(kept, id: \.self) { site in
                    LabeledContent(site) {
                        Button("Don’t Keep") { KeptSites.set(site, kept: false); kept = KeptSites.all().sorted() }
                            .buttonStyle(.link)
                    }
                }
                HStack {
                    Spacer()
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
                    Text("Use View › Hide an Element… to hide a banner, a sticky video or anything else on a page, on every page of that site.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(hidden.sites.keys.sorted(), id: \.self) { site in
                        DisclosureGroup {
                            ForEach(hidden.selectors(for: site), id: \.self) { selector in
                                LabeledContent {
                                    Button("Show") { hidden.remove(selector, site: site) }.buttonStyle(.link)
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
        .alert("Add a filter list from the web", isPresented: $askingAddress) {
            TextField("https://…", text: $webAddress)
            Button("Add") {
                if let url = URL(string: webAddress.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true {
                    blocker.importFromWeb(url)
                }
                webAddress = ""
            }
            Button("Cancel", role: .cancel) { webAddress = "" }
        } message: {
            Text("Paste the address of an Adblock Plus–style list or hosts file.")
        }
    }

    private func symbol(_ mode: BlockingMode) -> String {
        switch mode { case .standard: "shield.lefthalf.filled"; case .strict: "shield.fill"; case .off: "shield.slash" }
    }
    private func color(_ mode: BlockingMode) -> Color {
        switch mode { case .standard: .purple; case .strict: .red; case .off: .gray }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        if panel.runModal() == .OK, let url = panel.url { blocker.importFile(url) }
    }
}
