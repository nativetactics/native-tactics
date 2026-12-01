#!/usr/bin/env python3
"""M4 build-logic tests: apply_nt_host, upstream clean, snowdrop native vs profile, fingerprint inputs."""
from __future__ import annotations

import hashlib
import importlib.util
import os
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

    print("== apply_nt_host ==")
    r = subprocess.run([sys.executable, str(APPLY)], cwd=str(MIG))
    ok(r.returncode == 0, "apply_nt_host.py exit 0")
    ok((DERIVED / ".nt-host-stamp").is_file(), "derived stamp written")
    ok((DERIVED / "dm/host/nt_qol.h").is_file(), "nt_qol.h installed in derived")
    ok((DERIVED / "dm/host/nt_home_sm.h").is_file(), "nt_home_sm.h installed in derived")

    print("== upstream clean ==")
    st = subprocess.run(
        ["git", "status", "--porcelain"],
        cwd=UPSTREAM,
        capture_output=True,
        text=True,
        check=True,
    )
    ok(st.stdout.strip() == "", "upstream-nxnative git status empty")

    print("== DM_SNOWDROP_POOLS native vs profile ==")
    sd = load_module(DERIVED / "dm/tools/snowdrop_pools.py", "snowdrop_pools_nt")
    # game.find_dir reads os.environ (DM_GAMES_DIR / DM_GAMES_FIRST), same as the rewriter process.
    os.environ["DM_GAME"] = "010067300059A000"
    os.environ["DM_GAMES_DIR"] = str(MIG / "nt-profile")
    os.environ["DM_GAMES_FIRST"] = "1"
    os.environ.pop("DM_SNOWDROP_POOLS", None)
    sizes, where = sd.profile_sizes(os.environ)
    ok(sizes == (2048, 512, 1408), f"profile sizes from nt-profile ({sizes})")
    ok("profile" in where, f"profile source marked ({where})")

    os.environ["DM_SNOWDROP_POOLS"] = "native"
    sizes_n, where_n = sd.profile_sizes(os.environ)
    ok(sizes_n is None, "native mode returns None sizes (skip compact cut)")
    ok("native" in where_n.lower(), f"native reason logged ({where_n})")
    ok(not sd.compact_enabled(os.environ), "compact_enabled False for native")
    os.environ.pop("DM_SNOWDROP_POOLS", None)
    ok(sd.compact_enabled(os.environ), "compact_enabled True for profile default")

    print("== native rejected on iOS (R44) ==")
    try:
        sd.compact_enabled({"DM_SNOWDROP_POOLS": "native", "DM_PLATFORM": "ios"})
        ok(False, "ios+native must raise")
    except SystemExit as e:
        ok("iOS" in str(e), f"ios native rejected ({e})")

    print("== fingerprint key changes with external game.tsv ==")
    bip = (DERIVED / "scripts/build_ipa_from_nsp.py").read_text(encoding="utf-8")
    ok("eff_snowdrop_pools" in bip, "build_ipa_from_nsp fingerprints eff_snowdrop_pools")
    ok("DM_SNOWDROP_POOLS" in bip, "fingerprint includes DM_SNOWDROP_POOLS env")
    ok("game.py" in bip.split("eff_snowdrop_pools")[0][-500:] or "dm/games/game.py" in bip, "fingerprint includes game.py")

    # Effective pools resolution mirrors game.py find_dir
    sys.path.insert(0, str(DERIVED / "dm/games"))
    import game

    d1 = game.find_dir("010067300059A000")
    pools1 = " ".join(game.Game(d1).words("snowdrop_pools", ""))
    ok(pools1 == "2048 512 1408", f"resolved pools {pools1}")

    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)
        # Minimal external profile with different snowdrop_pools
        ext = td_path / "010067300059A000"
        ext.mkdir()
        src_tsv = (NT_PROFILE / "game.tsv").read_text(encoding="utf-8")
        alt = src_tsv.replace("2048\t512\t1408", "2048\t512\t1024")
        if alt == src_tsv:
            fail("could not rewrite snowdrop_pools in temp profile")
        (ext / "game.tsv").write_text(alt, encoding="utf-8")
        os.environ["DM_GAMES_DIR"] = str(td_path)
        os.environ["DM_GAMES_FIRST"] = "1"
        # Re-import find with new env (game.search_dirs reads environ each call)
        d2 = game.find_dir("010067300059A000")
        pools2 = " ".join(game.Game(d2).words("snowdrop_pools", ""))
        ok(pools2 == "2048 512 1024", f"external TSV changes pools to {pools2}")
        ok(pools1 != pools2, "fingerprint input eff_snowdrop_pools would change")

        # Hash of the two fingerprints' pool component differs
        h1 = hashlib.sha256(repr({"eff_snowdrop_pools": pools1}).encode()).hexdigest()
        h2 = hashlib.sha256(repr({"eff_snowdrop_pools": pools2}).encode()).hexdigest()
        ok(h1 != h2, "pool fingerprint component differs after external TSV edit")

    print("== patched markers ==")
    launcher = (DERIVED / "dm/mac/launcher.c").read_text(encoding="utf-8")
    ok("--check" in launcher and "check_only" in launcher, "launcher.c has early --check")
    ok("No save/log dirs" in launcher or "posix_spawn" in launcher, "check path documented")
    ok("MacOS component" in launcher and "Contents component" in launcher, "R46 Contents/MacOS name check")
    ok("path_inside_contents" in launcher, "R46 realpath containment")
    ok("main.fixups.tsv" in launcher and "O_NONBLOCK" in launcher, "R46 per-module pairs + O_NONBLOCK")
    ok("nt_modules_floor_ok" in launcher and "nt_romfs_check_ok" in launcher,
       "R50 profile-shaped module floor + romfs policy helpers")
    ok("romfs_image_open_fd" in launcher, "R50 single-FD romfs open")
    ok("romfs.img outside Contents" in launcher, "R48/R50 rejects external romfs.img symlink")
    ok((DERIVED / "dm/host/nt_launcher_check.h").is_file(), "nt_launcher_check.h installed")
    romfs_h = (DERIVED / "dm/host/romfs_image.h").read_text(encoding="utf-8")
    ok("romfs_image_open_fd" in romfs_h and "O_NONBLOCK" in romfs_h and "S_ISREG" in romfs_h,
       "romfs_image_open_fd + O_NONBLOCK+S_ISREG")
    hid = (DERIVED / "dm/host/hle_hid.c").read_text(encoding="utf-8")
    ok("nt_clamp_stick_circle" in hid, "hle_hid uses post-round stick clamp")
    front = (DERIVED / "dm/host/front_mac.m").read_text(encoding="utf-8")
    ok("willUseFullScreenPresentationOptions" in front, "fullscreen auto-hide delegate")
    ok("nt_home_sm_step" in front and "nt_on_home_short_press" in front, "Home short-press hook wired")
    ok("nt_home_sm_require_release" in front, "R46 Home need_release from idle/focus loss")
    ok("display_sleep_touch_changed" in front, "R46 display sleep only on input delta")
    ok("nt_ds_touch_changed" in front and "nt_ds_src_phys" in front, "R48/R50 per-source sleep snapshots")
    ok("nt_phys_take" in front and "phys_forget" in front and "pad_set(p, " in front,
       "R50 physical owner for sleep under DM_PAD_MERGE")
    ok("NT_DISPLAY_IDLE_S" in front or "display_sleep_touch" in front, "display sleep idle policy")
    nvn = (DERIVED / "dm/gfx/nvn/nvn_mtl.m").read_text(encoding="utf-8")
    ok("tex_by_id(tid)" in nvn and "mt_fit" in nvn, "R50 VP-fit uses resolved Metal texture sizes")
    bip2 = (DERIVED / "scripts/build_ipa_from_nsp.py").read_text(encoding="utf-8")
    ok("def patch_files(repo, exe_dir, mods, game_id=None, env=None)" in bip2, "R46 patch_files takes env")
    ok("patch_files(repo, exe_dir, mods, env.get('DM_GAME'), env=env)" in bip2
       or "env=env)" in bip2, "R46 fingerprint calls patch_files with env=")
    ok("_cols[0].strip() == 'snowdrop_pools'" in bip2 or 'split("\\t")' in bip2 or "split('\\t')" in bip2,
       "R48 TSV first-field snowdrop_pools parse")
    apply_src = APPLY.read_text(encoding="utf-8")
    ok("refusing dirty-tree fallback" in apply_src, "R46 git archive must succeed")

    print("== R48 snowdrop_pools notes must not steal key ==")
    # Mirror the fingerprint TSV parse: a decoy 'snowdrop_pools notes' row must be ignored.
    decoy = "snowdrop_pools notes\t1000\t2000\t3000\nsnowdrop_pools\t2048\t512\t1536\n"
    eff = ""
    for _ln in decoy.splitlines():
        if not _ln.strip() or _ln.lstrip().startswith("#"):
            continue
        _cols = _ln.split("\t")
        if _cols and _cols[0].strip() == "snowdrop_pools":
            eff = " ".join(v.strip() for v in _cols[1:] if v.strip())
            break
    ok(eff == "2048 512 1536", f"TSV field parse got real pools ({eff})")
    # Old whitespace-split would have matched the decoy first
    bad = ""
    for _ln in decoy.splitlines():
        _parts = _ln.split()
        if _parts and _parts[0] == "snowdrop_pools":
            bad = " ".join(_parts[1:])
            break
    ok(bad.startswith("notes"), "whitespace-split still fooled by decoy (documents bug)")
    ok(eff != bad, "R48 field parse differs from buggy whitespace split")

    # Context mismatch guard: re-apply a bogus patch must fail
    print("== context mismatch fails ==")
    bogus = NT_HOST / "patches" / "_bogus_test_only.json"
    try:
        bogus.write_text(
            '{"file":"dm/mac/launcher.c","replacements":[{"old":"THIS_STRING_IS_NOT_IN_FILE_XYZ","new":"nope"}]}',
            encoding="utf-8",
        )
        # Fresh derived then apply including bogus — expect failure
        r2 = subprocess.run([sys.executable, str(APPLY)], cwd=str(MIG), capture_output=True, text=True)
        ok(r2.returncode != 0, "apply fails on context mismatch")
        ok("expected exactly 1 match" in (r2.stderr + r2.stdout), "mismatch error message")
    finally:
        if bogus.exists():
            bogus.unlink()
        # Restore a good derived tree for later compile checks
        subprocess.run([sys.executable, str(APPLY)], cwd=str(MIG), check=True)

    print(f"test_m4_build_logic: {checks} checks PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
