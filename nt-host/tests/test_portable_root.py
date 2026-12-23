#!/usr/bin/env python3
"""Portable data-root resolution for Finder launches of a built game app."""
from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

NT_HOST = Path(__file__).resolve().parents[1]
REPO = NT_HOST.parent
UPSTREAM = Path(os.environ["NT_TEST_UPSTREAM"]) if os.environ.get("NT_TEST_UPSTREAM") else Path()


def apply_patches(derived: Path) -> None:
    env = os.environ.copy()
    r = subprocess.run(
        [sys.executable, "-IB", str(NT_HOST / "apply_nt_host.py"),
         "--upstream", str(UPSTREAM), "--derived", str(derived)],
        cwd=REPO, capture_output=True, text=True, env=env,
    )
    if r.returncode != 0:
        raise AssertionError(f"apply_nt_host failed:\n{r.stdout}\n{r.stderr}")


class PortableRootPatch(unittest.TestCase):
    derived: Path
    launcher_c: str
    launcher_swift: str

    @classmethod
    def setUpClass(cls):
        if not os.environ.get("NT_TEST_UPSTREAM") or not (UPSTREAM / "dm/mac/launcher.c").is_file():
            raise unittest.SkipTest("set NT_TEST_UPSTREAM to a pinned nxnative checkout")
        cls._tmp = tempfile.TemporaryDirectory(prefix="nt-portable-root-")
        cls.derived = Path(cls._tmp.name) / "derived-nxnative"
        apply_patches(cls.derived)
        cls.launcher_c = (cls.derived / "dm/mac/launcher.c").read_text(encoding="utf-8")
        cls.launcher_swift = (cls.derived / "dm/mac/Launcher.swift").read_text(encoding="utf-8")

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_walks_up_from_app_instead_of_requiring_games(self):
        self.assertTrue('strcmp(sl + 1, "Games")' not in self.launcher_c, "Games folder is still required")
        self.assertTrue("NativeTactics.portable" in self.launcher_c, "missing portable marker search")
        self.assertTrue("nxnative/" in self.launcher_c, "missing nxnative title folder search")
        self.assertTrue("for (int up = 0; up < 4; up++)" in self.launcher_c, "missing 4-level walk")

    def test_priority_env_then_custom_then_auto(self):
        self.assertTrue('getenv("DM_SUPPORT_ROOT")' in self.launcher_c, "missing env root")
        self.assertTrue("dataFolder.root" in self.launcher_c, "missing custom dataFolder.root")
        start = self.launcher_c.find("static int nt_portable_support_root(")
        body = self.launcher_c[start:self.launcher_c.find("\nint main(", start)]
        env_at = body.find('getenv("DM_SUPPORT_ROOT")')
        custom_at = body.find("nt_copy_pref_data_folder")
        auto_at = body.find("nt_dir_marks_portable")
        self.assertTrue(0 <= env_at < custom_at < auto_at, "resolver priority is not env, custom, auto")

    def test_album_dir_follows_portable_root(self):
        self.assertTrue("DM_ALBUM_DIR" in self.launcher_c, "missing DM_ALBUM_DIR")
        self.assertTrue("nt_portable_album_dir" in self.launcher_c, "album dir is not portable-aware")
        self.assertTrue("/Pictures/" in self.launcher_c, "missing Pictures album path")

    def test_logs_chosen_path_and_source(self):
        self.assertTrue("portable-auto" in self.launcher_c, "missing portable-auto source")
        self.assertTrue("source=%s" in self.launcher_c, "missing source log")
        for token in ("env", "custom", "portable-auto", "default"):
            self.assertTrue(token in self.launcher_c, f"missing source token {token}")

    def test_offline_custom_volume_does_not_fall_back_silently(self):
        self.assertTrue("DM_DATA_FOLDER_OFFLINE" in self.launcher_c, "C launcher does not flag offline volume")
        self.assertTrue("DM_DATA_FOLDER_OFFLINE" in self.launcher_swift, "Swift launcher does not flag offline volume")

    def test_launcher_has_data_folder_row(self):
        for token in ("DataFolderRow", "UserDefaults.standard", "dataFolder.root",
                      "Choose Folder", "Use Automatic", "Show in Finder"):
            self.assertTrue(token in self.launcher_swift, f"missing {token}")
        compact = self.launcher_swift.replace(" ", "")
        self.assertTrue("CloudSavesRow()\nDataFolderRow()" in compact, "Data Folder row is not next to Cloud saves")


class PortableRootWalk(unittest.TestCase):
    """Compile the patched resolver and exercise Finder layouts."""

    derived: Path
    helper: Path

    @classmethod
    def setUpClass(cls):
        if not os.environ.get("NT_TEST_UPSTREAM") or not (UPSTREAM / "dm/mac/launcher.c").is_file():
            raise unittest.SkipTest("set NT_TEST_UPSTREAM to a pinned nxnative checkout")
        cls._tmp = tempfile.TemporaryDirectory(prefix="nt-portable-walk-")
        root = Path(cls._tmp.name)
        cls.derived = root / "derived-nxnative"
        apply_patches(cls.derived)
        src = (cls.derived / "dm/mac/launcher.c").read_text(encoding="utf-8")
        start = src.find("static int nt_path_is_stop(")
        if start < 0:
            start = src.find("static int nt_portable_support_root(")
        end = src.find("\nint main(", start)
        if start < 0 or end < 0:
            raise AssertionError("patched launcher.c is missing nt_portable_support_root")
        helper_c = root / "portable_root_harness.c"
        helper_c.write_text(
            "#include <CoreFoundation/CoreFoundation.h>\n"
            "#include <limits.h>\n#include <stdio.h>\n#include <stdlib.h>\n"
            "#include <string.h>\n#include <sys/stat.h>\n#include <unistd.h>\n"
            + src[start:end]
            + r'''
int main(int argc, char **argv) {
    if (argc < 3) return 2;
    const char *contents = argv[1];
    const char *id = argv[2];
    char out[PATH_MAX] = "", offline[PATH_MAX] = "";
    const char *source = "default";
    int rc = nt_portable_support_root(contents, id, out, sizeof out, &source, offline, sizeof offline);
    printf("rc=%d source=%s root=%s offline=%s\n", rc, source, out, offline);
    return 0;
}
''',
            encoding="utf-8",
        )
        cls.helper = root / "portable_root_harness"
        clang = subprocess.run(
            ["clang", "-O0", "-Wall", "-Wextra", "-o", str(cls.helper), str(helper_c),
             "-framework", "CoreFoundation"],
            capture_output=True, text=True,
        )
        if clang.returncode != 0:
            raise AssertionError(f"harness compile failed:\n{clang.stderr}")

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def run_resolve(self, contents: Path, title_id: str, env: dict | None = None) -> str:
        e = os.environ.copy()
        e.pop("DM_SUPPORT_ROOT", None)
        if env:
            e.update(env)
        r = subprocess.run(
            [str(self.helper), str(contents), title_id],
            capture_output=True, text=True, env=e,
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def test_env_support_root_wins(self):
        contents = Path(self._tmp.name) / "Game.app" / "Contents"
        contents.mkdir(parents=True)
        line = self.run_resolve(contents, "010067300059A000",
                                {"DM_SUPPORT_ROOT": "/tmp/from-env/nxnative"})
        self.assertIn("source=env", line)
        self.assertIn("root=/tmp/from-env/nxnative", line)

    def test_marker_one_level_above_app_without_games_folder(self):
        lib = Path(self._tmp.name) / "LibraryRoot"
        app = lib / "Mario.app"
        contents = app / "Contents"
        contents.mkdir(parents=True)
        (lib / "NativeTactics.portable").write_text("portable=1\n", encoding="utf-8")
        line = self.run_resolve(contents, "010067300059A000")
        self.assertIn("rc=1", line)
        self.assertIn("source=portable-auto", line)
        self.assertIn(f"root={lib / 'nxnative'}", line)

    def test_marker_above_games_folder(self):
        lib = Path(self._tmp.name) / "SSDRoot"
        contents = lib / "Games" / "Mario.app" / "Contents"
        contents.mkdir(parents=True)
        (lib / "NativeTactics.portable").write_text("portable=1\n", encoding="utf-8")
        line = self.run_resolve(contents, "010067300059A000")
        self.assertIn("source=portable-auto", line)
        self.assertIn(f"root={lib / 'nxnative'}", line)

    def test_existing_title_folder_counts_as_portable(self):
        lib = Path(self._tmp.name) / "ExistingRoot"
        tid = "010067300059A000"
        contents = lib / "Games" / "Mario.app" / "Contents"
        contents.mkdir(parents=True)
        (lib / "nxnative" / tid).mkdir(parents=True)
        line = self.run_resolve(contents, tid)
        self.assertIn("source=portable-auto", line)
        self.assertIn(f"root={lib / 'nxnative'}", line)

    def test_no_marker_falls_back_to_default(self):
        contents = Path(self._tmp.name) / "Plain" / "Mario.app" / "Contents"
        contents.mkdir(parents=True)
        line = self.run_resolve(contents, "010067300059A000")
        self.assertIn("rc=0", line)
        self.assertIn("source=default", line)


if __name__ == "__main__":
    unittest.main()
