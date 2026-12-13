"""Reproduce overlapping binary publications with two suspended/resumed operations.
Interleave on a single thread to force the same PID and TID, without a compiler.
"""
from pathlib import Path
import contextlib, hashlib, os, subprocess, sys, tempfile, types, unittest
from unittest import mock

import ast
import shutil
import time

root = Path(sys.argv.pop(1)).resolve() / 'dm'
src = root / 'gfx/tools/dmsh_mtlcache.py'


def extract(path, names):
    code = ast.parse(path.read_bytes(), str(path))
    code.body = [f for f in code.body if isinstance(f,(ast.FunctionDef,ast.ClassDef)) and f.name in names]
    env = dict(os=os, shutil=shutil, time=time, sys=sys, threading=__import__('threading'))
    exec(compile(code, str(path), 'exec'), env)
    return env


cache = extract(root / 'tools/shader_cache.py', {'_Files','_nt_cache_dir'})
build = extract(root / 'gfx/tools/dmsh_build.py', {'sweep_work'})
mtl = types.ModuleType('mtl')
mtl.__file__ = str(src)
with mock.patch.dict(sys.modules, {k: types.ModuleType(k) for k in ['romfs','shader_cache','shader_lib']}):
    with mock.patch.object(sys, 'path', sys.path.copy()):
        exec(compile(src.read_bytes(), str(src), 'exec'), vars(mtl))
mtl.compiler_id = lambda sdk: 'test-' + sdk



class Store(dict):
    batch = lambda self: contextlib.nullcontext()
    def has(self,key): return key in self
    def to_file(self,key,path):
        if not self.has(key): return False
        Path(path).write_bytes(self[key])
        return True
    def put_file(self,key,path): self[key] = Path(path).read_bytes()
    def put(self,key,data): self[key] = data


def blob(target, which):
    return b'MTLB\x00' + target.encode() + b':' + bytes([which])*127 + b'|SIDE'+bytes([which])


class Race(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = Path(tmp.name)
        self.libs = [str(self.d/name) for name in ['out.metallib','out_x.metallib']]
        self.src = [str(self.d/(str(i)+'.metal')) for i in [1,2]]
        for i,s in enumerate(self.src,1): Path(s).write_bytes(bytes([i]))
        for dst in self.libs: Path(dst).write_bytes(b'old')
        self.originals = set(self.d.iterdir())
        self.store = Store()
        self.airs, self.outs = [], []
        self.after_air = None
        self.inject_failure = False
        def compiler(target):
            def run(msl, air, lib):
                self.airs.append(str(air))
                self.outs.append(str(lib))
                self.assertTrue(str(air).endswith('.air'))
                Path(air).write_bytes(Path(msl).read_bytes())
                if self.after_air:
                    cb, self.after_air = self.after_air, None
                    cb()
                data = blob(target,Path(air).read_bytes()[0])
                Path(lib).write_bytes(data if not self.inject_failure else b'partial')
                if self.inject_failure: raise subprocess.CalledProcessError(1,'fake')
            return run
        self.targets = {'mac':('macosx','mac-record',compiler('mac')), 'ios':('iphoneos','ios-record',compiler('ios'))}
        self.cache = mtl.Cache(self.store,self.targets,str(self.d))

    def publish(self,i,split=False,target='mac'):
        if split:
            self.cache.compile_split(target,self.src[i],self.libs,lambda raw: raw.split(b'|'))
        else:
            self.cache.compile(target,self.src[i],self.libs[0])

    def overlap(self,action,after,final):
        # At a precise point in the first publication, let a rival finish its own.
        triggered = []
        replace = os.replace
        def x(a,b):
            if str(b)!=final: return replace(a,b)
            if triggered: return replace(a,b)
            triggered.append(True)
            if after: replace(a,b)
            action(1)
            if not after: replace(a,b)
        with mock.patch.object(os,'replace',x):
            action(0)
        self.assertTrue(triggered, "publication barrier was not reached")

    def test_clone(self):
        mtl._clonefile = None  # force non-APFS copy path
        self.overlap(lambda i:mtl.clone(self.src[i],self.libs[0]),False,self.libs[0])
        self.assertEqual(Path(self.libs[0]).read_bytes(),bytes([1]))

    def test_air(self):
        self.after_air = lambda:self.cache.compile('mac',self.src[1],self.libs[1])
        self.publish(0)
        self.assertEqual(len(set(self.airs)),2)
        self.assertEqual(Path(self.libs[0]).read_bytes(),blob('mac',1))

    def test_publish(self):
        self.overlap(self.publish,False,self.libs[0])
        self.assertEqual(len(set(self.outs)),2)
        self.assertEqual(Path(self.libs[0]).read_bytes(),blob('mac',1))

    def digest(self,split):
        self.overlap(lambda i:self.publish(i,split),True,self.libs[int(split)])
        for i in (1,2):
            key = self.cache.path('mac',bytes([i]))
            pieces=blob('mac',i).split(b'|') if split else [blob('mac',i)]
            self.assertEqual(self.store[key],pieces[0])
            if split:self.assertEqual(self.store[key[:-9]+'_x.metallib'],pieces[1])
        self.assertEqual(set(self.d.iterdir()),self.originals)

    def test_split_control(self):
        self.publish(0,True)
        self.publish(0,True)
        key=self.cache.path('mac',bytes([1]))
        self.assertEqual(self.store[key[:-9]+'_x.metallib'],blob('mac',1).split(b'|')[1])
        self.assertEqual([Path(p).read_bytes() for p in self.libs],blob('mac',1).split(b'|'))
        self.assertEqual(self.cache.stats['mac','reused'],1)

    def test_digest(self): self.digest(False)
    def test_split_digest(self): self.digest(True)

    def failure(self,split):
        self.inject_failure=True
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish(0,split)
        self.assertFalse(self.store)
        for dst in self.libs:self.assertEqual(Path(dst).read_bytes(),b'old')
        self.assertEqual(set(self.d.iterdir()), self.originals)

    def test_failure(self): self.failure(False)
    def test_split_failure(self): self.failure(True)

    def test_control(self):
        for target in ['mac','ios']:
            self.publish(0,target=target)
            self.publish(0,target=target)
            _,record,_=self.targets[target]
            sdk=self.targets[target][0]
            ident=hashlib.sha256(mtl.FORMAT+b'\0'+record.encode()+b'\0test-'+sdk.encode()).digest()
            key=hashlib.sha256(ident+b'\0\x01').hexdigest()
            self.assertEqual(self.store[f'metallib/{target}/{key}.metallib'],blob(target,1))
            self.assertEqual(self.cache.stats[target,'reused'],1)
            self.assertEqual(self.cache.stats[target,'compiled'],1)
        self.assertEqual(set(self.d.iterdir()),self.originals)

    def test_pruned_piece(self):
        self.publish(0,True)
        for out in self.libs: Path(out).write_bytes(b'old')
        key=self.cache.path('mac',bytes([1]))
        side=key[:-9]+'_x.metallib'
        self.assertIn(side,self.store)
        # Disappear after probing, before the actual read. Both APIs report a miss.
        oldread=self.store.to_file
        oldget=self.store.get
        def vanish(k):
            if k==side:self.store.pop(k,None)
        def read(k,path):
            vanish(k)
            return oldread(k,path)
        def get(k):
            vanish(k)
            return oldget(k)
        with mock.patch.object(self.store,'to_file',read),mock.patch.object(self.store,'get',get):
            self.publish(0,True)
        self.assertEqual(self.cache.stats['mac','reused'],0)
        self.assertEqual(self.cache.stats['mac','compiled'],2)
        self.assertEqual([Path(p).read_bytes() for p in self.libs],blob('mac',1).split(b'|'))
        self.assertEqual(self.store[side],Path(self.libs[1]).read_bytes())

    def test_clone_interrupted(self):
        def partial(src,dst):
            Path(dst).write_bytes(b'partial')
            raise OSError('simulated full volume')
        with mock.patch.object(mtl,'_clonefile',None),mock.patch.object(mtl.shutil,'copyfile',partial):
            with self.assertRaises(OSError):
                mtl.clone(self.src[0],self.libs[0])
        self.assertEqual(Path(self.libs[0]).read_bytes(),b'old')
        self.assertEqual(set(self.d.iterdir()), self.originals)

    def test_binary_restore(self):
        class Bytes(cache['_Files']):
            def get(self,name):
                return name.encode('ascii') if name else None
        store=Bytes()
        self.assertFalse(store.to_file('',self.libs[0]))
        self.overlap(lambda i:store.to_file(str(i),self.libs[0]),False,self.libs[0])
        self.assertEqual(Path(self.libs[0]).read_bytes(),b'0')
        self.assertEqual(set(self.d.iterdir()), self.originals)

    def test_binary_replace_failed(self):
        class Bytes(cache['_Files']):
            def get(self,name):return b'new'
        with mock.patch.object(os,'replace',side_effect=OSError('simulated')):
            with self.assertRaises(OSError):
                Bytes().to_file('key',self.libs[0])
        self.assertEqual(Path(self.libs[0]).read_bytes(),b'old')
        self.assertEqual(set(self.d.iterdir()), self.originals)

    def test_sweep(self):
        for kind in ('apfs','smbfs','nfs','afpfs','webdav','macfuse','osxfuse',''):
            with self.subTest(kind=kind):
                child=self.d/'dmsh_live'
                child.mkdir(exist_ok=True)
                (child/'pid').write_text('123456')
                # A PID on a different Mac cannot be looked up locally.
                volumes=types.SimpleNamespace(fs_type=lambda _:kind)
                build['shader_cache']=types.SimpleNamespace(vol_space=volumes)
                with mock.patch.object(os,'kill',side_effect=ProcessLookupError) as lookup, mock.patch.object(sys,'platform','darwin'):
                    build['sweep_work'](str(self.d))
                self.assertEqual(lookup.call_count, int(kind=='apfs'))
                self.assertEqual(child.exists(),kind!='apfs')
        # Preserve local work while the original owner is alive.
        build['shader_cache']=types.SimpleNamespace(vol_space=types.SimpleNamespace(fs_type=lambda _:'apfs'))
        with mock.patch.object(os,'kill',return_value=None): build['sweep_work'](str(self.d))
        self.assertTrue(child.exists())

    def test_directory_lag(self):
        other=self.d/'db'
        other.mkdir()
        collisions=FileExistsError(17,'lag')
        with mock.patch.object(os,'makedirs',side_effect=collisions), \
             mock.patch.object(os,'stat',side_effect=[FileNotFoundError(),other.stat()]):
            cache['_nt_cache_dir'](str(other))

    def test_directory_conflict(self):
        with self.assertRaises(FileExistsError):
            cache['_nt_cache_dir'](self.libs[0])
        self.assertEqual(Path(self.libs[0]).read_bytes(),b'old')


if __name__=='__main__': unittest.main(verbosity=2)
