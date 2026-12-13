"""Synthetic clone_tree inputs only. No installed apps, games or user profiles."""
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("apply_nt_host", Path(__file__).parents[1] / "apply_nt_host.py")
nt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(nt)


class SourceFilter(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.src, self.dst = (Path(tmp.name) / n for n in ("source", "out"))
        self.sentinel = Path("scripts/build_ipa_from_nsp.py")
        for name in (self.sentinel, "nested/kept.h", "nested/not.nsp.txt", "dm/host/gen/generated.c"):
            path = self.src / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("source")
        (self.src / "nested/safe").symlink_to("kept.h")
        # Isolate all Git calls, including the archive run by clone_tree.
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_ALLOW_PROTOCOL="")
        context = patch.dict(os.environ, env, clear=True)
        context.start()
        self.addCleanup(context.stop)

    def commit(self):
        for args in (["init", "--quiet", "--template="], ["add", "-f", "-A"],
                     ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                      "commit", "-qm", "synthetic input"]):
            subprocess.run(["git", *args], cwd=self.src, check=True)

    def add_private(self):
        names = ["Example.Keys", "nested/.NSP", "nested/a.NsZ", "x/y/B.Xci", "x/y/B.XCZ",
                 "x/y/a.Nca", "x/y/b.nCz", "x/y/tiCkeT.TiK", "x/y/game.NuP", "x/folder.NsP/sub/code.h"]
        for name in names:
            path = self.src / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"synthetic-filter-marker")
        (self.src / "nested/link.NCA").symlink_to("kept.h")
        (self.src / "nested/link.NSP").symlink_to("..", target_is_directory=True)
        (self.src / "nested/alias").symlink_to("../Example.Keys")
        (self.src / "nested/missing.TIK").symlink_to("absent")

    def assert_filtered(self):
        self.assertTrue((self.dst / self.sentinel).is_file())
        self.assertEqual((self.dst / "nested/kept.h").read_text(), "source")
        self.assertTrue((self.dst / "nested/not.nsp.txt").is_file())
        self.assertEqual(os.readlink(self.dst / "nested/safe"), "kept.h")
        self.assertFalse(os.path.lexists(self.dst / "nested/alias"))
        self.assertFalse((self.dst / "dm/host/gen").exists())
        self.assertFalse((self.dst / ".git").exists())
        forbidden = (".keys", ".nsp", ".nsz", ".xci", ".xcz", ".nca", ".ncz", ".tik", ".nup")
        self.assertFalse([p.name for p in self.dst.rglob("*") if p.name.lower().endswith(forbidden)])
        self.assertTrue((self.src / "nested/link.NSP").is_symlink())
        self.assertEqual((self.src / "Example.Keys").read_bytes(), b"synthetic-filter-marker")

    def test_git_omits_blobs_before_extraction(self):
        self.add_private()
        self.commit()
        (self.src / "untracked.h").write_text("absent from archive")
        run = subprocess.run

        def capture(cmd, **kw):
            self.assertEqual(cmd[:2], ["git", "archive"])
            result = run(cmd, **kw)
            self.assertNotIn(b"synthetic-filter-marker", result.stdout)
            return result

        with patch.object(nt.subprocess, "run", side_effect=capture):
            nt.clone_tree(self.src, self.dst)
        self.assert_filtered()
        self.assertFalse((self.dst / "untracked.h").exists())

    def test_local_filtered_never_calls_unfiltered_cp(self):
        self.add_private()
        (self.src / "lib/gen").mkdir(parents=True)
        (self.src / "lib/gen/keep.h").touch()
        copy = shutil.copy2

        def checked(src, dst, **kw):
            self.assertNotEqual(Path(src).read_bytes(), b"synthetic-filter-marker")
            return copy(src, dst, **kw)

        with patch.object(nt.subprocess, "run", side_effect=AssertionError("unexpected cp")), \
                patch.object(nt.shutil, "copy2", side_effect=checked):
            nt.clone_tree(self.src, self.dst)
        self.assert_filtered()
        self.assertTrue((self.dst / "lib/gen/keep.h").is_file())

    def test_only_dangling_alias_triggers_filter_without_dereferencing(self):
        (self.src / "nested/alias").symlink_to("../absent.NuP")
        with patch.object(nt.subprocess, "run", side_effect=AssertionError("unexpected cp")):
            nt.clone_tree(self.src, self.dst)
        self.assertFalse(os.path.lexists(self.dst / "nested/alias"))
        self.assertTrue((self.dst / "nested/safe").is_symlink())

    def test_clean_tree_uses_fast_copy_and_recovers_partial_failure(self):
        def attempt(cmd, **kw):
            self.assertEqual(cmd, ["cp", "-ac", str(self.src), str(self.dst)])
            shutil.copytree(self.src, self.dst, symlinks=True)
            if rc:
                (self.dst / "partial").touch()
            return subprocess.CompletedProcess(cmd, rc)

        for rc in (0, 1):
            with self.subTest(rc=rc), patch.object(nt.subprocess, "run", side_effect=attempt) as cp:
                nt.clone_tree(self.src, self.dst)
                cp.assert_called_once()
                self.assertFalse((self.dst / "partial").exists())
                self.assertFalse((self.dst / "dm/host/gen").exists())
                self.assertTrue((self.dst / self.sentinel).is_file())
                self.assertTrue((self.dst / "nested/safe").is_symlink())

    def test_git_failure_never_falls_back_to_copy(self):
        self.commit()
        fail = subprocess.CompletedProcess([], 1, b"", b"fixture failure")
        with patch.object(nt.subprocess, "run", return_value=fail) as run, \
                self.assertRaisesRegex(nt.PatchError, "refusing dirty-tree fallback"):
            nt.clone_tree(self.src, self.dst)
        run.assert_called_once()
        self.assertFalse(self.dst.exists())

    def test_missing_sentinel_discards_incomplete_results(self):
        self.add_private()
        (self.src / self.sentinel).unlink()
        for use_git in (False, True):
            if use_git:
                self.commit()
            with self.subTest(git=use_git), self.assertRaisesRegex(nt.PatchError, "incomplete"):
                nt.clone_tree(self.src, self.dst)
            self.assertFalse(self.dst.exists())


if __name__ == "__main__":
    unittest.main()
