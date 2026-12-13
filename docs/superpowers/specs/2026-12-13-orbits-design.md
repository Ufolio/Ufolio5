# Orbits, pinned tabs and the Arc import (v5): design

13 Dec 2026. New code for v5, not a port of Ufolio2's Spaces.

## Why

The README promises Orbits, and v5 doesn't have them yet. Arc shuts down on 22 Dec 2026.
Its users need somewhere to take their Spaces, and Orbits are Ufolio's name for Spaces.

## Goals

- **Orbits:** named sets of tabs (Work, Personal, Study…), each with an icon (an SF Symbol or an
  emoji) and a colour. A window shows one Orbit at a time, and switching swaps its tabs instantly.
- **Pinned tabs, per Orbit:** a pinned tab stays put. You can always go back to its home page,
  and closing it only puts it to sleep.
- **Import from Arc:** each Space becomes an Orbit, its pinned tabs become that Orbit's pinned
  tabs, its folders become bookmark folders, and Arc's Favourites go into Ufolio's Favourites.

## Non-goals (this round)

- Syncing Orbits between Macs. Open tabs keep syncing as they do now.
- An Orbit using a different Profile from its window.
- Importing Arc's Easels, Notes, Boosts and split views.
- Arc's unpinned "Today" tabs. Arc archives these itself.

## Anti-goals

- Anything that makes tab switching, launching or memory use worse. Tabs in other Orbits sleep
  like any unselected tab.
- A cluttered toolbar: with only one Orbit, nothing about Orbits shows at all.

## Approaches considered

1. **Every tab carries its Orbit, and the window filters (chosen).** `TabState` gains `orbit` and
   `pinned`, the window keeps a `currentOrbit`, and the tab bar and sidebar show only that Orbit's
   tabs. It's a small change to the existing tab list. Sleep, Sync, extensions and session restore
   keep working with one flat list.
2. **One tab list per Orbit inside each window.** It's cleaner on paper, but every reader of
   `tabs.tabs` (extensions, page commands, Sync, ForgetOnClose, session restore) would need
   rewriting.
3. **Orbits as separate windows.** It's simple, but it's not what Arc users expect, and a window
   per Orbit costs memory.

## Design

### Model (Core, unit-tested)

- `Orbit { id, name, icon (symbol or emoji), colour index, pinned: [PinnedPage] }`.
- `PinnedPage { id, url, title }` is the pinned tab's home page. Pinned pages belong to the
  Orbit, so every window showing that Orbit has them (as in Arc).
- `OrbitStore`: one per Profile, saved to `Orbits.json` in the profile's folder. It always holds
  at least one Orbit ("Personal", house icon). It handles add, rename, recolour, delete (an
  Orbit's open tabs move to the next Orbit) and reorder, with at most 12 Orbits.
- `TabState` gains `orbit: OrbitID` and `pinnedPage: UUID?`. `TabList` gains
  `visible(in:)`, with the pinned pages first in the Orbit's order and then the rest.

### Window

- `currentOrbit` is set per window, and a new window opens on the Orbit you used last.
- **Switching** selects the tab you last had in that Orbit, or opens a new tab when it has none.
  ⌘1–⌘9 and ⌘⇧[ / ] count only the visible tabs.
- A **pinned tab** is created the first time you click its pinned page in a window. Closing it
  puts it to sleep and keeps it pinned. "Back to Pinned Page" returns to its home page. You can
  pin or unpin from the tab's right-click menu.

### Look

- **Tabs down the side:** pinned pages sit as a grid of glass icon tiles at the top of the
  sidebar (four across), then the tabs. A row of Orbit icons sits at the bottom of the sidebar,
  the current one filled in its colour. You can also two-finger swipe across the sidebar to
  change Orbit, springing as you go (instant with Reduce Motion).
- **Tabs along the top:** pinned pages are compact icon-only tabs at the left of the tab bar, as
  in Safari. An Orbit button sits in the toolbar's glass capsule, showing the current Orbit's
  icon, with a menu of Orbits.
- **Window › Orbits:** lists the Orbits, with ⌃1–⌃9, ⌃⌘→ / ⌃⌘← for the next and previous Orbit,
  and New Orbit… (⌃⌘N).
- **Settings › Tabs › Orbits:** lists the Orbits, with icon picker (symbols and emoji), colour
  dots, rename, reorder and delete.
- With one Orbit, nothing about Orbits shows. The first New Orbit makes them appear.

### Session restore and Sync

- `SavedSession.Tab` gains optional `orbit` and `pinnedPage`. Being optional, older session
  files still load.
- Sync's open tabs stay as a flat list per Mac. Each tab may carry its Orbit's name as an
  optional field, which older versions ignore.

### Import from Arc

- **Reading:** `ArcSidebar` (Core, unit-tested with fixture JSON) reads
  `~/Library/Application Support/Arc/StorableSidebar.json`. Its shape is known from the
  open-source arc-export:
  - `sidebar.containers`: the container after the one marked `global` holds `spaces` and `items`.
  - Each space has `title` and `newContainerIDs`, a list alternating a `{"pinned"}` or
    `{"unpinned"}` marker with a container id.
  - Each item has `id`, `parentID`, `title`, and `data.tab.savedURL` / `savedTitle`. Any item
    without a tab is a folder.
  - Each Space's emoji/colour and the Favourites row are read only if found (the exact keys are
    unconfirmed). Without them, Orbits get a colour from the palette and a default icon.
- **Mapping:**
  - Each Space becomes an Orbit with the same name. If one already exists, its pinned pages are
    merged and duplicates skipped.
  - The top level of a Space's pinned section becomes the Orbit's pinned pages, up to 24. Any
    more go to a bookmark folder named after the Space.
  - Folders become bookmark folders named "Space › Folder". Deeper folders are flattened into
    that name, because v5 bookmark folders are flat.
  - Favourites go to Ufolio's Favourites.
- **Where:**
  - History & Bookmarks ⋯ › Import from Arc… replaces today's "Import from Arc", which reads
    Arc's Chrome-style bookmarks file and finds almost nothing.
  - File › Import from Arc… as well.
  - A summary afterwards, for example: "Brought over 4 Orbits, 31 pinned tabs and 12 folders
    from Arc."
  - The whole import can be undone in one step.

## Left to the builder

- Exact sizes: tiles, the Orbit dot row and the swipe threshold.
- How the 24-pinned-page cap reads in the summary.
- Whether "Back to Pinned Page" is also a button on the tab.

## Risks

- **No real Arc file to test with:** Arc isn't installed here. The fixtures are built from the
  documented shape, and a real `StorableSidebar.json` should be tried before release.
- **The window controller is 1,200 lines:** the Orbit logic stays in Core and a small
  `OrbitSwitcher` view, so it doesn't grow much.
