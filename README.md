# Native Tactics

**English** · [Русский](README.ru.md) · [Website](https://nativetactics.github.io/native-tactics/) · [Discussions](https://github.com/nativetactics/native-tactics/discussions) · [X](https://x.com/NativeTactics) · [YouTube](https://www.youtube.com/@nativetacticsapp) · [Reddit](https://www.reddit.com/user/NativeTactics)

![Native Tactics](docs/social-preview.png)

Native Tactics is a macOS wizard and game launcher that builds a native Mac app from a game dump you already own. It uses [seedds/nxnative](https://github.com/seedds/nxnative) (MIT License, Metal 4) and has optional support for [ly05010419/MacNativeGames](https://github.com/ly05010419/MacNativeGames) (MIT License). This is a public testing build: **one profile** is tested so far, and it currently uses the MacNativeGames engine. nxnative also targets Switch 2 dumps, but we have not tested a Switch 2 title in Native Tactics yet.

It provides a local game library with shortcuts, custom achievements, LAN remote play for a second player (coming soon), offline diagnostic reports, and optional save and achievement sync through iCloud Drive and Google Drive for Desktop. Keys and firmware stay on your Mac by default in a Keychain-backed encrypted store (AES-256-GCM). For multi-Mac setups there is an optional client-side vault: PBKDF2-HMAC-SHA256 (600,000 iterations) + AES-256-GCM, with a master passphrase of at least 12 characters.

![Native Tactics Library](docs/library-preview.png)

This is an independent project. It is not affiliated with Nintendo, nor with the authors of `nxnative`, `MacNativeGames`, or `steamac`, beyond using their open-source engines and taking architectural inspiration from their work.

This repository does **not** include games, encryption keys, firmware, or save data. You provide those from your own console and your own purchases.

Support / Поддержать: [Boosty](https://boosty.to/nativetactics)

### Current build: [v0.4.16](https://github.com/nativetactics/native-tactics/releases/tag/v0.4.16)
- **60 fps at 1080p** in Mario + Rabbids Kingdom Battle.
- **Mouse & keyboard** controls plus **DualSense** support.
- **One-click save import** (`Saves ▸`): JKSV, Checkpoint, a Ryujinx save folder or a `.zip`, with an automatic backup of your current save.

**Testers wanted!** If you have an Apple Silicon Mac and your own copy of the game, join the [r/macgaming testers thread](https://www.reddit.com/r/macgaming/comments/1y90sky/looking_for_testers_mario_rabbids_kingdom_battle/).

### Status & Feedback
- **Mario + Rabbids Kingdom Battle** profile & custom PC controls are **still under active testing** (especially rare screens, DLC edge cases, P2 DualSense). LAN Remote Play is coming soon and not ready yet.
- Found a bug or have an idea/feature request? Please open an issue at **[GitHub Issues](https://github.com/nativetactics/native-tactics/issues)**! You can attach a scrubbed offline report from **Settings → General → Diagnostics → Collect Diagnostic Report…** (no personal paths or keys are included).

### Credits & Upstream Projects
- **[seedds/nxnative](https://github.com/seedds/nxnative)** (MIT License) — primary native Switch / Switch 2 runtime & Metal 4 translation engine.
- **[ly05010419/MacNativeGames](https://github.com/ly05010419/MacNativeGames)** (MIT License) — legacy engine integration and engine overlay base.
- **[fxgl/steamac](https://github.com/fxgl/steamac)** — inspiration for engineering practices implemented from scratch in Swift/Python (content-based `.inputs.json` build receipts, `Localizable.xcstrings` validation, `GamePerfStats`, Liquid Glass `AppIcon.icon`, offline scrubbed diagnostic reports).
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

### Fast Cloud Uploads (optional `rclone`)

Large game archives (10–26 GB) upload much faster and more reliably via [rclone](https://github.com/rclone/rclone) (bypasses macOS FileProvider, uses 4 parallel streams, 128 MB resumable chunks, and supports 70+ cloud providers including Google Drive, OneDrive, Dropbox, S3, SFTP, Yandex Disk, and experimental iCloud Drive):

- **Google Drive (recommended, 1-click):** `rclone config create gdrive drive scope=drive` → set `gdrive:Native Tactics/Apps` in *Settings → Keys & Cloud*.
- **iCloud Drive (experimental in rclone, requires Apple ID + 2FA):** `rclone config create icloud iclouddrive` → set `icloud:Native Tactics/Apps`.

### nxnative keyboard fix

The [source patch](Resources/tools/nxnative/key-aliases.patch) keeps a game action
held until both mapped keys are released. It applies to the Native Tactics
derived nxnative host with the existing macOS input patches.
From that source tree, run `git apply --check <path-to-patch>` and
`git apply <path-to-patch>`, then rebuild the game app from your own dump.
Updating the wizard through Homebrew does not rebuild existing game apps.
