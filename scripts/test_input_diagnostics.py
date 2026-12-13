"""No game or user material. Exercise only diagnostic status selection."""
import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('inspect_game', Path(__file__).resolve().parents[1] / 'Resources/tools/inspect_game.py')
inspector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inspector)


class InputDiagnostics(unittest.TestCase):
    def setUp(self):
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.root = Path(area.name)
        self.path = self.root / 'sample.nsp'
        self.path.write_bytes(bytes(3072))
        (self.root / 'cache.keys').write_text('not a key file')
        self.keys = dict(header_key=bytes(32), master_key_00=b'', titlekek_00=b'', key_area_key_application_00=b'')

    def verify(self, path, entries, rejected=False):
        def read(*args):
            if rejected:
                raise ValueError('incompatible sample')
        mock = SimpleNamespace(read_nca_header=read, container_entries=lambda *_: ('nsp', entries))
        with patch.dict(sys.modules, {'extract_exefs': mock}):
            return inspector.cmd_keys(SimpleNamespace(path=str(path)), self.keys)

    def test_plain_sample_is_inconclusive(self):
        self.path.write_bytes(bytes(512)+b'NCA3'+bytes(3072-516))
        entries = [('cache.keys', 0, 7), ('data.nca', 0, 3072)]
        result = self.verify(self.path, entries, True)
        self.assertTrue(result['ok'])
        self.assertEqual(result['nca_check'], 'sample-plain')

    def test_bad_container_is_not_bad_key(self):
        for entries in [[], [('cache.keys', 0, 42)], [('short.nca', 128, 3072)]]:
            result = self.verify(self.path, entries)
            self.assertTrue(result['ok'])
            self.assertEqual(result['nca_check'], 'sample-invalid')

    def test_mixed_container_still_checks_encrypted_header(self):
        self.path.write_bytes(bytes(512)+b'NCA2'+bytes(6144-516))
        entries = [('first.nca', 0, 3072), ('second.nca', 3072, 3072)]
        self.assertEqual(self.verify(self.path, entries)['nca_check'], 'ok')
        self.assertFalse(self.verify(self.path, entries, True)['ok'])
        self.keys.clear()
        self.assertFalse(self.verify(self.path, entries)['ok'])

    def test_interrupted_header_read_is_an_input_error(self):
        def interrupted(*args):
            raise OSError("test medium disconnected")
        reader = SimpleNamespace(read_nca_header=interrupted, container_entries=lambda *_: ('nsp', [('data.nca', 0, 3072)]))
        with patch.dict(sys.modules, {'extract_exefs': reader}):
            result = inspector.cmd_keys(SimpleNamespace(path=str(self.path)), self.keys)
        self.assertTrue(result['ok'])
        self.assertEqual(result['nca_check'], 'sample-invalid')


if __name__ == '__main__':
    unittest.main()
