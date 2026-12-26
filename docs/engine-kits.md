# Versioned nxnative engine kits

An engine release pairs one nxnative revision with the Native Tactics patch layer and the shader translator built for it. Changing the engine affects future builds. Installed games keep their own runtime until the owner updates them in the library.

## On a Mac

1. Open Settings → Engines and check for an engine update. The launcher checks the signature, release number and minimum launcher version before showing an offer.
2. Review the revision, patch count, shader chain and download size. Click Install Kit to stage the files. A build in progress prevents switching.
3. Review the library after installation. The existing game updater checks each build. A change to the shader chain or patch recipe requires a full rebuild. An in-place host update is offered only for compatible changes.
4. The launcher checks the selected engine’s Python environment. If any build modules are missing, use **Install build modules** in Settings → Engines before building a game.
5. When a previous verified engine is available, use Roll Back to switch to it offline. On a clean Mac, the first kit has no previous engine to restore. Switching leaves installed games as they are and preserves the highest accepted release number.

The channel is opt-in. A custom engine path remains under its owner's control. Changing libraries or choosing a custom engine while an update is being prepared cancels activation. The original managed installation remains available when its revision, translator and patches match the bundled layer.

Under the selected data root, `Engine/engine-selection.json` holds the active and previous selection. Each managed version lives in `Engine/Kits/<payload SHA-256>/`. The two checkouts, local patches and signed release stay together. The Python environment under `Engine/venv` remains shared. On the next successful update the launcher can remove an obsolete snapshot it created only if all its files still match its installation record. Local edits and extra files keep that snapshot on disk.

## Maintainer workflow

For a temporary checkout in builds from this source, pass `--engine-path DIR --no-save-engine-path` to the CLI.
The option applies to both inspection and building. It keeps the selected engine unchanged on success.
This option is available in 0.4.35 and later. For 0.4.34, use a separate test settings domain.

An upstream commit is a candidate. The local monitor checks the Git history, ordered patch replay and the upstream versions of files overwritten by the patch layer. A changed target of `copy_into` needs a human comparison even when all string replacements succeed. For example, an upstream translator change requires rebuilding and checking the translator with the local source changes included.

1. Review the exact Git revision. Update `nt-host/UPSTREAM_PIN` and the affected patches in an isolated review. Recheck tool fingerprints and the chain header. Run the affected engine tests and the game-specific checks before promotion.
2. Review the inputs recorded in [the kit lock](../scripts/engine_kit_lock.json). The lock records the full upstream commit, both translator hashes, patch recipe and shader chain. For a new bundled layer, update `bundledSequence`, `bundledLockSHA256` (SHA-256 of the exact lock file) and the sequence assertion in EngineKitTests together. Run `python3 -IB scripts/engine_kit.py check-bundled`. Packaging checks both the source and the staged copy. A local monitor draft by itself cannot authorize a kit.
3. Choose a strictly increasing sequence at least as high as the bundled sequence and the first released launcher that supports the kit. Use a fresh output directory outside the repository. For example, with `UPSTREAM`, `SEQ`, `MINIMUM` and `OUTPUT` set in the release shell, run

```sh
/usr/bin/python3 -IB scripts/engine_kit.py build \
  --upstream "$UPSTREAM" --sequence "$SEQ" --minimum "$MINIMUM" \
  --notes "Describe the user-visible changes and rebuild requirements here." --out "$OUTPUT"
```

The optional pair `--draft PATH --draft-sha256 HASH` reuses only the Git pack and history boundary from a locally prepared candidate. The authoring tool reads the reviewed layer again from the project. It restores the repository offline, checks connectivity, applies every manifest, checks the tool lock and hashes the resulting files. The ZIP contains a bounded Git history, the layer, its licence and the inventory. No game files or user's Git settings are collected.

4. Exercise two real kits on a test Mac before signing. The tests generate temporary signatures and use isolated folders. Set `KIT_TEST` to an earlier build output and `KIT_NEXT` to the newer one. These should be successive revisions with different shader chains for the full integration exercise.

```sh
/usr/bin/python3 -IB scripts/test_engine_kit.py
KIT_LAUNCHER_VERSION="$(plutil -extract CFBundleShortVersionString raw '/Applications/Native Tactics.app/Contents/Info.plist')" \
  KIT_TEST="$PREVIOUS_OUTPUT" KIT_NEXT="$OUTPUT" swift test --filter EngineKitTests
python3 scripts/l10n.py check --strict
```

For an upstream update that retains the shader chain and the exact local translator, add `KIT_SAME_CHAIN=1` to the Swift command. This tests the new kit with the previous kit's minimum sequence. Use `KIT_PATCH_ONLY=1` for a patch recipe change at the same upstream revision. The two options are mutually exclusive. Both exercise installation, rollback, and selection of the active checkout. These checks do not replace testing the affected games.

5. On the authorized release Mac, use the [verified Sparkle distribution](sparkle-updates.md) and its existing signing identity. The [signing tool](https://github.com/sparkle-project/Sparkle/blob/2.10.1/sign_update/main.swift) signs the exact bytes of `payload.json`, including its final newline. The envelope command checks the ZIP and validates the signature against the public key in `scripts/sparkle-release.env`. Keep the signing identity on the release Mac.

```sh
"$NT_SPARKLE_DIST/bin/sign_update" --account native-tactics-production -p \
  "$OUTPUT/payload.json" > "$OUTPUT/payload.sig"
/usr/bin/python3 -IB scripts/engine_kit.py envelope \
  --payload "$OUTPUT/payload.json" --signature "$OUTPUT/payload.sig" \
  --out "$OUTPUT/stable.json"
```

6. After approval, publish `engine-<sequence>.zip` under the matching `engine-<sequence>` GitHub release. Keep it separate from the latest launcher release, for example as a prerelease. Verify the public asset's size and SHA-256 before deploying the exact signed envelope to `docs/engine/stable.json` on Pages. Preserve assets referenced by the engine channel when retiring an old launcher. Test the public feed, install and rollback before announcing it.

The launcher's Sparkle appcast and Homebrew version are independent of this feed. A launcher released before the kit feature needs a one-time application update. An absent feed returns “No separate engine release has been published yet.”
