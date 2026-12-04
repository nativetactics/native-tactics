#!/usr/bin/env python3
"""Content-based build receipts (build.inputs.json) for Native Tactics.app.

Inspired by fxgl/steamac's guest-artifacts.py:
- Hashes all Swift/Resource/script inputs by working-tree bytes (ignoring caches).
- Binds those inputs to the built app binary and key bundle outputs.
- Writes Contents/Resources/build.inputs.json (before codesign) with NO personal paths.
- Verifies an existing .app against its receipt and current workspace inputs.

Usage:
  build_receipt.py write  <path/to/Native Tactics.app>
  build_receipt.py verify <path/to/Native Tactics.app> [--strict] [--skip-inputs]
"""
import datetime
import hashlib
import json
import os
import plistlib
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

INPUT_PATHS = (
    "Package.swift",
    "Sources/NativeTactics",
    "Resources/engines",
    "Resources/tools",
    "Resources/profiles",
    "Resources/AppIcon.icon",
    "Resources/AppIcon.icns",
    "Resources/Localizable.xcstrings",
    "scripts/package_app.sh",
    "scripts/sparkle_config.py",
    "scripts/sparkle-release.env",
    "scripts/build_receipt.py",
    "scripts/l10n.py",
)

OUTPUT_RELPATHS = (
    "Contents/Info.plist",
    "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle",
    "Contents/Resources/Assets.car",
    "Contents/Resources/AppIcon.icns",
    "Contents/Resources/Localizable.xcstrings",
)

IGNORE_NAMES = {"__pycache__", ".DS_Store"}
IGNORE_SUFFIXES = {".pyc", ".pyo"}
SCHEMA = "nativetactics-build-receipt-1"


def _add_record(digest, *fields):
    for field in fields:
        data = os.fsencode(field)
        digest.update(len(data).to_bytes(8, "big"))
        digest.update(data)


def _file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _iter_input_files():
    files = []
    for rel in INPUT_PATHS:
        p = ROOT / rel
        if not p.exists() and not p.is_symlink():
            continue
        if p.is_dir() and not p.is_symlink():
            for dirpath, dirnames, filenames in os.walk(p, followlinks=False):
                dirnames[:] = sorted(d for d in dirnames if d not in IGNORE_NAMES)
                for fn in sorted(filenames):
                    if fn in IGNORE_NAMES or any(fn.endswith(s) for s in IGNORE_SUFFIXES):
                        continue
                    fp = Path(dirpath) / fn
                    files.append(fp.relative_to(ROOT).as_posix())
        else:
            files.append(rel)
    return sorted(set(files))


def compute_inputs_digest():
    files = _iter_input_files()
    digest = hashlib.sha256()
    _add_record(digest, SCHEMA)
    for rel in files:
        p = ROOT / rel
        if p.is_symlink():
            _add_record(digest, rel, "symlink", os.readlink(p))
        elif p.is_file():
            kind = "executable" if (p.stat().st_mode & 0o111) else "file"
            _add_record(digest, rel, kind, _file_sha256(p))
    return digest.hexdigest(), len(files)


def compute_outputs(app_path: Path) -> dict:
    out = {}
    for rel in OUTPUT_RELPATHS:
        p = app_path / rel
        if p.is_file():
            out[rel] = _file_sha256(p)
    return out


def _cmd_line(cmd):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
        if r.returncode == 0:
            return r.stdout.strip().splitlines()[0] if r.stdout.strip() else ""
    except Exception:
        pass
    return ""


def _git_info():
    commit = _cmd_line(["git", "-C", str(ROOT), "rev-parse", "--short=12", "HEAD"])
    if not commit:
        return None, None
    try:
        r = subprocess.run(
            ["git", "-C", str(ROOT), "status", "--porcelain", "--", *INPUT_PATHS],
            capture_output=True, text=True, timeout=5,
        )
        dirty = bool(r.stdout.strip()) if r.returncode == 0 else None
    except Exception:
        dirty = None
    return commit, dirty


def write_receipt(app_path: Path) -> Path:
    info_plist = app_path / "Contents/Info.plist"
    version, bundle_ver = "unknown", "unknown"
    if info_plist.is_file():
        with info_plist.open("rb") as f:
            pl = plistlib.load(f)
            version = str(pl.get("CFBundleShortVersionString", "unknown"))
            bundle_ver = str(pl.get("CFBundleVersion", "unknown"))

    inputs_sha, input_count = compute_inputs_digest()
    outputs = compute_outputs(app_path)
    bin_path = app_path / "Contents/MacOS/NativeTactics"
    if not bin_path.is_file():
        raise SystemExit(f"build_receipt: missing executable in {app_path}")
    unsigned_bin_sha = _file_sha256(bin_path)

    commit, dirty = _git_info()
    receipt = {
        "schema": SCHEMA,
        "version": version,
        "bundle_version": bundle_ver,
        "built_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "git_commit": commit,
        "git_dirty": dirty,
        "swift_version": _cmd_line(["swift", "--version"]),
        "macos_sdk": _cmd_line(["xcrun", "--show-sdk-version"]),
        "inputs_sha256": inputs_sha,
        "input_file_count": input_count,
        "unsigned_binary_sha256": unsigned_bin_sha,
        "outputs": outputs,
    }
    dst = app_path / "Contents/Resources/build.inputs.json"
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return dst


def verify_receipt(app_path: Path, strict: bool = False, skip_inputs: bool = False) -> int:
    receipt_path = app_path / "Contents/Resources/build.inputs.json"
    if not receipt_path.is_file():
        print(f"build_receipt: MISSING {receipt_path}", file=sys.stderr)
        return 1
    try:
        data = json.loads(receipt_path.read_text(encoding="utf-8"))
    except Exception as e:
        print(f"build_receipt: INVALID JSON ({e})", file=sys.stderr)
        return 1

    problems = []
    if data.get("schema") != SCHEMA:
        problems.append(f"unexpected schema: {data.get('schema')!r}")

    expected_outputs = data.get("outputs") or {}
    if not isinstance(expected_outputs, dict) or "Contents/Info.plist" not in expected_outputs:
        problems.append("missing Contents/Info.plist in outputs")
    else:
        for rel, want_sha in expected_outputs.items():
            p = app_path / rel
            if not p.is_file():
                problems.append(f"missing output file: {rel}")
            else:
                got_sha = _file_sha256(p)
                if got_sha != want_sha:
                    problems.append(f"output mismatch {rel}: got {got_sha[:12]} want {want_sha[:12]}")
    if not (app_path / "Contents/MacOS/NativeTactics").is_file():
        problems.append("missing Contents/MacOS/NativeTactics")

    stale = False
    if not skip_inputs:
        cur_sha, cur_count = compute_inputs_digest()
        if cur_sha != data.get("inputs_sha256"):
            stale = True
            msg = (
                f"inputs changed since build (built {str(data.get('inputs_sha256', ''))[:12]} "
                f"({data.get('input_file_count')} files), now {cur_sha[:12]} ({cur_count} files))"
            )
            if strict:
                problems.append(msg)
            else:
                print(f"build_receipt: WARN {msg}", file=sys.stderr)

    if problems:
        for p in problems:
            print(f"build_receipt: FAIL {p}", file=sys.stderr)
        return 1

    status = "STALE (outputs intact)" if stale else "OK"
    print(
        f"build_receipt: {status} — v{data.get('version')} ({data.get('bundle_version')}), "
        f"inputs={str(data.get('inputs_sha256', ''))[:12]} ({data.get('input_file_count')} files), "
        f"outputs={len(expected_outputs)} verified"
    )
    return 0


def main():
    args = sys.argv[1:]
    if len(args) < 2 or args[0] not in ("write", "verify"):
        raise SystemExit("usage: build_receipt.py write|verify <app_path> [--strict] [--skip-inputs]")
    cmd = args[0]
    app_path = Path(args[1]).resolve()
    flags = set(args[2:])
    if cmd == "write":
        dst = write_receipt(app_path)
        print(f"build_receipt: wrote {dst}")
        return 0
    return verify_receipt(app_path, strict=("--strict" in flags), skip_inputs=("--skip-inputs" in flags))


if __name__ == "__main__":
    sys.exit(main())
