# Project Beautify

Started 19 December 2026. The aim: Ufolio polished to a very high standard. Native, or as near native as can be, controls and
materials; Liquid Glass on macOS 26 as an accent (the frosted material as macOS 15's fallback); everything else made beautiful.

## Where glass goes (the owner's call, 22 December 2026)

"Only using touches of Liquid Glass here and there, too much of it lags down the browsing experience." This replaces the first
brief's pure Liquid Glass.

- Glass: what floats for a moment and there's one of. Menus (`GlideMenu`), the Favourites dropdown, notices, Ufolio's boxes
  (`UfolioAlert`), the permission bar, Reader's controls, the update card, and the toolbar's own buttons (the system's). Also,
  by the owner's choice the same day: the selected tab (`TabPill`, and a selected pinned tile), one touch of it in the row, and
  the cards on the start page, in the setup guide and on The Vault's door (`StartGlass`).
- Flat: what's on screen while you browse, what scrolls, and what comes in numbers. Every tab and pinned tile but
  the selected one, Settings Home's search, readings and cards (`FlatCard`), the Library's
  search field, and the slide-outs over a page (`CardBody`, solid in the window's own shade).
- Never glass on glass, never a grid or list of it (the start page's cards aside), never a pane of it over a live page. A new card takes `FlatCard`.
- The Settings window is still one sheet of glass, the owner's design; nothing on it is glass as well.

## Rules

- System first: `glassEffect` / `NSGlassEffectView`, system buttons, toolbars, sheets, menus and symbols before anything drawn
  by hand. A custom view only where the system has nothing (the tab strip, the saucer), and then it matches the system's
  metrics: corner radii from `Design.Radius`, the system's fonts, colours from the system palette.
- One glass. Anything small that floats over the page for a moment goes through `GlassSurface` (or its AppKit twin): no surface of its own.
- No fixed colours where a system colour exists (`.secondaryLabelColor`, `.separatorColor`, accent). Fixed colours stay only
  for brand art (the UFO, wallpapers).
- No hand-made shadows on glass: the glass brings its own.
- Every change is rendered and looked at, light and dark, before it's done.
- The toolbar, tabs, sidebar and frosting stay as they are, and stay still (`Motion.reduced`, `.pop`).
- Content moves lightly (the owner's call, 19 December 2026): hover, press and things arriving, through `Motion.content…` and
  `.press`. Nothing over a third of a second, nothing that runs by itself, nothing with Reduce Motion on.
- Menus and drop-down lists glide out of what opened them and draw back into it (`Motion.glideIn`, `glideOut`); sections unfold
  under their heading (`withAnimation(Motion.contentSmooth)`, `.unfold`). A sidebar folder's tabs slide out from under it and
  back (`SidebarController.glideFolders`). No bounce, no popping. A toolbar button's menu is a
  `GlideMenu`; right-click menus and pickers are the Mac's own, which open as macOS opens them.
- Six icons move where they are when used: the bookmark star, Reload, a tab's mute, Downloads (the saucer, then a tick), Copy and
  The Vault's padlock. Nothing round them moves; at once with Reduce Motion. No more without the owner's say.
- A seventh, by the owner's call on 22 December 2026: the Updates icon in Settings (`UpdateArrow`), its arrow dropping through
  the disc every few seconds while an update waits. The only one that plays by itself, and only while Settings is in front.
- Controls are neutral (the owner's call, 19 December 2026): fills are graphite (`Brand.accent`), words and the outline round
  what's chosen are the text colour (`Brand.ink`). Green is for the brand and for "on" or "safe": the alien, the website's
  headlines, the shield, and switches (`.switchTint()`). "Use your Mac's accent colour" overrides all of it. Never tint
  plain glass with `Brand.ink`: it fills the glass, so a button came out solid black in Light.
- One button (the owner's call, 19 December 2026), outside the toolbar: `UfolioButtonStyle` in SwiftUI (every window's default,
  through `brandTint()`), `UfolioButton` in AppKit, the same in Ufolio's web pages. Corners as
  everything else its height (8 at 24, 9 at 28, 10 at 34), never round ends; three heights (24, 28, 34); plain, main (the accent) and red. No button style of a window's own. Links,
  list rows and bare symbols stay as they are.
- Questions and messages are Ufolio's own box: `UfolioAlert`, or `.ask` in SwiftUI. Never SwiftUI's `.alert` or
  `.confirmationDialog`, whose buttons are the Mac's. (The offer to go back a version, in `Rollback`, stays the Mac's on purpose.)
- Type is Apple's only, through the system (`.system`, `-apple-system`, `ui-serif`, `ui-monospace`), never by a font file: SF Pro
  for everything, SF Mono for keys and code, New York for Reader's serif. SF Rounded only inside art (a site's letter tile)
  and in the tab strip. Ufolio's own web pages ask for smooth text; websites get it from Settings (Smooth text on websites, on
  unless turned off); the app's own text is smoothed by macOS, as the Mac is set.
- Cards and tiles on dark or coloured ground take `Design.Radius.tile` and `LitEdge`.
- One corner, 10 points (`Design.Radius.standard`, the owner's call, 22 December 2026): the address field and the sheet under it,
  tabs, rows, cards, menus, notices, boxes. Buttons and other short things take
  `Design.Radius.control` of their height. Apart: site icons are artwork, the page and slide-outs follow the window's curve (10 there was tried, and the owner turned it down), Settings has `Design.Radius.settings`.

## Survey (19 December 2026)

| What | Where | Now | To do |
|---|---|---|---|
| Reader's control bar | Window/Reader.swift | capsule of `.regularMaterial` on every macOS | done |
| Start Page cards and buttons | Window/StartPage.swift | `.ultraThinMaterial` with a white wash | done |
| Update-required card | Update/UpdateGateViews.swift | `.regularMaterial` card | done |
| Frosted backgrounds (AppKit) | SettingsWindow, TabBar, LibraryCard, AddressBar, CompactMode, UfolioAlert | `NSVisualEffectView` | check each: glass on 26 where it floats; leave window backgrounds that are meant to be the system's sidebar material |
| Hand-drawn views | TabBar, GlideMenu, SidebarController | `draw(_:)` | check each against the system's look |
| Shadows | 25 places | `.shadow` / `NSShadow` | remove where they sit on glass |
| Fixed colours | 62 places | `Color(red:…)` and the like | system colours outside brand art |

## Done

- 19 December 2026: the Start Page's cards and buttons, the Reader's control bar and the update-required card are Liquid
  Glass on macOS 26 (interactive glass for the Start Page's buttons), frosted on 15. Checked on screen: the Extensions card,
  Browse Extensions and the Privacy Report over the dark wallpaper.
- 19 December 2026, second round: neutral controls in place of green; one corner radius and lit edge for the start page's,
  Settings', Bookmarks' and History's cards; the start page's icons, headings and cards share one left and right edge;
  selection rings stand off their pictures; every pane's headings are one colour; light motion in content.
- 19 December 2026, third round (read through in code; to be built and looked at): frosted buttons answer a press, not only
  the pointer; Force Field's, Reader's, the setup guide's and the pickers' buttons use `.press`; the hover wash on Settings'
  tabs has the chosen tab's corners; Reader's and the setup guide's chosen marks are neutral; floating cards have a drawn
  shadow only on macOS 15 (`frostShadow`), as glass brings its own.
- 19 December 2026, Beta 17: the window's frost is 65% in light and dark alike (`WindowFrost.cover`; it was 50% in the dark and
  84% in the light). Address suggestions were tried on Liquid Glass and put back: it lost its edge over the sidebar. A menu's
  highlight has corners running parallel to the menu's. Lists in Settings, Downloads, Save4Later and the Library ease as rows
  come and go (they still asked for the toolbar's stillness). Marks and drop outlines that were the Mac's blue are neutral.
  Private Browsing's card takes the shared corner and lit edge. Force Field's saucer lights up when it's on.
- 22 December 2026: History & Bookmarks redrawn (`LibraryTimeline.swift`): an Overview with Favourites along the top and a day
  of History under them, History as a timeline of cards, counts in the sidebar. All flat. Its lists draw their own picked row
  (`QuietSelection`), and a card there is drawn in slices, a row each, so a long day still scrolls as a list.
- 22 December 2026: glass kept for accents (see "Where glass goes"). Not yet measured in a running copy.
