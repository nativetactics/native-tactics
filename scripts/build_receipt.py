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
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

INPUT_PATHS = (
    "Package.swift",
    "Sources/NativeTactics",
    "Sources/RemoteWire",
    "Sources/SaveArchive",
    "Resources/engines",
    "Resources/tools",
    "Resources/profiles",
    "Resources/AppIcon.icon",
    "Resources/AppIcon.icns",
    "Resources/Localizable.xcstrings",
    "Resources/nt-intro-glow.mp4",
    "nt-host/apply_nt_host.py",
    "nt-host/UPSTREAM_PIN",
    "nt-host/patches",
    "nt-host/headers",
    "nt-host/include",
    "nt-host/games",
    "nt-host/tests",
    "scripts/package_app.sh",
    "scripts/engine_kit.py",
    "scripts/engine_kit_lock.json",
    "scripts/check_payload.py",
    "scripts/sparkle_config.py",
    "scripts/sparkle-release.env",
    "scripts/build_receipt.py",
    "scripts/l10n.py",
    "scripts/report/collect_report.sh",
    "scripts/report/make_report_app.sh",
    "scripts/report/report_app.applescript",
    "scripts/report/build/Сообщить о проблеме.app",
)

SPARKLE_INPUTS = ("Sparkle.framework", "LICENSE")
OUTPUT_RELPATHS = (
    "Contents/Info.plist",
    "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle",
    "Contents/Resources/Licenses/Sparkle.txt",
    "Contents/Resources/Assets.car",
    "Contents/Resources/AppIcon.icns",
    "Contents/Resources/Localizable.xcstrings",
    "Contents/Resources/nt-intro-glow.mp4",
    "Contents/Resources/nt-host/include/dmsh_xlate",
)

IGNORE_NAMES = {"__pycache__", ".DS_Store"}
IGNORE_SUFFIXES = {".pyc", ".pyo"}
SCHEMA = "nativetactics-build-receipt-2"
MACH64_BYTE_ORDER = {b"\xcf\xfa\xed\xfe": "<", b"\xfe\xed\xfa\xcf": ">"}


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


def _macho_slice_digest(path: Path) -> str:
    # codesign can retain signature-dependent __LINKEDIT virtual padding
    # even after stripping the signature. Hash its actual file bytes and all
    # other load-command fields unchanged.
    with path.open("r+b") as binary:
        header = binary.read(32)
        order = MACH64_BYTE_ORDER.get(header[:4])
        if order is None or len(header) != 32:
            raise ValueError("expected a 64-bit Mach-O executable")
        count, command_bytes = struct.unpack_from(order + "II", header, 16)
        end = 32 + command_bytes
        if end > path.stat().st_size or count > command_bytes // 8:
            raise ValueError("invalid Mach-O load command table")
        offset = 32
        linkedit = None
        for _ in range(count):
            if offset + 8 > end:
                raise ValueError("invalid Mach-O load command table")
            binary.seek(offset)
            command, size = struct.unpack(order + "II", binary.read(8))
            if size < 8 or offset + size > end:
                raise ValueError("invalid Mach-O load command size")
            if command == 0x19 and size >= 72 and binary.read(16).rstrip(b"\0") == b"__LINKEDIT":
                if linkedit is not None:
                    raise ValueError("duplicate __LINKEDIT segment")
                linkedit = offset
            offset += size
        if offset != end or linkedit is None:
            raise ValueError("missing __LINKEDIT or invalid Mach-O load command table")
        binary.seek(linkedit + 32)
        binary.write(b"\0" * 8)
    return _file_sha256(path)


def _unsigned_binary_sha256(path: Path) -> str:
    # Strip the signature from a private copy with Apple's tool before hashing.
    with tempfile.TemporaryDirectory(prefix="nt-build-receipt-") as directory:
        root = Path(directory)
        copy = root / "NativeTactics"
        shutil.copyfile(path, copy)
        result = subprocess.run(
            ["/usr/bin/codesign", "--remove-signature", str(copy)],
            capture_output=True, text=True, timeout=30,
        )
        if result.returncode:
            raise ValueError(f"could not normalize executable signature: {result.stderr.strip()}")
        with copy.open("rb") as binary:
            thin = binary.read(4) in MACH64_BYTE_ORDER
        if thin:
            return _macho_slice_digest(copy)

        # A universal executable has signature-dependent offsets between
        # slices. Hash each architecture with the same rules as a thin Mach-O.
        lipo = "/usr/bin/lipo"
        archs = subprocess.run([lipo, "-archs", str(copy)], capture_output=True,
                               check=True, text=True, timeout=30).stdout.split()
        if not archs:
            raise ValueError("universal executable has no architectures")
        digest = hashlib.sha256()
        for index, arch in enumerate(sorted(archs)):
            part = root / f"slice-{index}"
            subprocess.run([lipo, str(copy), "-thin", arch, "-output", str(part)],
                           capture_output=True, check=True, timeout=30)
            _add_record(digest, arch, _macho_slice_digest(part))
        return digest.hexdigest()


def _iter_input_files(root, paths):
    files = []
    for rel in paths:
        p = root / rel
        if not p.exists() and not p.is_symlink():
            continue
        if p.is_dir() and not p.is_symlink():
            for dirpath, dirnames, filenames in os.walk(p, followlinks=False):
                dirnames[:] = sorted(d for d in dirnames if d not in IGNORE_NAMES)
                for directory in dirnames:
                    link = Path(dirpath) / directory
                    if link.is_symlink():
                        files.append(link.relative_to(root).as_posix())
                for fn in sorted(filenames):
                    if fn in IGNORE_NAMES or any(fn.endswith(s) for s in IGNORE_SUFFIXES):
                        continue
                    fp = Path(dirpath) / fn
                    files.append(fp.relative_to(root).as_posix())
        else:
            files.append(rel)
    return sorted(set(files))


def _hash_input_files(digest, root, paths, group):
    files = _iter_input_files(root, paths)
    for rel in files:
        p = root / rel
        if p.is_symlink():
            _add_record(digest, group, rel, "symlink", os.readlink(p))
        elif p.is_file():
            kind = "executable" if (p.stat().st_mode & 0o111) else "file"
            _add_record(digest, group, rel, kind, _file_sha256(p))
    return len(files)


def compute_inputs_digest(sparkle=False):
    digest = hashlib.sha256()
    _add_record(digest, SCHEMA)
    count = _hash_input_files(digest, ROOT, INPUT_PATHS, "workspace")
    if sparkle:
        directory = os.environ.get("NT_SPARKLE_DIST")
        if not directory or not all((Path(directory) / name).exists() for name in SPARKLE_INPUTS):
            raise ValueError("set NT_SPARKLE_DIST to the Sparkle distribution used for this build")
        count += _hash_input_files(digest, Path(directory), SPARKLE_INPUTS, "sparkle")
    return digest.hexdigest(), count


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

    outputs = compute_outputs(app_path)
    sparkle = (app_path / "Contents/Frameworks/Sparkle.framework").is_dir()
    inputs_sha, input_count = compute_inputs_digest(sparkle)
    bin_path = app_path / "Contents/MacOS/NativeTactics"
    if not bin_path.is_file():
        raise SystemExit(f"build_receipt: missing executable in {app_path}")
    unsigned_bin_sha = _unsigned_binary_sha256(bin_path)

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

    if not isinstance(data, dict) or data.get("schema") != SCHEMA:
        print("build_receipt: FAIL unsupported receipt schema; build a new bundle to verify it", file=sys.stderr)
        return 1

    problems = []
    expected_outputs = data.get("outputs") or {}
    if not isinstance(expected_outputs, dict) or "Contents/Info.plist" not in expected_outputs:
        problems.append("missing Contents/Info.plist in outputs")
    else:
        actual_outputs = compute_outputs(app_path)
        for rel in sorted(expected_outputs.keys() | actual_outputs.keys()):
            if expected_outputs.get(rel) != actual_outputs.get(rel):
                problems.append(f"output mismatch {rel}")

    bin_path = app_path / "Contents/MacOS/NativeTactics"
    expected_bin_sha = data.get("unsigned_binary_sha256")
    if not bin_path.is_file():
        problems.append("missing Contents/MacOS/NativeTactics")
    elif not isinstance(expected_bin_sha, str) or re.fullmatch(r"[a-f0-9]{64}", expected_bin_sha) is None:
        problems.append("missing or invalid executable digest")
    else:
        try:
            if _unsigned_binary_sha256(bin_path) != expected_bin_sha:
                problems.append("executable content hash differs from receipt")
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            problems.append(str(error))

    stale = False
    if not skip_inputs:
        try:
            cur_sha, cur_count = compute_inputs_digest((app_path / "Contents/Frameworks/Sparkle.framework").is_dir())
        except (OSError, ValueError) as error:
            stale = True
            msg = str(error)
        else:
            stale = cur_sha != data.get("inputs_sha256")
            msg = (
                f"inputs changed since build (built {str(data.get('inputs_sha256', ''))[:12]} "
                f"({data.get('input_file_count')} files), now {cur_sha[:12]} ({cur_count} files))"
            )
        if stale:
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
        try:
            dst = write_receipt(app_path)
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            print(f"build_receipt: FAIL {error}", file=sys.stderr)
            return 1
        print(f"build_receipt: wrote {dst}")
        return 0
    return verify_receipt(app_path, strict=("--strict" in flags), skip_inputs=("--skip-inputs" in flags))


if __name__ == "__main__":
    sys.exit(main())
