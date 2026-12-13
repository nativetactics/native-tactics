"""Run without modifying TREE. python3 -IB test_spv_inventory.py TREE [--trial]."""
import argparse, importlib.util, json, os, subprocess, sys, tempfile
from pathlib import Path
p=argparse.ArgumentParser()
p.add_argument('tree',type=Path)
p.add_argument('--trial',action='store_true')
o=p.parse_args()
here=Path(__file__).resolve().parent
tree=o.tree.resolve()
module=Path('dm/gfx/tools/dmsh_chain.py')
test=Path('dm/tools/tests/test_mac_metal.py')
spv=Path('dm/third_party/ryujinx/src/Spv.Generator')
def load(root):
    spec=importlib.util.spec_from_file_location('dmsh_chain_fixture', root/module)
    mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
    return mod
def check(root):
    env=dict(os.environ,TMPDIR=str(root),HOME=str(root))
    for k in ['DMSH_SCONST','XLATE_DEBUG','XLATE_REDUCED']:env.pop(k,None)
    def cli(*args):
        return subprocess.check_output([sys.executable,'-IB',str(root/module),*args],text=True,env=env,cwd=root).strip()
    print('xlate-source-sha',cli('--xlate-source-sha'),'DMSH_CHAIN',cli())
    r=subprocess.run([sys.executable,'-IB',str(root/test)],env=env,cwd=root,text=True,capture_output=True)
    print('test_mac_metal.py', r.returncode, *[x for x in r.stderr.splitlines() if x.startswith(('FAIL','Ran ','OK','ERROR','First differing'))])
    return r.returncode
def write(p,b):
    p.parent.mkdir(parents=True,exist_ok=True)
    p.write_bytes(b)
def link(src,dst):
    dst.parent.mkdir(parents=True,exist_ok=True)
    dst.symlink_to(src)
def populate(root,code):
    write(root/module,code.encode())
    write(root/test,(tree/test).read_bytes())
    for name in ('third_party','mac'):
        link(tree/'dm'/name,root/'dm'/name)
    link(tree/'dm/gfx/tools/dmsh_xlate',root/'dm/gfx/tools/dmsh_xlate')
    for f in load(tree).FILES:
        target=(root/'dm/gfx'/f)
        if not target.exists():link((tree/'dm/gfx'/f).resolve(),target)
def synthetic(root,code):
    write(root/module,code.encode())
    standalone=load(root)
    assert standalone.FILES==load(tree).FILES
    all_paths={f for f in standalone.FILES if '/Spv.Generator/' in f}
    print('standalone inventory',len(standalone.FILES),'required Spv.Generator',len(all_paths))
    assert len(all_paths)==17
    for f in standalone.FILES:
        if f!='tools/dmsh_chain.py':write(root/'dm/gfx'/f,b'fixture')
    for f in ['Program.cs','dmsh_xlate.csproj']:write(root/'dm/gfx/tools/dmsh_xlate'/f,b'fixture')
    def sums():
        m=load(root)
        return m.version(),m.xlate_source_sha()
    normal=sums()
    for path in all_paths:
        target=root/'dm/gfx'/path
        target.unlink()
        try:load(root).version()
        except FileNotFoundError as e:assert Path(e.filename)==target
        else:raise AssertionError(path)
        target.write_bytes(b'fixture')
    for name in ('new.cs','extra/nested.csproj','shaders/test.glsl','api.props','obj/a.cs','bin/a.cs','._x.cs','.build/p.cs','a.txt'):
        path=root/spv/name
        write(path,b'new')
        changed=not name.startswith(('obj/','bin/','.','a.txt'))
        assert tuple(a!=b for a,b in zip(sums(),normal))==(changed,changed),name
        path.unlink()
    assert sums()==normal
    print('PASS 17 missing, 4 detected and 5 ignored additions on fresh import, restored both digests')
with tempfile.TemporaryDirectory(prefix="nt-test-") as tmp:
    root=Path(tmp)
    code=(tree/module).read_text()
    populate(root,code)
    if o.trial:
        print('before')
        assert check(root)==1
        patch=json.loads((here.parent/'patches/99zzzz_spv_inventory.json').read_text())
        for item in patch['replacements']:
            assert code.count(item['old'])==1
            code=code.replace(item['old'],item['new'])
        (root/module).write_text(code)
        print('after')
    assert check(root)==0
    assert load(root).FILES==load(tree).FILES
    synthetic(root/'synthetic',code)
