# Contributing to Native Tactics

Thank you for your interest in contributing to **Native Tactics**!

## Important Policy (BYO Dumps, Keys & Licensing)

- **Never** commit or attach game dumps, ROMs, encryption keys (`prod.keys` / `title.keys`), firmware archives, personal save files, or tokens.
- Keep all code, docs, tests, and screenshots free of copyrighted game artwork, branding, and personal local paths (`/Users/...`).
- **License compatibility (MIT):** Native Tactics is licensed under the [MIT License](LICENSE). Contributions must be your own original work or come from MIT-compatible sources. Do **not** copy source code, shaders, 3D models, or media from copyleft repositories (GPL / AGPL) or repositories without an open-source license — behavioral/UX inspiration implemented cleanly from scratch is welcome.
- **Large changes:** Before starting a major feature or architectural refactor, open an [Issue](https://github.com/nativetactics/native-tactics/issues) first to align on scope and macOS-native design.

## Building & Testing Locally

Requirements: **macOS 14+**, **Apple Silicon**, **Swift 5.9+**, **Xcode** (for `swift test` / XCTest).

```sh
# 1. Sync & strictly validate the localization catalog (EN/RU + custom languages)
python3 -B scripts/l10n.py sync
python3 -B scripts/l10n.py check --strict

# 2. Verify bundled engine metadata & patches
python3 -IB scripts/engine_kit.py check-bundled

# 3. Run unit tests (EngineKitTests)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --disable-sandbox

# 4. Build, sign, and verify payload & build receipt
bash scripts/package_app.sh

# 5. Run the full offline CLI self-test suite (close any running games first)
"dist/Native Tactics.app/Contents/MacOS/NativeTactics" --cli --self-test

# 6. Verify signature & build receipt
codesign --verify --deep --strict "dist/Native Tactics.app"
python3 -B scripts/build_receipt.py verify "dist/Native Tactics.app" --strict
```

For a Sparkle build, set `NT_SPARKLE_DIST` to the same distribution when checking workspace inputs. Use `--skip-inputs` to check a distributed bundle's executable and receipt-listed outputs without the original workspace. Rebuild bundles with a version 1 receipt to get a verifiable executable digest.

## Adding a Translation

Native Tactics uses an Apple String Catalog (`Resources/Localizable.xcstrings`) with live language switching:

```sh
python3 -B scripts/l10n.py export <lang_code> translations.json
# Translate values in translations.json, then:
python3 -B scripts/l10n.py import <lang_code> translations.json
python3 -B scripts/l10n.py check --strict
```

## Engineering & SwiftUI Guidelines

- Prefer `@Published` properties on `ObservableObject` models over view-local `@State` to keep compatibility across SwiftPM `--build-system native` and Xcode versions.
- Run filesystem, hashing, image decoding, and Keychain operations off the main thread.
- Keep user-facing settings sandbox-friendly via `Prefs.d` so offline `--self-test` and `--snapshots` runs stay isolated.
- Respect macOS **Reduce Motion**, Light/Dark appearance, keyboard + gamepad navigation, and long localized strings.
- Keep PRs focused and include automated coverage in `Tests/EngineKitTests/` and/or `Sources/NativeTactics/SelfTest.swift` for new logic.

## Security Issues

If you discover a security or privacy issue (such as credential/key handling, update signature verification, or save/path traversal), please do not post sensitive details publicly — open a private security advisory on GitHub or contact the maintainers directly.
