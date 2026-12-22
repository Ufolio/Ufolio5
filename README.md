<p align="center">
  <img src="docs/icon.png" width="160" alt="The Ufolio icon">
</p>

<h1 align="center">Ufolio</h1>

<p align="center">
  <b>The coolest browser yet. Fast. Private. Light. Powerful when it matters.</b><br>
  A native Mac browser built on Apple's WebKit, with ad and tracker blocking built in.
</p>

<p align="center">
  <a href="https://github.com/Ufolio/Ufolio5/releases"><b>Download for Mac</b></a>
  &nbsp;·&nbsp; <a href="https://ufoliobrowser.com">ufoliobrowser.com</a>
  &nbsp;·&nbsp; <a href="CHANGELOG.md">What's new</a>
</p>

<p align="center">
  Free and open source &nbsp;·&nbsp; macOS 15 Sequoia or later &nbsp;·&nbsp; Apple silicon &amp; Intel<br>
  Ufolio 5 is in beta, with new versions arriving often.
</p>

---

## At a glance

- **Native and small.** A download of about 11 MB and about 60 MB of memory for the app itself. It uses
  the WebKit already on your Mac, so there's no second browser engine on board.
- **Quick where you feel it.** Head Start loads the page you're heading for before you press Return.
- **Blocking built in.** Force Field stops ads, trackers, cookie banners and pop-ups, with uBlock Origin's
  lists inside.
- **Private by default.** No account and no analytics. Your history, bookmarks and passwords stay on
  your Mac.
- **Light with lots of tabs.** Tabs you're not using hand their memory back, even with 100 open.

---

## What's on board

### Speed

- **Head Start** loads the search you've paused on, or the suggestion you've arrowed to, so it's ready when
  you press Return. Resting on a link gets its site ready too, and on sites that allow it, fetches the next page
  of the site you're on.
- **New windows, ready.** The next window is prepared while you pause, so ⌘N feels instant.
- **Tabs that rest.** Tabs you're not using give back their memory and wake where you left them, and Ufolio
  keeps itself under a memory limit you set.
- **Auto Optimiser** rests busy pages and clears spare memory by itself.
- **Three performance modes**: Warp is the fastest, Cruise is balanced and Glide is for the longest battery life.
  Ufolio switches to Glide when your Mac is in Low Power Mode.

### Force Field

- **Blocks ads and trackers before they download**, and shows what it stopped on each page. Pages heavy with ads
  gain the most; a page with few ads may load no faster than it would without blocking.
- **uBlock Origin inside**: its filter lists and fixes, straight from its GitHub. Lists refresh daily, and
  its Quick fixes every 3 hours.
- **YouTube, honestly.** Force Field blocks and skips YouTube's ads where it can. YouTube changes how its ads
  arrive all the time, so no browser can promise to stop every one. Fixes usually arrive within hours, with
  no app update needed.
- **Clears the clutter**: cookie banners, newsletter pop-ups, "Sign in with Google" pop-ups, "turn off your ad
  blocker" walls and the gaps ads leave behind.
- **Yours to adjust**: Standard, Strict or Off, for everything or for one site. Hide any element on a page, or
  add your own filter lists.

### Privacy

- **Third-party cookies blocked**, with fingerprinting protection and Global Privacy Control.
- **Private windows** that keep no history and no cookies.
- **Clean Links** strips tracking tags such as `utm_source` and `fbclid`.
- **Impostor alerts** spot look-alike addresses such as `paypa1.com`.
- **Shred and Forget on Close** clear what sites have stored, one at a time or all together.
- **Throwaway Email** gives you an address for sign-ups, gone when you quit.

### The Vault

- **Passwords, passkeys, two-factor codes, cards and notes**, locked behind a 4-digit code and a strong password.
- **AutoFill** with Touch ID or your Mac's password.
- **Password Health** shows which passwords are weak, reused or found in a known breach.

### Tabs and pages

- **Tabs along the top or down the side**, with pinned tabs as tiles and folders to group them.
- **Orbits** keep Work, Personal and anything else in their own sets of tabs. **Profiles** keep their sign-ins
  apart as well.
- **Glance**: Option-click a link to peek at its page over the one you're on.
- **Split View** puts two pages side by side (⌃⌘S).
- **Reader, Translate and Save4Later** for reading without distractions, in your language, when it suits you.
- **Picture in Picture** floats a playing video when you switch tabs.
- **Chrome and Safari extensions** (macOS 15.4 or later).
- **Sync** through your own iCloud Drive, sealed with your own pairing code.

### Design

- **Frosted glass that follows your Mac**, in light and dark, with Liquid Glass on macOS 26.
- **A calm start page**: your Favourites, the sites you visit most and recently closed tabs.
- **Motion that stays out of the way**, and respects Reduce Motion.

---

## Install

1. Download **UfolioBrowser-x.y.z.dmg** from the newest of [Ufolio's releases](https://github.com/Ufolio/Ufolio5/releases).
2. Open it and drag **Ufolio Browser** onto **Applications**.
3. The first time you open it, macOS says it can't verify the app, because it isn't signed with a
   paid Apple Developer ID. Click **Done**, then go to **System Settings › Privacy & Security**,
   scroll to **Security** and click **Open Anyway** next to Ufolio Browser. You only do this once.

Moving in? The setup guide brings your bookmarks over from another browser, and **File › Import from Arc…**
brings your tabs, pinned sites and folders.

Ufolio then keeps itself up to date, and shows you what's new. Every update is signed and checked before it
installs, and if one ever won't start, Ufolio offers to go back. Choose Stable or Beta in **Settings › Updates**.

---

## Our promises

- **No analytics.** Ufolio collects nothing about you.
- **No servers of ours.** Bookmarks, history and passwords never come to us, because there's nowhere for them to go.
- **Open source.** Ufolio is GPL-3.0: every line is here to read, and any version someone shares must be open too.

<details>
<summary><b>The privacy fine print</b></summary>

- Live search suggestions send what you type in the address bar to your chosen search engine. You can turn them
  off in Settings › Search, and private windows never send them.
- Head Start visits pages before you open them, so those sites see the visit. You can turn it off in
  Settings › Performance.
- Sync goes through your own iCloud Drive, Mac to Mac. Each Mac's file is encrypted (AES-256-GCM) with a key from
  a pairing code that stays on your Macs, so nobody else who can see your iCloud Drive can read your bookmarks,
  history or tabs.
- The Vault is encrypted on your Mac (ChaCha20-Poly1305 inside AES-256-GCM). Once you've set it up, it opens only
  with your code and password, or your recovery key. Saved passwords from before you set it up are encrypted with a key
  only your Mac account can read.
- Breach checks send the first 5 characters of a password's hash to Have I Been Pwned, never the password or
  enough to work it out.
- Throwaway Email uses Guerrilla Mail's free service, so those emails are kept on its servers, for an hour each.
- Force Field's rules and PushQuick (wording and feature switches) are downloaded from this repository every few
  hours: plain downloads with no identifiers, each signed with the project's key, so a changed copy is refused.
  Filter lists come from their own publishers.
- Site icons come from each site directly, not through a third-party icon service.
- Bookmarks and history are stored in `~/Library/Application Support/Hush Browser/`. The folder keeps its old name
  so existing data stays in place after an update.
- Updates come only from this repository's releases, signed with the project's own key. Ufolio checks that
  signature before installing anything.

</details>

---

## For developers

<details>
<summary><b>Build from source</b></summary>

All you need is Apple's Command Line Tools (`xcode-select --install`). Xcode is optional.

```bash
./scripts/build-app.sh
```

This makes `build/Ufolio Browser.app`, `build/UfolioBrowser-<version>.dmg` (the installer) and
`build/UfolioBrowser-<version>.zip` (what installed copies download to update themselves). A copy
of that zip is also made as `build/HushBrowser-<version>.zip`, so copies installed before the
rename can still update; it will be dropped once they've all moved to a version that knows the new name.

</details>

<details>
<summary><b>Releasing an update</b></summary>

1. Go through [RELEASING.md](RELEASING.md) (security, bug and performance review). Then put the
   new version number in `VERSION`, note the changes in `CHANGELOG.md` and commit.
2. Tag and push:

   ```bash
   git tag v1.2.3 && git push origin main v1.2.3
   ```

GitHub Actions (`.github/workflows/release.yml`) builds the app, signs the update with the
`HUSH_UPDATE_KEY` repository secret, and publishes a release with the DMG, the update zip and its
signature. The release notes come from `CHANGELOG.md`. Installed copies check every few hours and
install the update the next time they quit, or straight away from Settings › Updates. If
GitHub is too busy to start the build, run it again from **Actions › Release › Run workflow** on
`main`.

</details>

<details>
<summary><b>Updating Force Field without a release</b></summary>

The YouTube scripts (`rules/youtube-shield.js`, `rules/youtube-ads.js`) and Force Field's rules
pack (`rules/forcefield.json`: remote off-switches, extra blocked domains and hidden elements)
reach every copy of Ufolio within 4 hours, with no new version.

1. Edit the file and raise its version (the `Version:` line, or `"version"` in the pack).
2. Sign it: `./scripts/sign-youtube-ads.sh youtube-shield` (or `youtube-ads`), or
   `./scripts/sign-forcefield.sh`.
3. Push to `main`. GitHub Actions (`.github/workflows/rules.yml`) checks the signatures, plays real
   YouTube videos in WebKit with the new rules, and only if every video starts publishes them to
   the `rules-live` branch, which is where Ufolio downloads them from.

If YouTube won't play videos for GitHub's machines (nothing can be checked, so nothing is
published), run the same test on your Mac and publish from there:

```bash
python3 tests/youtube/run.py --publish
```

</details>

<details>
<summary><b>PushQuick: changing wording and switches without a release</b></summary>

PushQuick (`live/live.json`) holds the wording of Ufolio's notices and banners, and switches
that turn features off everywhere if one misbehaves. Raise its `"version"`, edit and push to
`main`: GitHub Actions (`.github/workflows/live.yml`) checks it, signs it with the
`HUSH_UPDATE_KEY` secret and publishes it to the `live-pack` branch. Copies of Ufolio pick it up
within about 4 hours. Every key and switch is listed in [live/README.md](live/README.md).

</details>

<details>
<summary><b>Project layout</b></summary>

| Folder | What's in it |
| --- | --- |
| `Sources/App` | App entry point, menus and keyboard shortcuts |
| `Sources/Window` | The browser window: toolbar, address bar, tabs, sidebar, Orbits, start page, downloads |
| `Sources/Core` | The model, with no windows: tabs, Orbits, bookmarks, history, settings, sessions, Sync files |
| `Sources/Blocker` | Force Field: blocking, filter lists, YouTube scripts, Clean Links, fingerprinting |
| `Sources/Library` | History & Bookmarks, in its own window and in the sidebar |
| `Sources/Settings` | The Settings window and its panes |
| `Sources/Sync` | Sync through iCloud Drive |
| `Sources/Extensions` | Chrome and Safari extensions |
| `Sources/Update` | Checking for, installing and rolling back updates |
| `tests` | Unit tests for `Core` and `Blocker` (`./scripts/test.sh`) |
| `scripts/build-app.sh` | Builds the app, update zip and DMG |
| `scripts/make-dmg-background.swift`, `scripts/dmg-settings.py` | The styled installer window |

</details>

---

## License

Copyright © 2026 danxharvard.

Ufolio is free software: you can redistribute it and/or modify it under the terms of the
[GNU General Public License](LICENSE) as published by the Free Software Foundation, either
version 3 of the License, or (at your option) any later version. It comes with no warranty.

The Ufolio name and logo identify this project. If you share your own version, please give it a
different name and icon.

---

<p align="center">
  Made on planet Mac. 🛸
</p>
