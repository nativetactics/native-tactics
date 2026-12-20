"""Synthetic repeat-build regression. Run with the path to the applied engine only."""
import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch, Mock

REPO = Path(sys.argv.pop(1) if len(sys.argv)>1 and not sys.argv[1].startswith('-')
            else os.environ.get('NT_HOST_SOURCE','.')).resolve(strict=True)
sys.path.insert(0, str(REPO / 'dm/tools'))
spec = importlib.util.spec_from_file_location('build_ipa_from_nsp', REPO / 'scripts/build_ipa_from_nsp.py')
nsp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(nsp)
APP = 0x0100000000020000
TID = APP + 0x1007
STAMP = 1_666_000_000_000_000_000


class Origin(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.calls = []
        self.after = None
        self.work = self.root / 'work'
        self.work.mkdir()
        self.base = self.root / 'base.nsp'
        self.base.write_bytes(b'base')
        self.p = self.package('DLC-A', b'A')
        for change in (patch.object(nsp, 'run', self.decode), patch.object(nsp, 'say', Mock()),
                       patch.object(nsp, 'PROG', Mock()), patch.object(nsp, 'is_package', lambda p: True),
                       patch.object(nsp, 'nx_extract_source_sha', lambda r: 'test')):
            change.start()
            self.addCleanup(change.stop)

    def decode(self, args, log):
        _, _, action, src, dst, kind, tid = args
        self.assertEqual((action, kind), ('--aoc', '--romfs-image'))
        self.assertEqual(dst, self.work / 'aoc.partial' / f'{int(tid,16)-APP-0x1000}.img')
        self.calls.append(src)
        dst.parent.mkdir(exist_ok=True)
        dst.write_bytes(src.read_bytes())
        if self.after:
            self.after()

    def package(self, folder, data, name='add.nsp'):
        p = self.root / folder / name
        p.parent.mkdir(exist_ok=True)
        p.write_bytes(data)
        os.utime(p, ns=(STAMP, STAMP))
        return p

    def scan(self, versions):
        meta = {self.base:[('Application',APP,0)]}
        meta.update({p:[('AddOnContent',TID,v)] for p,v in versions})
        app, family = nsp.scan_nsps(self.root, lambda paths: {p:meta[p] for p in paths})
        self.assertEqual(app, APP)
        self.assertCountEqual(family['dlc'],[(TID,v,p) for p,v in versions])
        return family['dlc']

    def build(self, rows, app=APP):
        return nsp.extract_aoc(None, None, REPO, self.work, app, {'dlc':rows}, self.work)

    def check(self, data, count, rows=None, app=APP):
        dst = self.build(rows or [(TID,1,self.p)], app)
        self.assertEqual((dst / '7.img').read_bytes(),data)
        self.assertEqual(len(self.calls), count)
        marker = (self.work / 'aoc.key').read_bytes()
        self.assertNotIn(os.fsencode(self.root), marker)
        self.assertNotIn(self.p.name.encode(),marker)

    def test_scanner_selects_newer_package_in_other_folder(self):
        self.check(b'A',1,self.scan([(self.p,1)]))
        q = self.package('DLC-B', b'B')
        rows = self.scan([(self.p,1),(q,2)])
        self.check(b'B',2,rows)
        self.check(b'B',2,rows[::-1])

    def test_same_version_other_folder(self):
        self.check(b'A',1)
        self.check(b'B',2,[(TID,1,self.package('DLC-B',b'B'))])

    def test_version_only(self):
        self.check(b'A',1)
        self.check(b'A',2,[(TID,2,self.p)])

    def test_same_path_same_mtime_coarse_fs(self):
        with patch.object(nsp.romfs_image,'file_identity',return_value=[1,1,STAMP,STAMP]):
            self.check(b'A',1)
            self.package('DLC-A',b'B')
            self.check(b'B',2)

    def test_large_package_metadata_and_atomic_replacement(self):
        a,b = b'A'*(2<<20), b'B'*(2<<20)
        self.package('DLC-A',a)
        with patch.object(nsp,'_nt_input_digest',side_effect=AssertionError('bulk read')):
            self.check(a,1)
            self.check(a,1)
            self.package('DLC-B',b).replace(self.p)
            self.check(b,2)

    def test_alias_skips_extraction(self):
        alias = self.root / 'alias'
        alias.symlink_to(self.p.parent,target_is_directory=True)
        self.check(b'A',1)
        self.check(b'A',1,[(TID,1,alias/self.p.name)])

    def test_changed_during_extraction_keeps_previous_tree(self):
        self.check(b'A',1)
        self.package('DLC-A',b'B')
        self.after = lambda: self.package('DLC-A',b'C')
        with self.assertRaises(nsp.BuildError):
            self.build([(TID,1,self.p)])
        self.assertEqual((self.work/'aoc/7.img').read_bytes(),b'A')
        self.assertFalse((self.work/'aoc.key').exists())
        self.after = None
        self.check(b'C',3)

    def test_changed_during_reuse(self):
        self.check(b'A',1)
        def invalidate(path, key):
            self.package('DLC-A',b'C')
            return 'reused'
        with patch.object(nsp,'reused',side_effect=invalidate):
            with self.assertRaises(nsp.BuildError):
                self.build([(TID,1,self.p)])
        self.check(b'C',2)

    def test_subprogram_and_removal(self):
        self.check(b'A',1,app=APP+1)
        self.check(b'A',1,app=APP+2)
        self.assertIsNone(self.build([]))
        self.assertFalse((self.work/'aoc').exists())
        self.assertFalse((self.work/'aoc.key').exists())

    def test_merged_package_and_removed_index(self):
        rows = [(TID,1,self.p),(TID+1,1,self.p)]
        self.check(b'A',2,rows)
        self.assertTrue((self.work/'aoc/8.img').exists())
        self.check(b'A',3)
        self.assertFalse((self.work/'aoc/8.img').exists())

    def test_old_marker_is_invalidated_only_once(self):
        self.check(b'A',1)
        legacy = nsp.extraction_key(REPO, 'dlc', [self.p], [TID])
        old = nsp.fingerprint(legacy,('stat',self.work/'aoc'))
        (self.work/'aoc.key').write_text(old+'\n1 DLC\n')
        self.check(b'A',2)
        self.check(b'A',2)

    def test_alias_prefix_changes_only(self):
        stub = self.root / '2-add.nsp'
        stub.symlink_to(self.p)
        self.check(b'A',1)
        self.check(b'A',1,[(TID,1,stub)])

    def test_flattened_siblings_in_separate_folders(self):
        tmp = self.root / 'launcher'
        tmp.mkdir()
        names = {tmp/'base.nsp':(self.base,'Application',APP),
                 tmp/'add.nsp':(self.p,'AddOnContent',TID),
                 tmp/'add.nsz':(self.package('DLC-B',b'B','add.nsz'),'AddOnContent',TID+1)}
        for path,(target,_,_) in names.items():
            path.symlink_to(target)
        _, fam = nsp.scan_nsps(tmp,lambda paths:{p:[(*names[p][1:],0)] for p in paths})
        self.assertCountEqual([row[0] for row in fam['dlc']],[TID,TID+1])

    def test_real_siblings_in_one_folder(self):
        tmp = self.root / 'launcher'
        tmp.mkdir()
        names = {tmp/'base.nsp':(self.base,'Application',APP),
                 tmp/'2-add.nsp':(self.p,'AddOnContent',TID),
                 tmp/'add.nsz':(self.package('DLC-A',b'B','add.nsz'),'AddOnContent',TID)}
        for path,(target,_,_) in names.items():
            path.symlink_to(target)
        _, fam = nsp.scan_nsps(tmp,lambda paths:{p:[(*names[p][1:],0)] for p in paths})
        self.assertEqual(fam['dlc'],[(TID,0,tmp/'2-add.nsp')])

    def convert_pair(self, extension):
        keys = self.root/'empty'
        keys.touch()
        tmp = self.root/'launcher'
        tmp.mkdir()
        first = self.package('one',b'A','same'+extension)
        second = self.package('two',b'B','same'+extension)
        a = tmp/first.name
        b = tmp/('2-'+second.name)
        a.symlink_to(first)
        b.symlink_to(second)
        before = [nsp.romfs_image.file_identity(p) for p in (a,b)]
        runs = []
        def fake(cmd, log, **kwargs):
            if '-D' not in cmd:
                return self.decode(cmd,log)
            raw = Path(cmd[-1]).resolve()
            self.assertEqual(raw.suffix,extension.lower())
            out = Path(cmd[cmd.index('-o')+1])/(raw.stem+nsp.COMPRESSED[raw.suffix])
            out.write_bytes(raw.read_bytes())
            runs.append(raw.name)
        family = {'dlc':[(TID,1,a),(TID+1,1,b)]}
        with patch.object(nsp,'nsz_command',return_value=[sys.executable]), patch.object(nsp,'run',side_effect=fake):
            for _ in range(2):
                decoder = nsp.NszDecompressor(self.work,keys,{})
                try:
                    dst = nsp.extract_aoc(None,None,REPO,self.work,APP,family,self.work,nsz=decoder)
                    self.assertEqual([(dst/(str(i)+'.img')).read_bytes() for i in (7,8)], [b'A',b'B'])
                finally:
                    decoder.close()
                self.assertEqual(len(runs),2)
                self.assertEqual(before,[nsp.romfs_image.file_identity(p) for p in (a,b)])
                self.assertFalse((self.work/'nsp.partial').exists())

    def test_lowercase_duplicated_input_names(self):
        self.convert_pair('.nsz')

    def test_uppercase_source_not_modified(self):
        self.convert_pair('.NSZ')

    def test_uppercase_copy_fallback(self):
        with patch.object(nsp.ctypes,'CDLL',side_effect=OSError('unavailable')):
            self.convert_pair('.XCZ')


if __name__ == '__main__':
    unittest.main()
