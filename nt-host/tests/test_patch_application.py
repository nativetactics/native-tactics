"""Exercise the patch loader without an engine checkout."""
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import apply_nt_host as host


class PatchApplication(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.dest = root / "derived"
        self.dest.mkdir()
        dirs = patch.multiple(host, HERE=root, INCLUDE=root / "include",
                              PATCH_DIR=root, DERIVED=self.dest)
        dirs.start()
        self.addCleanup(dirs.stop)
        self.spec = root / "01_test.json"

    def test_create_without_replacements_at_both_levels(self):
        self.spec.write_text(json.dumps({
            "file": "first", "create": True,
            "additional_files": [{"file": "second", "create": True}]
        }))
        patches = host.load_patches()
        self.assertEqual(host.apply_all(patches), [(self.spec.name, host.sha256_file(self.spec))])
        for name in ("first", "second"):
            self.assertEqual((self.dest / name).read_bytes(), b"")
        with self.assertRaisesRegex(host.PatchError, "already exists"):
            host.apply_all(patches)

    def test_invalid_operation_cannot_hide_behind_valid_create(self):
        self.spec.write_text(json.dumps({
            "file": "first", "create": True, "additional_files": [{"file": "other"}]
        }))
        with self.assertRaises(host.PatchError):
            host.load_patches()

    def test_m5a_header_is_copied_once_by_its_patch(self):
        name = "nt_mario_m5a.h"
        header = host.INCLUDE / name
        header.parent.mkdir()
        header.write_text("test header")
        actual = Path(__file__).resolve().parents[1] / "patches/08_mario_m5a_obs.json"
        self.spec.write_text(json.dumps({"copy_into": json.loads(actual.read_bytes())["copy_into"]}))
        with patch.object(host.shutil, "copy2", wraps=host.shutil.copy2) as copy:
            host.apply_all(host.load_patches())
        target = self.dest / "dm/host" / name
        copy.assert_called_once_with(header, target)
        self.assertEqual(target.read_bytes(), header.read_bytes())


if __name__ == "__main__":
    unittest.main()
