# PushQuick

PushQuick changes Ufolio's wording, switches features off, fixes single sites, updates lists and
tunes memory **without a new version**. Push a change to `main` and GitHub checks it, signs it and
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

Ufolio2 (0.66 and earlier) reads the same file: its own keys (`notice.*`, `update.*`,
`tabPreviews`, `bookmarkOffer`, `memory.*`, `announcements`) can stay in it and v5 ignores them.
