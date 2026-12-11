import SwiftUI

struct GeneralSettings: View {
    @AppStorage(Prefs.tabLayout) private var layout = TabLayout.top.rawValue
    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue
    @AppStorage(Prefs.searchSuggestions) private var suggestions = true

    var body: some View {
        Form {
            Section {
                Picker("Tab layout", selection: $layout) {
                    Text("Original").tag(TabLayout.top.rawValue)
                    Text("Vertical").tag(TabLayout.side.rawValue)
                }
                .pickerStyle(.radioGroup)
                Text(layout == TabLayout.side.rawValue ? "Tabs in a sidebar down the side of the window."
                                                       : "Tabs along the top of the window, like Safari.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Search") {
                Picker("Search engine", selection: $engine) {
                    ForEach(SearchEngine.allCases) { Text($0.name).tag($0.rawValue) }
                }
                Toggle("Show search suggestions", isOn: $suggestions)
            }
        }
        .formStyle(.grouped)
    }
}

struct ForceFieldSettings: View {
    @AppStorage(Prefs.blockingMode) private var mode = BlockingMode.strict.rawValue
    @AppStorage(Prefs.hideCookieBanners) private var hideCookieBanners = true
    @AppStorage(Prefs.autoRejectCookies) private var autoRejectCookies = true
    @AppStorage(Prefs.collapseAdSpace) private var collapseAdSpace = true
    @AppStorage(Prefs.blockAnnoyances) private var blockAnnoyances = true
    @AppStorage(Prefs.blockChatWidgets) private var blockChatWidgets = false
    @AppStorage(Prefs.httpsUpgrade) private var httpsUpgrade = true
    @AppStorage(Prefs.globalPrivacyControl) private var gpc = true
    @AppStorage(Prefs.autoUpdateLists) private var autoUpdateLists = true

    var body: some View {
        Form {
            Section {
                Picker("Blocking", selection: $mode) {
                    ForEach(BlockingMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Text((BlockingMode(rawValue: mode) ?? .strict).detail)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Pages") {
                Toggle("Hide cookie banners", isOn: $hideCookieBanners)
                Toggle("Turn down cookie requests automatically", isOn: $autoRejectCookies)
                Toggle("Close the gaps left by blocked ads", isOn: $collapseAdSpace)
                Toggle("Block sign-in and newsletter pop-ups", isOn: $blockAnnoyances)
                Toggle("Block chat widgets", isOn: $blockChatWidgets)
            }
            Section("Privacy") {
                Toggle("Upgrade sites to HTTPS", isOn: $httpsUpgrade)
                Toggle("Ask sites not to sell or share my data", isOn: $gpc)
                Toggle("Keep filter lists up to date", isOn: $autoUpdateLists)
            }
        }
        .formStyle(.grouped)
    }
}
