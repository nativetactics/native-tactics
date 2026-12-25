"""No compiler, SDK or game. Run with python3 -B test_shader_helper_timeout.py /path/to/derived."""
import ast, json, os, shlex, subprocess, sys, tempfile, types, unittest
from pathlib import Path
from unittest import mock

here = Path(__file__).resolve().parent
if len(sys.argv)<2 or sys.argv[1].startswith('-'):
    raise SystemExit("usage: python3 -B test_shader_helper_timeout.py /path/to/derived")
repo = Path(sys.argv.pop(1)).resolve()
def source(rel):
    return (repo/rel).read_text()

def module(name, rel):
    m = types.ModuleType(name)
    m.__file__ = str(repo/rel)
    exec(compile(source(rel), m.__file__, 'exec'), vars(m))
    return m

nsp = module('nsp', 'scripts/build_ipa_from_nsp.py')
pch = module('dmsh_pch', 'dm/gfx/tools/dmsh_pch.py')
# Use the actual thread-pool translation path. The rest of the script runs compilers at import.
program = source('dm/gfx/tools/dmsh_build.py')
translate = '\n'.join(ast.get_source_segment(program, f) for f in ast.parse(program).body
                      if isinstance(f, ast.FunctionDef) and f.name in ('translate','xlate_errors'))
driver = '''import concurrent.futures as cf, json, os, re, sys, tempfile, dmsh_pch
from pathlib import Path
sys.path.insert(0, os.environ['LIBS'])
import shader_lib
out = Path(sys.argv[2])
image = out/'b-TEST.img'
loose = out/'b-TEST'
assert not image.exists() and not loose.exists()
out.mkdir(parents=True, exist_ok=True)
XLATE, w, NJ = os.environ['XLATE'], os.environ['WORK'], 1
XLATE_CACHE = None
cache_hits = set()
jobs, c1s, xerr, loc = {}, {}, {}, {'a':[0]}
def job_for(*args): return {}, 0
def rec_of(k): return 0, 0
''' + translate + '''
for _ in range(4): translate(['a'])
shader_lib.write({'k_b.metallib': b'new', 'inputs.tsv': b'inputs\\tnew\\n'}, str(image))
print('shaders 4: ok 4')
'''
helper = '''import os, sys, time
from pathlib import Path
base = Path(os.environ['WORK'])
with (base/'started').open('a') as f: print(os.getpid(), file=f)
if os.environ['MODE']=='stuck':
    (base/'b-TEST.img.part').write_bytes(b'unfinished')
    (base/'b-TEST').mkdir()
    (base/'b-TEST'/'inputs.tsv').write_bytes(b'broken')
    (base/'b-TEST.img').write_bytes(b'broken')
    time.sleep(8)
# Total sleep exceeds the 1s per-helper limit, with headroom for process startup.
else: time.sleep(0.325)
with (base/'done').open('a') as f: print(os.getpid(), file=f)
'''

class Timeout(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.t = t = Path(tmp.name)
        self.sh = t/'sh'
        self.logs = t/'logs'
        self.out = self.sh/'cache'
        self.out.mkdir(parents=True)
        self.helper = t/'custom-translator'
        # The managed Python path can contain spaces. A shebang cannot quote them.
        fixture = t/'translator_fixture.py'
        fixture.write_text(helper)
        self.helper.write_text('#!/bin/sh\nexec ' + shlex.join([sys.executable, str(fixture)]) + ' "$@"\n')
        self.helper.chmod(0o700)
        tools = t/'dm/gfx/tools'
        tools.mkdir(parents=True)
        (tools/'dmsh_pch.py').write_text(source('dm/gfx/tools/dmsh_pch.py'))
        (tools/'own_compilers.py').write_text(driver)
        self.g = types.SimpleNamespace(id='0100',dir=t,table=lambda n: t/n)
        self.image = self.out/'b-TEST.img'
        nsp.shader_lib.write({'k_b.metallib':b'good', 'inputs.tsv':b'inputs\tgood\n'}, str(self.image))
        self.old = self.image.read_bytes()
        (self.sh/'mac-b-TEST.key').write_text('old')
        self.patches = mock.patch.multiple(nsp, PROG=mock.Mock(), say=mock.Mock(),
            chain_of=lambda r:'TEST', chain_tables=mock.Mock(return_value=True), stale_shaders=mock.Mock(return_value=None),
            shader_regressions=mock.Mock(), prune_stale_chains=mock.Mock(), prune_shader_cache=mock.Mock())
        self.patches.start()
        self.addCleanup(self.patches.stop)

    def build(self, mode, seen=None, mac=True):
        env = dict(PATH=os.environ['PATH'], WORK=str(self.out), MODE=mode, LIBS=str(repo/'dm/tools'),
                   DMSH_XLATE_TIMEOUT='1', PYTHONDONTWRITEBYTECODE='1')
        try:
            nsp.build_shaders(sys.executable, self.t, self.sh, self.helper, env, self.logs, self.g, mac=mac, seen=seen)
        except nsp.BuildError as exc:
            log = self.logs/'dmsh_build.log'
            if log.is_file() and hasattr(exc, 'add_note'):
                exc.add_note(log.read_text(errors='replace')[-1600:])
            raise
        return (nsp.shader_lib.view(self.out/'b-TEST')/'k_b.metallib').read_bytes()

    def test_slow_package(self):
        self.assertEqual(self.build('slow'), b'new')
        self.assertEqual(len((self.out/'done').read_text().splitlines()), 4)
        self.assertFalse(list(self.sh.glob('.shader-rebuild-*')))

    def test_stalled_helper(self):
        with self.assertRaises(nsp.BuildError): self.build('stuck')
        self.assertIn('[RED] custom-translator timed out after 1s', (self.logs/'dmsh_build.log').read_text())
        self.assertTrue((self.out/'started').exists())
        self.assertFalse((self.out/'done').exists())
        self.assertEqual(self.image.read_bytes(), self.old)
        self.assertFalse((self.sh/'mac-b-TEST.key').exists())
        self.assertFalse((self.out/'b-TEST.img.part').exists())
        self.assertFalse((self.out/'b-TEST').exists())
        self.assertFalse(list(self.sh.glob('.shader-rebuild-*')))
        nsp.shader_regressions.assert_not_called()
        nsp.prune_shader_cache.assert_not_called()
        self.assertEqual(self.build('slow'), b'new')

    def test_limits(self):
        with mock.patch.dict(os.environ, {}, clear=True), mock.patch.object(subprocess,'Popen') as popen:
            proc = popen.return_value
            proc.communicate.return_value = (None,None)
            for name, seconds in [('dmsh_xlate',600),('spirv-cross',600),('metal',None)]:
                pch.spawn_run([name])
                proc.communicate.assert_called_with(None, timeout=seconds)
            for value in ('0','-1','inf','nan','abc','86401'):
                os.environ['DMSH_XLATE_TIMEOUT'] = value
                with self.assertRaisesRegex(RuntimeError,'DMSH_XLATE_TIMEOUT'): pch.spawn_run(['dmsh_xlate'])
            self.assertEqual(popen.call_count,3)
            proc.communicate.side_effect = subprocess.TimeoutExpired('spirv-cross',0.1)
            with self.assertRaises(subprocess.TimeoutExpired): pch.spawn_run(['spirv-cross'],timeout=0.1)
            proc.kill.assert_called_once()
            proc.wait.assert_called()

if __name__ == '__main__': unittest.main(verbosity=2)
