from pathlib import Path
import tempfile
import unittest
from check_payload import REQUIRED, audit


class PayloadTest(unittest.TestCase):
    def setUp(self):
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.root = Path(area.name)
        for name in REQUIRED + ('Resources/nt-host/patches/01.json', 'Resources/profiles/game/glyph-sets/extra/k/icon.bin'):
            f = self.root / 'Contents' / name
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_bytes(b'fixture')
        self.add = self.root / 'Contents/Resources'

    def test_normal(self):
        self.assertEqual(list(audit(self.root)), [])

    def test_translator_requires_matching_executable(self):
        import shutil
        layer = self.add / "nt-host"
        (layer / "patches/99y_sm86_xlate.json").write_text("{}")
        self.assertIn("missing translator", next(audit(self.root)))
        binary = layer / "include/dmsh_xlate"
        binary.parent.mkdir()
        shutil.copy2(Path(__file__).resolve().parents[1] / "nt-host/include/dmsh_xlate", binary)
        self.assertEqual(list(audit(self.root)), [])
        binary.chmod(0o644)
        self.assertIn("unexpected shader translator", next(audit(self.root)))
        binary.chmod(0o755)
        with binary.open("ab") as out:
            out.write(b"changed")
        self.assertIn("unexpected shader translator", next(audit(self.root)))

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
