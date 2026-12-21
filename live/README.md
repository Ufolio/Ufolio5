# PushQuick

PushQuick sends messages, changes Ufolio's wording, switches features off, fixes single sites,
updates lists and tunes memory, the cache and the Auto Optimiser **without a new version**. Push a change to `main` and GitHub checks it, signs it and
publishes it; copies of Ufolio pick it up within about 4 hours (or a couple of minutes after they
next open). Every key below is read by Ufolio v5; a test fails if this list and the app drift apart.

1. Raise `"version"` by one (Ufolio only takes a newer pack).
2. Edit any of the sections below.
3. Commit and push. Check the **PushQuick** run on GitHub.

A pack that's unsigned, altered or older is ignored, and anything left out uses Ufolio's own
wording and settings, so nothing depends on being online.

## Wording (`text`)

`{name}`-style names are filled in by Ufolio and must match the names in the table exactly, or
Ufolio keeps its own wording.

| Key | Names | Built-in wording |
| --- | --- | --- |
| `warning.lookalike.title` | `{real}` | This might not be {real} |
| `warning.lookalike.detail` | `{visited}` `{real}` | {visited} looks like {real}, a site often copied to steal passwords. Check the address before you sign in or pay. |
| `warning.http.title` | | This website isn’t secure |
| `warning.http.detail` | `{site}` | {site} doesn’t use an encrypted connection, so others on your network could see or change what you send it. |
| `warning.goBack` | | Go Back |
| `warning.visit` | | Visit Website |
| `extensions.add.title` | `{name}` | Add “{name}” to Ufolio? |
| `extensions.add.button` | | Add Extension |
| `sync.needsICloud` | | Turn on iCloud Drive in System Settings to sync. |
| `sync.failed` | | Ufolio couldn’t reach iCloud Drive. It’ll try again shortly. |
| `notice.headStart.title` | | Head Start |
| `notice.headStart.often` | `{site}` | {site} is ready to go. Ufolio preloaded it because you visit it often. Mute or turn off anytime. |
| `notice.headStart.ahead` | `{site}` | {site} is ready to go. Ufolio preloaded it before you clicked. Mute or turn off anytime. |
| `notice.headStart.muteHelp` | `{site}` | No more Head Start notices for {site} |
| `notice.headStart.turnOffHelp` | | Turn Head Start notices back on in Settings › Performance |
| `notice.milestone.title` | `{count}` | {count} ads abducted |
| `notice.milestone.first` | `{count}` | Ufolio’s beam has cleared {count} ads and trackers from your pages. It’s only getting started. (1,000) |
| `notice.milestone.second` | `{count}` | That’s {count} ads and trackers beamed off your pages. The mothership has noticed. (10,000) |
| `notice.milestone.third` | `{count}` | {count} ads and trackers abducted. The mothership is proud. (100,000) |
| `notice.milestone.fourth` | `{count}` | {count} ads and trackers abducted. You’re an honorary alien now. (1,000,000) |
| `notice.milestone.muteHelp` | | No milestone notices for a day |
| `notice.milestone.turnOffHelp` | | Turn milestone notices back on in Settings › Force Field |
| `notice.update.title` | `{version}` | Ufolio {version} is ready to install |
| `notice.update.detail` | | Downloaded and checked. Install it when you like: your tabs come back just as they were. |
| `notice.update.detailDated` | `{day}` | It installs by itself on {day}, or now if you like. Your tabs come back just as they were. |
| `notice.update.installingTitle` | `{version}` | Ufolio is updating to {version} |
| `notice.update.installingDetail` | `{seconds}` | Restarting in {seconds} seconds. Your tabs come back just as they were. |
| `notice.busyPage.title` | `{site}` | {site} is keeping your Mac busy |
| `notice.busyPage.detail` | | It’s working hard in the background. |
| `notice.button.sleepTab` | | Put Tab to Sleep |
| `notice.button.ignore` | | Ignore |
| `notice.busyPage.ignoreHelp` | | No more of these notices for this tab |
| `notice.forgotten.title` | `{site}` | {site} forgotten |
| `notice.forgotten.titleMany` | `{count}` | {count} sites forgotten |
| `notice.forgotten.detail` | | Its cookies and website data were cleared after you closed it. |
| `notice.forgotten.detailMany` | | Their cookies and website data were cleared after you closed them. |
| `notice.extension.offer` | `{name}` | Add “{name}” to Ufolio? |
| `notice.extension.offerUnnamed` | | Add this extension to Ufolio? |
| `notice.extension.detail` | | Chrome extensions work in Ufolio. Manage them any time in Settings › Extensions. |
| `notice.extension.adding.title` | | Adding to Ufolio… |
| `notice.extension.adding.detail` | | Downloading it from the Chrome Web Store. You’ll see what it can do before it’s added. |
| `notice.extension.busy.title` | | Another extension is being added |
| `notice.extension.busy.detail` | | Try again in a moment, once it’s done. |
| `notice.extension.added` | | Added to Ufolio |
| `notice.extension.failed` | | Couldn’t add it |
| `notice.extension.notAdded` | | Not added |
| `notice.extension.addedDetail` | | It’s ready in the toolbar. |
| `notice.extension.retryDetail` | | Try again from Settings › Extensions. |
| `notice.button.mute` | | Mute |
| `notice.button.turnOff` | | Turn Off |
| `notice.button.installNow` | | Install Now |
| `notice.button.muteUpdate` | | Mute for 7 Days |
| `notice.button.addExtension` | | Add to Ufolio |

## Switches (`switches`)

`false` turns a feature off everywhere; remove it (or `true`) to turn it back on. The same names
work in `sites` to turn a feature off on one site only.

| Switch | Turns off |
| --- | --- |
| `headStart` | Loading the page you're about to open ahead (Head Start) |
| `autoPiP` | Videos floating out when you switch tabs or leave Ufolio |
| `suggestions` | Search suggestions from the search engine as you type |
| `lookalike` | The warning for sites that look like well-known ones |
| `cleanLinks` | Removing tracking tags from links |
| `extensions` | Running extensions (they stay installed) |
| `sync` | Ufolio Sync (nothing is deleted; it carries on when switched back on) |
| `forceField` | Force Field (only in `sites`: turns it off on one site that breaks) |
| `adWall` | Removing “turn off your ad blocker” walls |
| `appBanners` | Hiding “Open in app” banners and sheets |
| `feedAds` | Hiding sponsored posts in Facebook’s feed and promoted posts on X |
| `embedStandIns` | Video players shown as stand-ins until clicked, and big frames far down a page loaded as you near them |
| `autoOptimiser` | The Auto Optimiser (your own switch in Settings › Performance stays as it is) |
| `announcements` | Showing the announcements below (those not yet shown wait until it's back on) |

## Site fixes (`sites`)

```json
"sites": { "example.com": { "off": ["headStart", "forceField"] } }
```

A plain host name; it covers its subdomains too. `off` takes the switch names above.

## Lists (`lists`)

- `lists.trackingTags`: more tracking tags removed from links everywhere, e.g. `["newtag_id"]`.
- `lists.suggestions`: a search engine's suggestion address, with `{query}`, by engine
  (`google`, `duckduckgo`, `bing`, `brave`, `ecosia`); https only.

## Tuning (`tuning`)

Numbers are kept within the range shown, so a typo can't make Ufolio misbehave.

| Number | Range | Built in | What it does |
| --- | --- | --- | --- |
| `sleep.keepAwake` | 3–40 | 10 | Tabs kept awake before background tabs open asleep |
| `sleep.keepAwakeLowMemory` | 1–10 | 3 | Tabs kept awake when the Mac is short of memory |
| `sleep.idleLowMemory` | 0–900 | 120 | Seconds a tab may sit unused before it sleeps when the Mac is short of memory |
| `cache.limitMB` | 200–10000 | 1000 | Page copies kept (MB) before they're cleared while Ufolio is in the background |
| `optimiser.busyPercent` | 30–100 | 60 | How busy (% of a core, for two minutes) a background page is before the Auto Optimiser rests it |
| `optimiser.backgroundMinutes` | 2–120 | 10 | Minutes in the background before the Auto Optimiser clears WebKit's memory copies |

## Announcements (`announcements`)

A message in a notice at the top of the window, shown **once on each Mac** (until it's put away)
to everyone, or only to some versions and channels. One shows at a time: a few seconds after
Ufolio opens, or when a new pack arrives. Use a new `id` for each message; an `id` already shown
on a Mac is never shown there again.

```json
"announcements": [{
  "id": "switch-to-beta-1",
  "title": "Updates are waiting",
  "detail": "This copy missed the latest betas. Switch to Beta to get them.",
  "symbol": "arrow.down.circle.fill",
  "until": "2027-01-31",
  "audience": { "minVersion": "5.0.0-beta.15", "maxVersion": "5.0.0-beta.20", "channels": ["stable"] },
  "button": { "title": "Switch to Beta", "action": "update:beta" }
}]
```

- `id` (up to 60 characters), `title` (up to 80) and `detail` (up to 300) are needed; one
  without them, or longer, is left out.
- `symbol`: an SF Symbol name (a megaphone if left out or unknown).
- `until`: the last day it's shown, as `2027-01-31`. A date written any other way leaves it out.
- `audience`: `minVersion` and `maxVersion` (both included) and `channels` (`beta`, `stable`).
  Anything left out means everyone. Copies before Beta 15 don't read announcements.
- `button` (optional): `title` (up to 30 characters) and one `action`:

| Action | Does |
| --- | --- |
| `https://…` | Opens that page in a new tab |
| `settings:<pane>` | Opens that Settings pane (`updates`, `forceField`, `performance`, `passwords`…) |
| `update:check` | Opens Settings › Updates and checks for an update |
| `update:beta` | Switches this copy to the Beta channel (the click is the choice) and checks |

  Any other action leaves the whole announcement out, so a mistake never shows a dead button.

Ufolio2 (0.66 and earlier) reads the same file: its own keys (`notice.*`, `update.*`,
`tabPreviews`, `bookmarkOffer`, `memory.*`) can stay in it and v5 ignores them. Ufolio2 reads
`announcements` too, in its own way: give v5-only ones an `audience` with `minVersion` 5.0.0-beta.15.
