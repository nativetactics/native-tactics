"""Temporary data only. Run with the path to the applied engine as the first argument."""
import importlib.util
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch, Mock

REPO = Path(sys.argv.pop(1) if len(sys.argv)>1 and not sys.argv[1].startswith('-')
            else os.environ.get('NT_HOST_SOURCE','.')).resolve(strict=True)
sys.path.insert(0,str(REPO/'dm/tools'))

def script(name):
    spec = importlib.util.spec_from_file_location(name, REPO/'scripts'/(name+'.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

nsp = script('build_ipa_from_nsp')
dump = script('pack_dump')
FONTS = ('standard.ttf', 'chinese_simplified.ttf', 'chinese_simplified_ext.ttf',
         'chinese_traditional.ttf', 'korean.ttf', 'nintendo_ext.ttf')

def replace_same_stamp(p):
    st = p.stat()
    p.write_bytes(b'!' * st.st_size)
    os.utime(p, ns=(st.st_atime_ns,st.st_mtime_ns))

class Scratch(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
    def use(self, context):
        self.addCleanup(context.stop)
        return context.start()

class FontTest(Scratch):
    def setUp(self):
        super().setUp()
        self.src = self.root/'src.ttf'
        self.src.write_bytes(b'source')
        self.repo = self.root/'repo'
        generators = self.repo/'dm/tools'
        generators.mkdir(parents=True)
        for script in ('make_shared_fonts.py','make_ext_font.py'):
            (generators/script).write_text('generator')
        self.work = self.root/'work'
        self.work.mkdir()
        self.font = self.work/'font'
        self.count = 0
        self.limit = 6
        self.after = None
        self.use(patch.dict(os.environ, STD_FONT=str(self.src)))
        self.use(patch.object(nsp,'PROG',Mock()))
        self.use(patch.object(nsp,'build_mac_host',return_value='no-build'))
        self.use(patch.object(nsp,'run',self.generate))
    def generate(self,cmd,*args,**kwargs):
        self.count += 1
        self.assertEqual(Path(cmd[1]).name, 'make_shared_fonts.py')
        self.assertEqual(Path(cmd[2]).parent,self.work)
        for name in FONTS[:self.limit]:
            (Path(cmd[2])/name).write_text(name+str(self.count))
        if self.after: self.after()
    def build(self):
        self.assertEqual(nsp.mac_host('python',self.repo,self.work,{},self.root,None)[1], self.font)
    def complete(self,i):
        for name in FONTS:
            path = self.font/name
            self.assertFalse(path.is_symlink())
            self.assertEqual(path.read_text(),name+str(i))
    def test_build_once(self):
        self.build()
        self.build()
        self.assertEqual(self.count,1)
        self.complete(1)
    def test_every_font_is_required(self):
        self.build()
        for i,name in enumerate(FONTS,2):
            (self.font/name).unlink()
            self.build()
            self.assertEqual(self.count,i)
            self.complete(i)
    def test_empty_output_is_regenerated(self):
        self.build()
        (self.font/'korean.ttf').write_bytes(b'')
        self.build()
        self.complete(2)
    def test_replacement_at_same_time(self):
        self.build()
        replace_same_stamp(self.font/'nintendo_ext.ttf')
        self.build()
        self.complete(2)
    def test_changed_input_same_size_and_time(self):
        self.build()
        replace_same_stamp(self.src)
        self.build()
        self.complete(2)
    def test_changed_generator(self):
        self.build()
        replace_same_stamp(self.repo/'dm/tools/make_ext_font.py')
        self.build()
        self.complete(2)
    def test_interrupted_generation_preserves_previous(self):
        self.build()
        self.src.write_bytes(b'another')
        self.limit = 2
        def stop(): raise KeyboardInterrupt
        self.after = stop
        with self.assertRaises(KeyboardInterrupt): self.build()
        self.complete(1)
        self.limit, self.after = 6, None
        self.build()
        self.complete(3)
    def test_partial_generation_without_error(self):
        self.build()
        self.src.write_bytes(b'another')
        self.limit = 5
        with self.assertRaises(nsp.BuildError): self.build()
        self.complete(1)
    def test_input_changes_during_generation(self):
        self.build()
        self.src.write_bytes(b'another')
        self.after = lambda: replace_same_stamp(self.src)
        with self.assertRaises(nsp.BuildError): self.build()
        self.complete(1)
    def test_link_does_not_replace_target(self):
        self.build()
        f = self.font/FONTS[0]
        ext = self.root/'external.ttf'
        f.rename(ext)
        f.symlink_to(ext)
        self.build()
        self.assertEqual(ext.read_text(),FONTS[0]+'1')
        self.complete(2)
    def test_key_link_is_never_written_through(self):
        self.build()
        k = self.work/'font.key'
        ext = self.root/'notes'
        ext.write_text('keep')
        k.unlink()
        k.symlink_to(ext)
        self.build()
        self.assertEqual(ext.read_text(),'keep')
        self.assertFalse(k.is_symlink())
        self.complete(2)
    def test_source_in_output_preserved(self):
        self.build()
        with patch.dict(os.environ,STD_FONT=str(self.font/FONTS[1])):
            with self.assertRaises(nsp.BuildError): self.build()
        self.complete(1)
    def test_key_directory_is_preserved(self):
        self.build()
        k = self.work/'font.key'
        k.unlink()
        k.mkdir()
        (k/'owned').write_bytes(b'other')
        with self.assertRaises(nsp.BuildError): self.build()
        self.assertEqual(self.count,1)
        self.assertEqual((k/'owned').read_bytes(),b'other')
        self.complete(1)
    def test_source_in_staging_with_case_alias(self):
        self.build()
        p = self.work/'Font.partial/source'
        p.parent.mkdir()
        if not (self.work/'font.partial').exists(): self.skipTest('case-sensitive filesystem')
        p.write_bytes(b'other')
        with patch.dict(os.environ, STD_FONT=str(p)):
            with self.assertRaises(nsp.BuildError): self.build()
        self.assertEqual(p.read_bytes(),b'other')
        self.complete(1)
    def test_outward_link_inside_staging_is_preserved(self):
        p = self.work/'font.partial/source'
        p.parent.mkdir()
        p.symlink_to(self.src)
        with patch.dict(os.environ, STD_FONT=str(p)):
            with self.assertRaises(nsp.BuildError): self.build()
        self.assertTrue(p.is_symlink())
        self.assertEqual(p.read_bytes(),b'source')

class DumpTest(Scratch):
    def setUp(self):
        super().setUp()
        self.src = self.root/'input'
        self.dst = self.root/'out/ExeFS'
        self.old = self.dst.with_name('ExeFS.old.partial')
        self.tmp = self.dst.with_name('ExeFS.partial')
        self.src.mkdir()
        self.dst.mkdir(parents=True)
        (self.src/'main').write_bytes(b'new')
        (self.dst/'main').write_bytes(b'old')
        self.use(patch.object(dump,'clone',shutil.copy2))
    def run_copy(self):
        dump.exefs(self.src,self.dst)
    def verify_complete(self):
        self.assertEqual((self.dst/'main').read_bytes(),b'new')
        self.assertFalse(self.old.exists() or self.tmp.exists())
        self.assertEqual((self.src/'main').read_bytes(),b'new')
    def test_cached_is_reused(self):
        self.run_copy()
        with patch.object(dump,'clone',side_effect=AssertionError):
            self.run_copy()
        self.verify_complete()
    def test_failed_copy(self):
        with patch.object(dump,'clone',side_effect=OSError('full')):
            with self.assertRaises(OSError): self.run_copy()
        self.assertEqual((self.dst/'main').read_bytes(),b'old')
        self.run_copy()
        self.verify_complete()
    def test_failed_publish_preserves_previous(self):
        rename=Path.rename
        def change(path,target):
            if path==self.tmp: raise OSError('rename failed')
            return rename(path,target)
        with patch.object(Path,'rename',change):
            with self.assertRaises(OSError): self.run_copy()
        self.assertEqual((self.dst/'main').read_bytes(),b'old')
        self.run_copy()
        self.verify_complete()
    def test_interrupted_after_first_move(self):
        rename=Path.rename
        def change(path,target):
            value=rename(path,target)
            if path==self.dst: raise KeyboardInterrupt
            return value
        with patch.object(Path,'rename',change):
            with self.assertRaises(KeyboardInterrupt): self.run_copy()
        self.assertEqual((self.dst/'main').read_bytes(),b'old')
        self.run_copy()
        self.verify_complete()
    def test_crash_after_first_rename(self):
        self.dst.rename(self.old)
        self.tmp.mkdir()
        with patch.object(dump,'clone',side_effect=OSError('full')):
            with self.assertRaises(OSError): self.run_copy()
        self.assertEqual((self.dst/'main').read_bytes(),b'old')
        self.run_copy()
        self.verify_complete()
    def test_crash_after_second_rename(self):
        self.run_copy()
        self.old.mkdir()
        (self.old/'main').write_bytes(b'old')
        self.run_copy()
        self.verify_complete()
    def test_unavailable_restore_keeps_the_old_copy(self):
        rename=Path.rename
        def change(path,target):
            if target==self.dst: raise OSError('busy')
            return rename(path,target)
        with patch.object(Path,'rename',change):
            with self.assertRaisesRegex(dump.Error,'old.partial'): self.run_copy()
        self.assertEqual((self.old/'main').read_bytes(),b'old')
        self.run_copy()
        self.verify_complete()
    def test_linked_result(self):
        linked=self.root/'outside'
        (self.dst/'main').write_bytes(b'new')
        self.dst.rename(linked)
        self.dst.symlink_to(linked)
        self.run_copy()
        self.assertFalse(self.dst.is_symlink())
        self.assertEqual((linked/'main').read_bytes(),b'new')
        self.verify_complete()
    def test_linked_file_is_not_reused(self):
        self.run_copy()
        linked=self.root/'outside'
        (self.dst/'main').rename(linked)
        (self.dst/'main').symlink_to(linked)
        self.run_copy()
        self.assertFalse((self.dst/'main').is_symlink())
        self.assertEqual(linked.read_bytes(),b'new')
        self.verify_complete()
    def test_equal_timestamps_different_content(self):
        self.run_copy()
        self.run_copy()
        replace_same_stamp(self.dst/'main')
        self.run_copy()
        self.verify_complete()
    def test_overlap_refused(self):
        with self.assertRaises(dump.Error): dump.exefs(self.src,self.src)
        self.assertEqual((self.src/'main').read_bytes(),b'new')
    def test_source_links_into_staging(self):
        self.tmp.mkdir()
        data=self.src/'main'
        data.rename(self.tmp/'original')
        data.symlink_to(self.tmp/'original')
        with self.assertRaises(dump.Error): self.run_copy()
        self.assertEqual(data.read_bytes(),b'new')
        self.assertEqual((self.dst/'main').read_bytes(),b'old')
    def test_source_case_alias(self):
        alternate=self.dst.with_name('exefs')
        if not alternate.exists(): self.skipTest('case-sensitive filesystem')
        (self.dst/'.owned').write_bytes(b'keep')
        with self.assertRaises(dump.Error): dump.exefs(alternate,self.dst)
        self.assertEqual((alternate/'.owned').read_bytes(),b'keep')
    def test_source_inside_case_alias(self):
        folder=self.dst.with_name('exefs.partial')
        folder.mkdir()
        if not self.tmp.exists(): self.skipTest('case-sensitive filesystem')
        self.src=folder/'base/exefs'
        self.src.mkdir(parents=True)
        (self.src/'main').write_bytes(b'new')
        with self.assertRaises(dump.Error): self.run_copy()
        self.assertEqual((self.src/'main').read_bytes(),b'new')

if __name__ == '__main__': unittest.main()
