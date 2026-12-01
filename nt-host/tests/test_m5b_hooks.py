#!/usr/bin/env python3
"""M5b Slice 3: apply, patch_nso dry-run, capstone ABI for tick/UI/inverse/TACTICAM + PC key CUTS."""
from __future__ import annotations

import os
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
NT_HOST = HERE.parent
MIG = NT_HOST.parent
UPSTREAM = MIG / "upstream-nxnative"
DERIVED = MIG / "derived-nxnative"
APPLY = NT_HOST / "apply_nt_host.py"
NT_PROFILE = MIG / "nt-profile" / "010067300059A000"
MAIN_NSO = MIG / "work" / "extract" / "v589824" / "ExeFS" / "main"
BID = "3b39e0c06b8841f1baf0ea4d54286bfe"
PY = MIG / "venv" / "bin" / "python"
if not PY.is_file():
    PY = Path(sys.executable)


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

    print("== apply + upstream clean ==")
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
    ok((DERIVED / "dm/host/nt_mario_m5b.h").is_file(), "nt_mario_m5b.h installed")
    ok((DERIVED / "dm/host/nt_mario_tacticam.h").is_file(), "nt_mario_tacticam.h installed")
    front = (DERIVED / "dm/host/front_mac.m").read_text()
    ok("g_mario_mouse_accepted_btns" in front, "front_mac accepted mask")
    ok("nt_mario_mouse_on_down" in front, "front_mac down helper")
    ok("+e.scrollingDeltaY" in front or "scrollingDeltaY)" in front, "front_mac +scrollingDeltaY")
    ok("mouseExited:" in front and "nt_mario_mouse_reset_local" in front, "front_mac exit reset")
    ok("nt_mario_mouse_leave_bounds" in front, "front_mac leave_bounds on letterbox")
    hle = (DERIVED / "dm/host/hle_hid.c").read_text()
    ok("nt_mario_mouse_ctl_parse" in hle, "DM_CTL strict parse")
    ok("mouse rejected" in hle, "DM_CTL reject log")
    ok("dm_input_take_m5b_pad_event" in hle and "g_m5b_pad_latch" in hle, "independent m5b pad latch")
    ok("m5b_pad_note" in hle, "m5b_pad_note on setters")
    ok("*end != '\\0'" in hle, "mwheel requires end NUL")
    loader = (DERIVED / "dm/host/loader.c").read_text()
    ok("nt_mario_m5b_post_load" in loader and "NT_MARIO_M5B_OWNER" in loader, "loader m5b post_load")
    ok("nt_mario_tacticam_post_load" in loader and "NT_MARIO_TACTICAM_OWNER" in loader,
       "loader tacticam post_load")
    hdr = (DERIVED / "dm/host/nt_mario_m5b.h").read_text()
    ok("NT5BUITK" in hdr and "NT5BINVR" in hdr, "UI+inverse magics in header")
    ok("!m->patch_off" in hdr and "m->patch_off < 0" in hdr and "m->patch_len > before" in hdr,
       "patch window rejects zero offsets and bounds negative offsets by patch length")
    ok("vm_region_recurse_64" in hdr, "RW region check")
    ok("NT_MARIO_CHAN_SET_OFF" in hdr, "f797f8 setter")
    ok("mouse + 0xc), 12)" in hdr or "mouse + 0xc), 12" in hdr, "R55 RW 12 before f79594")
    mouse_h = (DERIVED / "dm/host/nt_mario_mouse.h").read_text()
    ok("nt_mouse_leave_bounds" in mouse_h, "leave_bounds helper")

    print("== patches.py STUB emitters ==")
    sys.path.insert(0, str(DERIVED / "dm/tools"))
    import nso_asm  # noqa: F401

    ns: dict = {}
    exec(compile((NT_PROFILE / "patches.py").read_text(encoding="utf-8"), "patches.py", "exec"), ns)
    ok(callable(ns["mouse_tick_stub"]) and callable(ns["mouse_pc_poll_stub"]), "tick+poll stubs")
    ok(callable(ns["mouse_ui_tick_stub"]) and callable(ns["mouse_widget_inverse_stub"]), "ui+inv stubs")
    ok(callable(ns["tacticam_action_stubs"]), "tacticam stubs")
    ok(ns["STUBS"][BID] is ns["mario_stubs"], "STUBS uses mario_stubs")
    cuts = ns["CUTS"][BID]
    ok(any(c[0] == 0xF7AEE8 for c in cuts), "PC key CUTS at f7aee8")
    key_cut = next(c for c in cuts if c[0] == 0xF7AEE8)
    ok(len(key_cut[1]) == 84 * 2 and len(key_cut[2]) == 84 * 2, "PC key CUTS 84 bytes")

    print("== patch_nso dry-run (1440p+PC key CUTS + STUBs + 2 OBS) ==")
    ok(MAIN_NSO.is_file(), "extract main present")
    with tempfile.TemporaryDirectory(prefix="m5b-s3-rewrite-", dir="/tmp") as td:
        td_path = Path(td)
        exefs = td_path / "ExeFS"
        exefs.mkdir()
        shutil.copy2(MAIN_NSO, exefs / "main")
        out = td_path / "out"
        out.mkdir()
        env = os.environ.copy()
        env.update(
            {
                "DM_GAME": "010067300059A000",
                "DM_GAMES_DIR": str(MIG / "nt-profile"),
                "DM_GAMES_FIRST": "1",
                "DM_MARIO_1440P": "1",
                "DM_PLATFORM": "mac",
            }
        )
        cmd = [
            str(PY),
            str(DERIVED / "dm/tools/patch_nso.py"),
            str(exefs / "main"),
            str(out),
            "main",
        ]
        r3 = subprocess.run(cmd, cwd=str(DERIVED / "dm/tools"), env=env, capture_output=True, text=True)
        if r3.returncode != 0:
            print(r3.stdout[-4000:])
            print(r3.stderr[-4000:])
        ok(r3.returncode == 0, "patch_nso dry-run exit 0")
        ct = (out / "main.cuts.tsv").read_text().lower()
        ot = (out / "main.obs.tsv").read_text().lower()
        for needle in ("10985a0", "10985ac", "abf26c", "abf274", "f7aee8"):
            ok(needle in ct, f"cuts contain {needle}")
        for stub in ("ea67c0", "fcda70", "f7a26c", "9f8d24", "c35358", "8a8468", "8a84ac"):
            ok(stub in ct, f"stub site {stub} in cuts.tsv")
        ok("11084d4" in ot and "110860c" in ot, "2 pacing OBS")
        # Verify 21-word PC key CUTS on rewritten image (decompressed via patch_nso).
        patched = out / "main.patched.bin"
        if patched.is_file():
            blob = patched.read_bytes()
            code = bytes.fromhex(key_cut[2])
            ok(blob[0xF7AEE8 : 0xF7AEE8 + 84] == code, "patched bin has 21-word PC key names")

    print("== capstone ABI: mouse tick + UI + inverse + PC poll + TACTICAM ==")
    from capstone import CS_ARCH_ARM64, CS_MODE_ARM, Cs

    class StubCtx:
        def __init__(self, base: int = 0x3D67000):
            self.base = base
            self.words: list[int] = []
            self.puts: list[tuple] = []
            self._sites: list[tuple] = []

        def here(self) -> int:
            return self.base + 4 * len(self.words)

        def emit(self, w: int) -> None:
            self.words.append(w & 0xFFFFFFFF)

        def site(self, off: int, orig: str) -> None:
            self._sites.append((off, orig))

        def put(self, off: int, words: list[int], why: str) -> None:
            self.puts.append((off, list(words), why))

    def disasm(words: list[int], base: int) -> list[str]:
        md = Cs(CS_ARCH_ARM64, CS_MODE_ARM)
        blob = b"".join(struct.pack("<I", w) for w in words)
        return [f"{i.mnemonic} {i.op_str}" for i in md.disasm(blob, base)]

    ctx_t = StubCtx(0x3D67000)
    ns["mouse_tick_stub"](ctx_t)
    lines = disasm(ctx_t.words, ctx_t.base)
    ok(any("sub sp, sp, #0x60" in m for m in lines), "tick: sub sp,#0x60")
    ok(any("stp x0, x1, [sp]" in m for m in lines), "tick: save x0,x1")
    ok(any("str x0, [sp, #0x50]" in m for m in lines), "tick: f7a1a0 result on stack")
    ok(not any("mov x17" in m for m in lines), "tick: no x17 result save")
    ok(any("ldr x0, [sp, #0x50]" in m for m in lines), "tick: restore result from stack")
    bls = [m for m in lines if m.startswith("bl ")]
    ok(len(bls) == 1 and "0xf7a1a0" in bls[0].replace(" ", ""), "tick: BL f7a1a0 exactly once")
    ok(any(m.startswith("cbz x16") for m in lines), "tick: cbz on tick_slot")
    ok(any(m.startswith("blr ") for m in lines), "tick: blr present")
    ok(ctx_t.puts and ctx_t.puts[0][0] == 0xFCDA70, "tick: put at fcda70")
    magic = 0x4E5435424D4F5553
    blob = b"".join(struct.pack("<I", w) for w in ctx_t.words)
    ok(struct.pack("<Q", magic) in blob, "NT5BMOUS magic in tick stub")

    ctx_ui = StubCtx(0x3D68000)
    ns["mouse_ui_tick_stub"](ctx_ui)
    ulines = disasm(ctx_ui.words, ctx_ui.base)
    ok(any(m.startswith("bl ") and "0x9f8d90" in m.replace(" ", "") for m in ulines), "ui: BL 9f8d90")
    ok(any(m.startswith("cbz x16") for m in ulines), "ui: cbz ui_slot")
    ok(ctx_ui.puts and ctx_ui.puts[0][0] == 0x9F8D24, "ui: put at 9f8d24")
    ok(struct.pack("<Q", 0x4E5435425549544B) in b"".join(struct.pack("<I", w) for w in ctx_ui.words),
       "NT5BUITK magic")
    # R54: blr x16 (host) must precede bl 0x9f8d90; x0..x7 restored before the original.
    blr_idxs = [i for i, m in enumerate(ulines) if m.startswith("blr ")]
    bl_idxs = [i for i, m in enumerate(ulines) if m.startswith("bl ") and "0x9f8d90" in m.replace(" ", "")]
    ok(len(blr_idxs) == 1 and len(bl_idxs) == 1 and blr_idxs[0] < bl_idxs[0],
       "ui: blr host BEFORE bl 9f8d90")
    # Between blr and bl: four ldp restoring x0..x7 from the frame.
    between = ulines[blr_idxs[0] + 1 : bl_idxs[0]]
    ok(sum(1 for m in between if m.startswith("ldp x") and "[sp" in m) >= 4,
       "ui: restore x0..x7 before bl 9f8d90")
    ok("dm_input_peek_raw" in hle, "hle_hid dm_input_peek_raw")
    ok("fabsf(lines) > 1000" in hle or "fabsf(lines) > 1000.f" in hle, "mwheel |lines|<=1000 gate")
    ok("Up inside picture" in front or "pending_down" in front or
       "keep pending_down" in front, "front_mac short-click Up comment")

    ctx_inv = StubCtx(0x3D69000)
    ns["mouse_widget_inverse_stub"](ctx_inv)
    ilines = disasm(ctx_inv.words, ctx_inv.base)
    ok(any(m.startswith("bl ") and "0xed1348" in m.replace(" ", "") for m in ilines), "inv: BL ed1348")
    ok(any(m.startswith("cbz x16") for m in ilines), "inv: cbz inv_slot")
    ok(ctx_inv.puts and ctx_inv.puts[0][0] == 0xC35358, "inv: put at c35358")
    ok((0xC35354, "e10314aa") in ctx_inv._sites, "inv: assert prev mov x1,x20")
    ok(struct.pack("<Q", 0x4E543542494E5652) in b"".join(struct.pack("<I", w) for w in ctx_inv.words),
       "NT5BINVR magic")

    ctx_p = StubCtx(0x3D6A000)
    ns["mouse_pc_poll_stub"](ctx_p)
    plines = disasm(ctx_p.words, ctx_p.base)
    ok(any(m.startswith("cbz x0") for m in plines), "poll: cbz x0")
    ok(any("ldr w8, [x24, #0xc]" in m for m in plines), "poll: displaced ldr")
    ok(any(m.startswith("b ") and "0xf7a270" in m.replace(" ", "") for m in plines), "poll: b f7a270")
    ok(any(m.startswith("b ") and "0xf7a2d0" in m.replace(" ", "") for m in plines), "poll: b f7a2d0")

    ctx_t1 = StubCtx(0x3D6B000)
    ns["tacticam_action_stubs"](ctx_t1)
    tlines = disasm(ctx_t1.words, ctx_t1.base)
    ok(any(m.startswith("bl ") and "0x1aa5b0" in m.replace(" ", "") for m in tlines),
       "tac: BL 1aa5b0 present")
    puts = {p[0] for p in ctx_t1.puts}
    ok(0x8A8468 in puts and 0x8A84AC in puts, "tac: put at 8a8468 and 8a84ac")
    blob_t = b"".join(struct.pack("<I", w) for w in ctx_t1.words)
    ok(struct.pack("<Q", 0x4E54354254414331) in blob_t, "NT5BTAC1 magic")
    ok(struct.pack("<Q", 0x4E54354254414332) in blob_t, "NT5BTAC2 magic")
    ok((0x8A8464, "e00313aa") in ctx_t1._sites and (0x8A8460, "e1230091") in ctx_t1._sites,
       "tac1: assert prev words")
    ok((0x8A84A8, "74861891") in ctx_t1._sites and (0x8A84A4, "e00313aa") in ctx_t1._sites,
       "tac2: assert prev words")
    # R57: both host (BLR) and orig (BL 1aa5b0) branches restore x0..x3 from [sp]/[sp,#0x10]
    # — never ldp x2, x1 (which clobbers x1=&ctx).
    def tac_branch_ldp_ok(lines: list[str], branch_tag: str) -> None:
        # Find restore pairs immediately before blr / bl 1aa5b0.
        for i, m in enumerate(lines):
            if branch_tag == "blr" and m.startswith("blr "):
                window = lines[max(0, i - 4) : i]
            elif branch_tag == "orig" and m.startswith("bl ") and "0x1aa5b0" in m.replace(" ", ""):
                window = lines[max(0, i - 4) : i]
            else:
                continue
            joined = " | ".join(window)
            ok("ldp x2, x1" not in joined and "ldp x3, x1" not in joined,
               f"tac {branch_tag}: no ldp that clobbers x1 ({joined})")
            ok(any("ldp x0, x1, [sp]" in w for w in window),
               f"tac {branch_tag}: ldp x0, x1, [sp]")
            ok(any("ldp x2, x3, [sp, #0x10]" in w for w in window),
               f"tac {branch_tag}: ldp x2, x3, [sp, #0x10]")
            return
        fail(f"tac: missing {branch_tag} branch for LDP check")

    tac_branch_ldp_ok(tlines, "blr")
    tac_branch_ldp_ok(tlines, "orig")
    # Word-level: both LDP(0,1,sp,0) and LDP(2,3,sp,0x10) appear; forbidden A94107E2 absent.
    ok(0xA94007E0 in ctx_t1.words, "tac: LDP x0,x1,[sp] word present")  # LDP(0,1,31,0)
    ok(0xA9410FE2 in ctx_t1.words, "tac: LDP x2,x3,[sp,#0x10] word present")
    ok(0xA94107E2 not in ctx_t1.words, "tac: forbidden LDP x2,x1,[sp,#0x10] absent")
    ok("g_m5b_stick_prev" in hle or "nt_m5b_stick_rising" in hle, "hle per-source stick prev")
    ok("_Atomic uint32_t g_m5b_stick_prev" in hle, "hle stick prev is atomic uint32")
    ok("atomic_exchange_explicit" in (NT_HOST / "include/nt_mario_m5b.h").read_text(),
       "stick rising uses atomic_exchange_explicit")
    ok("NT_M5B_STICK_SRC_" in hle, "hle stick source enums")
    mouse_h = (NT_HOST / "include/nt_mario_mouse.h").read_text()
    ok("park_after_take = 0" in mouse_h, "nt_mouse_set clears park_after_take on re-enter")
    tac_h = (NT_HOST / "include/nt_mario_tacticam.h").read_text()
    ok("nt_tt_prot_is_rw" in tac_h and "no mprotect" in tac_h, "HUD install RW-only no mprotect")
    ok("nt_tt_mouse_sample_changed" in tac_h and "nt_tt_cal_stable" in tac_h,
       "mouse_serial/tick split helpers")
    ok("nt_tt_window_scale" in tac_h and "NT_TT_APP_GOT" in tac_h, "guest window scale")
    # Cached early enabled gate before 0x1eca8
    cached = tac_h.split("nt_mario_hud_cached_exists")[1].split("nt_tt_die_mprotect")[0]
    ok("if (!g_nt_tt.enabled)" in cached and cached.find("if (!g_nt_tt.enabled)") < cached.find("0x1eca8"),
       "cached_exists checks enabled before guest parse")

    # Original 21 want words on real extract (via patch_nso decompress into /tmp).
    want = bytes.fromhex(key_cut[1])
    with tempfile.TemporaryDirectory(prefix="m5b-s3-want-", dir="/tmp") as td2:
        td2p = Path(td2)
        exefs2 = td2p / "ExeFS"
        exefs2.mkdir()
        shutil.copy2(MAIN_NSO, exefs2 / "main")
        # Read want from uncompressed image produced by a no-op path: use patched bin from dry-run above
        # or decode via nso loader. Prefer main.patched.bin sibling from earlier dry-run — re-run minimal.
        env = os.environ.copy()
        env.update(
            {
                "DM_GAME": "010067300059A000",
                "DM_GAMES_DIR": str(MIG / "nt-profile"),
                "DM_GAMES_FIRST": "1",
                "DM_MARIO_1440P": "0",  # skip 1440p; still apply PC key + stubs
                "DM_PLATFORM": "mac",
            }
        )
        out2 = td2p / "out"
        out2.mkdir()
        r4 = subprocess.run(
            [str(PY), str(DERIVED / "dm/tools/patch_nso.py"), str(exefs2 / "main"), str(out2), "main"],
            cwd=str(DERIVED / "dm/tools"),
            env=env,
            capture_output=True,
            text=True,
        )
        ok(r4.returncode == 0, "patch_nso (no 1440p) exit 0")
        # Confirm original matched: cuts.tsv lists f7aee8 with want hex
        ct2 = (out2 / "main.cuts.tsv").read_text()
        ok("f7aee8" in ct2.lower(), "f7aee8 in cuts without 1440p")
        ok(want.hex()[:16] in ct2.replace("\t", ""), "want prefix in cuts.tsv")

    print(f"test_m5b_hooks: {checks} checks PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
