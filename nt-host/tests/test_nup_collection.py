"""Small synthetic NUP + fake macOS packer fixtures. No game, compiler or signing."""
import copy
import hashlib
import os
from pathlib import Path
import sys
import tempfile
import tracemalloc
import unittest
from unittest import mock

root = Path(sys.argv.pop(1) if len(sys.argv) > 1 and not sys.argv[1].startswith('-')
            else os.environ.get('NT_HOST_SOURCE', '.')).resolve()
sys.path.insert(0, str(root / 'dm/tools/tests'))
import test_nsp_nup as fx
import test_nsp_mac_app as mac
import shader_cache
nu, rfs = fx.pack_nup, fx.romfs


def tree(index, **files):
    return {'exefs': {'main': f'module{index}'.encode(), 'main.npdm': fx.npdm(fx.S1 + index)},
            'romfs': {'tables/layout': bytes([index]), f'items/item{index}': bytes([index]) * 4096, **files}}


def quiet(_): pass


class Programs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.source = self.work / 'fixture.nup'
        self.rows = [(0, fx.S1 + i, 0, tree(i), b'') for i in (0, 1, 6)]
        self.rows.append((2, fx.S1 + 0x1003, 0, {'romfs': {'need.txt': b'addon'}}, b''))
        fx.write_nup(self.source, self.rows)

    def test_select_independent_programs_without_reading_foreign_payloads(self):
        with nu.Nup(self.source) as n:
            outputs = {}
            for i in (6, 0, 1):
                out = self.work / f'program-{i}'
                with mock.patch.object(n, 'copy', wraps=n.copy) as seen:
                    pid, base, _, dlc = nu.scan(n, i)
                    self.assertEqual(pid, fx.S1 + i)
                    self.assertEqual(set(n.siblings), {0, 1, 6} - {i})
                    self.assertEqual(nu.pack_version(n, base, base, pid, out, say=quiet), 'packed')
                    nu.pack_dlc(n, pid, dlc, out / 'dlc', say=quiet)
                    read = [n.files[c.args[0]] for c in seen.call_args_list]
                    self.assertEqual([x[0] for x in read if x[1] >= 4096], [f'item{i}'.encode()])
                    self.assertEqual(sum(f[1] for f in read if f[0] == b'need.txt'), len(b'addon'))
                outputs[i] = out
                self.assertEqual((rfs.Path(out / 'dlc/3.img') / 'need.txt').read_bytes(), b'addon')
                previous = {p: p.stat() for p in out.rglob('*') if p.is_file()}
                with mock.patch.object(n, 'copy', wraps=n.copy) as seen:
                    self.assertEqual(nu.pack_version(n, base, base, pid, out, say=quiet), 'kept')
                    nu.pack_dlc(n, pid, dlc, out / 'dlc', say=quiet)
                    self.assertFalse(any(n.files[c.args[0]][0] in (b'need.txt', b'layout', f'item{i}'.encode()) for c in seen.call_args_list))
                for p, st in previous.items():
                    self.assertEqual((st.st_ino, st.st_mtime_ns), (p.stat().st_ino, p.stat().st_mtime_ns))
            for i, out in outputs.items():
                self.assertEqual((out / 'ExeFS/main').read_bytes(), f'module{i}'.encode())
                mount = rfs.Path(out / 'RomFS.img')
                self.assertEqual((mount / 'tables/layout').read_bytes(), bytes([i]))
                self.assertEqual((mount / f'items/item{i}').read_bytes(), bytes([i]) * 4096)
                self.assertEqual(rfs.os.listdir(mount / 'items'), [f'item{i}'])

    def test_required_edition_romfs_and_dlc_and_integrity(self):
        fx.write_nup(self.source, fx.edition())
        out = self.work / 'edition'
        def extract():
            with nu.Nup(self.source) as n:
                pid, base, _, dlc = nu.scan(n, 1)
                result = nu.pack_version(n, base, base, pid, out, say=quiet)
                nu.pack_dlc(n, pid, dlc, out / 'aoc', say=quiet)
                return result
        self.assertEqual(extract(), 'packed')
        files = [('RomFS.img/System/RegionLangMask.txt', b'own'), ('romfs_programs/0.img/data/s1', b'data' * 100),
                 ('aoc/1.img/System/AocUpgradeVersion.txt', b'1')]
        for name, data in files: self.assertEqual(rfs.Path(out / name).read_bytes(), data)
        stamps = [(p, p.stat().st_mtime_ns) for p in out.rglob('*.img')]
        self.assertEqual(extract(), 'kept')
        for p, mtime in stamps: self.assertEqual(p.stat().st_mtime_ns, mtime)
        broken = fx.edition()
        broken[0][3]['romfs']['data/s1'] = (3, hashlib.sha256(b'yes').digest(), b'bad', 0)
        fx.write_nup(self.source, broken)
        with self.assertRaisesRegex(nu.Error, 's1'): extract()
        for name, data in files: self.assertEqual(rfs.Path(out / name).read_bytes(), data)

    def test_romfs_directory_trailing_slash_never_lists_a_regular_file(self):
        with nu.Nup(self.source) as n:
            pid, base, _, _ = nu.scan(n, 0)
            nu.pack_version(n, base, base, pid, self.work, say=quiet)
        img = self.work / 'RomFS.img'
        obj = rfs.Image(img)
        self.assertEqual(obj.find('items'), obj.find('items/'))
        for suffix in ('', '/'):
            with rfs.os.scandir(str(img / 'items') + suffix) as entries:
                self.assertEqual([e.name for e in entries], ['item0'])
            with self.assertRaises(NotADirectoryError):
                with rfs.os.scandir(str(img / 'items/item0') + suffix) as entries: list(entries)

    def test_shader_cache_write_failure_keeps_adjacent_primary_and_newer_backup(self):
        # This checks write isolation only. The game selects its own save slot.
        folder = self.work / 'synthetic-slots'
        folder.mkdir()
        primary, backup = folder / 'slot', folder / 'slot.bak'
        primary.write_bytes(b'current')
        backup.write_bytes(b'older')
        os.utime(primary, (10, 10))
        os.utime(backup, (20, 20))
        def snapshot():
            return {p.name: (p.stat().st_mtime_ns, p.read_bytes()) for p in folder.iterdir()}
        before = snapshot()
        self.assertGreater(backup.stat().st_mtime_ns, primary.stat().st_mtime_ns)
        warnings = []
        store = shader_cache.Store(self.work / 'cache/fixture.db', say=warnings.append, readonly='')
        self.addCleanup(store.close)
        store.put('existing', b'ok')
        # Force SQLite's SQLITE_FULL without filling the volume.
        pages = store.db.execute('PRAGMA page_count').fetchone()[0]
        store.db.execute(f'PRAGMA max_page_count={pages}')
        with store.batch():
            store.put('large', os.urandom(256 << 10))
        self.assertTrue(store.full)
        self.assertTrue(warnings)
        self.assertFalse(store.has('large'))
        self.assertEqual(store.get('existing'), b'ok')
        self.assertEqual(snapshot(), before)

    def test_zstd_member_stream_is_bounded_and_truncation_detected(self):
        raw = bytes(range(256)) * 32768
        digest = hashlib.sha256(raw).digest()
        compressed = fx.zstd.compress(raw, options={fx.zstd.CompressionParameter.window_log: 17})
        limit = 64 << 10
        for truncated in (False, True):
            member = len(raw), digest, compressed[:-1] if truncated else compressed, 1
            fx.write_nup(self.source, [(0, fx.S1, 0, tree(0, large=member), b'')])
            with nu.Nup(self.source) as n:
                n.READ_CHUNK = n.DECODE_CHUNK = limit
                self.assertEqual(sorted(f[0] for f in n.files), [b'item0', b'large', b'layout', b'main', b'main.npdm'])
                large = n.child(n.packages[0].romfs, b'large')
                h = hashlib.sha256()
                def consume(chunk):
                    self.assertLessEqual(len(chunk), limit)
                    h.update(chunk)
                    return len(chunk)
                sink = mock.Mock()
                sink.write = consume
                tracemalloc.start()
                try:
                    if truncated:
                        with self.assertRaisesRegex(nu.Error, 'large'): n.copy(large, sink)
                    else:
                        self.assertEqual(n.copy(large, sink), len(raw))
                        self.assertEqual(h.digest(), digest)
                    self.assertLess(tracemalloc.get_traced_memory()[1], 16 * limit)
                finally: tracemalloc.stop()


class FakeBundle(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.enterContext(mock.patch.object(mac, 'TEST_ROOT', Path(tmp.name)))
        self.enterContext(mock.patch.object(mac.pack_app, 'source_commit', return_value='fixture'))
        self.case = mac.PackReuse()
        self.addCleanup(self.case.doCleanups)
        self.case.setUp()
        self.t = self.case.tmp
        self.contents = Path(self.case.args.out) / 'Contents'

    def test_supplemental_library_resolves_with_child_then_missing_stops_publication(self):
        child = self.t / 'child'
        for name in ('b-0123456789ab', 'gl', 'tables'): (child / name).mkdir(parents=True)
        (child / 'b-0123456789ab/k.metallib').write_bytes(b'library')
        (child / 'tables/gl_capture.tsv').write_text('fixture.vert\n')
        extra = child / 'gl/gl_shaders.metallib'
        extra.write_bytes(b'child GL')
        table = child / 'gl/gl_shaders.tsv'
        good = '# GL shader ABI 5\nfixture\tvert\tr:0:1\n'
        table.write_text(good)
        self.case.args.program = ['\t'.join(map(str, (1, self.t / 'patched', self.t / 'romfs', child / 'b-0123456789ab', child / 'tables', self.t / 'html')))]
        self.case.pack()
        payload = self.contents / 'PlugIns/ShaderLibraries.bundle/Contents/Resources/msl/p1/gl'
        self.assertEqual((payload / extra.name).read_bytes(), b'child GL')
        self.assertEqual((payload / 'gl_shaders.tsv').read_text(), good)
        for bad, diagnostic in [('child table', 'unsupported supplemental GL'),
                                (good.replace('vert', 'frag'), 'missing 1 of 1'),
                                (good.replace('r:0:1', 'r:0:0'), 'missing 1 of 1')]:
            with self.subTest(table=bad), \
                    mock.patch.object(mac.pack_app, 'replace_app', side_effect=AssertionError('publication must not start')), \
                    self.assertRaisesRegex(SystemExit, diagnostic):
                table.write_text(bad)
                self.case.pack()
            self.assertEqual((payload / 'gl_shaders.tsv').read_text(), good)
        table.write_text(good)
        extra.unlink()
        with mock.patch.object(mac.pack_app, 'replace_app', side_effect=AssertionError('publication must not start')), \
                self.assertRaisesRegex(SystemExit, 'no supplemental GL'):
            self.case.pack()
        self.assertEqual((payload / extra.name).read_bytes(), b'child GL')

    def test_child_rebuild_and_cancelled_collection_publication(self):
        parent = self.case.args
        child = copy.copy(parent)
        child.out = str(self.t / 'Child.app')
        child.patched = str(self.t / 'child-modules')
        mods = Path(child.patched)
        mods.mkdir()
        (mods / 'main.fixups.tsv').write_bytes(b'fixups')
        def publish_child(version):
            (mods / 'main.patched.bin').write_bytes(version)
            self.case.args = child
            self.case.pack()
            self.case.args = parent
        child_output = Path(child.out) / 'Contents/Resources/dm'
        parent.program = ['\t'.join(map(str, (1, child_output, self.t / 'romfs', self.t / 'msl', self.t / 'profile', self.t / 'html')))]
        marker = self.contents / 'Resources/dm/p1/main.patched.bin'
        publish_child(b'v1')
        self.case.pack()
        self.assertEqual(marker.read_bytes(), b'v1')
        publish_child(b'v2')
        with mock.patch.object(mac.pack_app, 'write_key', side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
            self.case.pack()
        self.assertEqual(marker.read_bytes(), b'v1')
        self.assertEqual((child_output / 'main.patched.bin').read_bytes(), b'v2')
        self.case.pack()
        self.assertEqual(marker.read_bytes(), b'v2')
        self.assertEqual((self.contents / 'Resources/dm/main.patched.bin').read_bytes(), b'code')


if __name__ == '__main__':
    unittest.main()
