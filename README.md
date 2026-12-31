# Native Tactics

**English** · [Русский](README.ru.md) · [Website](https://nativetactics.github.io/native-tactics/) · [Discussions](https://github.com/nativetactics/native-tactics/discussions) · [X](https://x.com/NativeTactics) · [Bluesky](https://bsky.app/profile/nativetactics.bsky.social) · [Mastodon](https://mastodon.social/@nativetactics) · [YouTube](https://www.youtube.com/@nativetacticsapp) · [Reddit](https://www.reddit.com/user/NativeTactics) · [r/NativeTactics](https://www.reddit.com/r/NativeTactics) · [Discord](https://discord.gg/eWP6amZnX4)

![Native Tactics](docs/social-preview.png)

Native Tactics is a macOS wizard and game launcher that builds standalone native Mac `.app` bundles from Switch 1 (`.nsp`/`.xci`/`.nsz`/`.xcz`) and Switch 2 (`.nup` / unpacked dump) game dumps you already own. **[seedds/nxnative](https://github.com/seedds/nxnative) (MIT License, Metal 4) is the default build engine** across all Switch 1 and Switch 2 titles, with one-click engine installation/updating and bundled `nt-host` patches in **Settings → Engines**.

It provides a local game library with **All Games / Switch 1 / Switch 2** filtering, shortcuts, custom achievements, one-click save import, signed in-app updates (Sparkle), offline diagnostic reports, and optional save/achievement sync through iCloud Drive and Google Drive for Desktop. Keys and firmware stay on your Mac by default. For multi-Mac setups, an optional encrypted vault with a master passphrase.

![Native Tactics Library](docs/library-preview.png)

This is an independent project. It is not affiliated with Nintendo, nor with the authors of `nxnative`, `MacNativeGames`, or `steamac`, beyond using their open-source engines and taking architectural inspiration from their work.

This repository does **not** include games, encryption keys, firmware, or save data. You provide those from your own console and your own purchases.

Support / Поддержать: [Boosty](https://boosty.to/nativetactics)

### Current build: [v0.4.39](https://github.com/nativetactics/native-tactics/releases/latest)

**What changed in 0.4.39**

The shelf keeps your selection as the library changes. When the shelf has no selection, pressing Confirm once selects the first visible game without launching it. When two controllers are connected, each left stick has its own repeat timer for navigating the shelf. Cloud sync preserves recent changes to favorites and play time when a library entry changes during a sync. A game hidden during play still receives its session time.

Before a quick game update, the launcher rechecks the selected source. If that source has changed, it stops so you can review the new options. The bundled engine uses [nxnative eeb4d2e2d](https://github.com/seedds/nxnative/commit/eeb4d2e2d5061401ec06951b5b29f3e81cee6ca5) with 272 Native Tactics patches. Builds can reuse verified files from earlier stages when the inputs match. **You can update the launcher without rebuilding games.** Update a game individually to use the new runtime.

**Engine updates.** Open **Settings → Engines** to check for [signed engine kits](docs/engine-kits.md). A kit includes nxnative, our patches and the matching shader translator. You can switch back to the previous engine. Installed games keep their current runtime until you update each game in the library.

**Build failed in 0.4.27?** Update the launcher and retry the build in the same working folder. If Python modules are missing, select **Settings → Engines → Check build Python → Install build modules**. Native Tactics downloads packages from PyPI into an isolated environment. Use Python 3.14 for Apple Silicon when available. The command-line equivalent is `"/Applications/Native Tactics.app/Contents/MacOS/NativeTactics" --cli --install-build-modules`.

Games built on 0.4.27 need no rebuild for this hotfix. For Mario + Rabbids Kingdom Battle 1.9, see [mouse controls and camera limits](nt-host/README.md#kingdom-battle-mouse-controls).

Download the [`.dmg` or `.zip`](https://github.com/nativetactics/native-tactics/releases/latest) from GitHub Releases, or install with Homebrew below.

- **One-click `nxnative` engine setup** (**Settings → Engines**): downloads the pinned compatible `seedds/nxnative` revision, applies the bundled `nt-host` patch layer automatically, supports auto-detection.

### 11 verified games on `nxnative`

- **Verified Switch 2 title on `nxnative`:**
  - **Stellar Blade Complete Edition** (`0400341027E14000`, Switch 2 `.nup`): **60 fps** on Apple Silicon, UE4 PC High (`1080p`) / PC Ultra (`1440p`) graphics preset, and macOS Mouse → Switch 2 Joy-Con 2 Mouse bridge.
- **Verified Switch 1 titles on `nxnative` (all built & smoke-tested as standalone Mac `.app`s):**
  - **Mario + Rabbids Kingdom Battle** & **Sparks of Hope**: **60 fps**, 1080p/1440p, native mouse & keyboard + trackpad scroll, DualSense.
  - **Red Dead Redemption** (1.0.7): **60 fps**, native Render scale (`0.5×–1.5×`), PC mouse & keyboard (look/aim, menus, weapon wheel, map), dynamic DualSense/KBM prompts ([demo](https://youtu.be/B77meSEGNVI)).
  - **XCOM 2 Collection** (`p0`/`p1`/`p2` War of the Chosen): multi-program Mac `.app` with native PC mouse & keyboard.
  - **NARUTO X BORUTO Ultimate Ninja STORM CONNECTIONS** (EU 1.7.0): **60 fps**, `720p/900p/1080p` Render scale, DualSense haptics/touchpad/lightbar, live PlayStation/KBM/Switch prompts & menu confirm toggle.
  - **LEGO City Undercover** (Europe, 1.0.3) — original 30 fps with an optional PlayStation menu layout.
  - **Astral Chain**, **Bayonetta 3**, **NieR:Automata**, **Super Smash Bros. Ultimate**: built, signed, and smoke-verified on `nxnative`.
- **One-click save import** (`Saves ▸`): JKSV, Checkpoint, a Ryujinx save folder or a `.zip`, with an automatic backup of your current save.

### Status & Feedback
- **Default engine:** `seedds/nxnative` is the default build path for both Switch 1 and Switch 2 dumps; any general Switch 1 / Switch 2 dump supported by `nxnative` can be built directly without extra flags.
- LAN Remote Play is still in development.
- **Community:** [r/NativeTactics](https://www.reddit.com/r/NativeTactics) — tester feedback and bug reports.
- Found a bug or have an idea/feature request? Please post in **[r/NativeTactics](https://www.reddit.com/r/NativeTactics)** or open an issue at **[GitHub Issues](https://github.com/nativetactics/native-tactics/issues)**! You can attach a scrubbed offline report from **Settings → General → Diagnostics → Collect Diagnostic Report…** (no personal paths or keys are included).

### Support

Native Tactics is free and open source. If you find it useful, you can support development on [Boosty](https://boosty.to/nativetactics).

### Credits & Upstream Projects
- **[seedds/nxnative](https://github.com/seedds/nxnative)** (MIT License) — primary native Switch / Switch 2 runtime & Metal 4 translation engine.
- **[ly05010419/MacNativeGames](https://github.com/ly05010419/MacNativeGames)** (MIT License) — legacy engine integration and engine overlay base.
- **[fxgl/steamac](https://github.com/fxgl/steamac)** — inspiration for engineering practices, implemented from scratch.
- **Kenney** — replacement controller/keyboard glyphs (see `Kenney-License.txt` inside the glyph folder).

### Install with Homebrew

```sh
brew install --cask nativetactics/tap/native-tactics
```

*(Because the app uses ad-hoc signing, if macOS blocks the first launch run `xattr -cr "/Applications/Native Tactics.app"`.)*

### Requirements

- **Launcher** (Native Tactics.app): Apple Silicon, macOS 14 or later. Building the launcher from source also needs Swift 5.9+.
- **Building and playing game apps:** both engines use Metal 4 and need macOS 26 or later on Apple Silicon. A Mac on macOS 14 or 15 can install and open the launcher, but cannot build or play game apps.
  - [seedds/nxnative](https://github.com/seedds/nxnative): macOS 26.6 or later and Xcode 27.2.
  - [MacNativeGames](https://github.com/ly05010419/MacNativeGames) (optional): macOS 26 or later.

### Build from source

Requires macOS 14+ and Swift 5.9+ (this builds the launcher only).

```sh
git clone https://github.com/nativetactics/native-tactics.git
cd native-tactics
./scripts/package_app.sh
```

The app appears at `dist/Native Tactics.app`. Or build the binary only:

```sh
swift build -c release
```

For a local CLI test without another launcher icon, use a new directory under `.noindex`. The tool keeps its test library in the adjacent `NativeTacticsData` folder unless a data directory is set explicitly. Reuse the tool for later checks. When finished, remove only `BuildTool.noindex` and keep any library data you need.

```sh
mkdir -p .build/tests.noindex
./scripts/package_app.sh --test-cli "$PWD/.build/tests.noindex/run"
.build/tests.noindex/run/BuildTool.noindex/Contents/MacOS/NativeTactics --cli --self-test
```

### Fast Cloud Uploads (optional `rclone`)

For the first backup of a game, use a local sync folder. Leave the rclone remote field empty until that backup appears in the library. You can then use direct transfers to download it or confirm a replacement. Bulk uploads skip direct transfers.

Large game archives (10–26 GB) upload and download much faster and more reliably via [rclone](https://github.com/rclone/rclone), which bypasses macOS FileProvider and supports 70+ providers including Google Drive, OneDrive, Dropbox, S3, SFTP, Yandex Disk, and experimental iCloud Drive.

In *Settings → Keys & Cloud* you can install rclone and use the one-click **Connect Google Drive** button, or optionally connect iCloud Drive (experimental in rclone, requires Apple ID + 2FA). A configured remote shows a Connected badge. Chunk size defaults to Auto (tuned per provider); you can also set it manually (`8 MB`–`128 MB`).

If you already have an rclone remote, set something like `gdrive:Native Tactics/Apps` or `icloud:Native Tactics/Apps` in the same settings pane.

### nxnative keyboard fix

The [source patch](Resources/tools/nxnative/key-aliases.patch) keeps a game action
held until both mapped keys are released. It applies to the Native Tactics
derived nxnative host with the existing macOS input patches.
From that source tree, run `git apply --check <path-to-patch>` and
`git apply <path-to-patch>`, then rebuild the game app from your own dump.
Updating the wizard through Homebrew does not rebuild existing game apps.
