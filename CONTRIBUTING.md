# Contributing to Native Tactics

Thank you for your interest in contributing to **Native Tactics**!

## Important Policy (BYO Dumps & Keys)

- **Never** commit or attach game dumps, ROMs, encryption keys (`prod.keys` / `title.keys`), firmware archives, personal save files, or tokens.
- Keep all code, docs, and screenshots free of copyrighted game artwork and personal paths.

## Building & Testing Locally

Requirements: **macOS 14+**, **Apple Silicon**, **Swift 5.9+**.

```sh
# 1. Sync & strictly validate localization catalog (EN/RU + custom languages)
python3 -B scripts/l10n.py sync
python3 -B scripts/l10n.py check --strict

# 2. Build, sign, and verify build receipt
bash scripts/package_app.sh

# 3. Run the full offline self-test suite (close any running games first)
"dist/Native Tactics.app/Contents/MacOS/NativeTactics" --cli --self-test

# 4. Verify signature & build receipt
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

## SwiftUI Guidelines

- Prefer `@Published` properties on `ObservableObject` models over view-local `@State` to keep compatibility across SwiftPM `--build-system native` and Xcode versions.
- Run filesystem, hashing, and Keychain operations off the main thread.
- Keep PRs focused and include self-test coverage in `Sources/NativeTactics/SelfTest.swift` for new logic.
