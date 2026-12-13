#!/usr/bin/env python3
"""M5c: apply, stamp, 8 vtable slots vs main.patched.bin and 6 against R43, upstream clean."""
from __future__ import annotations

import hashlib
import os
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
NT_HOST = HERE.parent
MIG = NT_HOST.parent
UPSTREAM = MIG / "upstream-nxnative"
DERIVED = MIG / "derived-nxnative"
APPLY = NT_HOST / "apply_nt_host.py"
R43 = Path(os.environ.get("NT_R43_SPEC", MIG / "R43_M5_MARIO_HOOKS_SPEC.md"))
MAIN_PATCHED = MIG / "work" / "patched_v589824" / "main.patched.bin"
PY = MIG / "venv" / "bin" / "python"
if not PY.is_file():
    PY = Path(sys.executable)

# slot_rva → original_rva (R43 §slots main + M5c)
SLOTS = {
    0x2E69700: 0x4A7A4C,  # Exploration
    0x2E69570: 0x4A34F0,  # Combat
    0x2E560A8: 0x39C350,  # Aim
    0x2ED9ED8: 0x75C7FC,  # Camera Free
    0x2EDA030: 0x75DDF4,  # Camera Step
    0x2EB4348: 0x75C7FC,  # Camera Limited
}
FIT_SLOTS = {0x2EB45B0: 0x67A22C, 0x2EB46C0: 0x48BAF8}


def fail(msg: str) -> None:
    raise SystemExit(f"FAIL: {msg}")


def main() -> int:
    checks = 0

    def ok(cond: bool, msg: str) -> None:
        nonlocal checks
        checks += 1
        if not cond:
            fail(msg)
        print(f"  PASS: {msg}")

    print("== apply + upstream clean + stamp ==")
    r = subprocess.run([str(PY), str(APPLY)], cwd=str(MIG))
    ok(r.returncode == 0, "apply_nt_host.py exit 0")
    st = subprocess.run(
        ["git", "status", "--porcelain", "--untracked-files=all"],
        cwd=UPSTREAM,
        capture_output=True,
        text=True,
        check=True,
    )
    ok(st.stdout.strip() == "", "upstream-nxnative git status empty")
    stamp = (DERIVED / ".nt-host-stamp").read_text()
    ok("layer=nt-host-m5c" in stamp or "layer=nt-host-m6b" in stamp,
       "stamp layer nt-host-m5c or nt-host-m6b")
    ok((DERIVED / "dm/host/nt_mario_m5c.h").is_file(), "nt_mario_m5c.h installed")
    loader = (DERIVED / "dm/host/loader.c").read_text()
    ok("nt_mario_m5c_post_load" in loader and "NT_MARIO_M5C_OWNER" in loader, "loader m5c post_load")
    ok("11_loader_m5c_post.json" in stamp or "11_loader_m5c_post" in stamp.replace(" ", ""),
       "stamp lists 11_loader_m5c_post")
    # stamp format: "patch 11_loader_m5c_post.json sha256=..."
    ok(any("11_loader_m5c_post.json" in line for line in stamp.splitlines()),
       "patch 11_loader_m5c_post.json in stamp")
    hle = (DERIVED / "dm/host/hle_hid.c").read_text()
    ok("dm_pad_players_mask" in hle, "hle_hid dm_pad_players_mask")
    ok("dm_pad_p2_reported" in hle, "hle_hid dm_pad_p2_reported")
    ok("nt_mario_m5c_p2_blocks_p1" in hle, "hle_hid P2 gate on dm_input_set")
    ok("nt_mario_m5c_gate_tick" in hle and "hold_kbd" in hle, "hle_hid fill() gate + hold_kbd")
    ok("nt_mario_m5c_p2_release_seq" in hle and "s_hid_seen_release_seq" in hle,
       "hle_hid fill() drains on p2_release_seq")
    ok("static uint64_t hold" not in hle, "no static hold in dm_input_set")
    ok("g_front_players" in hle and "dm_pad_p2_reported" in hle, "physical P2 via g_front_players")
    ok("reported(1)" not in hle.split("dm_pad_p2_reported")[1].split("void dm_pad_players")[0],
       "dm_pad_p2_reported does not call reported(1)")
    ok("NT_M5C_HOLD_STICK" in hle and "m5c_stick_held" in hle, "stick hold in fill/dm_input_set")
    ok("gate BEFORE Joy-Con" in hle or "BEFORE Joy-Con branch" in hle, "gate before Joy-Con")
    hdr = (NT_HOST / "include/nt_mario_m5c.h").read_text()
    ok("mach_vm_region" in hdr and "no mprotect" in hdr, "RW-only install, no mprotect")
    ok("hold_kbd" in hdr and "hold_mouse" in hdr and "hold_pad1" in hdr, "separate hold masks")
    ok("42be18" in hdr and "nt_m5c_viewport_screen" in hdr, "raycast + viewport")
    ok("capture_epoch" in hdr, "capture_epoch in camera session")
    ok("NT_M5C_RAYCAST_PARAMS" in hdr and "0x70" in hdr, "raycast params 0x70")
    ok("nav_cancel_epoch" in hdr and "nt_m5c_nav_request_cancel" in hdr, "nav_cancel_epoch")
    ok("nt_m5c_capture_epoch_monotonic" in hdr, "monotonic capture_epoch")
    ok("raw_mouse_buttons" in hdr, "raw_mouse_buttons for hold")
    ok("nt_m5c_rtti_is_entity" in hdr and "N4Game5Actor6EntityE" in hdr, "Entity RTTI check")
    ok("nt_m5c_owner_vt_ok" in hdr and "nt_m5c_confirm_owners_live" in hdr, "vt + Confirm live")
    ok("nt_m5c_mouse_sample_stale" in hdr, "stale sample.epoch helper")
    ok("nt_mario_m5c_note_mouse_raw" in hdr, "note_mouse_raw for hold")
    ok("nt_m5c_filtered_mouse_buttons" in hdr, "filtered mouse for TACTICAM/M5c")
    ok("filter only in fill()" in hle or "Store raw" in hle or "store raw keyboard" in hle.lower(),
       "dm_input_set stores raw; filter in fill")
    ok("Drain Joy-Con latch" in hle or "do NOT merge hold_kbd" in hle, "Joy-Con hold_pad1 separate")
    ok("DM_MARIO_EXPLORE" in hdr and "DM_MARIO_COMBAT" in hdr and "DM_MARIO_CAMERA" in hdr
       and "DM_MARIO_P2_GATE" in hdr and "DM_MARIO_M5C" in hdr, "all opt-in flags")
    ok("NT_M5C_MAIN_TEXT_RX" in hdr and "0x1b60000" in hdr, "RX text bound 0x1b60000")
    ok("nt_m5c_ptr_in_main_rx" in hdr and "nt_m5c_slot_readable_ok" in hdr, "RX + readable helpers")
    ok("nt_m5c_page_readable" in hdr or "nt_m5c_vt_slot9_readable" in hdr, "mach_vm READ for vt[9]")
    ok("combat_gen" in hdr and "pending_gen" in hdr, "Combat gen for Confirm")
    ok("NT_M5C_GPM_GOT" in hdr and "0x3178620" in hdr, "GPM GOT 0x3178620")
    ok("NT_M5C_COMBAT_VT" in hdr and "0x2e69548" in hdr, "Combat VT 0x2e69548")
    ok("NT_M5C_GPM_VT" in hdr and "0x2e4c288" in hdr, "GPM VT 0x2e4c288")
    ok("nt_m5c_live_gpm" in hdr and "nt_m5c_gpm_session_ok" in hdr, "GPM session helpers")
    ok("nt_m5c_combat_mode_alive" in hdr and "nt_m5c_aim_confirm_ready" in hdr,
       "Combat VT alive + Aim Confirm gate")
    ok("emitted_cell" in hdr, "emitted_cell from combat_update")
    ok("nt_m5c_live_combat_mode" not in hdr,
       "no live_combat_mode (GOT is GPM not Combat)")
    ok("nt_mario_m5c_p2_release_seq" in hdr and "g_nt_m5c_p2_release_seq" in hdr,
       "atomic p2_release_seq")
    ok("nt_mario_m5c_publish_mouse" in hdr, "publish_mouse with sample.epoch")
    ok("nt_m5c_hid_should_drain_p1_latch" in hdr, "P2→P1 latch drain helper")
    ok("zero sticks ONLY when HOLD_STICK" in hle, "JoyDual zeros sticks only on HOLD_STICK")
    ok("g_joy_latch[0][0]" in hle and "s_hid_seen_release_seq" in hle, "P2→P1 drains g_joy_latch")
    m5b = (NT_HOST / "include/nt_mario_m5b.h").read_text()
    ok("nt_mario_m5c_p2_blocks_p1" in m5b, "m5b parks mouse on P2 gate")
    ok("raw_buttons" in m5b and "ch[1]" in m5b and "ch[2]" in m5b, "m5b raw + ch[1]/ch[2]")
    ok("filtered_buttons" in m5b and "note_mouse_raw" in m5b, "m5b publishes filtered")
    ok("nt_mario_m5c_publish_mouse" in m5b and "sample.epoch" in m5b,
       "m5b publish_mouse with sample.epoch")
    ok("nt_mario_tacticam_note_mouse_epoch" in m5b, "m5b feeds TACTICAM with sample.epoch")
    tt = (NT_HOST / "include/nt_mario_tacticam.h").read_text()
    ok("nt_mario_tacticam_set_capture_epoch" in tt and "note_mouse_epoch" in tt,
       "TACTICAM capture_epoch park")
    ok("nt_mario_m5c_p2_blocks_p1" in tt,
       "tacticam rejects P1 on P2 turn")

    print("== 8 slots in the guest and 6 in R43 ==")
    ok(MAIN_PATCHED.is_file(), "main.patched.bin present")
    blob = MAIN_PATCHED.read_bytes()
    import struct

    for slot, orig in {**SLOTS, **FIT_SLOTS}.items():
        raw = struct.unpack_from("<Q", blob, slot)[0]
        ok(raw == orig, f"slot {slot:#x} addend == {orig:#x} (got {raw:#x})")
        ok(f"{slot:x}" in hdr.lower() or f"0x{slot:x}" in hdr.lower() or
           f"{slot:#x}" in hdr.lower() or str(slot) in hdr,
           f"header mentions slot {slot:#x}")
        # Header uses hex constants like 0x2e69700ull
        ok(re.search(rf"0x{slot:x}ull", hdr, re.I) is not None,
           f"header constant 0x{slot:x}ull")

    ok(R43.is_file(), "R43 spec present")
    r43 = R43.read_text()
    for slot, orig in SLOTS.items():
        # R43 table uses compact hex without 0x, e.g. 2e69700=...
        ok(f"{slot:x}" in r43.lower(), f"R43 mentions slot {slot:x}")
        ok(f"{orig:x}" in r43.lower(), f"R43 mentions orig {orig:x}")

    # A* / nav constants from R43 M5c
    for needle in ("13d3b70", "13d4484", "13d86d4", "13d9ae8", "5cc0e8", "0x260", "0x17c0", "0xf0"):
        ok(needle.lower() in hdr.lower() or needle in hdr, f"header has {needle}")

    print("== apply_nt_host.py integrity ==")
    apply_txt = APPLY.read_text()
    ok("nt-host-m5c" in apply_txt or "nt-host-m6b" in apply_txt,
       "STAMP_LAYER nt-host-m5c or nt-host-m6b")
    ok("nt_mario_m5c.h" in apply_txt, "apply copies nt_mario_m5c.h")

    digest = hashlib.sha256(hdr.encode()).hexdigest()
    print(f"  nt_mario_m5c.h sha256={digest}")
    print(f"test_m5c_hooks: {checks} checks PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
