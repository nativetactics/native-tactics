"""Run python3 -B test_extract_retry.py /path/to/derived against an applied host tree.

Uses only synthetic NUP, module and shader data. No toolchain or decoder executable.
"""
import ast
import contextlib
import hashlib
import io
import os
from pathlib import Path
import struct
import sys
import tempfile
import types
import unittest
from unittest import mock

root = Path(sys.argv.pop(1) if len(sys.argv) > 1 and not sys.argv[1].startswith('-')
            else os.environ.get('NT_HOST_SOURCE', '.')).resolve()
fixtures = root / 'dm/tools/tests'
sys.path[:0] = [str(fixtures), str(root / 'dm/gfx/tools')]
import test_nsp_incremental as inc
nsp = inc.nsp
nu = nsp.pack_nup
with mock.patch.object(inc.game, 'load', return_value=mock.Mock(pairs=lambda *_: [], get=lambda key, default=None: default)):
    import shader_split as ss


def synthetic_nup():
    # Reuse the repository's NUP v1 encoder without importing unrelated LZ4B tests.
    source = fixtures / 'test_nsp_nup.py'
    module = ast.parse(source.read_bytes(), str(source))
    module.body = [f for f in module.body if isinstance(f, ast.FunctionDef)
                   and f.name in ('write_nup', 'npdm', 'tlv', 'program_nacp', 'control_nacp', 'edition')]
    scope = dict(Path=Path, struct=struct, hashlib=hashlib, zstd=nu.zstd, pack_nup=nu,
                 S1=0x0100F00000010000, S2=0x0400F00000010001, META=b'')
    exec(compile(module, str(source), 'exec'), scope)
    return types.SimpleNamespace(**scope)


fixture = synthetic_nup()


class NupRetry(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.src = self.root / 'test.nup'
        self.out = self.root / 'out'
        self.img = self.out / 'RomFS.img'

    def write(self, code, payload):
        tid = fixture.S1
        tree = dict(exefs={'main': code, 'main.npdm': fixture.npdm(tid)}, romfs={'large': payload})
        fixture.write_nup(self.src, [(0, tid, 0, tree, b'')])

    def run_pack(self, program=None, interrupt=None):
        def signature():
            return self.src.stat().st_size, hashlib.sha256(self.src.read_bytes()).digest()
        before = signature()
        try:
            with nu.Nup(self.src) as n:
                app, base, _, _ = nu.scan(n, program)
                if interrupt:
                    original = n.copy
                    def copy(i, out):
                        if n.files[i][0] != interrupt: return original(i, out)
                        class Interrupted:
                            def write(_, chunk):
                                out.write(chunk)
                                self.assertGreater(len(chunk), 0)
                                self.assertLess(len(chunk), n.files[i][1])
                                raise KeyboardInterrupt
                        return original(i, Interrupted())
                    n.copy = copy
                    n.DECODE_CHUNK = 64
                return nu.pack_version(n, base, base, app, self.out, say=lambda *_: None)
        finally:
            self.assertEqual(signature(), before)
            self.assertFalse(list(self.out.glob('.nup-*')))

    def contents(self):
        return {p.relative_to(self.out): p.read_bytes() for p in self.out.rglob('*') if p.is_file()}

    def test_interrupted_member_preserves_all_files_then_retries_and_reuses(self):
        self.write(b'old', b'old bytes')
        self.assertEqual(self.run_pack(), 'packed')
        for name in ('RomFS.img.part', 'RomFS.img.inputs.json.part', 'ExeFS.partial/foreign'):
            target = self.out / name
            target.parent.mkdir(exist_ok=True)
            target.write_bytes(b'foreign')
        before = self.contents()
        raw = b'changed' * (2**20)
        self.write(b'new', raw)
        with self.assertRaises(KeyboardInterrupt): self.run_pack(interrupt=b'large')
        self.assertEqual(self.contents(), before)
        self.assertEqual(self.run_pack(), 'packed')
        self.assertEqual((self.out / 'ExeFS/main').read_bytes(), b'new')
        self.assertEqual((nsp.rfs.Path(self.img) / 'large').read_bytes(), raw)
        self.assertEqual(self.run_pack(), 'kept')
        for name, value in before.items():
            if value == b'foreign': self.assertEqual((self.out / name).read_bytes(), value)

    def test_program_switch_interrupted_in_sibling(self):
        fixture.write_nup(self.src, fixture.edition())
        self.run_pack(0)
        before = self.contents()
        self.assertTrue((self.out / 'romfs_programs/1.img').exists())
        with self.assertRaises(KeyboardInterrupt): self.run_pack(1, b's1')
        self.assertEqual(self.contents(), before)
        self.run_pack(1)
        self.assertEqual((self.out / 'ExeFS/main').read_bytes(), b'switch 2 code')
        self.assertFalse((self.out / 'romfs_programs/1.img').exists())
        self.assertIn('data/s1', nu.romfs_image.read_index(self.out / 'romfs_programs/0.img'))
        self.assertNotIn('data/s1', nu.romfs_image.read_index(self.img))
        self.assertEqual(self.run_pack(1), 'kept')

    def test_zstd_unavailable_or_truncated_never_publishes(self):
        raw = b'abcd' * 1000
        self.write(b'first', raw)
        with mock.patch.object(nu, 'zstd', None), self.assertRaisesRegex(nu.Error, 'zstd module'):
            self.run_pack()
        self.assertFalse(self.contents())
        self.write(b'first', (len(raw), hashlib.sha256(raw).digest(), nu.zstd.compress(raw)[:-1], 1))
        with self.assertRaisesRegex(nu.Error, 'large'): self.run_pack()
        self.assertFalse(self.contents())
        self.write(b'first', raw)
        self.assertEqual(self.run_pack(), 'packed')
        self.assertEqual(self.run_pack(), 'kept')


class DecoderRetry(unittest.TestCase):
    def host(self, data, diagnostic=b''):
        proc = mock.Mock(stdin=io.BytesIO(), stdout=io.BytesIO(data))
        return mock.patch.object(ss, '_OODLE', (proc, io.BytesIO(diagnostic)))

    def test_service_stopped_in_ue_package_is_fatal_even_for_provisional_profile(self):
        case = inc.SplitShaders()
        case.setUp()
        self.addCleanup(case.doCleanups)
        g = case.own()
        def scan(_):
            extra = ss.ue_packages([('entry', lambda: ss.oodle(b'content', 8))], [])
            return 'test', {}, set(), extra
        def split(*args, **kwargs):
            ss.scan_file(('test', 'test'))
            case.split(*args, **kwargs)
        with mock.patch.object(nsp, 'ALLOW_DAMAGED', True):
            with self.host(struct.pack('<Q', 8) + b'short'), mock.patch.object(ss, 'scan_file_in', scan), mock.patch.object(nsp, 'run', split):
                with self.assertRaisesRegex(SystemExit, 'decoder host stopped'): case.go(g)
            self.assertFalse(case.pkg.exists())
            self.assertFalse(case.pkg.with_suffix('.key').exists())
            key = case.go(g)
            self.assertEqual(case.go(g), key)
            self.assertEqual(case.splits, 1)
            case.redump(case.ex / 'RomFS/a.bin')
            case.log += '[RED] 1 file(s) could not be read, their shaders are left out (first: texture)\n'
            case.go(g)
            case.go(g)
            self.assertEqual(case.splits, 2)

    def test_missing_decoder_probe_and_required_request(self):
        with self.host(b'', b'no streaming decoder to find'):
            self.assertIsNone(ss.oodle_supposed(b'x', 4))
            with self.assertRaisesRegex(SystemExit, 'required decoder unavailable'): ss.oodle(b'x', 4)
        with self.host(b'', b'crashed'), self.assertRaisesRegex(SystemExit, 'decoder host stopped'):
            ss.oodle_supposed(b'x', 4)

    def test_refused_stream_is_still_local_and_success_is_quiet(self):
        with self.host(struct.pack('<QQ', 0, 4) + b'data'):
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(ss.ue_packages([('entry', lambda: ss.oodle(b'bad', 9))], [])[0], 'unreadable')
            with contextlib.redirect_stdout(io.StringIO()) as output:
                self.assertEqual(ss.oodle(b'good', 4), b'data')
                ss.oodle_stop()
            self.assertEqual(output.getvalue(), '')

    def test_failed_spawn_releases_temporary_file(self):
        err = io.BytesIO()
        with mock.patch.dict(os.environ, DM_OODLE_HOST='synthetic', DM_OODLE_MODULES='synthetic'), \
             mock.patch.object(tempfile, 'TemporaryFile', return_value=err), \
             mock.patch.object(ss.subprocess, 'Popen', side_effect=OSError('unavailable')), \
             self.assertRaisesRegex(SystemExit, 'Decoder unavailable'):
            ss.oodle(b'x', 4)
        self.assertTrue(err.closed)


if __name__ == '__main__':
    unittest.main()
