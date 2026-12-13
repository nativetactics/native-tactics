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
_PRIVATE_SUFFIXES = (".keys", ".nsp", ".nsz", ".xci", ".xcz", ".nca", ".ncz", ".tik", ".nup")


def _private_path(path: str) -> bool:
    return any(part.lower().endswith(_PRIVATE_SUFFIXES) for part in path.split("/"))


def _needs_filter(src: Path | str) -> bool:
    # Check names before cp, without following directory links or opening files.
    with os.scandir(src) as entries:
        for item in entries:
            if item.name.lower().endswith(_PRIVATE_SUFFIXES):
                return True
            if item.is_symlink() and _private_path(os.readlink(item.path)):
                return True
            if item.is_dir(follow_symlinks=False) and _needs_filter(item.path):
                return True
    return False


def _ignore_private(folder, names, *, fallback):
    ignored = set()
    for name in names:
        path = os.path.join(folder, name)
        if ((fallback and name in (".git", "gen")) or name.lower().endswith(_PRIVATE_SUFFIXES)
                or (os.path.islink(path) and _private_path(os.readlink(path)))):
            ignored.add(name)
    return ignored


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
        if any((dst / parent).is_symlink() for parent in reversed(Path(rel).parents) if parent.parts):
            continue
        p = dst / rel
        if p.is_symlink():
            p.unlink()
        elif p.is_dir():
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
        # Exclude blobs at archive creation, including children of matching directories.
        omit = [f":(exclude,glob,icase)**/*{suffix}{tail}"
                for suffix in _PRIVATE_SUFFIXES for tail in ("", "/**")]
        arch = subprocess.run(
            ["git", "archive", "--format=tar", "HEAD", "--", ".", *omit],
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
            members = (m for m in tf if not _private_path(m.name)
                       and not ((m.issym() or m.islnk()) and _private_path(m.linkname)))
            tf.extractall(dst, members=members)
        _purge_excluded(dst)
        sentinel = dst / "scripts" / "build_ipa_from_nsp.py"
        if not sentinel.is_file():
            shutil.rmtree(dst, ignore_errors=True)
            raise PatchError(
                f"[nt-host] git archive produced incomplete tree (missing {sentinel})"
            )
        return

    r = None if _needs_filter(src) else subprocess.run(
        ["cp", "-ac", str(src), str(dst)], capture_output=True, text=True)
    if r is None or r.returncode != 0:
        # Do not treat a partial tree as success just because a sentinel file appeared.
        if dst.exists():
            shutil.rmtree(dst, ignore_errors=True)
        shutil.copytree(
            src,
            dst,
            symlinks=True,
            # Keep the original broad .git/gen ignore only for a failed cp.
            ignore=lambda folder, names: _ignore_private(folder, names, fallback=r is not None),
            copy_function=shutil.copy2,
        )
        _purge_excluded(dst)
        sentinel = dst / "scripts" / "build_ipa_from_nsp.py"
        if not sentinel.is_file():
            if dst.exists():
                shutil.rmtree(dst, ignore_errors=True)
            if r is None:
                raise PatchError(f"[nt-host] filtered copy produced incomplete tree (missing {sentinel})")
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
        entries = [data, *data.get("additional_files", [])]
        if any(
            "edits" in entry
            or type(entry.get("create", False)) is not bool
            or (("replacements" in entry or entry.get("create")) and not entry.get("file"))
            or ("file" in entry and not entry.get("create") and "replacements" not in entry)
            or not isinstance(entry.get("replacements", []), list)
            for entry in entries
        ):
            raise PatchError(f"[nt-host] unsupported patch schema in {f.name}")
        if not data.get("copy_into") and not any(
            x.get("file") and (x.get("create") or x.get("replacements")) for x in entries
        ):
            raise PatchError(f"[nt-host] no applicable operations in {f.name}")
        data["_patch_file"] = f.name
        out.append(data)
    return out


def apply_all(patches: list[dict]) -> list[tuple[str, str]]:
    """Returns list of (relative path, sha256 of patch json)."""
    report = []
    for p in patches:
        label = p["_patch_file"]
        for entry in (p, *p.get("additional_files", [])):
            if "file" not in entry:
                continue
            rel = entry["file"]
            target = DERIVED / rel
            if entry.get("create"):
                try:
                    target.touch(exist_ok=False)
                except FileExistsError:
                    raise PatchError(f"[nt-host] patch {label}: new target already exists {rel}") from None
            elif not target.is_file():
                raise PatchError(f"[nt-host] missing target {rel}")
            for i, rep in enumerate(entry.get("replacements", [])):
                apply_replacement(target, rep["old"], rep["new"], f"{label}#{i}")
        for copy in p.get("copy_into", []):
            src = HERE / copy["src"]
            dst = DERIVED / copy["dst"]
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)
        report.append((label, sha256_file(PATCH_DIR / label)))
    for name in ("nt_qol.h", "nt_home_sm.h", "nt_mario_m5b.h",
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


def write_stamp(patch_report: list[tuple[str, str]], patches: list[dict]) -> None:
    lines = [
        f"upstream={subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=UPSTREAM, text=True).strip()}",
        "layer=nt-host-m6b",
    ]
    for name, digest in patch_report:
        lines.append(f"patch {name} sha256={digest}")
    header_paths = set()
    for directory in (INCLUDE, HERE / "headers"):
        for header in sorted(directory.glob("*.h")):
            path = header.relative_to(HERE).as_posix()
            header_paths.add(path)
            lines.append(f"header {path} sha256={sha256_file(header)}")
    payload_paths = {"apply_nt_host.py"}
    payload_paths.update(entry["src"] for patch in patches for entry in patch.get("copy_into", []))
    for path in sorted(payload_paths - header_paths):
        lines.append(f"payload {path} sha256={sha256_file(HERE / path)}")
    (DERIVED / ".nt-host-stamp").write_text("\n".join(lines) + "\n", encoding="utf-8")


def main(argv: list[str] | None = None) -> int:
    global UPSTREAM, DERIVED
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--upstream", type=Path, default=UPSTREAM)
    ap.add_argument("--derived", type=Path, default=DERIVED)
    ap.add_argument("--skip-clean-check", action="store_true")
    ap.add_argument("--print-paths", action="store_true")
    args = ap.parse_args(argv)

    target_derived = args.derived.resolve()
    UPSTREAM, DERIVED = args.upstream.resolve(), target_derived

    if args.print_paths:
        print(f"upstream={UPSTREAM}")
        print(f"derived={target_derived}")
        print(f"patches={PATCH_DIR}")
        return 0

    assert_separate_trees(UPSTREAM, target_derived)

    if not args.skip_clean_check:
        ensure_upstream_clean()
    if not UPSTREAM.is_dir():
        raise PatchError(f"[nt-host] missing upstream: {UPSTREAM}")

    # Stage into a sibling directory and swap atomically only after full patch + stamp verification.
    target_derived.parent.mkdir(parents=True, exist_ok=True)
    stage = target_derived.parent / f".{target_derived.name}.staging.{os.getpid()}"
    backup = target_derived.parent / f".{target_derived.name}.prev.{os.getpid()}"
    if stage.exists():
        shutil.rmtree(stage)
    try:
        DERIVED = stage
        print(f"[nt-host] cloning {UPSTREAM} -> {stage} (target {target_derived})")
        clone_tree(UPSTREAM, stage)
        patches = load_patches()
        report = apply_all(patches)
        write_stamp(report, patches)
        if not (stage / ".nt-host-stamp").is_file():
            raise PatchError("[nt-host] missing .nt-host-stamp after staging")

        if backup.exists():
            shutil.rmtree(backup)
        had_prev = target_derived.exists()
        published = False
        if had_prev and sys.platform == "darwin":
            import ctypes
            libc = ctypes.CDLL(None, use_errno=True)
            libc.renamex_np.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
            libc.renamex_np.restype = ctypes.c_int
            if libc.renamex_np(os.fsencode(stage), os.fsencode(target_derived), 0x00000002) != 0:
                err = ctypes.get_errno()
                raise OSError(err, os.strerror(err))
            published = True
            shutil.rmtree(stage, ignore_errors=True)
        else:
            if had_prev:
                os.replace(target_derived, backup)
            try:
                os.replace(stage, target_derived)
                published = True
            except BaseException:
                if had_prev and backup.exists() and not target_derived.exists():
                    os.replace(backup, target_derived)
                raise
            finally:
                if published and backup.exists():
                    shutil.rmtree(backup, ignore_errors=True)
    except BaseException:
        if stage.exists():
            shutil.rmtree(stage, ignore_errors=True)
        raise

    DERIVED = target_derived
    print(f"[nt-host] applied {len(patches)} patch files; stamp {target_derived / '.nt-host-stamp'}")
    for name, digest in report:
        print(f"  {name} sha256={digest[:16]}…")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
