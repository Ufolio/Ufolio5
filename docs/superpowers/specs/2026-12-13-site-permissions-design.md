# Site permissions: camera and microphone

13 Dec 2026. The first of six features the owner chose after the README audit (see the README
decisions). Built on `v5-features`, from v5.

## Why

The README promises: "Ufolio never uses your Mac's location. Websites can ask, and Ufolio checks
with you first." Today v5 never asks. WebKit refuses every location request, and with no
media-capture delegate, camera and microphone get WebKit's default. So video calls and maps don't
work, and the promise is false. The owner wants all three permissions handled together, to the
same polish as the rest of v5.

## Location: set aside for now (owner, 13 Dec)

A test app showed that on the Mac, WebKit never asks the app about location. Even with Location
Services on, the page's request just hangs: no delegate call, no macOS prompt, no position.
Location would need Ufolio to supply it itself (a page-script bridge feeding CoreLocation). The
owner chose to set location aside and do camera and microphone now. Sites asking for location
stay refused, as today.

The design keeps a **kind** field so location can join later without a format change. Every
location line below is for that later work and isn't built now.

## Goals

- When a site asks for its camera, microphone, or camera and microphone, Ufolio asks you.
- The question is a **frosted bar across the top of the page** (owner's choice: option B, frosted).
- Your answer can be remembered for that site. You can see and change every remembered answer in
  **Settings › Websites**.
- While a site is using the camera or microphone, you can see it and stop it in one click.

## Non-goals

- Notifications, screen sharing, clipboard, MIDI, motion sensors, pop-ups and autoplay.
  Notifications need separate WebKit work on the Mac. They can join this bar and pane later.
- Location (set aside, see above).

## Anti-goals (would make it a failure even if it works)

- A prompt a page can trick you into accepting: by timing it under a click or a keypress, or by
  hiding which site is really asking (an embedded frame).
- A prompt that blocks the whole window, or that shows on a different tab than the one that asked.
- Remembering anything from a Private window.
- A bar that jumps the page around or looks like Chrome's grey infobar.

## Approaches considered

| | What | Trade-off |
|---|---|---|
| A | Glass card dropping from the address bar (Safari) | Quiet and native, but easy to miss on a busy page |
| **B (chosen)** | **Frosted bar across the top of the page** | Hard to miss and stays with its tab. Frosted glass keeps it from feeling like Chrome |
| C | Standard alert sheet | Simplest, but blocks the window and can't wait on its own tab |

The owner picked B, frosted.

## Design

### The bar

```
 ┌ toolbar ─────────────────────────────────────────────────────────────┐
 │ ‹ ›            🔒 meet.example.com                                    │
 ├──────────────────────────────────────────────────────────────────────┤
 │ 🎥  meet.example.com wants to use your camera and microphone          │
 │     ☐ Remember for this site            [Don't Allow]  [Allow]       │  ← frosted glass,
 ├──────────────────────────────────────────────────────────────────────┤     page shows through
 │ page…                                                                 │
```

- **Glass:** Liquid Glass (`NSGlassEffectView`) on macOS 26. On macOS 15, an `NSVisualEffectView`
  with the `.headerView` material. It has the same hairline and corner treatment as Ufolio's
  other glass.
- **Placement (my call):** it floats over the top edge of the page, inset like the Find bar, so the
  page never reflows or jumps. The page scrolls under the glass.
  - Tabs along the top: full width, under the tab bar.
  - Tabs down the side: inside the rounded page card, with the card's corner radius at the top.
- **Motion:** it glides down from under the toolbar with the shared spring and slight pop, and
  glides back up when answered. With Reduce Motion it fades instead.
- **Contents:**
  - A symbol: `location.fill`, `video.fill`, `mic.fill`, or both camera and microphone.
  - "**site** wants to use your location", "your camera", "your microphone", or "your camera and
    microphone". The site is shown as its **full host** (`meet.example.com`, not `example.com`), bold,
    so a subdomain can't hide behind its parent. The scheme is added only when it isn't https.
  - When an embedded frame asks: "**maps.example.com** (in news.example.com) wants…", so you
    always know who is really asking.
  - **Remember for this site** is a checkbox, on by default. Unticked, the answer lasts only
    until the tab closes or leaves the site.
  - **Don't Allow** and **Allow**. Allow is the default-styled button.
- **Safety:**
  - Neither button responds for the first 0.4 s after the bar appears. Clicks in that time are
    ignored, so a page can't time the prompt under your click.
  - There is no Return-to-Allow. The bar doesn't take keyboard focus away from the page.
  - Esc while the bar has focus means Don't Allow (not remembered).
- **Several requests:** one bar per tab, with requests in a queue. WebKit's camera-and-microphone
  request is one question, not two. A repeat of a pending request joins it rather than stacking.
- **Ending without an answer:** if the tab navigates to another site, reloads or closes, the
  pending request is answered Don't Allow and not remembered. The bar leaves with the page.
- **Background tab:** the request waits on its own tab, and the bar is there when you switch to
  it. The tab shows a small symbol of what's being asked (side layout: on the row; top layout:
  in place of the favicon) until you answer.

### Remembered answers

- Each answer is stored per **profile**, per **kind** (location, camera, microphone), and per
  **requester**:
  - the asking frame's origin (scheme, host, port), **paired with the top-level site** when an
    embedded frame asks. An Allow for maps.example.com inside news.example.com doesn't carry into
    other sites that embed it. This is my call; Safari and Chrome do the same.
- Values: **Ask** (the default, so nothing stored), **Allow** or **Deny**. A stored Allow or Deny
  answers WebKit at once, with no bar.
- A camera-and-microphone request is answered by both stored values. If either is Deny, deny.
  If both are Allow, allow. Otherwise ask, with the bar showing only what isn't decided yet.
- Storage is `SitePermissions.json` in the profile's folder, next to `history.json`. It's a
  `Core` model with no AppKit, unit tested like `OrbitStore`.
- **Private windows** read the profile's saved answers and defaults, as Safari's do. New answers
  live in a layer in front of them, in memory, and vanish when the window closes. Nothing touches
  disk. This is my call.
- **What clears them (my call):** permissions are settings, not site data, as in Safari.
  - **Forget This Site** (one profile, and undoable) clears every answer under that registrable
    site (`Domains.site`), subdomains and embedded pairs included. Undo brings them back.
  - **Shred this site** clears that site's answers in every profile, as Shred already does for
    site data.
  - **Shred all**, shred-on-quit and forget-on-close **don't** clear permissions. Otherwise
    "Remember" would mean nothing to people who shred on quit.
- **Sync:** not synced (my call). Camera and location rights are per-Mac decisions, as in Safari.

### Settings › Websites

- A new pane after Privacy & Security, with symbol `globe` and a blue tile, like the other panes.
- A sidebar list of the kinds (Camera and Microphone now, Location later). Each shows its sites:
  favicon, host, and an Ask, Allow or Deny pop-up. "Remove" forgets a site.
  - An embedded pair reads "maps.example.com in news.example.com".
  - A non-https or non-default-port origin shows its scheme or port, so no two rows look the same.
- **When visiting other websites:** Ask or Deny, a default per kind for sites you haven't
  answered.
- Empty state: "Sites that ask to use your camera will appear here." No "Nothing here yet."
- The pane follows the open window's profile, as the Orbits section does.

### While in use

- **Camera or microphone live:** a small red capsule in the address bar, with `video.fill` and/or
  `mic.fill`. It uses WebKit's public `cameraCaptureState` and `microphoneCaptureState`, observed
  per web view. Clicking it opens a small menu:
  - Stop Camera
  - Stop Microphone
  - Always Deny for This Site
  
  "Stop" sets the capture state to `.none`.
- The tab gets the same red symbol, so a call in a background tab is never hidden.
- **Location:** WebKit doesn't report live location use, so the address bar shows a quiet
  `location.fill` from the moment you allow location on a page until it navigates away. Clicking
  it opens the same kind of menu, with Always Deny for This Site.

### When macOS says no

- Camera and microphone: the first use triggers macOS's own prompt, using the usage text already
  in `Info.plist`. Releases are signed ad hoc, and macOS ties that approval to the signature, so
  macOS may ask again after an update. The "macOS said no" state below has to read well, because
  people will actually see it.
- If macOS has Ufolio denied (camera, microphone or Location Services), the bar says so instead:
  "Ufolio isn't allowed to use your camera. Turn it on in System Settings › Privacy & Security."
  It has an **Open System Settings** button, and the site's request is denied.
- Location: `CLLocationManager.authorizationStatus` is checked before showing the bar. The
  Location Services usage text already in `Info.plist` covers the system prompt.

## How it hooks into WebKit (the builder's guide, not owner decisions)

- **Camera and microphone:** the public `WKUIDelegate`
  `webView(_:requestMediaCapturePermissionFor:initiatedByFrame:type:decisionHandler:)` on
  `BrowserWindowController`, which is already the UI delegate.
- **Location:** not built now. The test showed WebKit doesn't call
  `_webView:requestGeolocationPermissionForOrigin:…` on the Mac, so location will need Ufolio's own
  provider when it comes back.
- Every decision handler is called exactly once (answered, denied on navigation, or denied on
  close). A request that never gets an answer is a bug.

## Left to the builder

- File split. Suggested:
  - `Core/SitePermissions.swift`: the model, store and decision logic, tested.
  - `Window/PermissionBar.swift`: the bar.
  - `Window/WindowPermissions.swift`: the delegate methods and the in-use indicator.
  - `Settings/WebsitesPane.swift`: the pane.
- Exact spacing and type sizes, matching the Find bar and the notices' type ramp.
- Test coverage:
  - Origin keys.
  - Combining camera and microphone answers.
  - The Private (in-memory) store.
  - Forget This Site clearing permissions.
  - The JSON round-trip.
