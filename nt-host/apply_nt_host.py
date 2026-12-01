#!/usr/bin/env python3
"""Build derived-nxnative/ from upstream-nxnative/ and apply Native Tactics host patches.

upstream-nxnative is never modified. derived is a clone of tracked upstream sources, then surgical
exact-context replacements from nt-host/patches/*.json (fail on missing/ambiguous context).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile
from io import BytesIO
from pathlib import Path

HERE = Path(__file__).resolve().parent
MIG = HERE.parent
UPSTREAM = MIG / "upstream-nxnative"
DERIVED = MIG / "derived-nxnative"
PATCH_DIR = HERE / "patches"
INCLUDE = HERE / "include"

# Ignored / generated trees that must not ride into derived from a dirty working copy.
EXCLUDE_FROM_DERIVED = (
    ".git",
    "dm/host/gen",
)


class PatchError(SystemExit):
    pass


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with p.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def ensure_upstream_clean() -> None:
    if not (UPSTREAM / ".git").exists():
        raise PatchError(f"[nt-host] missing git repo: {UPSTREAM}")
    st = subprocess.run(
        ["git", "status", "--porcelain", "--untracked-files=all"],
        cwd=UPSTREAM,
        capture_output=True,
        text=True,
        check=True,
    )
    if st.stdout.strip():
        raise PatchError(
            "[nt-host] upstream-nxnative is dirty; refuse to build derived:\n"
            + st.stdout
        )


def assert_separate_trees(src: Path, dst: Path) -> None:
    """Refuse before any delete/copy if derived coincides with upstream or is its ancestor/descendant."""
    s, d = src.resolve(), dst.resolve()
    if s == d:
        raise PatchError(f"[nt-host] --derived must differ from --upstream ({s})")
    try:
        d.relative_to(s)
        raise PatchError(f"[nt-host] --derived {d} is inside --upstream {s}")
    except ValueError:
        pass
    try:
        s.relative_to(d)
        raise PatchError(f"[nt-host] --upstream {s} is inside --derived {d}")
    except ValueError:
        pass


def _purge_excluded(dst: Path) -> None:
    for rel in EXCLUDE_FROM_DERIVED:
        p = dst / rel
        if p.is_dir():
            shutil.rmtree(p, ignore_errors=True)
        elif p.exists():
            p.unlink()


def clone_tree(src: Path, dst: Path) -> None:
    """Copy only tracked upstream files (git archive). Non-git sources: cp/copytree with exclusions.

    R46: when --upstream has .git, git archive MUST succeed — never silently fall back to
    copying a dirty working tree (ignored files would leak into derived).
    """
    assert_separate_trees(src, dst)
    if dst.exists():
        shutil.rmtree(dst)
    dst.parent.mkdir(parents=True, exist_ok=True)

    if (src / ".git").exists():
        arch = subprocess.run(
            ["git", "archive", "--format=tar", "HEAD"],
            cwd=src,
            capture_output=True,
        )
        if arch.returncode != 0 or not arch.stdout:
            err = (arch.stderr or b"").decode("utf-8", "replace")[:500]
            raise PatchError(
                f"[nt-host] git archive failed for {src} (rc={arch.returncode}); "
                f"refusing dirty-tree fallback. {err}"
            )
        dst.mkdir(parents=True, exist_ok=True)
        with tarfile.open(fileobj=BytesIO(arch.stdout), mode="r:") as tf:
            tf.extractall(dst)
        _purge_excluded(dst)
        sentinel = dst / "scripts" / "build_ipa_from_nsp.py"
        if not sentinel.is_file():
            shutil.rmtree(dst, ignore_errors=True)
            raise PatchError(
                f"[nt-host] git archive produced incomplete tree (missing {sentinel})"
            )
        return

    r = subprocess.run(["cp", "-ac", str(src), str(dst)], capture_output=True, text=True)
    if r.returncode != 0:
        # Do not treat a partial tree as success just because a sentinel file appeared.
        if dst.exists():
            shutil.rmtree(dst, ignore_errors=True)
        shutil.copytree(
            src,
            dst,
            symlinks=True,
            ignore=shutil.ignore_patterns(".git", "gen"),
            copy_function=shutil.copy2,
        )
        # copytree ignore only matches directory *names*; also drop dm/host/gen explicitly.
        _purge_excluded(dst)
        sentinel = dst / "scripts" / "build_ipa_from_nsp.py"
        if not sentinel.is_file():
            if dst.exists():
                shutil.rmtree(dst, ignore_errors=True)
            raise PatchError(
                f"[nt-host] copy failed (cp rc={r.returncode}): {r.stderr or r.stdout}"
            )
        return

    _purge_excluded(dst)
    sentinel = dst / "scripts" / "build_ipa_from_nsp.py"
    if not sentinel.is_file():
        if dst.exists():
            shutil.rmtree(dst, ignore_errors=True)
        raise PatchError(
            "[nt-host] cp -ac reported success but derived is incomplete "
            f"(missing {sentinel})"
        )


def apply_replacement(path: Path, old: str, new: str, label: str) -> None:
    text = path.read_text(encoding="utf-8")
    n = text.count(old)
    if n != 1:
        raise PatchError(
            f"[nt-host] patch {label}: expected exactly 1 match of context in {path.relative_to(DERIVED)}, found {n}"
        )
    path.write_text(text.replace(old, new, 1), encoding="utf-8")


def load_patches() -> list[dict]:
    files = sorted(PATCH_DIR.glob("*.json"))
    if not files:
        raise PatchError(f"[nt-host] no patches in {PATCH_DIR}")
    out = []
    for f in files:
        data = json.loads(f.read_text(encoding="utf-8"))
        data["_patch_file"] = f.name
        out.append(data)
    return out


def apply_all(patches: list[dict]) -> list[tuple[str, str]]:
    """Returns list of (relative path, sha256 of patch json)."""
    report = []
    for p in patches:
        label = p["_patch_file"]
        for entry in (p, *p.get("additional_files", [])):
            rel = entry["file"]
            target = DERIVED / rel
            if entry.get("create"):
                try:
                    target.touch(exist_ok=False)
                except FileExistsError:
                    raise PatchError(f"[nt-host] patch {label}: new target already exists {rel}") from None
            elif not target.is_file():
                raise PatchError(f"[nt-host] missing target {rel}")
            for i, rep in enumerate(entry["replacements"]):
                apply_replacement(target, rep["old"], rep["new"], f"{label}#{i}")
        for copy in p.get("copy_into", []):
            src = HERE / copy["src"]
            dst = DERIVED / copy["dst"]
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)
        report.append((label, sha256_file(PATCH_DIR / label)))
    for name in ("nt_qol.h", "nt_home_sm.h", "nt_mario_m5a.h", "nt_mario_m5b.h",
                 "nt_mario_mouse.h", "nt_mario_tacticam.h", "nt_mario_m5c.h",
                 "nt_mario_vp_fit.h", "nt_game_title.h", "nt_launcher_check.h",
                 "nt_overlay.h", "nt_mouse_look.h", "nt_report_menu.h", "nt_achievements.h",
                 "nt_remote_wire.h", "nt_remote.h"):
        src = INCLUDE / name
        if not src.is_file():
            continue
        # VP-fit and its title helper are also used in nvn_mtl.m.
        dst_host = DERIVED / "dm/host" / name
        shutil.copy2(src, dst_host)
        if name in ("nt_mario_vp_fit.h", "nt_game_title.h"):
            dst_gfx = DERIVED / "dm/gfx/nvn" / name
            shutil.copy2(src, dst_gfx)
        # Remote wire is shared; nvn present only needs the atomic fast-path (patched inline).
        if name == "nt_remote_wire.h":
            dst_gfx = DERIVED / "dm/gfx/nvn" / name
            shutil.copy2(src, dst_gfx)
    return report


def write_stamp(patch_report: list[tuple[str, str]]) -> None:
    lines = [
        f"upstream={subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=UPSTREAM, text=True).strip()}",
        "layer=nt-host-m6b",
    ]
    for name, digest in patch_report:
        lines.append(f"patch {name} sha256={digest}")
    for directory in (INCLUDE, HERE / "headers"):
        for header in sorted(directory.glob("*.h")):
            lines.append(f"header {header.relative_to(HERE)} sha256={sha256_file(header)}")
    (DERIVED / ".nt-host-stamp").write_text("\n".join(lines) + "\n", encoding="utf-8")


def main(argv: list[str] | None = None) -> int:
    global UPSTREAM, DERIVED
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--upstream", type=Path, default=UPSTREAM)
    ap.add_argument("--derived", type=Path, default=DERIVED)
    ap.add_argument("--skip-clean-check", action="store_true")
    ap.add_argument("--print-paths", action="store_true")
    args = ap.parse_args(argv)

    UPSTREAM, DERIVED = args.upstream.resolve(), args.derived.resolve()

    if args.print_paths:
        print(f"upstream={UPSTREAM}")
        print(f"derived={DERIVED}")
        print(f"patches={PATCH_DIR}")
        return 0

    assert_separate_trees(UPSTREAM, DERIVED)

    if not args.skip_clean_check:
        ensure_upstream_clean()
    if not UPSTREAM.is_dir():
        raise PatchError(f"[nt-host] missing upstream: {UPSTREAM}")

    print(f"[nt-host] cloning {UPSTREAM} -> {DERIVED}")
    clone_tree(UPSTREAM, DERIVED)
    patches = load_patches()
    report = apply_all(patches)
    write_stamp(report)
    print(f"[nt-host] applied {len(patches)} patch files; stamp {DERIVED / '.nt-host-stamp'}")
    for name, digest in report:
        print(f"  {name} sha256={digest[:16]}…")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
