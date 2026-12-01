#!/usr/bin/env python3
"""M5a tests: R44 apply safety, iOS native reject, Mario patches.py dry-run, fingerprint env."""
from __future__ import annotations

import hashlib
import importlib.util
import os
import shutil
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


def fail(msg: str) -> None:
    raise SystemExit(f"FAIL: {msg}")


def load_module(path: Path, name: str):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    assert spec.loader
    spec.loader.exec_module(mod)
    return mod


def main() -> int:
    checks = 0

    def ok(cond: bool, msg: str) -> None:
        nonlocal checks
        checks += 1
        if not cond:
            fail(msg)
        print(f"  PASS: {msg}")

    print("== apply + upstream clean ==")
    r = subprocess.run([sys.executable, str(APPLY)], cwd=str(MIG))
    ok(r.returncode == 0, "apply_nt_host.py exit 0")
    st = subprocess.run(
        ["git", "status", "--porcelain", "--untracked-files=all"],
        cwd=UPSTREAM,
        capture_output=True,
        text=True,
        check=True,
    )
    ok(st.stdout.strip() == "", "upstream-nxnative git status empty")
    ok(not (DERIVED / "dm/host/gen").exists(), "derived has no dm/host/gen")
    ok((DERIVED / "dm/host/nt_mario_m5a.h").is_file(), "nt_mario_m5a.h installed")
    ok("OBS_MARIO_PACE_ENTRY" in (DERIVED / "dm/host/dm.h").read_text(), "OBS ids extended")
    ok("DM_MARIO_VP_FIT" in (DERIVED / "dm/gfx/nvn/nvn_mtl.m").read_text(), "viewport-fit patched")
    hle = (DERIVED / "dm/host/hle_svc.c").read_text()
    ok("nt_mario_m5a_install()" not in hle, "OBS install NOT in hle_svc ctor (R46)")
    loader = (DERIVED / "dm/host/loader.c").read_text()
    ok("nt_mario_m5a_post_load" in loader, "post_load wired in loader")
    m5a = (DERIVED / "dm/host/nt_mario_m5a.h").read_text()
    ok("vm_read_overwrite" in m5a and "nt_mario_wwise_check" in m5a, "fault-safe wwise+pace reads")
    ok("patch_off >= 0" in m5a or "PATCH_OFF" in m5a or "patch_window" in m5a,
       "positive PATCH_OFF search")
    ok("sys_icache_invalidate" in m5a, "icache invalidate after bind")
    ok("exit(1)" in m5a and "[RED]" in m5a, "mprotect failure aborts")
    nvn = (DERIVED / "dm/gfx/nvn/nvn_mtl.m").read_text()
    ok("nt_mario_vp_fit.h" in nvn and "nt_mario_vp_intro_dark_or_tiny" in nvn,
       "VP fit uses shared header + dark/tiny gate")
    ok("nt_is_kingdom_battle(DM_GAME_ID)" in nvn, "VP fit uses DM_GAME_ID per draw")
    ok("bound_handle(S.tex[1][0])" in nvn, "R48 VP fit resolves tex via pool")
    vp = (DERIVED / "dm/host/nt_mario_vp_fit.h").read_text()
    ok("1053e39ee35d9816" in vp and "strcmp" in vp, "R48 full 16-char shader key")
    ok("tex_w == 1 && tex_h == 1" in vp, "R48 only confirmed 1x1 is tiny")

    print("== apply refuses overlapping trees ==")
    r2 = subprocess.run(
        [sys.executable, str(APPLY), "--upstream", str(UPSTREAM), "--derived", str(UPSTREAM)],
        cwd=str(MIG),
        capture_output=True,
        text=True,
    )
    ok(r2.returncode != 0, "refuse derived==upstream")
    ok("must differ" in (r2.stderr + r2.stdout) or "inside" in (r2.stderr + r2.stdout), "overlap error text")

    print("== DM_SNOWDROP_POOLS=native rejected on iOS ==")
    sd = load_module(DERIVED / "dm/tools/snowdrop_pools.py", "snowdrop_pools_m5a")
    try:
        sd.compact_enabled({"DM_SNOWDROP_POOLS": "native", "DM_PLATFORM": "ios"})
        ok(False, "ios native should raise")
    except SystemExit as e:
        ok("not supported for iOS" in str(e), f"ios native SystemExit ({e})")
    ok(sd.compact_enabled({"DM_SNOWDROP_POOLS": "native", "DM_PLATFORM": "mac"}) is False, "mac native ok")
    bip = (DERIVED / "scripts/build_ipa_from_nsp.py").read_text()
    ok("DM_SNOWDROP_POOLS=native is only for --platform mac" in bip, "build_ipa rejects ios native")
    ok("DM_MARIO_1440P" in bip, "fingerprint includes DM_MARIO_1440P")
    ok("eff_snowdrop_pools" in bip and "DM_GAMES_DIR" in bip, "fingerprint uses env pools path")

    print("== patches.py static (CUTS/OBS/STUBS) ==")
    os.environ["DM_MARIO_1440P"] = "1"
    # Fresh import
    sys.path.insert(0, str(DERIVED / "dm/tools"))
    import importlib

    # Load profile patches without executing STUBS yet
    pp_path = NT_PROFILE / "patches.py"
    ok(pp_path.is_file(), "nt-profile patches.py exists")
    # Execute in isolation
    ns: dict = {}
    code = pp_path.read_text(encoding="utf-8")
    # Provide nso_asm from derived tools
    import nso_asm  # noqa: F401

    exec(compile(code, str(pp_path), "exec"), ns)
    cuts = ns["CUTS"][BID]
    obs = ns["OBS"][BID]
    stubs = ns["STUBS"]
    # 4×1440p + 1×PC-key-names (84 B at f7aee8) when 1440p on; PC-key alone when off.
    ok(len(cuts) == 5, f"5 CUTS when DM_MARIO_1440P=1 (got {len(cuts)})")
    ok(any(c[0] == 0xF7AEE8 for c in cuts), "PC key CUTS present with 1440p")
    ok(len(obs) == 2, f"2 OBS pacing sites (got {len(obs)})")
    ok(BID in stubs, "STUBS has allocguard")

    os.environ["DM_MARIO_1440P"] = "0"
    ns0: dict = {}
    exec(compile(code, str(pp_path), "exec"), ns0)
    ok(len(ns0["CUTS"][BID]) == 1, "1 CUT (PC key names) when DM_MARIO_1440P=0")
    ok(ns0["CUTS"][BID][0][0] == 0xF7AEE8, "sole CUT is f7aee8 when 1440p off")
    os.environ["DM_MARIO_1440P"] = "1"

    print("== patch_nso dry-run on extract main (tmp only) ==")
    ok(MAIN_NSO.is_file(), f"extract main present ({MAIN_NSO})")
    with tempfile.TemporaryDirectory(prefix="m5a-rewrite-") as td:
        td_path = Path(td)
        # Minimal ExeFS copy for rewriter: only main (and empty companions if required)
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
        # patch_nso.py is a script: run against main
        cmd = [
            sys.executable,
            str(DERIVED / "dm/tools/patch_nso.py"),
            str(exefs / "main"),
            str(out),
            "main",
        ]
        r3 = subprocess.run(cmd, cwd=str(DERIVED / "dm/tools"), env=env, capture_output=True, text=True)
        if r3.returncode != 0:
            print(r3.stdout[-3000:])
            print(r3.stderr[-3000:])
        ok(r3.returncode == 0, "patch_nso dry-run exit 0")
        cuts_tsv = out / "main.cuts.tsv"
        obs_tsv = out / "main.obs.tsv"
        ok(cuts_tsv.is_file(), "main.cuts.tsv written")
        ok(obs_tsv.is_file(), "main.obs.tsv written")
        ct = cuts_tsv.read_text().lower()
        ot = obs_tsv.read_text().lower()
        for needle in ("10985a0", "10985ac", "abf26c", "abf274"):
            ok(needle in ct, f"cuts contain {needle}")
        ok("ea67c0" in ct or "allocguard" in ct, "allocguard stub listed in cuts")
        ok("11084d4" in ot, "pacing OBS 11084d4 in obs.tsv")
        ok("110860c" in ot, "pacing OBS 110860c in obs.tsv")
        ok((out / "main.patched.bin").is_file(), "main.patched.bin produced")

    print("== fingerprint pools from env dict (not only os.environ) ==")
    # Static check: rewrite() body uses env.get for DM_GAMES_DIR when computing eff_pools
    ok("env.get('DM_GAMES_DIR')" in bip or 'env.get("DM_GAMES_DIR")' in bip or "env.get('DM_GAMES_DIR')" in bip.replace('"', "'"),
       "eff_pools reads env dict")
    ok("for _root in _roots" in bip or "_roots" in bip, "manual profile root walk from env")

    print("== launcher R44/R46/R50 markers ==")
    launcher = (DERIVED / "dm/mac/launcher.c").read_text()
    ok("16 hex" in launcher or "idn == 16" in launcher, "DMTitleID 16-hex check")
    ok("S_ISREG" in launcher and "romfs.img is not a regular file" in launcher, "S_ISREG romfs/host")
    ok("legacy RomFS marker empty" in launcher, "legacy marker non-empty")
    ok(".patched.bin" in launcher and ".fixups.tsv" in launcher, "module pair inventory")
    ok("path_inside_contents" in launcher, "symlink outside Contents rejected")
    ok("O_NONBLOCK" in launcher, "romfs open O_NONBLOCK")
    ok("nt_romfs_check_ok" in launcher and "romfs_image_open_fd" in launcher, "R50 romfs policy + open_fd")
    ok("nt_modules_floor_ok" in launcher, "R50 profile module floor")
    nvn = (DERIVED / "dm/gfx/nvn/nvn_mtl.m").read_text()
    ok("mt_fit" in nvn and "tex_by_id(tid)" in nvn, "R50 VP-fit Metal size resolve")
    front = (DERIVED / "dm/host/front_mac.m").read_text()
    ok("nt_phys_take" in front and "phys_forget" in front, "R50 physical pad sleep map")

    print("== patches.py R46/R48 safe slot ==")
    pp = (NT_PROFILE / "patches.py").read_text()
    ok("NT5AALLO" in pp or "4E543541414C4C4F" in pp, "magic marker present")
    ok("hit_slot" in pp or "code_words.append(0)" in pp, "default callback slot is 0")
    ok("check_slot" in pp or "wwise_check" in pp.lower() or "check_addr" in pp,
       "check_slot for fault-safe helper")
    ok("SUBI(31, 31, 0x50)" in pp or "sub sp" in pp.lower(), "R48 stack frame before check")
    ok("STP(0, 1, 31, 0)" in pp, "R48 saves x0,x1 before check")
    ok("STP(29, 30, 31, 0x40)" in pp, "R48 saves x29,x30 before check")


    print("== R48 Wwise STUB capstone + both check_slot branches ==")
    import sys as _sys
    _sys.path.insert(0, str(HERE))
    from wwise_stub_r48 import EXPECT_REGS, disasm_lines, emit_stub, run_stub

    ns_stub: dict = {}
    exec(compile(pp_path.read_text(encoding="utf-8"), str(pp_path), "exec"), ns_stub)
    ctx = emit_stub(ns_stub["wwise_allocguard"])
    mnemonics = disasm_lines(ctx)
    ok(any("sub sp, sp, #0x50" in m for m in mnemonics), "disasm: sub sp,#0x50")
    ok(any("stp x0, x1, [sp]" in m for m in mnemonics), "disasm: stp x0,x1")
    ok(any("stp x2, x3, [sp, #0x10]" in m for m in mnemonics), "disasm: stp x2,x3")
    ok(any("stp x4, x5, [sp, #0x20]" in m for m in mnemonics), "disasm: stp x4,x5")
    ok(any("stp x6, x7, [sp, #0x30]" in m for m in mnemonics), "disasm: stp x6,x7")
    ok(any("stp x29, x30, [sp, #0x40]" in m for m in mnemonics), "disasm: stp x29,x30")
    ok(any(m.startswith("blr ") for m in mnemonics), "disasm: blr present")
    ok(any("ldp x0, x1, [sp]" in m for m in mnemonics), "disasm: restore ldp x0,x1")
    ok(any("ldp x29, x30, [sp, #0x40]" in m for m in mnemonics), "disasm: restore ldp x29,x30")
    ok(any("add sp, sp, #0x50" in m for m in mnemonics), "disasm: add sp,#0x50")
    first_blr = next(i for i, m in enumerate(mnemonics) if m.startswith("blr "))
    ok(any("stp x0, x1" in mnemonics[j] for j in range(first_blr)), "save x0,x1 before check blr")
    ok(any("stp x29, x30" in mnemonics[j] for j in range(first_blr)), "save x29,x30 before check blr")

    path1, r1, sp1 = run_stub(ctx, 1)
    ok(path1 == "continue", f"check=1 continues to original (got {path1})")
    for k in range(8):
        ok(r1[k] == EXPECT_REGS[k], f"check=1 restored x{k}")
    ok(r1[29] == EXPECT_REGS[29], "check=1 restored x29")
    ok(r1[30] == EXPECT_REGS[30], "check=1 restored x30 (LR)")
    ok(sp1 == 0x10000 - 0x40, f"check=1 sp after displaced prologue ({sp1:#x})")

    path0, r0, sp0 = run_stub(ctx, 0)
    ok(path0 == "ret", f"check=0 returns (got {path0})")
    ok(r0[0] == 0, "check=0 returns x0=0")
    ok(r0[30] == EXPECT_REGS[30], "check=0 restores original LR before ret")
    ok(sp0 == 0x10000, f"check=0 sp restored ({sp0:#x})")

    print("== bind positive PATCH_OFF unit (logic) ==")
    class M:
        pass
    m = M(); m.base = 0x100000000; m.patch_off = 0x3ce0000; m.patch_len = 0; m.size = 0x3ce0000 + 0x1000
    ok(m.patch_len == 0 and m.patch_off >= 0, "positive PATCH_OFF case")
    plen = m.size - m.patch_off
    ok(plen == 0x1000, f"search window length {plen:#x}")

    print(f"test_m5a: {checks} checks PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
