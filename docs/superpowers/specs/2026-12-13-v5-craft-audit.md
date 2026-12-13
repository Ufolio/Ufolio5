# Ufolio v5: craft audit and plan

13 Dec 2026. Audit of branch `v5` at a78e584, against the "exceptional native Mac browser" brief.

## Baseline

- Swift 6.3.3 (`swiftc` via `scripts/build-app.sh`, no Xcode project), macOS 15 minimum, running on
  macOS 26.7 on the 2017 Intel iMac.
- `./scripts/test.sh`: 123 passed, 0 failed.
- About 19,400 lines of Swift in 9 modules: App, Window, Core, Blocker, Library, Settings, Sync,
  Update, Extensions.

## What is sound (keep)

- **Approach A, AppKit first.** It uses `NSWindow`, a unified `NSToolbar`, `NSSplitViewController`
  and `WKWebView`. SwiftUI is used only inside panels. The design doc chose this, and it is right
  for 250 tabs.
- **The tab model is separate from the views.** It lives in `Core/TabList.swift` and is unit-tested.
- **Web views are reused while awake.** Sleeping tabs give up their `WKWebView` and keep their URL
  and scroll position. Tab switching swaps subviews and recreates nothing.
- **One frosted sheet** (`WindowFrost`, `.sidebar` material, behind-window) sits edge to edge under
  both layouts. The owner chose this deliberately over macOS 26's floating sidebar panel, so it
  stays.
- **The history search runs off the main thread.** History loads off the main thread too. The
  update, live-pack and remote-rule checks are deferred until after launch.

## Findings, ranked

### Correctness

1. **Sleeping tabs don't show as asleep.** `putToSleep` marks the tab suspended but never refreshes
   the tab bar or sidebar. The sidebar's "nothing changed" check also ignores `isSuspended`.
   (Confirmed: `BrowserWindowController.swift:892`, `SidebarController.swift:167`.)
2. **Window observers outlive the window.** The resize, full-screen and split-resize observers are
   never removed. `lastCleaned` is keyed by `ObjectIdentifier` (which can be reused) and is never
   pruned. `audioWatchers`, `extensionTabs` and `blockCounts` are not cleared on close.
3. **"Close Other Tabs" is O(n²).** Each close reselects a tab and reloads the strip. That can wake
   sleeping neighbours, each of which creates a web view.
4. **Toolbar items are removed by fixed index** when the layout changes (`removeItem(at: 2/1/0)`).
5. **Saves fail silently.** The `try? write` calls for history, bookmarks, the session and the lists
   neither log nor retry. A damaged `bookmarks.json` loads as empty (a backup copy is kept).

### Performance (250 tabs, Intel iMac)

1. **The top tab bar is not virtualised.** Each tab has its own hand-drawn `TabButton` with two
   window observers. At 250 tabs that is 500 observers, and every key or main change redraws all
   250. `layout()` repositions every button on each resize frame.
2. **Browsing triggers a full history sync on main.** Any history change marks Sync dirty. The next
   round (about 30 s later) collects, merges and compares all of history on main.
3. **History refresh runs on main.** `LibraryModel.refresh` filters, sorts and groups up to 10k
   entries on main on every search keystroke (debounced). `HistoryGroup.bySite` runs inside `body`.
4. **The session is encoded and written on main** every 30 s and on every app switch.
5. **Favicons and tile icons decode on main** (`Favicons.fetch` and `TileIcons` disk reads).
6. **Each launch rebuilds the built-in rule JSON** to fingerprint it (9 serialisations and hashes on
   main).

### Native fidelity and visual system

1. **There are no design tokens.** About 15 distinct corner radii are used for the same roles: the
   address capsule is 17 in the toolbar and 18 in the sidebar, and cards are 12, 14, 15 or 16. There
   are about 100 fixed font sizes and seven `primary.opacity` fill levels. Hover is drawn three
   different ways.
2. **The tab selection is drawn by hand.** It uses an `NSShadow` in Light mode, white-alpha fills in
   Dark mode, branches on `isDark`, and does not respond to Increase Contrast.
3. **The address capsule is glass inside a toolbar item.** On macOS 26 that is glass over toolbar
   glass. The focus ring is hand-made.
4. **The page card radius is read from the private `_cornerRadius` key**, with fallbacks of 26 and
   10.
5. **Animations are not standardised.** About 8 spring sets and custom curves are in use. Several
   animations ignore Reduce Motion: the start page reveal, Sync panel, address focus fade, Downloads
   and Force Field beam.
6. **Hand-made effects** are an anti-goal in the design doc: hover shadows on cards (Library, start
   page), a glow on the Sync tint, the update gate's full-window material scrim with a shadowed card,
   and the start page's daily star sky (owner-requested identity, kept, flagged).
7. **Keyboard gaps compared with Safari:** ⌃Tab / ⌃⇧Tab, and ⇧⌘L Show/Hide Sidebar.

## Plan

Each stage is built, tested and checked on screen as a test copy, then committed on `v5` (not
pushed). The order below was agreed with the owner on 13 Dec 2026.

1. **Tab layer correctness and scale.** Done in 518ed0a.
2. **Design tokens and motion.** This stage.
   - `Window/Design.swift` holds radii, sizes, spacing, system fills that grow with Increase
     Contrast, and fonts.
   - `Core/Motion.swift` holds the shared SwiftUI motion presets and `.buttonStyle(.pop)`.
   - Floating panels pop in and fade out, and icon buttons dip when pressed.
   - Every animation is still under Reduce Motion.
3. **Notifications and Head Start.**
   - A modern, near-native notification card at the bottom right, shown for 10 s and held while
     the pointer is over it.
   - It pops in and has two buttons, Mute and Turn Off.
   - Head Start and its notices are checked end to end.
4. **Force Field redesign**, modern and in Ufolio's branding.
   - **4b. Setup Guide** on first launch, which v5 doesn't have yet. Port Ufolio2's guide (welcome,
     bring your bookmarks from another browser, search, Force Field level, tabs, look, default
     browser, Sync, done) in the new design, with the alien illustrations. It can be shown again
     from Settings.
5. **Speed and memory.**
   - History sync merge, Library refresh, session encode and favicon decode move off the main
     thread.
   - Rule fingerprints are cached.
   - RAM is tuned, with measurements.
6. **Text**: crisp, smooth fonts in the window and in pages (the Smooth text setting is checked).
7. **Tabs and address bar polish.**
   - The selected tab and sidebar row use system fills and dynamic colours, with no `NSShadow` and
     no `isDark` branches.
   - The sidebar selection is no longer faint, and the address capsule no longer stacks glass on
     glass.
8. **Measurement and final polish.**
   - Run `scripts/measure-scroll.sh` and the 250-tab script (`scripts/open-250.sh`), logged here.
   - Remove the remaining hand-made shadows, glows and scrims.

## Decisions for the owner

- **The top tab bar stays custom AppKit, like Safari's.** It is restyled and made to scale; it is
  not replaced by `NSTabView` or system window tabs, which do not hold 250 tabs.
- **The start page star sky** is the one remaining animated background. It is kept, because it is
  the owner's identity piece. It shows once a day and respects Reduce Motion.
