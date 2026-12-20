# Native Tactics Host Adaptation Layer (`nt-host`)

Clean, standalone host patches, headers, and unit tests applied on top of an upstream `nxnative` checkout via `apply_nt_host.py`. Contains **only** open-source host adaptation code — no game binaries, no keys, and no game assets.

## Highlights

- **LEGO City Undercover (Europe 1.0.3)** runs at its original 30 fps. The matching build offers a PlayStation menu layout.
- **Audio and graphics** handle short audio buffers and temporary Metal objects during Vulkan memory mapping. The build checks for conflicting compute shader layouts.

- **Universal Mouse Look (`16_front_mac_mouse_look`):** Raw-delta mouse camera emulation (`DM_MOUSE_LOOK=1`) for 3D games on Apple Silicon Macs.
- **Red Dead Redemption Switch 1.0.7 (`17..21_rdr_*`):**
  - `DM_RDR_DIRECT_MOUSE=1` — direct camera & aim angular deltas (`Roam` / `Cover` / `Aim`).
  - `DM_RDR_UI_MOUSE=1` — SWF menu hover & left-click via native `ChangeState` (automatically yields to gamepads).
  - `DM_RDR_WHEEL_MAP_MOUSE=1` — weapon wheel cursor-angle sector selection, map drag pan, and scroll-wheel zoom.
  - `DM_RDR_PC_KEYS=1` — PC keyboard layout (`Enter`, `Esc`/`Backspace`, `Shift`, `Space`, `E`, `R`, `Q`, `Tab`, `M`, `Ctrl`, `C`/MMB, `H`) + MiniUI EULA scroll wheel & capture guard.
  - `DM_RDR_PROMPTS=auto|kbm|ps4|switch` — live 3-way button prompt switching between Keyboard+Mouse (with optional `romfs-overlay/fonts.rpf`), PlayStation (`× ○ □ △`), and Switch (`A B X Y`).
- **Mario + Rabbids Kingdom Battle & Sparks of Hope (`07..15_*`):** Viewport fit, mouse click-to-move / tactical camera, achievements bridge, remote co-op wire, and Russian launcher localization.
- **Quality of Life (`04..14_*`):** RomFS overlay support (`DM_ROMFS_OVERLAY`), DLC folder scanning, crash/problem report menu (`Cmd-Shift-R`), and Mac launcher localization.

## Usage

```bash
python3 nt-host/apply_nt_host.py --upstream /path/to/nxnative --derived /path/to/derived-nxnative
```

## Kingdom Battle mouse controls

On the supported 1.9 build, hold the right mouse button and drag horizontally to rotate. In the opening exploration area, vertical drag tilts the view up to 7° either side of the normal 27° angle. Cameras with several presets retain the native steps. Losing focus clears the gesture. Cutscenes and other camera types may restrict movement.

Mouse controls are opt-in. The following entries in the per-title `env.txt` select the mouse, exploration, combat and camera controls, then the tactical interface.

```text
DM_MARIO_MOUSE=1
DM_MARIO_M5C=1
DM_UI_NATIVE_REQUEST=1
```

On macOS this file lives in `~/Library/Application Support/nxnative/010067300059A000/`. Its settings affect every build with that title ID. Remove just those entries to restore your previous defaults. Leave other settings in place.

A full rebuild can preserve a recognized existing menu overlay when the build and game data match. If the launcher reports a mismatch, use a different app name and keep the original. The release includes no game files. A fresh build has the game's own menu assets.

## Graphics regression tests

The Vulkan test compares a loose directory with a synthetic packed image and counts bytes read for file signatures. The Metal test needs a Mac with a Metal device and generated host headers. It checks a single RGBA8 pool that ends at the last pixel, including a GPU write in the same submission. Both tests run without game files.

```bash
tree=/path/to/derived-nxnative
python3 -IB nt-host/tests/test_vk_probe.py "$tree"
python3 -IB nt-host/tests/test_pso_row_boundary.py "$tree"
python3 -IB nt-host/tests/test_supplemental_gl.py "$tree"
make -C "$tree/dm/host" GAME=0100B8E016F76000 host_headers
python3 -IB nt-host/tests/test_b2t_tail.py "$tree"
python3 -IB nt-host/tests/test_texture_retry.py "$tree" \
  --profile-header "$tree/dm/host/gen/0100B8E016F76000/game_profile.h" --stock
```

The PSO test reopens manifests after an interrupted write. The GL test builds synthetic
rows for registered stage lists and checks both the source hash and shader stage.
An NVN title with a separate GL interface needs its own capture list. A pipeline
manifest by itself cannot tell the packer which GL shaders a regional build uses.

The texture test injects two allocation failures into a temporary copy of the test
source. It checks recovery through the registered texture cache without a guest
write. With `--stock` it also runs the original partial upload cases. None of these
tests needs a game image or player data.

## Patch format

A file entry with `"create": true` creates an empty file when `replacements` is omitted. It fails if the destination already exists. The same rule applies to `additional_files`. For an existing file, supply a list of replacements. Each old string must occur exactly once.

Use `copy_into` for header copies owned by an individual patch. For example, `08_mario_m5a_obs.json` installs `nt_mario_m5a.h`.

Run `python3 -IB nt-host/tests/test_patch_application.py` from the repository root to test these rules without an engine checkout.

## Optional Metal library reuse on macOS

In the launcher, use **Reuse Metal shaders and pipelines across builds** beside the default work folder. The switch is off by default. It controls both stores for managed, full Mac builds. The storage report lists each store separately within the cache total. Disabling reuse stops sharing on future builds and leaves existing files on disk. A change to this setting can rebuild local pipeline archives once. An archive created without the full SDK identity and matching content receipt cannot be promoted into the shared store.

The settings below control each store independently for a single launcher process. An explicit `0` overrides the corresponding preference. Each build can fall back to ordinary compilation when the store is absent, unavailable or too large. A first build still needs the compiler. Changes to Xcode, the SDK, the target GPU or shader inputs can require new work.

Set `NATIVETACTICS_SHARED_SHADERS=1` for the launcher process to try sharing shader outputs between full builds of one title under the default work root. This experiment is off by default. It requires the managed nxnative engine, the bundled build command, and a filesystem supporting APFS clones. Custom paths, partial builds, and explicit DMSH cache settings keep their usual behavior.

Each build keeps its private database. Successful builds can publish a snapshot in `nxnative/shader-cas-v1/<TitleID>` under the work root. A reader verifies the content it reuses and checks compiler identity before accepting compiled Metal libraries. An interrupted reader can recover on its next run when the files still identify that work directory. Unknown files remain untouched.

The shared store normally keeps two generations per title. If a second generation would leave too little room for a reader, a successful build can replace that title's sole snapshot. Both the temporary copy and the final snapshot with its read reserve must fit. Other titles keep their snapshots. If space is still insufficient the build keeps its private cache and skips sharing.

The snapshot store has a shared logical budget of 16 GiB. Set `NATIVETACTICS_SHADER_CACHE_BYTES` to a positive decimal byte count up to 17179869184 to lower it. The store reserves 32 GiB of free space and may skip reuse under contention or when space runs low. Existing work directories and offline pipeline archives have separate storage.

On an APFS test volume with more than 32 GiB free, run `python3 -IB nt-host/tests/test_shader_snapshot.py --engine <derived-nxnative>` under Python 3.14. The test interrupts only its own synthetic reader process. It also checks the recovery path, a damaged snapshot and the disk limits.

## Bundled Metal pipelines

If the device archive lists a descriptor but cannot provide its pipeline, the host tries the matching entry in the app's indexed bundle once. It skips bundles marked incompatible and retains the direct path for valid device hits. The same fallback covers the first compatibility probe during warm-up.

Run \`python3 -IB nt-host/tests/test_pso_shadow.py <derived-nxnative>\` on a Mac with Metal tools. The test uses a temporary copy and three synthetic archive parts. It checks both render and compute descriptors without requiring a game.

## Optional offline pipeline reuse

Use **NATIVETACTICS_SHARED_PIPELINES=1** for the same managed, full Mac builds. This switch is separate from shader snapshots and is also off by default. The shared store is in the default work folder under **nxnative/pipeline-cache/nt-pso-v1**. The store uses a logical limit of 8 GiB. You can set **NATIVETACTICS_PSO_CACHE_BYTES** to a positive decimal byte count up to 17179869184. It leaves 32 GiB of free space. Existing build outputs and shader snapshots have separate budgets.

Only complete, successful groups may be restored. Each lookup uses the title, platform, SDK build, minimum OS, GPU target, compiler, configuration and library inputs. The host still regenerates the prewarm indices. Multiple groups still require the local merge. A missing, busy or damaged entry falls back to normal compilation. The cache is disposable. Stop your builds before cleaning it and preserve the original game data and work folders.
