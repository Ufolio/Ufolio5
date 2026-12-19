# Project Beautify

Started 19 December 2026. The aim: Ufolio polished to a very high standard. Native, or as near native as can be, controls and
materials; pure Liquid Glass on macOS 26 (the frosted material only as macOS 15's fallback); everything else made beautiful.

## Rules

- System first: `glassEffect` / `NSGlassEffectView`, system buttons, toolbars, sheets, menus and symbols before anything drawn
  by hand. A custom view only where the system has nothing (the tab strip, the saucer), and then it matches the system's
  metrics: corner radii from `Design.Radius`, the system's fonts, colours from the system palette.
- One glass. Anything that floats over the page goes through `GlassSurface` (or its AppKit twin): no surface of its own.
- No fixed colours where a system colour exists (`.secondaryLabelColor`, `.separatorColor`, accent). Fixed colours stay only
  for brand art (the UFO, wallpapers).
- No hand-made shadows on glass: the glass brings its own.
- Every change is rendered and looked at, light and dark, before it's done.
- Motion stays as it is (`Motion.reduced`).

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
