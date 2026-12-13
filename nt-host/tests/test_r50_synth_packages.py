#!/usr/bin/env python3
"""Exercise the real --check entry point with small, disposable Mac bundles."""
import importlib.util
import os
import plistlib
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path


MIGRATION = Path(__file__).resolve().parents[2]
DERIVED = Path(os.environ.get("NT_TEST_DERIVED", MIGRATION / "derived-nxnative")).resolve() / "dm"
MARIO = "010067300059A000"
BASTION = "010038600B27E000"
MARKER = "marker.bin"


def make_bundle(folder, launcher, title, modules, required, *, arm32=False):
    target = folder / "Fixture.app" / "Contents"
    macos = target / "MacOS"
    res = target / "Resources"
    dm = res / "dm"
    macos.mkdir(parents=True)
    dm.mkdir(parents=True)
    shutil.copy2(launcher, macos / "nxnative")
    # If --check ever spawns its child, the sentinel will make the test fail.
    host = macos / "dmhost"
    host.write_text('#!/bin/sh\ntouch "$(dirname "$0")/spawned"\nexit 88\n')
    host.chmod(0o755)
    suffixes = (".bin", ".fixups.tsv", ".tr.bin", ".tr.idx") if arm32 else (".patched.bin", ".fixups.tsv")
    files = [module + suffix for module in modules for suffix in suffixes]
    for name in files:
        (dm / name).write_bytes(b"fixture")
    info = {
        "CFBundleExecutable": "nxnative",
        "CFBundleIdentifier": "org.example.nt.fixture",
        "CFBundleName": "R50 fixture",
        "CFBundlePackageType": "APPL",
        "DMTitleID": title,
        "DMRomfsMarker": MARKER,
        "DMModuleFiles": files,
    }
    if required is not None:
        info["DMRequiredModules"] = required
    (target / "Info.plist").write_bytes(plistlib.dumps(info))
    legacy = res / "romfs"
    legacy.mkdir()
    (legacy / MARKER).write_bytes(b"fixture")
    return macos, res


def write_image(path, marker=MARKER):
    data = b"fixture"
    name = marker.encode()
    entry = "<QQIHBB"
    index = struct.pack(entry, 1, 1, 0, 0, 0, 0)
    index += struct.pack(entry, 32, len(data), 0, len(name), 1, 0) + name
    path.write_bytes(struct.pack("<8sQQQ", b"DMROMFS1", 32 + len(data), len(index), 2) + data + index)


def check(macos, name, expected, romfs_path=None):
    run = subprocess.run([str(macos / "nxnative"), "--check"], text=True,
                         capture_output=True, timeout=5)
    assert (run.returncode, "check: ok" in run.stdout, "check: FAIL" in run.stderr) == (
        0 if expected else 1, expected, not expected
    ), (name, run.returncode, run.stdout, run.stderr)
    if romfs_path is not None:
        assert f"romfs={romfs_path} dm=" in run.stdout, run.stdout
    assert not (macos / "spawned").exists()
    print(f"  PASS: {name}")


def check_pack_profile(root):
    spec = importlib.util.spec_from_file_location("nt_r50_pack", DERIVED / "mac" / "pack_app.py")
    packer = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(packer)
    patched = root / "patched"
    patched.mkdir()
    fixups = patched / "main.fixups.tsv"
    fixups.write_text("# BUILD_ID 1234\n")
    profile = root / "profile"
    profile.mkdir()
    tsv = profile / "game.tsv"
    tsv.write_text("modules\tmain subsdk0 subsdk1 sdk\n"
                   "build\tv0\t1.0\tmain=1234\tsubsdk0=5678\tsdk=0001\n"
                   "build\tv1\t1.1\tmain=abcd\tsubsdk1=9abc\tsdk=0002\n")
    assert packer.required_profile_modules(profile, patched) == ["main", "subsdk0", "sdk"]
    fixups.write_text("# BUILD_ID abcd\n")
    assert packer.required_profile_modules(profile, patched) == ["main", "subsdk1", "sdk"]
    fixups.write_text("# BUILD_ID unknown\n")
    assert packer.required_profile_modules(profile, patched) == ["main", "subsdk0", "subsdk1", "sdk"]
    print("  PASS: packager selects build-specific modules and falls back to the profile")
    fixups.write_text("# BUILD_ID 1234\n")
    modules = ["main", "subsdk0", "sdk"]
    for exts in (("patched.bin", "fixups.tsv"), ("bin", "tr.bin", "tr.idx", "fixups.tsv")):
        files = [patched / f"{stem}.{ext}" for stem in modules for ext in exts]
        assert packer.check_profile_modules(profile, patched, files, []) == modules
        for missing in files:
            try:
                packer.check_profile_modules(profile, patched, [p for p in files if p != missing], [])
            except SystemExit as exc:
                assert "required profile module missing" in str(exc), exc
            else:
                raise AssertionError(f"accepted inventory without {missing.name}")
    print("  PASS: ARM64 pairs and ARM32 quartets require every file for each profile module")


def check_translated(root, launcher):
    macos, res = make_bundle(root / "translated", launcher, "0100EA80032EA000",
                             ["main", "sdk"], ["main", "sdk"], arm32=True)
    plist = res.parent / "Info.plist"
    info = plistlib.loads(plist.read_bytes())
    names = info["DMModuleFiles"]
    check(macos, "complete translated game", True)
    for missing in names:
        info["DMModuleFiles"] = [s for s in names if s != missing]
        plist.write_bytes(plistlib.dumps(info))
        check(macos, "ARM32 missing declaration for " + missing, False)
    for extra in ("sdk.patched.bin", "rtld.tr.idx"):
        (res / "dm" / extra).write_bytes(b"fixture")
        info["DMModuleFiles"] = names + [extra]
        plist.write_bytes(plistlib.dumps(info))
        check(macos, "mixed or stray file " + extra, False)
    info["DMModuleFiles"] = names
    plist.write_bytes(plistlib.dumps(info))
    (res / "dm/sdk.tr.idx").unlink()
    check(macos, "declared but absent translation index", False)


def main():
    with tempfile.TemporaryDirectory(prefix="nt-r50-", dir=MIGRATION) as td:
        root = Path(td)
        stub = root / "stub.c"
        stub.write_text(
            '#include <stdlib.h>\n#include "account_users.h"\n#include "dm_lan_peers.h"\n'
            '#include "save_sync.h"\n#include "session_events.h"\n'
            'void dm_account_nickname(int user, char *out, size_t cap) { (void)user; (void)out; (void)cap; abort(); }\n'
            'int dm_account_parse_user_env(const char *v) { (void)v; abort(); }\n'
            'int dm_account_save_dir(char *o, size_t n, const char *s, int u) { (void)o; (void)n; (void)s; (void)u; abort(); }\n'
            'unsigned dm_account_users_reload(void) { abort(); }\n'
            'void dm_lan_apply_saved_peers(void) { abort(); }\n'
            'void dm_lan_request_access(void) { abort(); }\n'
            'void dm_session_events_init(const char *a, const char *b, int c) { (void)a; (void)b; (void)c; abort(); }\n'
            'void dm_session_events_end_boot_failed(void) { abort(); }\n'
            'int save_sync_after_exit_user(const char *a, const char *b, int u) { (void)a; (void)b; (void)u; abort(); }\n'
            'int dm_mac_launcher(int show) { (void)show; return 0; }\n'
            'int dm_mac_microphone_consent(void) { return 0; }\n'
            'void dm_mac_record_launch_keys(void) {}\n'
            'void dm_prewarm_upload_schedule(void) {}\n'
            'int dm_prewarm_manifest_update_cli(void) { return 90; }\n'
            'int save_sync_after_exit(const char *a, const char *b) { (void)a; (void)b; return 0; }\n'
        )
        launcher = root / "launcher"
        subprocess.run([
            # The standalone launcher includes the host's unused ROM identity helper.
            "clang", "-Wall", "-Wextra", "-Werror", "-Wno-error=unused-function", "-I", str(DERIVED / "host"),
            str(DERIVED / "mac" / "launcher.c"), str(stub), "-framework", "CoreFoundation",
            "-o", str(launcher)
        ], check=True)
        macos, res = make_bundle(root / "bastion", launcher, BASTION, ["main", "sdk"], ["main", "sdk"])
        img = res / "romfs.img"
        check(macos, "Bastion legacy launches with the RomFS directory", True, res / "romfs")
        external = root / "external.img"
        write_image(external)
        img.symlink_to(external)
        check(macos, "external image beside a legacy marker", False)
        img.unlink()
        img.symlink_to(root / "missing.img")
        check(macos, "dangling image symlink", False)
        img.unlink()
        img.write_bytes(b"corrupt image")
        check(macos, "corrupt internal image beside a legacy marker", False)
        img.unlink()
        os.mkfifo(img)
        check(macos, "FIFO image is rejected without blocking", False)
        img.unlink()
        data_bundle = res.parent / "PlugIns" / "GameData.bundle"
        data_bundle.mkdir(parents=True)
        packed = data_bundle / "romfs.img"
        write_image(packed)
        img.symlink_to(packed)
        check(macos, "valid image linked within Contents", True)
        img.unlink()
        macos, _ = make_bundle(root / "mario", launcher, MARIO, ["main", "sdk"],
                               ["main", "subsdk0", "sdk"])
        check(macos, "Mario missing mandatory subsdk0 pair", False)
        macos, _ = make_bundle(root / "switch2", launcher, "040074A01BF12000",
                               ["main", "sdk"], ["main", "subsdk1", "sdk"])
        check(macos, "another profile build missing its required extra module", False)
        macos, _ = make_bundle(root / "old", launcher, BASTION, ["main", "sdk"], None)
        check(macos, "older Bastion bundle without required-module metadata", True)
        check_translated(root, launcher)
        check_pack_profile(root)
    print("test_r50_synth_packages: all launcher and inventory checks passed")


if __name__ == "__main__":
    main()
