from pathlib import Path
import shutil
import tempfile
import unittest
from check_payload import REQUIRED, REQUIRED_99Y, audit

REPO_XLATE = Path(__file__).resolve().parents[1] / "nt-host/include/dmsh_xlate"


class PayloadTest(unittest.TestCase):
    def setUp(self):
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.root = Path(area.name)
        for name in REQUIRED + ('Resources/nt-host/patches/01.json', 'Resources/profiles/game/glyph-sets/extra/k/icon.bin'):
            f = self.root / 'Contents' / name
            f.parent.mkdir(parents=True, exist_ok=True)
            if name == 'Resources/nt-host/include/dmsh_xlate':
                shutil.copy2(REPO_XLATE, f)
            else:
                f.write_bytes(b'fixture')
        self.add = self.root / 'Contents/Resources'

    def test_normal(self):
        self.assertEqual(list(audit(self.root)), [])

    def test_translator_requires_matching_executable(self):
        binary = self.add / "nt-host/include/dmsh_xlate"
        binary.chmod(0o644)
        self.assertIn("unexpected shader translator", next(audit(self.root)))
        binary.chmod(0o755)
        with binary.open("ab") as out:
            out.write(b"changed")
        self.assertIn("unexpected shader translator", next(audit(self.root)))

    def test_joint_loss_of_xlate_and_manifest_fails(self):
        (self.add / "nt-host/patches/99y_sm86_xlate.json").unlink()
        (self.add / "nt-host/include/dmsh_xlate").unlink()
        issues = list(audit(self.root))
        self.assertTrue(any("99y_sm86_xlate.json" in s for s in issues))
        self.assertTrue(any("dmsh_xlate" in s for s in issues))

    def test_each_required_99y_manifest_enforced(self):
        for rel in REQUIRED_99Y:
            target = self.root / "Contents" / rel
            saved = target.read_bytes()
            target.unlink()
            try:
                self.assertTrue(any(rel in s for s in audit(self.root)), f"missing check for {rel}")
            finally:
                target.write_bytes(saved)

    def test_contamination(self):
        for name in ['ROMFS.img', 'base.NsP', 'prod.keys', 'dump.nup', 'main.npdm', 'extra.bin']:
            (self.add / name).write_bytes(b'data')
        self.assertEqual(sum('game file' in s for s in audit(self.root)), 6)

    def test_mapped_paths_and_size(self):
        (self.add / 'config.json').write_bytes(b'prefix\x00/Users/user name/build\x00')
        (self.add / 'other.txt').write_bytes(b'/home/fixt/project')
        (self.add / 'huge').write_bytes(b'X' * (4 * 1024**2 + 1))
        problems = list(audit(self.root))
        self.assertEqual(sum('home path' in s for s in problems), 2)
        self.assertEqual(sum('size' in s for s in problems), 1)

    def test_broken_and_external_links(self):
        (self.add / 'alias').symlink_to(self.root.parent)
        (self.add / 'dangling').symlink_to('absent')
        self.assertEqual(sum('link:' in s for s in audit(self.root)), 2)

    def test_missing_host(self):
        (self.add / 'nt-host/UPSTREAM_PIN').unlink()
        self.assertTrue(any('UPSTREAM_PIN' in s for s in audit(self.root)))


if __name__ == '__main__':
    unittest.main()
