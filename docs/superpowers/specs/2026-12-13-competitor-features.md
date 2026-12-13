# What other browsers have that Ufolio doesn't (13 Dec 2026)

Desk research against Safari 26/27, Chrome, Brave, Arc/Dia, Zen, Nook, Firefox, Edge and Vivaldi,
from release notes and reviews read on 13 Dec 2026. "Ufolio lacks it" is from the README and a
search of `Sources`. Costs are estimates.

## Time-sensitive

Arc stops working on 22 Dec 2026 and deletes account data within 30 days (TechCrunch, 22 Oct
2026). Ufolio already imports Arc bookmarks; bringing over Spaces → Orbits, pinned tabs and
folders as well is the cheapest win available now. Unverified: whether Arc's local files stay
readable after the shutdown.

## Worth building (ranked)

| # | Feature | Who has it | On WKWebView? | Ufolio's better angle | Cost |
|---|---|---|---|---|---|
| 1 | Pinned tabs that return to their home page | Dia, Zen, Arc | Yes | Pinned set per Orbit; they sleep with Tab Sleep | Low |
| 2 | Saved, named tab groups | Safari, Chrome, Vivaldi | Yes | Groups inside Orbits; a closed group becomes a bookmark folder; synced | Low |
| 3 | Auto-archive idle tabs | Arc | Yes | Sleep → hibernate → archive into Recently Closed, keeping scroll position | Low, saves RAM |
| 4 | Watch a page for changes | Safari 27 "Notify Me" | Yes | "Watch this element" with the Zapper picker; no AI needed; respects Battery Saver | Medium |
| 5 | Restyle a site (Boosts) | Arc, Safari 27 | Yes (user CSS/JS) | Pick, hide, recolour or re-font an element; saved per site and synced | Low |
| 6 | Lock an Orbit/Profile with Touch ID | Zen | Yes | Pages hibernate while locked; can lock History & Bookmarks too | Low |
| 7 | Per-tab containers and a throwaway container | Brave | Yes | Pairs with Cloak addresses | Low–Medium |
| 8 | Mini window from a hotkey or other apps (Little Arc) | Arc, Zen | Yes | Glass mini window; promote to a tab with one click | Low |
| 9 | Split View up to 2×2 with per-pane address bars | Zen, Dia, Vivaldi, Firefox | Yes | Save a split as a group | Low (RAM grows per pane) |
| 10 | Notes on pages | Firefox Labs | Yes | Tied to the page or site, not the exact URL (Firefox users complain about that); searchable in ⌘K | Low |
| 11 | Browsing sessions in History ("Journeys") | Edge | Yes (heuristics) | Local only: "Tuesday afternoon: flights to Lisbon (14 pages)", reopen as a group | Low–Medium |
| 12 | Search the text of pages you read | Chrome (limited), Dia | Partly | Opt-in local index built while idle; never leaves the Mac | Medium |
| 13 | On-device AI: tab grouping, page summary | Safari 27, Nook, Firefox | Partly (macOS 26 + Apple Intelligence) | Opt-in, on device, one master switch; non-AI fallback on macOS 15 | Medium |
| 14 | Screen Time support | Safari | Yes (WebKit API) | Family Macs can use Ufolio | Low |
| 15 | Copy Link with Highlight | Safari | Yes | Also saves the highlight to the page's note | Low |
| 16 | Developer mode on localhost | Zen | Yes | Full URL, Web Inspector button, Force Field off for dev hosts | Low |
| 17 | Password check-up (weak and reused) | Safari/Passwords | Partly | Local check plus a link to each site's change-password page | Low |
| 18 | Passkeys (WebAuthn) | Safari, Chromium | Blocked | Needs Apple's restricted browser entitlement and Developer ID signing | Process, not code |

Skip: a built-in VPN (needs servers) and "agentic" browsing (conflicts with privacy and speed).

## History & Bookmarks ideas

Reading List, saved tab groups, browsing sessions (Edge Journeys), notes, highlights, page-change
alerts on bookmarks, natural-language history search. Edge removed Collections in 2026 and lost
users' notes and images when it did: keep everything local and exportable, and say so.

## What people dislike: avoid

- AI pushed on users (Firefox's "AI browser" backlash ended with a single AI off switch in Firefox
  148). Vivaldi now markets having no AI. If Ufolio adds AI: opt-in, on device, one switch.
- Crypto and rewards clutter (Brave Wallet/Rewards with no single off switch).
- AI behind subscriptions or regions (Opera Neon ~$20/month, Chrome Auto browse, Edge Copilot).
- Features retired along with users' data (Edge Collections, Dia Memory, Arc).
