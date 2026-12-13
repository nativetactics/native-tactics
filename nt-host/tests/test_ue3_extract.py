"""Synthetic UE3 blocks + defaults. Pass the staged source directory as argument 1.

Uses the same liblzo2 and Python lz4.block as the corresponding project readers.
"""
import contextlib
import os
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest import mock

import lz4.block

root = Path(sys.argv.pop(1) if len(sys.argv) > 1 and not sys.argv[1].startswith('-')
            else os.environ.get('NT_HOST_SOURCE', '.')).resolve()
sys.path[:0] = [str(root / 'dm/tools/tests'), str(root / 'dm/gfx/tools')]
import test_nsp_incremental as inc
nsp = inc.nsp
with mock.patch.object(inc.game, 'load', return_value=mock.Mock(pairs=lambda *_: [], get=lambda key, default=None: default)):
    import shader_split as ss


def encoded(codec, whole, *, wide=False):
    signature = ss.UE3_TAG + struct.pack('<HH', *((727, 78) if codec == 'lz4' else (864, 2)))
    summary = b'' if whole else signature + b'summary.'
    raw = (signature if whole else b'') + b'unit test data'
    if codec == 'lz4':
        packed = lz4.block.compress(raw, store_size=False)
    else:
        # LZO1X literal run followed by an end marker.
        packed = bytes([17 + len(raw)]) + raw + b'\x11\0\0'
    word = 'Q' if wide else 'I'
    chunk = ss.UE3_TAG + (bytes(4) if wide else b'') + struct.pack('<' + word * 5, 0x20000, len(packed), len(raw), len(packed), len(raw))
    return summary + chunk + packed, summary + raw


class UE3Extraction(unittest.TestCase):
    def check_package(self, codec, whole):
        with mock.patch.object(ss, 'oodle', side_effect=AssertionError('unexpected Oodle request')):
            for wide in ([False] if whole else [False, True]):
                with self.subTest(wide=wide):
                    blob, expected = encoded(codec, whole, wide=wide)
                    self.assertEqual(ss.ue3_body(blob, 'synthetic.xxx'), expected)
                    with self.assertRaisesRegex(SystemExit, 'outside|truncated'):
                        ss.ue3_body(blob[:-1], 'synthetic.xxx')

    def test_lzo_full(self): self.check_package('lzo', True)
    def test_lzo_chunk(self): self.check_package('lzo', False)
    def test_lz4_full(self): self.check_package('lz4', True)
    def test_lz4_chunk(self): self.check_package('lz4', False)

    def test_back_reference_and_bad_size(self):
        # Four initial bytes followed by a four-byte back reference at distance 1.
        block = bytes([21]) + b'ABCD' + b'\x60\0\x11\0\0'
        hdr = ss.UE3_TAG + struct.pack('<HH', 864, 2) + b'summary.'
        def package(n):
            return hdr + ss.UE3_TAG + struct.pack('<5I', max(64, n), len(block), n, len(block), n) + block
        with mock.patch.object(ss, 'oodle', side_effect=AssertionError('unexpected Oodle request')):
            self.assertEqual(ss.ue3_body(package(8), 'block.upk'), hdr + b'ABCDDDDD')
            with self.assertRaisesRegex(SystemExit, 'LZO1X'): ss.ue3_body(package(9), 'block.upk')
            with self.assertRaisesRegex(SystemExit, 'LZO1X'): ss.ue3_body(package(1 << 29), 'block.upk')

    def test_oodle_with_coincidental_lzo_suffix(self):
        blob, expected = encoded('lzo', False)
        data = b'\x8c\x0a' + b'X' * (len(blob) - 16 - 24 - 5) + b'\x11\0\0'
        with mock.patch.object(ss, 'oodle', return_value=expected[16:]) as decoder:
            self.assertEqual(ss.ue3_body(blob[:40] + data, 'legacy.upk'), expected)
            decoder.assert_called_once_with(data, len(expected) - 16)

    def test_truncated_blocks_cannot_be_cached(self):
        for codec in ('lzo', 'lz4'):
            for whole in (False, True):
                with self.subTest(codec=codec, whole=whole), contextlib.ExitStack() as stack:
                    case = inc.SplitShaders()
                    case.setUp()
                    stack.callback(case.doCleanups)
                    g = case.own()
                    archive = case.ex / 'RomFS/data.xxx'
                    binary, _ = encoded(codec, whole)
                    archive.write_bytes(binary[:-1])
                    def split(*args, **kwargs):
                        ss.scan_file((str(archive), archive.name))
                        case.split(*args, **kwargs)
                    stack.enter_context(mock.patch.object(nsp, 'run', split))
                    stack.enter_context(mock.patch.object(nsp, 'ALLOW_DAMAGED', True))
                    with self.assertRaisesRegex(SystemExit, 'outside|truncated'): case.go(g)
                    self.assertFalse(case.pkg.with_suffix('.key').exists())
                    self.assertFalse(case.pkg.with_suffix('.outputs.key').exists())
                    self.assertFalse(case.pkg.exists())
                    archive.write_bytes(binary)
                    result = case.go(g)
                    self.assertEqual(case.go(g), result)
                    self.assertEqual(case.splits, 1)


class Defaults(unittest.TestCase):
    def test_changed_coalesced_ini_with_same_size_and_mtime(self):
        with tempfile.TemporaryDirectory() as temp, mock.patch.object(nsp, 'say'):
            repo = Path(temp)
            source = repo / 'source'
            (source / 'Config').mkdir(parents=True)
            (source / 'Config/other').write_bytes(b'other')
            image = repo / 'RomFS.img'
            nsp.romfs_image.pack(source, image)
            original = image.read_bytes()
            title = 0x010000000000AAAA
            ini = repo / f'dm/games/{title:016X}/romfs_defaults/Config/Coalesced.ini'
            ini.parent.mkdir(parents=True)
            ini.write_bytes(b'limit=30')
            times = ini.stat()
            def go():
                packed = nsp.packed_romfs(repo, repo, title)
                self.assertEqual((packed / 'Config/other').read_bytes(), b'other')
                return (packed / 'Config/Coalesced.ini').read_bytes()
            with mock.patch.object(nsp.romfs_image, 'pack', side_effect=AssertionError('base image repacked')):
                self.assertEqual(go(), b'limit=30')
                ini.write_bytes(b'limit=60')
                os.utime(ini, ns=(times.st_atime_ns, times.st_mtime_ns))
                self.assertEqual((ini.stat().st_size, ini.stat().st_mtime_ns), (times.st_size, times.st_mtime_ns))
                self.assertEqual(go(), b'limit=60')
                with mock.patch.object(nsp.pack_dump, 'clone', side_effect=AssertionError('overlay cache missed')):
                    self.assertEqual(go(), b'limit=60')
            self.assertEqual(image.read_bytes(), original)


if __name__ == '__main__':
    unittest.main()
