"""python3 -IB test_raw_shader_slots.py TREE [--trial]; no actual game files required."""
import argparse,struct,sys,types,json,os
from pathlib import Path
args=argparse.ArgumentParser()
args.add_argument('tree',type=Path)
args.add_argument('--trial',action='store_true',help='apply local manifest in memory only')
opts=args.parse_args()
src=opts.tree.resolve()/'dm/gfx'
sys.path[:0]=[str(src/'tools'),str(src/'tests')]
os.environ["DM_GAME"]="010015100B514000"
if opts.trial:
    manifest=json.loads((Path(__file__).resolve().parents[1]/'patches/99zzz_raw_shader_slots.json').read_text())
    path=opts.tree.resolve()/manifest['file']
    body=path.read_text()
    for change in manifest['replacements']:
        assert body.count(change['old'])==1
        body=body.replace(change['old'],change['new'])
    module=types.ModuleType('shader_split')
    module.__file__=str(path)
    sys.modules['shader_split']=module
    exec(compile(body,str(path),'exec'),vars(module))
from test_vbf import program,split
def image(relr=(),tail=b''):
    module=bytearray(0x4000)
    struct.pack_into('<I',module,4,0x40)
    struct.pack_into('<4si',module,0x40,b'MOD0',0x10)
    struct.pack_into('<4Q',module,0x50,36,0x200,35,len(relr)*8)
    for i,x in enumerate(relr):
        struct.pack_into('<Q',module,0x200+i*8,x)
    v=program('vs')
    module[0x803:0x803+len(v)]=v
    module[len(module)-len(tail):]=tail
    struct.pack_into('<3Q',module,0x2100,1,2,3)
    return bytes(module)
def run():
    baseline=split.raw_shaders(image(),'main')
    assert [x[1] for x in baseline]==['vs']
    failures=0
    cases=[('control',image((0x2100,7)),{0x2100:1,0x2108:2,0x2110:3}),
           ('ctl',image(tail=split.CTL_MAGIC),{}),('bnsh',image(tail=b'BNSH'+bytes(8)),{}),
           ('bss',image((0x9000,)),{}),('bitmap',image((0x3ff8,3)),{0x3ff8:0}),
           ('bss-then-valid',image((0x9000,3,0x2100,5)),{0x2100:1,0x2110:3}),
           ('edge',image((0x3ff0,7)),{0x3ff0:0,0x3ff8:0})]
    for case,d,expect in cases:
        try:
            assert split.raw_shaders(d,'main')==baseline
            assert split.rel_targets(d)==expect
            print(case,'PASS same VS and exact relocation set')
        except (struct.error,AssertionError) as e:
            failures+=1
            print(case,'FAIL',str(e))
    return failures
if __name__=='__main__': sys.exit(run())
