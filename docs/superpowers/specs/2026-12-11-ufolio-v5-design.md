# Ufolio v5: design

11 December 2026. Status: draft for the owner's approval.

## Intent

Ufolio2 grew bloated and lost the fast, premium feel it had at `v0.61.0-beta.7`. v5 is a ground-up rewrite of Ufolio Browser: a native Mac WebKit browser whose core is a fast ad blocker. It looks and feels very like Safari, with Ufolio's own touches (the ad-blocker controls). It reaches that look through Apple's standard components, not hand-made effects, so it stays smooth on the owner's 2017 Intel iMac (i5-7600K, Radeon Pro 580, macOS 26), which is the benchmark.

The promise: "Beyond light speed. Out of this world performance. Remarkably light on RAM. A native Mac browser built on WebKit, with an ad blocker at its core. Light enough to sip memory, yet powerful enough to run 250 open tabs."

## Goals

1. **An update, not a new app.** v5 ships to current users through Ufolio2's in-browser software update. It keeps the app name "Ufolio Browser", the binary name, bundle ID `com.danxharvard.hushbrowser`, the signing identity and the update channel. On first launch it picks up the user's existing data, so nothing is lost and nothing has to be reinstalled.
2. **Day-one features** (all required before v5 can replace Ufolio2):
   - Tabs and an address bar with search and suggestions from history and bookmarks.
   - Two layouts, chosen in Settings: **Original** (tabs along the top, like Safari) and **Vertical** (tabs in a sidebar).
   - The ad blocker, ported unchanged in behaviour (see below), with its toolbar control: per-site on/off and the blocked count.
   - Bookmarks, history, downloads.
   - Autofill: saved logins, cards and contact details, with the same Touch ID/password lock options.
   - Encrypted Sync (iCloud Drive, pairing code).
   - PushQuick (the signed live pack).
   - In-browser signed software update, plus the minimum-version gate.
   - The basics: find on page, private windows, zoom, print, a plain start page, and a Settings window.
3. **Smooth, measured from day one.** Scrolling, WindowServer CPU and WebKit CPU are measured on the iMac from the first build that shows a page. Target: WindowServer while scrolling close to Safari's (about 28%; Ufolio2 measured about 39%).
4. **Holds 250 open tabs** without the window or the tab strip slowing down. Background tabs must not cost CPU or keep their web views in memory indefinitely.

## Non-goals (left in Ufolio2's git history)

Spaces/profiles, split view, reader mode, translate, burner mail, torrents, command palette, widgets, weather, the Christmas scene, link and tab previews, the element zapper, Free Up Memory, window colours, launch sound, the setup guide, Beam, AutoPiP, PushQuick announcements, and the Head Start notice. Any of them comes back only if the owner asks and it keeps the feel.

## Anti-goals (failure even if it works)

- Any hand-made visual effect (custom blur, frosting, glow, animated backgrounds) in the window. That is where Ufolio2's WindowServer cost came from.
- A user who updates and finds bookmarks, history, logins or Sync missing.
- A build that scrolls worse than Safari on the iMac.
- Features creeping back in without the owner asking.

## Constraints

- Swift; AppKit-first (see Approaches). Minimum macOS 15, the same as Ufolio2, so no user is stranded. On macOS 26 the standard toolbar and sidebar get Liquid Glass automatically; on 15 they show the standard look.
- Built by the existing scripts/workflow style: `./scripts/build-app.sh`, GitHub Actions `release.yml` signs and publishes, `live.yml` signs and publishes the live pack.
- The repo for v5 (new repo vs. a new branch of Ufolio2): see open questions.
- Owner's rules: releases only when asked; show a test copy before any visible change; never mention "Tahoe" on GitHub; short changelogs; open test apps with `open -g`; no force-push; keep the owner's email private.

## Approaches considered

- **A. AppKit window, SwiftUI only inside panels. Chosen by the owner.** `NSWindow` + `NSToolbar` + `NSSplitViewController` (sidebar for the Vertical layout) + an AppKit tab bar + `WKWebView`. SwiftUI only for Settings, the Sync pairing screen, and the bookmarks/history/downloads lists. This mirrors how Safari is built, gives direct control over redraws and layer commits (where Ufolio2's cost was), scales to 250 tabs, and gets Liquid Glass from the standard components.
- **B. SwiftUI throughout.** Less code, but SwiftUI decides when to redraw; with hundreds of tabs and a web view that is the hidden cost that made Ufolio2 heavy, and it is harder to tune. Rejected.
- **C. Strip Ufolio2 down.** Rejected: the owner asked for a rewrite, and files like the 117 KB `BrowserWindow.swift` would bring the weight with them.

## Decided parts of the how

### Window and layouts
- One `NSWindowController` per window. Toolbar: back/forward, sidebar toggle (Vertical), address field, ad-blocker control, share, new tab, downloads (when there are any). Unified, compact Safari-like toolbar style.
- **Original:** an AppKit tab bar under/within the toolbar like Safari's.
- **Vertical:** `NSSplitViewController` with a standard sidebar item (`NSSplitViewItem(sidebarWithViewController:)`) holding an `NSTableView`/`NSOutlineView` of tabs. Switching layout in Settings applies to open windows without a restart.
- Tabs keep their `WKWebView` only while recently used; long-idle background tabs are suspended (web view released, URL/title/scroll kept) and restored on selection. Exact thresholds are the builder's, tuned on the iMac.

### Ad blocker (ported, unchanged in behaviour)
Carry over from Ufolio2: the filter-list converter (`FilterConverter.swift`, `rules/`), the content-blocker setup and list storage (`ContentBlocker.swift`, `lists.json`), remote rules and their signature checks (`RemoteRules.swift`, `rules.yml`), the Force Field and YouTube rules and their signing, per-site "shields down" (`shieldsDown`), and the blocked-count stats (`stats.*`). Keep it fast: compiled `WKContentRuleList`s cached and only recompiled when a list changes, never on launch if nothing changed.

### Data and migration
v5 reads Ufolio2's storage in place on first launch (same bundle ID, so same `UserDefaults` domain and `~/Library/Application Support/Hush Browser/`):
- Bookmarks: `bookmarks.json` (default profile).
- History: `history.json`.
- Downloads list: `UserDefaults` `downloadList`.
- Autofill: logins and cards in the Keychain/vault as Ufolio2 stores them (`Autofill.swift`: `SavedLogin`, `SavedCard`, `Vault`), `neverSavePasswordHosts`, and the fill-lock setting.
- Ad blocker: `lists.json` and per-list files, `shieldsDown`, `stats.*`.
- Sync: `sync-state.json`, `sync-pairing-code`, and the iCloud Drive folder (`Ufolio/Macs/<this Mac>.json`, `pairing.json`), so a paired Mac stays paired.
- PushQuick: `live.json`.
- Settings that still mean something in v5 carry over; the rest are ignored, not deleted, so a rollback to Ufolio2 still works.

v5 keeps these formats where practical, so a Mac running v5 and one still on Ufolio2 can sync with each other during the changeover.

### Sync
`SyncLock.swift` moves over as it is. `Sync.swift` is adapted to v5's bookmarks, history and tabs, keeping the on-disk format compatible with Ufolio2's. The pairing-code screen is rebuilt with plain native controls (SwiftUI form in a sheet).

### PushQuick
`LivePack.swift`, `live/live.json` and `.github/workflows/live.yml` carry over: wording changes and feature switches, signed. Keep the 8 December fix: save an `Array` to `UserDefaults`, never an `ArraySlice`. Announcements stay out.

### Updates
The signed update system and `.github/workflows/release.yml` carry over, plus the minimum-version gate (`UpdateGate.swift`, `rules/minimum-version.json`). The first v5 release must be installable by the update code already in 0.66.1.

### Measuring
From the first build that shows a page: a repeatable scroll test on a fixed set of pages on the iMac, recording WindowServer and WebKit CPU, with Safari as the baseline. Results noted per build, so any regression shows immediately.

### Testing
Test-first for the logic that can be tested without a window: filter conversion, migration readers, Sync merge and encryption, PushQuick parsing and signature checks, update verification. Window tests that pop up anything only with the owner's go-ahead, launched with `open -g`.

## Left to the builder

Module and file layout, the tab-suspension thresholds, the start page's contents (kept plain), keyboard shortcuts (match Safari's), the order in which the day-one features land, and the exact shape of the measurement script.

## Settled after the builder check (Claude's calls unless marked)

1. **Repo (Claude's call):** v5 is built on a `v5` branch of `Ufolio/Ufolio2`, port source taken from `main` at `v0.66.1`. The update code in 0.66.1, the live pack and `rules/minimum-version.json` all point at that repo, so v5 must publish there; a new repo would need a bridge release first. `v5` is merged into `main` only when the owner approves the first v5 release. Ufolio2's tags stay for rollback.
2. **Version and channel (Claude's call):** first release `5.0.0-beta.1` (prerelease, beta users), then `5.0.0` stable when the owner says so. The builder confirms 0.66.1's updater orders `5.0.0` after `0.66.1` and handles the prerelease tag before anything is published. `minimum-version.json` is not raised while users may still be on Ufolio2.
3. **Spaces/profiles (Claude's call, owner to confirm):** each non-default Space's bookmarks become a bookmarks folder named after the Space, and its history joins the main history. The original files are left untouched, so a rollback to Ufolio2 still finds them.
4. **Storage (Claude's call):** a shared format, not a one-time import. v5 reads and writes Ufolio2's files and keys in place; new fields are additive only, so Ufolio2 still reads them after a rollback and Macs on either version sync.
5. **Session restore (Claude's call):** in scope, like Safari: windows and tabs come back after quit or update, restored suspended (no web view until selected). Sync keeps Ufolio2's tab fields as they are.
6. **Ad-blocker source:** the whole Ufolio2 repo at `v0.66.1`. The porting step first maps what the blocker touches (`ContentBlocker.swift`, `FilterConverter.swift`, `RemoteRules.swift`, `Blocklists.swift`, `rules/`, any user scripts or cosmetic injection) and lifts it out of the old window code.
7. **Bookmarks, history, downloads in the UI (Claude's call, following Safari):** bookmarks in a sidebar that the sidebar button shows in both layouts (in Vertical it sits as a section below the tabs); history in its own window; downloads in a toolbar popover. So `NSSplitViewController` is used in both layouts.
8. **Smoothness target (Claude's call):** measured by hand on the iMac and logged per build. Any regression against the previous build blocks a release until it's fixed or explained to the owner.
