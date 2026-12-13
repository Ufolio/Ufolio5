# Site Permissions (Camera and Microphone) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a site asks for the camera or microphone, Ufolio asks you in a frosted bar over the
top of the page. It can remember your answer, shows when either is in use, and lists every answer
in Settings › Websites.

**Architecture:**
- **Model** (`Core/SitePermissions.swift`, no AppKit, unit tested): answers, how they're keyed,
  the per-tab queue of waiting requests, and clearing.
- **Window:** the WebKit delegate and the bar's lifecycle per tab (`Window/WindowPermissions.swift`),
  the bar itself (`Window/PermissionBar.swift`, SwiftUI hosted over the page), and the in-use
  marks in the address capsule and on tabs.
- **Settings:** a new Websites pane.

**Tech Stack:** Swift 6.3, AppKit and SwiftUI, WKWebView with public media-capture APIs (macOS 12+;
the app's floor is 15), and AVFoundation's `AVCaptureDevice.authorizationStatus`.

**Spec:** `docs/superpowers/specs/2026-12-13-site-permissions-design.md`. Location is set aside:
build only camera and microphone, but keep `kind` open so location can join later.

## Global Constraints

- Build checks:
  - `./scripts/test.sh` (Core and Blocker plus tests) must exit 0.
  - The full-app type-check must exit 0 with no warnings: `swiftc -typecheck -parse-as-library -sdk "$(xcrun --show-sdk-path)" -target "$(uname -m)-apple-macos15.0" $(find Sources -name "*.swift")`
- Core files import Foundation only.
- Liquid Glass (`glassEffect` / `NSGlassEffectView`) on macOS 26, with the `.regularMaterial`
  fallback plus a 0.5 pt separator hairline on 15. This is the same pattern as `NoticeSurface` in
  `Window/Notices.swift`.
- Motion:
  - Use `Motion.spring` / `Motion.reduced` from `Core/Motion.swift`.
  - Arrivals glide with a slight pop (the notices use `.spring(response: 0.42, dampingFraction: 0.72)`).
  - With Reduce Motion, fade instead.
- Copy, exactly:
  - "**{host}** wants to use your camera", "…your microphone", "…your camera and microphone".
  - Embedded frame: "**{frame host}** (in {top host}) wants to use…".
  - Buttons: "Don't Allow", "Allow". Checkbox: "Remember for this site".
  - macOS denied: "Ufolio isn't allowed to use your camera. Turn it on in System Settings ›
    Privacy & Security." (microphone, or "camera and microphone", likewise). Button:
    "Open System Settings".
  - Stop menu: "Stop Camera", "Stop Microphone", "Always Deny for This Site".
  - Empty state: "Sites that ask to use your camera will appear here." (microphone likewise.)
- The host shown is the full host (no www stripping), plus the scheme when it isn't https.
- Each WebKit `decisionHandler` is called exactly once, on every path.
- Nothing from a Private window touches disk.
- Commits use `git -c user.name="$(git config user.name)" -c user.email="$(git config user.email)" commit`
  and end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never push.
- Don't touch `Window/SetupGuide.swift`, which another session owns.

## Review Focus

1. **Tab closed while its bar is waiting.** The handler gets `.deny` and the bar goes. Test:
   `permissions: closing a tab denies what it was waiting on` (Task 1, queue).
2. **Same-site navigation versus leaving the site.** A reload or another page on the same origin
   denies a pending request too, because the requesting document is gone. Test:
   `permissions: any navigation denies the waiting request` (Task 1).
3. **Camera and microphone where only one side is stored.** For example, camera Allow and
   microphone Ask: the bar asks only for the microphone, and Allow grants both. Test:
   `permissions: camera and microphone ask only for what isn't decided` (Task 1).
4. **A Private window inside a profile with saved answers.** It reads them, and its new answers
   never reach the profile's file. Test: `permissions: private layer reads through and writes nothing` (Task 1).
5. **Forget This Site with subdomains and embedded pairs, then Undo.** Test:
   `permissions: forgetting a site clears subdomains and pairs, and undo restores` (Task 1).

---

### Task 1: The model (`SitePermissions`) and the per-tab queue

**Files:**
- Create: `Sources/Core/SitePermissions.swift`
- Create: `tests/SitePermissionTests.swift`
- Modify: `tests/main.swift` (add `registerSitePermissionTests()` after `registerArcImportTests()`)

**Interfaces:**
- Produces:
  - `enum PermissionKind: String, Codable, CaseIterable { case camera, microphone }`
    (location joins later).
  - `enum PermissionAnswer: String, Codable { case ask, allow, deny }`.
  - `struct PermissionRequester: Hashable, Codable { let origin: String; let topSite: String? }`:
    - `origin` is `scheme://host[:port]`, lowercased, with the default port omitted.
    - `topSite` is the top-level origin, only when it differs from `origin`.
    - `static func make(frame: URL, top: URL?) -> PermissionRequester?` returns nil for non-http(s).
    - `var displayName: String` is the host, prefixed with the scheme when not https, with the
      port when non-default. For a pair: "{frame display} in {top display}".
    - `var site: String`: `Domains.site` of the frame host.
    - `var topSiteKey: String?`: `Domains.site` of the top host.
  - `final class SitePermissionStore: ObservableObject` (not MainActor, like `OrbitStore`):
    - `init(file: URL?)`; nil means in memory.
    - `init(privateOver base: SitePermissionStore)`: reads fall through to `base`, writes stay in
      memory.
    - `@Published private(set) var answers: [PermissionKind: [PermissionRequester: PermissionAnswer]]`
    - `@Published var defaults: [PermissionKind: PermissionAnswer]`: `.ask` or `.deny` only, and
      `.ask` by default.
    - `func answer(_ kind: PermissionKind, for r: PermissionRequester) -> PermissionAnswer`:
      stored, else the default.
    - `func set(_ answer: PermissionAnswer, _ kind: PermissionKind, for r: PermissionRequester)`:
      `.ask` removes the entry.
    - `func decide(_ kinds: Set<PermissionKind>, for r: PermissionRequester) -> PermissionVerdict`
    - `@discardableResult func forget(site: String) -> PermissionSnapshot`: removes every entry
      whose `site` or `topSiteKey` equals `site`, and returns what it removed.
    - `func restore(_ s: PermissionSnapshot)`
    - Saves as `SitePermissions.json` (atomic write, logs on failure, as `OrbitStore` does).
  - `enum PermissionVerdict: Equatable { case allow, deny, ask(Set<PermissionKind>) }`:
    - `.ask` carries only the kinds still undecided.
    - Any stored or default `.deny` among the asked kinds means `.deny`.
  - `struct PermissionSnapshot`: opaque, used for undo.
  - `final class PermissionQueue<Token>`: pure, one per window, keyed by tab.
    - `func enqueue(tab: UUID, requester: PermissionRequester, kinds: Set<PermissionKind>, token: Token) -> Bool`:
      returns false when the same requester and kinds are already waiting on that tab, and in
      that case it records the token to be answered together with the first.
    - `func current(tab: UUID) -> (PermissionRequester, Set<PermissionKind>)?`
    - `func resolve(tab: UUID) -> [Token]`: pops the current request and returns every token
      waiting on it.
    - `func drain(tab: UUID) -> [Token]`: every token waiting on that tab, for navigation and close.

- [ ] **Step 1: Write the failing tests** in `tests/SitePermissionTests.swift`, using `test(...)`
  and `expect(...)` from `tests/TestKit.swift`:
  - `permissions: requester keys`:
    - `make(frame: https://Meet.Example.com:443/x, top: nil)!.origin == "https://meet.example.com"`
    - `topSite == nil` when frame and top are the same origin.
    - `http://a.com:8080` gives `displayName == "http://a.com:8080"`.
    - Frame `https://maps.example.com` in top `https://news.example.org` gives
      `displayName == "maps.example.com in news.example.org"`.
    - `make(frame: file:///x, top: nil) == nil`.
  - `permissions: answers default to ask and remove on ask`: set allow, then set ask, and
    `answers[.camera]` is empty.
  - `permissions: camera and microphone ask only for what isn't decided` (Review Focus 3):
    - camera allow and microphone unset gives `decide([.camera, .microphone]) == .ask([.microphone])`
    - both allow gives `.allow`
    - camera deny gives `.deny`
    - a `.deny` default for microphone with nothing stored gives `.deny`
  - `permissions: an answer inside one site doesn't carry to another`: allow for maps in news;
    then `answer(.camera, for: maps in other) == .ask`.
  - `permissions: saved and read back`: temp file round trip, including `defaults`.
  - `permissions: private layer reads through and writes nothing` (Review Focus 4):
    - the base has allow
    - the private store sees allow
    - a private set to deny is seen in private
    - the base still says allow
    - the base file's bytes are unchanged
  - `permissions: forgetting a site clears subdomains and pairs, and undo restores` (Review Focus 5):
    - entries for `https://a.example.com`, `https://example.com`, maps-in-`example.com`, and
      `https://other.com`
    - `forget(site: "example.com")` leaves only `other.com`
    - `restore(snapshot)` brings all four back
  - `permissions: duplicate request joins the waiting one`: enqueue the same requester and kinds
    twice; the second returns false, and `resolve` returns both tokens.
  - `permissions: closing a tab denies what it was waiting on` (Review Focus 1): two requests on
    tab A, one on tab B. `drain(A)` returns A's tokens only, and `current(B)` is intact.
  - `permissions: any navigation denies the waiting request` (Review Focus 2): `drain` is what
    navigation calls. Assert `drain` on a tab with one request returns its token, and `current`
    is nil afterwards.

- [ ] **Step 2: Run** `./scripts/test.sh > /tmp/t.txt 2>&1; echo $?`. Expected: a non-zero exit,
  with "cannot find 'SitePermissionStore'".

- [ ] **Step 3: Implement** `Sources/Core/SitePermissions.swift` with the interfaces above.
  - Store JSON as `{ "defaults": {...}, "answers": { "camera": [ {"origin":…, "topSite":…, "answer":…} ] } }`.
    An array of rows, not dictionary keys, because a requester isn't a string.
  - The private overlay holds `base` weakly-unowned. The app keeps profile stores alive.

- [ ] **Step 4: Run** `./scripts/test.sh > /tmp/t.txt 2>&1; echo $?; tail -1 /tmp/t.txt`.
  Expected: `0`, and "N passed, 0 failed" with N = 141 + the new tests.

- [ ] **Step 5: Commit** "v5: Site permissions stage 1: answers, the per-tab queue (model and tests)".

### Task 2: WebKit hookup and stores per profile

**Files:**
- Create: `Sources/Window/WindowPermissions.swift`: an extension of `BrowserWindowController`.
- Modify:
  - `Sources/Window/ProfileSpace.swift`: `let permissions: SitePermissionStore`, stored next to
    `Orbits.json`, in the same two places.
  - `Sources/Window/BrowserWindowController.swift`:
    - stored properties `permissionStore` (lazy: private windows get
      `SitePermissionStore(privateOver: space.permissions)`, others `space.permissions`) and
      `permissionQueue = PermissionQueue<(WKPermissionDecision) -> Void>()`
    - in `webView(_:didStartProvisionalNavigation:)`: call `denyPendingPermissions(in:)`
    - in `forgetTab(_:)`: call `denyPendingPermissions(tab:)`

**Interfaces:**
- Consumes: Task 1, all of it.
- Produces, on `BrowserWindowController`:
  - `func webView(_:requestMediaCapturePermissionFor:initiatedByFrame:type:decisionHandler:)`
    (public `WKUIDelegate`).
    - `.camera` maps to `[.camera]`, `.microphone` to `[.microphone]`,
      `.cameraAndMicrophone` to both.
    - A non-http(s) requester gets `.deny`.
    - `decide`: `.allow` gives `.grant`, `.deny` gives `.deny`, and `.ask(k)` enqueues with the
      handler as the token, then calls `showPermissionBar(for:)` when that tab is selected.
  - `func answerPermission(tab: TabID, allow: Bool, remember: Bool)`:
    - `resolve`; every token gets `.grant` or `.deny`.
    - With `remember`, set the answer for each asked kind. Without it, store nothing; the
      answer lasts only for that request.
    - Then show the next request or hide the bar.
  - `func denyPendingPermissions(tab: TabID)` and `func denyPendingPermissions(in webView: WKWebView)`:
    `drain`, call `.deny` on each token, and hide the bar if that tab is shown.
  - `var permissionsAsking: Set<TabID>`, for the tab marks in Task 4.

- [ ] **Step 1: Implement** the above. In `select(_:)`, call `showPermissionBar(for: id)` after
  showing the page, so a waiting request reappears on its tab. Task 3 builds the bar; until
  then, `showPermissionBar` and `hidePermissionBar` are empty stubs in `WindowPermissions.swift`.
- [ ] **Step 2: Type-check** with the global command. Expected: exit 0, no warnings.
- [ ] **Step 3: Run** `./scripts/test.sh`. Expected: exit 0.
- [ ] **Step 4: Commit** "v5: Site permissions stage 2: WebKit asks, the window answers".

### Task 3: The frosted bar

**Files:**
- Create: `Sources/Window/PermissionBar.swift`
- Modify: `Sources/Window/WindowPermissions.swift` (replace the stubs)

**Interfaces:**
- Consumes: Task 2's `answerPermission(tab:allow:remember:)` and `permissionQueue.current(tab:)`.
- Produces: `final class PermissionBarHost` with:
  - `init(in container: NSView)`
  - `func show(_ request: PermissionBarModel.Request)`
  - `func hide()`
  - `struct PermissionBarModel.Request { requester: PermissionRequester; kinds: Set<PermissionKind>; systemDenied: Set<PermissionKind> }`

Build it like `WindowNotices`:
- An `NSHostingView` of a SwiftUI view, added to `container` only while shown.
- Pinned to the container's top, leading and trailing edges, with `Design.Space.s` insets.
  - With tabs down the side, the top corners follow `container.isCard`'s radius.
  - Otherwise it's a 12 pt continuous rounded rectangle.
- The surface is the `NoticeSurface` pattern. Move `NoticeSurface` out of `Notices.swift` into
  `Design.swift` as `GlassSurface` (not private) and use it from both, so there's no copy.
- Layout:
  - one line: symbol (`video.fill`, `mic.fill`, or both side by side; 15 pt, `.secondary`), the
    sentence with the host bold, `Spacer`, a "Remember for this site" checkbox (on by default),
    "Don't Allow", and "Allow" (`.borderedProminent`)
  - it wraps to two lines below 640 pt of width
- `systemDenied`: if `AVCaptureDevice.authorizationStatus(for:)` is `.denied` or `.restricted` for
  any asked kind:
  - the sentence becomes the macOS-denied copy, and the buttons become "Don't Allow" plus
    "Open System Settings"
  - that opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Camera` (or
    `?Privacy_Microphone`)
  - the request is answered deny as the bar closes
- Click guard: both buttons ignore clicks for 0.4 s from the moment the bar appears. Use a
  `@State var armedAt: Date`, checked in the action, not `.disabled()`, so the buttons don't
  flash grey.
- Esc while the bar has focus answers Don't Allow, not remembered. Return does nothing: no
  `keyboardShortcut(.defaultAction)` on Allow.
- Motion:
  - Insertion: `.move(edge: .top).combined(with: .scale(scale: 0.97, anchor: .top)).combined(with: .opacity)`
    on `.spring(response: 0.42, dampingFraction: 0.72)`.
  - Removal: `.move(edge: .top).combined(with: .opacity)`.
  - With `Motion.reduced`, `.opacity` only.
- Accessibility:
  - the bar is an element announced on arrival with `NSAccessibility.post(… .announcementRequested …)`,
    as notices are
  - its label is the full sentence

- [ ] **Step 1: Implement** `PermissionBar.swift` and wire up `showPermissionBar(for:)` and
  `hidePermissionBar()`.
- [ ] **Step 2: Type-check** (global). Expected: exit 0, no warnings.
- [ ] **Step 3: Build a test copy.**
  - Run `./scripts/build-app.sh --quick`, then copy the app to `build/Ufolio Permissions Test.app`
    with bundle ID `com.danxharvard.hushbrowser.permtest` (PlistBuddy, then `codesign --force --deep --sign -`).
  - Open it with `open -g` and load `https://webcammictest.com/`.
  - Expected: the bar glides in; clicking Allow within 0.4 s does nothing; after that, Allow
    works; switching tabs and back keeps the bar.
- [ ] **Step 4: Commit** "v5: Site permissions stage 3: the frosted bar".

### Task 4: In use: address capsule, tab marks, Stop menu

**Files:**
- Modify:
  - `Sources/Window/WindowPermissions.swift`
  - `Sources/Window/Toolbar.swift`: a `captureButton` in the address capsule, before
    `reloadButton`. On macOS 15, wrap the field in the same holder so it has a place.
  - `Sources/Window/TabBar.swift` and `Sources/Window/SidebarController.swift`: the mark.
  - `Sources/Core/TabList.swift`: `TabState.capture: TabCapture = .none`, which isn't saved.
    Exclude it from `Codable` with `CodingKeys`, as `audio` is handled today, or default it on
    decode.

**Interfaces:**
- Produces: `enum TabCapture: Equatable { case none, asking, camera, microphone, cameraAndMicrophone }`.
- KVO on each web view's `cameraCaptureState` and `microphoneCaptureState`, set up where the web
  view is made in `BrowserWindowController` (next to the existing observers). Each change sets
  `tabs[id].capture` and calls `refreshTabUI(id)`.
- `asking` comes from `permissionsAsking`.

- [ ] **Step 1: Write the failing test** in `tests/SitePermissionTests.swift`:
  `tabs: capture isn't saved`. Encode a `TabState` with `.camera`, decode it, and check the
  result is `.none`.
- [ ] **Step 2: Run tests.** Expected: FAIL.
- [ ] **Step 3: Implement.**
  - **Address capsule:** a red capsule (`systemRed` at 15 % fill, `systemRed` symbols
    `video.fill` and/or `mic.fill`, 11 pt) shown only when the selected tab is capturing. It
    glides in with `Motion` like the reload button's swaps.
  - **Click** opens an `NSMenu`:
    - "Stop Camera": `webView.setCameraCaptureState(.none)`
    - "Stop Microphone": `setMicrophoneCaptureState(.none)`
    - "Always Deny for This Site": set deny for both kinds, then stop both
  - **Tabs:** the mark sits where the audio symbol goes, and takes priority over audio. Red
    symbols while capturing; `video` or `mic` in `.secondary` while `.asking`. In the top
    layout, a pinned (icon-only) tab shows the mark in place of the favicon.
- [ ] **Step 4: Run tests and the type-check.** Expected: both exit 0.
- [ ] **Step 5: Commit** "v5: Site permissions stage 4: you can see and stop the camera and microphone".

### Task 5: Settings › Websites, and clearing

**Files:**
- Create: `Sources/Settings/WebsitesPane.swift`
- Modify:
  - `Sources/Settings/SettingsWindow.swift`: a `.websites` case after `.privacy`, with title
    "Websites", symbol `globe`, `.blue`, the blurb "Choose which websites can use your camera and
    microphone.", and keywords "camera microphone permissions allow deny websites"; it shows
    `WebsitesPane()`.
  - `Sources/Library/LibraryWindow.swift` `forgetSite(_:undo:)`: also `space.permissions.forget(site:)`,
    and Undo restores the snapshot within the same undo group.
  - `Sources/Window/Shredder.swift` `shred(site:)`: `forget(site:)` on every profile's store.
    `shredAll` is unchanged, by design.

**Interfaces:**
- Consumes: Task 1's `SitePermissionStore`.
- The pane follows the front window's profile, as `OrbitsSection` does:
  `AppDelegate.shared?.allWindows.last { !$0.isPrivate }?.space ?? .personal`.

- [ ] **Step 1: Implement the pane:**
  - A segmented "Camera" / "Microphone" picker at the top. It's a small control, not a second
    sidebar: Settings already has one.
  - A list of rows: favicon (`Favicons.shared.icon` or the placeholder), `displayName`, and a
    pop-up with Ask, Allow and Deny.
  - Row context menu: "Remove". Select a row and ⌫ removes it too.
  - Below the list: "When visiting other websites:" with a pop-up of Ask or Deny.
  - Empty state copy is exact, from the Global Constraints.
  - Match the other panes' grouped `Form` styling.
- [ ] **Step 2: Clearing:** after a forget, call `objectWillChange` so an open pane updates.
- [ ] **Step 3: Run tests and the type-check.** Expected: both exit 0.
- [ ] **Step 4: Commit** "v5: Site permissions stage 5: Settings › Websites, and Forget This Site clears them".

### Task 6: Review and on-screen check

- [ ] **Step 1:** Run a fresh code review of the branch's diff (superpowers:requesting-code-review)
  and fix what holds up.
- [ ] **Step 2:** Build the test copy (Task 3, Step 3) and check every state on screen with
  computer use, asking the owner for access first:
  - the bar with tabs on top and with tabs down the side
  - Reduce Motion
  - Light and Dark
  - a narrow window (wrapping)
  - an embedded-frame wording
  - Remember on and off
  - Settings › Websites after each
  - the Stop menu
  - a Private window writes no `SitePermissions.json` changes
- [ ] **Step 3:** Sweep the diff for dead code. Commit any fixes as
  "v5: Site permissions stage 6: fixes from the first look on screen".
