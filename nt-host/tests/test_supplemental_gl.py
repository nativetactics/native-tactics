"""Check the staged packer with synthetic rows, without Metal, game images or an app."""
import contextlib
import importlib.util
import io
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(sys.argv.pop(1)).resolve()
spec = importlib.util.spec_from_file_location('nt_test_pack', ROOT/'dm/mac/pack_app.py')
pack = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pack)
STAGES = ['0123456789abcdef.vert', '0123456789abcdef.frag']
EU = '01006CF00CF60000'


def manifest(stages):
    return '# GL shader ABI 5\n' + ''.join(s.replace('.', '\t') + '\tr:-1:0\ttest\n' for s in stages)


class Mix(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.msl = self.root/'b-1234'
        gl = self.root/'gl'
        gl.mkdir()
        self.table = gl/'gl_shaders.tsv'
        self.lib = gl/'gl_shaders.metallib'
        self.lib.write_bytes(b'fixture')
        self.cap = self.root/'gl_capture.tsv'
        self.cap.write_text('# profile\n' + '\n'.join(STAGES))
        self.table.write_text(manifest(STAGES))

    def test_complete(self):
        self.assertEqual(pack.supplemental_gl(self.msl, self.root), [self.lib, self.table])

    def test_pure_gl(self):
        self.lib.unlink()
        self.assertEqual(pack.supplemental_gl(self.root/'gl', self.root), [])

    def test_pure_nvn(self):
        self.cap.unlink()
        self.assertEqual(pack.supplemental_gl(self.msl, self.root), [])

    def test_missing_stage_even_with_same_hash(self):
        self.table.write_text(manifest(STAGES[:1] * 2))
        with self.assertRaisesRegex(SystemExit, '1 of 2'):
            pack.supplemental_gl(self.msl, self.root)

    def test_empty_lib(self):
        self.lib.write_bytes(b'')
        with self.assertRaisesRegex(SystemExit, 'library'):
            pack.supplemental_gl(self.msl, self.root)

    def test_table_only_header(self):
        self.table.write_text(manifest([]))
        with self.assertRaisesRegex(SystemExit, '2 of 2'):
            pack.supplemental_gl(self.msl, self.root)

    def test_broken_rows(self):
        self.table.write_text(manifest(STAGES).replace('r:-1:0', 'r:2:0'))
        with self.assertRaisesRegex(SystemExit, '2 of 2'):
            pack.supplemental_gl(self.msl, self.root)

    def test_table_version(self):
        self.table.write_text(manifest(STAGES).replace('ABI 5', 'ABI 1'))
        with self.assertRaisesRegex(SystemExit, 'ABI'):
            pack.supplemental_gl(self.msl, self.root)

    def test_mixed_without_regional_input(self):
        self.cap.unlink()
        for value in (None, '# none\n'):
            if value: self.cap.write_text(value)
            out = io.StringIO()
            with contextlib.redirect_stderr(out):
                self.assertEqual(pack.supplemental_gl(self.msl, self.root, EU), [])
            self.assertIn('gl_capture.tsv', out.getvalue())
            self.assertIn(EU, out.getvalue())
            self.assertNotIn(str(self.root), out.getvalue())

    def test_known_region_complete(self):
        out = io.StringIO()
        with contextlib.redirect_stderr(out):
            self.assertEqual(pack.supplemental_gl(self.msl, self.root, EU.lower()), [self.lib, self.table])
        self.assertEqual('', out.getvalue())

    def test_all_registered_stage_lists(self):
        count = 0
        for p in (ROOT/'dm/games').glob('*/gl_capture.tsv'):
            rows = [s for s in p.read_text().splitlines() if s and not s.startswith('#')]
            if not rows: continue
            self.cap.write_bytes(p.read_bytes())
            self.table.write_text(manifest(rows))
            self.assertEqual(pack.supplemental_gl(self.msl, self.root), [self.lib, self.table])
            count += len(rows)
        print(f'registered stages: {count}')
        self.assertGreater(count, 0)


if __name__ == '__main__':
    unittest.main()
