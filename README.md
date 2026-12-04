# Native Tactics

**English** · [Русский](README.ru.md) · [Website](https://nativetactics.github.io/native-tactics/) · [Discussions](https://github.com/nativetactics/native-tactics/discussions) · [X](https://x.com/NativeTactics) · [YouTube](https://www.youtube.com/@nativetacticsapp) · [Reddit](https://www.reddit.com/user/NativeTactics) · [r/NativeTactics](https://www.reddit.com/r/NativeTactics)

![Native Tactics](docs/social-preview.png)

Native Tactics is a macOS wizard and game launcher that builds a native Mac app from a game dump you already own. It uses [seedds/nxnative](https://github.com/seedds/nxnative) (MIT License, Metal 4) and has optional support for [ly05010419/MacNativeGames](https://github.com/ly05010419/MacNativeGames) (MIT License). This is a public testing build. **Mario + Rabbids Kingdom Battle** is verified on nxnative. **Red Dead Redemption** (Switch 1.0.7) is experimental, with mouse and keyboard controls. **NARUTO X BORUTO Ultimate Ninja STORM CONNECTIONS** (Switch EU 1.7.0) is a new experimental profile — testers wanted, not verified. Other title profiles exist in the engine manifests but are not tested in Native Tactics yet. nxnative also targets Switch 2 dumps, but we have not tested a Switch 2 title in Native Tactics yet.

It provides a local game library with shortcuts, custom achievements, LAN remote play for a second player (coming soon), offline diagnostic reports, and optional save and achievement sync through iCloud Drive and Google Drive for Desktop. Keys and firmware stay on your Mac by default in a Keychain-backed encrypted store (AES-256-GCM). For multi-Mac setups there is an optional client-side vault: PBKDF2-HMAC-SHA256 (600,000 iterations) + AES-256-GCM, with a master passphrase of at least 12 characters.

![Native Tactics Library](docs/library-preview.png)

This is an independent project. It is not affiliated with Nintendo, nor with the authors of `nxnative`, `MacNativeGames`, or `steamac`, beyond using their open-source engines and taking architectural inspiration from their work.

This repository does **not** include games, encryption keys, firmware, or save data. You provide those from your own console and your own purchases.

Support / Поддержать: [Boosty](https://boosty.to/nativetactics)

### Current build: [v0.4.21](https://github.com/nativetactics/native-tactics/releases/latest)

Download the [`.dmg` or `.zip`](https://github.com/nativetactics/native-tactics/releases/latest) from GitHub Releases, or install with Homebrew below.

- **Mario + Rabbids Kingdom Battle** (1.9.0 / v589824): **60 fps at 1080p**, mouse & keyboard, and DualSense support. Verified on nxnative. The bundled default profile still uses MacNativeGames until M5; prefer `--engine nxnative`.
- **Red Dead Redemption** (Switch 1.0.7, experimental): mouse and keyboard for look/aim, menus, the weapon wheel, and the map ([demo](https://youtu.be/B77meSEGNVI)). v0.4.19 adds a native **Render scale** (`0.5×–1.5×`, up to `2880×1620` at 60 fps) in Basic settings, alongside MetalFX upscaling, HDR, and texture filtering (`2x–16x`).
- **NARUTO X BORUTO Ultimate Ninja STORM CONNECTIONS** (Switch EU 1.7.0, `01005A20190A6000`, experimental): **60 fps** (stage select stays at 30 fps), native **Render scale** (`0.8×` 720p / `1.0×` 1600×900 / `1.2×` 1080p), and button prompts for PlayStation, keyboard, and Switch. DualSense: the touchpad acts as Minus, with player lightbar colors. Testers wanted — not verified.
- **One-click save import** (`Saves ▸`): JKSV, Checkpoint, a Ryujinx save folder or a `.zip`, with an automatic backup of your current save.

**Testers wanted!** If you have an Apple Silicon Mac and your own dump, we want feedback on Mario + Rabbids, Red Dead Redemption, and Naruto. For Mario and RDR: the [Mario + Rabbids testers thread](https://www.reddit.com/r/macgaming/comments/1y90sky/looking_for_testers_mario_rabbids_kingdom_battle/), and the Red Dead Redemption posts on [r/macgaming](https://www.reddit.com/r/macgaming/comments/1ybk9py/) and [r/reddeadredemption](https://www.reddit.com/r/reddeadredemption/comments/1ybkjrv/). For Naruto (Switch EU 1.7.0), please post in [r/NativeTactics](https://www.reddit.com/r/NativeTactics) or open a [GitHub Issue](https://github.com/nativetactics/native-tactics/issues).

### Status & Feedback
- **Mario + Rabbids Kingdom Battle** profile & custom PC controls are **still under active testing** (especially rare screens, DLC edge cases, P2 DualSense).
- **Red Dead Redemption** (1.0.7) remains **experimental** — please report what works and what breaks.
- **NARUTO X BORUTO Ultimate Ninja STORM CONNECTIONS** (Switch EU 1.7.0) is **experimental and not verified** — testers wanted; please report what works and what breaks.
- Other title profiles in `Resources/engines/*.json` are marked `profile_available` only and are **not tested** here.
- LAN Remote Play is coming soon and not ready yet.
- **Community:** [r/NativeTactics](https://www.reddit.com/r/NativeTactics) — tester feedback and bug reports.
- Found a bug or have an idea/feature request? Please post in **[r/NativeTactics](https://www.reddit.com/r/NativeTactics)** or open an issue at **[GitHub Issues](https://github.com/nativetactics/native-tactics/issues)**! You can attach a scrubbed offline report from **Settings → General → Diagnostics → Collect Diagnostic Report…** (no personal paths or keys are included).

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
