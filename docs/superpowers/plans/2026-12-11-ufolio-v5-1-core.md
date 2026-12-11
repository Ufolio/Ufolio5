# Ufolio v5, Plan 1 of 5: Core browser Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A fast AppKit WebKit browser with tabs, an address bar, both layouts (Original and Vertical) and Ufolio2's ad blocker, plus a repeatable smoothness measurement on the owner's iMac.

**Architecture:** One Swift module compiled by `swiftc` (as Ufolio2 is), on a `v5` branch of `Ufolio/Ufolio2` with the old `Sources/` removed. Window chrome is AppKit (`NSToolbar`, `NSSplitViewController`, `WKWebView`); SwiftUI only inside the Settings window. Logic with no UI lives in `Sources/Core/` and is tested by a small runner compiled with `swiftc`, because the installed Command Line Tools have neither XCTest nor Swift Testing.

**Tech Stack:** Swift 6.3, AppKit, WebKit, SwiftUI (Settings only), bash.

**Spec:** `docs/superpowers/specs/2026-12-11-ufolio-v5-design.md`

**The five plans:** 1 Core browser (this). 2 Data: bookmarks, history, downloads, session restore, migration incl. Spaces. 3 Autofill. 4 Sync + PushQuick. 5 Updates, release pipeline, the basics (find, private windows, zoom, print, start page), first beta. Each ends in a build the owner can try.

## Global Constraints

- Bundle ID `com.danxharvard.hushbrowser`, app name "Ufolio Browser", binary `Hush`, minimum macOS 15.0 (`-target <arch>-apple-macos15.0`).
- Only Apple's standard components for chrome. No custom blur, frosting, glow, shadows or animated backgrounds.
- Storage stays Ufolio2's: same `UserDefaults` keys and `~/Library/Application Support/Hush Browser/` files; additive changes only.
- Never mention "Tahoe" in anything pushed to GitHub. Commit with `git -c user.name="$(git config user.name)" -c user.email="$(git config user.email)" commit ...`, never printing those values. No force-push. Don't push the `v5` branch or tag anything without the owner's say-so.
- Ask the owner before any step that opens a window; launch with `open -g`.
- Every commit message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

- Look: as close as possible to Apple's Liquid Glass design (Safari 26), reached with standard AppKit components and the `macos-dev:macos-development` / `apple-hig` skills (owner request, 11 Dec).

## Review Focus

1. **Address bar text that looks half like a URL** ("localhost:3000", "192.168.1.1", "printer.local", "e.g. this", "what is 2.5") must go to the obvious place: pinned in Task 2.
2. **Closing the last tab** closes the window, as in Safari, and never leaves an empty window: pinned in Task 2.
3. **250 open tabs**: only the selected and recently used tabs hold a web view: pinned in Task 2 (suspension rule) and checked by hand in Task 7.
4. **Launch with unchanged filter lists** must not recompile rule lists: pinned in Task 5.
5. **A tampered signed rules file** is rejected and the bundled copy is used: pinned in Task 5.

---

### Task 1: Branch, skeleton, build and test runner

**Files:**
- Clone: `https://github.com/Ufolio/Ufolio2` to `~/Developer/Ufolio2` (if no clone exists), then `git switch -c v5` from `main` at `v0.66.1`.
- Delete: `Sources/` (all), `wallpapers/`, `rules/wallpapers.json*`, `scripts/publish-wallpapers.py`, `scripts/logo-concepts.swift`
- Create: `Sources/App/UfolioApp.swift`, `Sources/Core/.keep`, `Tests/TestKit.swift`, `Tests/main.swift`, `Tests/SmokeTests.swift`, `scripts/test.sh`
- Modify: `scripts/build-app.sh` (compile `$(find Sources -name '*.swift')` instead of `Sources/*.swift`), `VERSION` → `5.0.0-dev`

**Interfaces:**
- Produces: `func expect(_ ok: @autoclosure () -> Bool, _ what: String, file: String = #file, line: Int = #line)`, `func test(_ name: String, _ body: () throws -> Void)` in `Tests/TestKit.swift`; `Tests/main.swift` calls every `register…Tests()` function and exits non-zero on any failure. `scripts/test.sh` compiles `Sources/Core/**/*.swift` + `Tests/*.swift` with `swiftc` (no `-parse-as-library`, because `Tests/main.swift` is top-level code) into `build/tests` and runs it.
- Produces: `@main enum UfolioApp { static func main() }` creating `NSApplication`, an `AppDelegate` and one empty `NSWindow` titled "Ufolio Browser".

- [ ] **Step 1:** Write `Tests/SmokeTests.swift` with `func registerSmokeTests() { test("runner works") { expect(1 + 1 == 2, "arithmetic") } ; test("runner reports failure") { expect(false, "deliberate") } }`.
- [ ] **Step 2:** Run `./scripts/test.sh`. Expected: `1 passed, 1 failed`, exit code 1. Then delete the deliberate failure and run again. Expected: `1 passed, 0 failed`, exit 0.
- [ ] **Step 3:** Write `UfolioApp.swift`, update `build-app.sh` and `VERSION`.
- [ ] **Step 4:** Run `./scripts/build-app.sh --quick`. Expected: `build/Ufolio Browser.app` exists; `defaults read "$PWD/build/Ufolio Browser.app/Contents/Info" CFBundleIdentifier` prints `com.danxharvard.hushbrowser`.
- [ ] **Step 5:** Commit: `v5: start from a clean skeleton`.

### Task 2: Tab list and address input (Core)

**Files:**
- Create: `Sources/Core/TabList.swift`, `Sources/Core/AddressInput.swift`
- Test: `Tests/TabListTests.swift`, `Tests/AddressInputTests.swift`

**Interfaces:**
- Produces: `struct TabID: Hashable, Codable { let raw: UUID }`; `struct TabState: Codable, Equatable { var id: TabID; var url: URL?; var title: String; var lastSelected: Date; var isSuspended: Bool }`;
  `final class TabList { private(set) var tabs: [TabState]; private(set) var selectedID: TabID?; @discardableResult func open(_ url: URL?, after: TabID?, select: Bool, now: Date) -> TabID; func close(_ id: TabID) -> TabID?  /* new selection; nil = no tabs left */; func select(_ id: TabID, now: Date); func move(_ id: TabID, to index: Int); func suspendCandidates(now: Date, keepRecent: Int, idleAfter: TimeInterval) -> [TabID] }`
- Produces: `enum AddressInput { static func resolve(_ text: String, search: (String) -> URL) -> URL? }` (nil for empty/whitespace).

- [ ] **Step 1: Write failing tests**
  - `close selects right neighbour`: tabs A,B,C, select B, close B → returns C's id.
  - `close last-positioned selects left`: select C, close C → returns B.
  - `close only tab returns nil`: one tab, close → `nil`, `tabs.isEmpty`.
  - `open after inserts next to it`: open X after A in A,B → order A,X,B.
  - `suspend candidates`: 250 tabs, `lastSelected` 1 s apart, selected = newest; `suspendCandidates(now:, keepRecent: 10, idleAfter: 600)` with `now` = newest + 3600 → 240 ids, excludes selected and the 10 most recent, excludes already-suspended.
  - AddressInput, with `search = { URL(string: "https://s.test/?q=\($0)")! }`:
    `"example.com"` → `https://example.com`; `"https://a.b/c"` → unchanged; `"localhost:3000"` → `http://localhost:3000`; `"192.168.1.1"` → `http://192.168.1.1`; `"printer.local"` → `http://printer.local`; `"hello world"` → search; `"e.g. this"` → search; `"what is 2.5"` → search; `"  example.com  "` → `https://example.com`; `""` → `nil`; `"about:blank"` → `about:blank`.
- [ ] **Step 2:** `./scripts/test.sh`. Expected: these fail (types missing → compile error first; then failures).
- [ ] **Step 3:** Implement both files. Rule for AddressInput: has a scheme → as is; no spaces and (contains a dot with a valid-looking TLD of 2+ letters, or is `localhost[:port]`, an IPv4 address, or ends `.local`) → URL (`http` for localhost/IP/.local, else `https`); otherwise search.
- [ ] **Step 4:** `./scripts/test.sh`. Expected: all pass.
- [ ] **Step 5:** Commit: `v5: tab list and address input`.

### Task 3: Shared support carried from Ufolio2

**Files:**
- Create: `Sources/Core/Prefs.swift`, `Sources/Core/AppPaths.swift`, `Sources/Core/Domains.swift` — ported from Ufolio2 `v0.66.1` (`SettingsStore.swift` holds `Prefs`/`AppPaths`; find `Domains` with `git grep -n "enum Domains" v0.66.1`). Keep only the members the blocker (Task 5), the window (Task 4) and the layout setting (Task 6) use; same key strings and same folder (`Hush Browser`).
- Test: `Tests/SupportTests.swift`

**Interfaces:**
- Produces: whatever subset of `Prefs` / `AppPaths` / `Domains` the ported blocker needs, with Ufolio2's names unchanged, plus Ufolio2's `Prefs.tabLayout` (`"tabLayout"`) holding Ufolio2's `TabLayout` raw values: `.top` = Original, `.side` = Vertical, default `.top` when absent (Sync already carries this key), and `Prefs.sideTabsWidth` (default 250).
- Produces: `Prefs.searchURL(for query: String) -> URL` using Ufolio2's search-engine preference and default.

- [ ] **Step 1:** Tests: `AppPaths.support` ends with `Application Support/Hush Browser`; `Domains.site("www.news.bbc.co.uk")` equals Ufolio2's result (copy the expectation from running Ufolio2's function once, see Task 5 step 1 method); layout default is `TabLayout.top` on a fresh `UserDefaults(suiteName:)`.
- [ ] **Step 2:** Run, expect failures. **Step 3:** Port. **Step 4:** Run, expect pass.
- [ ] **Step 5:** Commit: `v5: carry over prefs, paths and domains`.

### Task 4: Browser window, tabs and address bar (Original layout)

**Files:**
- Create: `Sources/App/AppDelegate.swift`, `Sources/Window/BrowserWindowController.swift`, `Sources/Window/Toolbar.swift`, `Sources/Window/TabBar.swift`, `Sources/Window/WebContainer.swift`, `Sources/Window/WebViewFactory.swift`, `Sources/App/MainMenu.swift`
- Modify: `Sources/App/UfolioApp.swift`

**Interfaces:**
- Consumes: `TabList`, `AddressInput.resolve`, `Prefs.searchURL(for:)`.
- Produces: `final class BrowserWindowController: NSWindowController { let tabs: TabList; func openTab(_ url: URL?, select: Bool); func closeTab(_ id: TabID); func webView(for id: TabID) -> WKWebView? }`; `WebViewFactory.make() -> WKWebView` (the one place a `WKWebViewConfiguration` is built; Task 5 hooks the blocker here); `WebContainer` holds at most the web views of unsuspended tabs and shows the selected one.

- [ ] **Step 1:** Build the window: `NSWindow` with `.fullSizeContentView`, `toolbarStyle = .unified`, standard `NSToolbar` items in order: back/forward (`NSToolbarItemGroup`), sidebar toggle (hidden in Original), flexible space, address field (`NSSearchField`-styled `NSTextField` in an `NSToolbarItem`, centred), flexible space, shield item (placeholder until Task 5), share (`NSSharingServicePickerToolbarItem`), new tab. Tab bar: an AppKit view below the toolbar, plain `NSButton`-based tabs with title, favicon and a close button; tabs shrink to a minimum width, then the strip scrolls. No layer effects.
- [ ] **Step 2:** Menu and keys (match Safari): ⌘T new tab, ⌘W close tab, ⌘L focus address, ⌘R reload, ⌘⇧] / ⌘⇧[ next/previous tab, ⌘1–⌘9 select tab, ⌘[ / ⌘] back/forward, ⌘N new window, ⌘Q quit. Closing the last tab closes the window.
- [ ] **Step 3:** `./scripts/build-app.sh --quick`. Expected: builds with no warnings from `Sources/Window`.
- [ ] **Step 4:** Ask the owner, then `open -g "build/Ufolio Browser.app"`. Check by hand: three tabs on three sites; address bar shows the page's URL; typing "hello world" searches; ⌘W on the last tab closes the window; back/forward work. Record result in the commit message body.
- [ ] **Step 5:** Commit: `v5: browser window with tabs and address bar`.

### Task 5: Ad blocker port

**Files:**
- Create (ported from `v0.66.1`, behaviour unchanged): `Sources/Blocker/ContentBlocker.swift`, `Sources/Core/FilterConverter.swift`, `Sources/Blocker/RemoteRules.swift`, `Sources/Blocker/YouTubeAds.swift`, `Sources/Blocker/Blocklists.swift` (drop `HaGeZiSection` view until Settings needs it), `Sources/Blocker/Fingerprinting.swift`, plus the `UserScripts` and `BuiltInRules` enums. Drop: zapper rules (`installZapperRules`), anything only Stealth/Spaces used. Keep `insecureAllowed`.
- Create: `Sources/Core/RuleListCache.swift`, `Sources/Window/ShieldItem.swift`
- Modify: `Sources/Window/WebViewFactory.swift` (call `ContentBlocker.shared.attach(_:)`), navigation delegate (call `update(_:forHost:)` on main-frame navigation), `scripts/build-app.sh` keeps copying `youtube-ads.js`, `youtube-shield.js`, `forcefield.json`.
- Test: `Tests/BlockerTests.swift`, `Tests/fixtures/filters.txt`, `Tests/fixtures/filters.expected.json`

**Interfaces:**
- Consumes: `Prefs`, `AppPaths`, `Domains` (Task 3), `WebViewFactory` (Task 4).
- Produces (names kept from Ufolio2): `ContentBlocker.shared.prepare()`, `attach(_ controller: WKUserContentController)`, `update(_ controller:, forHost: String?)`, `isShieldsDown(_ host: String) -> Bool`, `setShields(_ up: Bool, for host: String, privately: Bool)`; stats `ads`, `trackers`.
- Produces: `struct RuleListCache { init(defaults: UserDefaults); func needsCompile(identifier: String, source: Data) -> Bool; func markCompiled(identifier: String, source: Data) }` (SHA-256 of `source` stored per identifier), used by `ContentBlocker` before every `WKContentRuleListStore.compileContentRuleList` call.

- [ ] **Step 1: Pin today's behaviour.** Write `Tests/fixtures/filters.txt` (about 40 lines: hosts-file lines, `||domain^` rules with `$third-party`/`$domain=`, exceptions `@@`, generic and scoped `##` cosmetic rules, comments, junk). In a scratch dir, compile Ufolio2 `v0.66.1`'s `FilterConverter.swift` (plus whatever it needs) with a 5-line driver that prints `convert(text).json` for the fixture, and save the output as `filters.expected.json`.
- [ ] **Step 2: Failing tests:**
  - `converter matches Ufolio2`: v5 `FilterConverter.convert(fixture).json`, parsed as JSON, equals `filters.expected.json` parsed.
  - `signed forcefield accepted`: `RemoteRules.isSigned(contents of rules/forcefield.json, signature: rules/forcefield.json.sig)` → true; same for `youtube-ads.js` / `youtube-shield.js` via `YouTubeAds`.
  - `tampered rules rejected`: flip one byte → false.
  - `unchanged list not recompiled`: `markCompiled("x", data)` then `needsCompile("x", data)` → false; changed data → true; unknown id → true.
  - `shields down survives`: set `shieldsDown = ["example.com"]` in a test suite's defaults → `isShieldsDown("www.example.com")` equals Ufolio2's answer for the same input.
  (If `isSigned`/`ContentBlocker` need WebKit, add `-framework WebKit` to `scripts/test.sh`; they stay out of `Sources/Core` but the runner may compile the `Sources/Blocker` files too.)
- [ ] **Step 3:** Run tests, expect failures. **Step 4:** Port the files; add `RuleListCache` and use it. **Step 5:** Run tests, expect pass.
- [ ] **Step 6: Shield toolbar item:** `NSToolbarItem` with an SF Symbol (`shield.lefthalf.filled`), a popover (`NSPopover`, SwiftUI content) showing the Force Field scene, a "Blocking on this site" toggle (calls `setShields`) and the count blocked on this page.
  **Force Field scene (owner request, 11 Dec):** port Ufolio2's saucer-and-alien animation (`v0.66.1:Sources/BrowserWindow.swift`, the Force Field `Canvas` from about line 1523: stars, saucer, pilot, beams pulling ads in; greys out when shields are down) into `Sources/Blocker/ForceFieldScene.swift`. It animates only while the popover is open (`TimelineView` paused otherwise) and caps at 30 fps on Intel, so it costs nothing when closed.
- [ ] **Step 7:** Build; ask the owner; open `https://www.theguardian.com` and a YouTube video. Expected: no ads, shield toggle reloads the page with ads, Console shows no rule recompile on second launch.
- [ ] **Step 8:** Commit: `v5: ad blocker carried over from Ufolio2`.

### Task 6: Vertical layout and the Settings window

**Files:**
- Create: `Sources/Window/SidebarController.swift`, `Sources/Window/LayoutSwitch.swift`, `Sources/Settings/SettingsWindow.swift`, `Sources/Settings/GeneralSettings.swift`
- Modify: `BrowserWindowController.swift`, `Toolbar.swift`

**Interfaces:**
- Consumes: `Prefs.tabLayout`, `Prefs.sideTabsWidth` (sidebar width), `TabList`.
- Produces: `NSSplitViewController` content in both layouts: item 0 = `NSSplitViewItem(sidebarWithViewController: SidebarController)`, item 1 = web content. `SidebarController` shows tabs (Vertical) in an `NSTableView` with `.style = .sourceList`; in Original it starts collapsed and is reserved for bookmarks (Plan 2). `LayoutSwitch.apply(_ layout: TabLayout, to: BrowserWindowController)` hides/shows the tab bar and the tab section of the sidebar; posted to all windows when the pref changes, no restart.
- Produces: `SettingsWindow.show()` (⌘,): `NSWindow` + `NSHostingController` with a SwiftUI `Form` (`.formStyle(.grouped)`), General pane: "Tab layout" picker (Original / Vertical), search engine picker.

- [ ] **Step 1:** Build sidebar and layout switch. Sidebar rows: favicon, title, close button on hover; drag to reorder calls `TabList.move`. The sidebar toggle toolbar item shows in both layouts.
- [ ] **Step 2:** Build Settings (owner request: it must look polished). Follow the `macos-dev:macos-development` and `apple-hig` skills: a standard macOS Settings window with toolbar-style panes (General, Ad Blocker, and later Passwords, Sync), grouped `Form`s, SF Symbols on pane icons, standard spacing, no custom backgrounds.
- [ ] **Step 3:** Build; ask the owner; switch layouts with 20 tabs open. Expected: switch is instant, selection kept, no window flicker; on macOS 26 sidebar and toolbar show Liquid Glass with no code of ours drawing it.
- [ ] **Step 4:** Commit: `v5: vertical layout and settings`.

### Task 7: Tab suspension at 250 tabs

**Files:**
- Modify: `Sources/Window/WebContainer.swift`, `BrowserWindowController.swift`
- Create: `scripts/open-250.sh` (writes 250 URLs from `scripts/speed-guard-urls.txt` repeated, opens them via the app's `--open-list <file>` argument, compiled only with `UFOLIO_TESTS`)

**Interfaces:**
- Consumes: `TabList.suspendCandidates(now:keepRecent:idleAfter:)`.
- Produces: a 60 s timer per window that suspends candidates with `keepRecent: 10, idleAfter: 600` (tune on the iMac; write final values in the commit): suspending saves URL, title and scroll position, removes the web view from the view tree and releases it; selecting a suspended tab recreates it from `WebViewFactory.make()` and restores scroll.

- [ ] **Step 1:** Implement. **Step 2:** `UFOLIO_TESTS=1 ./scripts/build-app.sh --quick`, ask the owner, run `scripts/open-250.sh`. Expected: tab strip and sidebar scroll smoothly; after 11 minutes idle, `ps -A -o rss,comm | grep WebContent` shows at most about 11 web content processes; selecting an old tab restores it at its scroll position.
- [ ] **Step 3:** Commit: `v5: suspend idle tabs`.

### Task 8: Smoothness measurement

**Files:**
- Create: `scripts/measure-scroll.sh`, `docs/perf/log.md`
- Modify: `Sources/App/UfolioApp.swift` (under `#if UFOLIO_TESTS`: `--measure-scroll <url>` loads the URL, then scrolls it smoothly with `window.scrollBy` at 60 Hz for 20 s, down and back, then quits)

**Interfaces:**
- Produces: `scripts/measure-scroll.sh <app path> [url]` (default URL `https://en.wikipedia.org/wiki/Mars`): launches the app with `open -g --args --measure-scroll`, samples `top -l 21 -s 1 -stats pid,command,cpu` and prints average CPU for `WindowServer`, `com.apple.WebKit.WebContent` and `Hush`, then appends a dated line with the commit hash to `docs/perf/log.md`.

- [ ] **Step 1:** Implement. **Step 2:** Ask the owner, run it three times on the iMac. Expected: three log lines; WindowServer average compared with the spec's reference (Safari about 28%, Ufolio2 about 39%). **Step 3:** Commit: `v5: scroll measurement`.

### Task 9: Test copy for the owner

- [ ] **Step 1:** `./scripts/test.sh` (all pass) and `./scripts/build-app.sh` (universal build). Paste both outputs' last lines in the hand-over.
- [ ] **Step 2:** Give the owner the app path and a three-line list of what to try (both layouts, the shield, 250 tabs) plus the measured numbers. Nothing is pushed or released.
