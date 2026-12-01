# Native Tactics Host Adaptation Layer (`nt-host`)

Clean, standalone host patches, headers, and unit tests applied on top of an upstream `nxnative` checkout via `apply_nt_host.py`. Contains **only** open-source host adaptation code — no game binaries, no keys, and no game assets.

## Highlights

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
