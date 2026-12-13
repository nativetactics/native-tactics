"""Two records, the same NVN2 key and distinct shared layout. Real packer and SQLite Store."""
import argparse, ast, collections, hashlib, json, os, re, struct, sys, tempfile, threading, types
from pathlib import Path
here=Path(__file__).resolve().parent
ap=argparse.ArgumentParser(description=__doc__)
ap.add_argument("tree",type=Path)
ap.add_argument("--patched",action="store_true")
a=ap.parse_args()
tree=a.tree.resolve()
tools=tree/"dm/gfx/tools"
sys.path.insert(0,str(tree/"dm/tools"))
sys.path.insert(0,str(tools))
import shader_cache, dmsh_ampere
from shader_binary import ctl_len, nvn2_ctl, red, CTL_MAGIC
# Same synthetic SM86 program as check.py, with a low address for the cache case.
code=b"".join(struct.pack("<QQ",lo,hi) for lo,hi in (
    (12<<32 | 0x17802,0x000fe20000000f00),(0x0100010000027a02,0x000fe20000000f00),
    (0x0000000201007387,0x000fe20000000800),(0x0000000001037983,0x000fe20000000800),
    (0x00000003ff007388,0x000fe20000000800),(0x000000000000794d,0x000fea0003800000)
)).ljust(256,b"\0")
base=bytearray(0x100)
struct.pack_into("<II",base,0,dmsh_ampere.CTL_MAGIC,dmsh_ampere.CTL_VERSION)
struct.pack_into("<I",base,0x30,len(base))
struct.pack_into("<I",base,0x38,96)
struct.pack_into("<II",base,0x40,0x100,0x100)
base[0x56]=5; base[0xb3]=3
struct.pack_into("<4I",base,0x58,1,1,1,16)
struct.pack_into("<H",base,0xba,0x40)
def edit(offset,n):
    c=bytearray(base)
    c[offset]=n
    return bytes(c)
base=bytes(base)
other=edit(0x64,32)
def load_functions(src,names,env):
    funcs=[f for f in ast.parse(src).body if isinstance(f,ast.FunctionDef) and f.name in names]
    assert set(names)=={f.name for f in funcs}
    exec(compile(ast.Module(body=funcs,type_ignores=[]),"candidate","exec"),env)
source=(tools/"shader_split.py").read_text()
def packer(src):
    e=dict(globals(),KEY_SKIP=(0,0),STAGE_NAME={"cs":"compute"},group=lambda x:"test")
    load_functions(src,["key_ctl","skey","same_shader","uniq_keys","merge_keys","write_packages"],e)
    return types.SimpleNamespace(**e)
def row(label,ctl):return (label,"cs",ctl,code)
before=packer(source)
key=before.skey(base,code)
assert before.skey(other,code)==key
A,B=row("a",base),row("b",other)
if not a.patched:
    for r1,r2 in ((A,B),(B,A)):
        first=before.uniq_keys([r1,r2])
        merged=before.merge_keys([(None,{key:r1},set(),None),(None,{key:r2},set(),None)])[0]
        assert len(first)==1 and first==merged=={key:r1}
        print("before scan",r1[0],r2[0],"both dedup paths keep shared",first[key][2][0x64])
    for change in json.loads((here.parent/"patches/99zzzz_cs_layout.json").read_text())["replacements"]:
        assert source.count(change["old"])==1
        source=source.replace(change["old"],change["new"])
after=packer(source)
def check_conflict(left,right,expected):
    a0,b0=row("a",left),row("b",right)
    assert after.skey(left,code)==after.skey(right,code)==key
    for r1,r2 in ((a0,b0),(b0,a0)):
        for fun,args in [(after.uniq_keys,[r1,r2]),(after.merge_keys,[(None,{key:r1},set(),None),(None,{key:r2},set(),None)])]:
            try:
                fun(args,registered={(key,"compute"):"b"})
            except SystemExit as err:
                assert expected and "control section or code area differs" in str(err)
            else:assert not expected
for off in (0x58,0x5c,0x60,0x64,0xa9,0xb0,0xb1,0xb2,0xb3,0xb4,0xb5,0xba,0xbb):
    check_conflict(base,edit(off,32),True)
for off,val in ((0x30,16),(0x64,1),(0x64,15),(0x64,16),(0xb6,44),(0xc8,32)):
    check_conflict(base,edit(off,val),False)
check_conflict(edit(0x56,1),edit(0x56,1)[:0x64]+bytes([32])+base[0x65:],False)
check_conflict(edit(0x56,8),edit(0x56,8)[:0x64]+bytes([32])+base[0x65:],True)
print("after 13 conflicting fields, 6 equivalent cases, non-compute and RT controls, 2 orders x 2 dedup paths: OK")
with tempfile.TemporaryDirectory(prefix="nt-test-") as work:
    w=Path(work)
    out=w/"out";out.mkdir()
    store=shader_cache.Store(w/"cas.db")
    facts={}
    load_functions((tools/"dmsh_facts.py").read_text(),["row"],dict_fn:=dict(json=json))
    e=dict(globals(),FACTS=facts,dmsh_facts=types.SimpleNamespace(row=dict_fn["row"]),MAP_ROWS={},MAP_CONFLICT_ROWS={},
        PAIRS={},PROFILE_ROWS=b"",TOOL_FP=b"test",CODE_FP="code",shader_rule_source=lambda name:b"test",
        out=str(out),STAGE_DIR={},IOSOUT=None,TARGETS={"mac"},CHAIN="synthetic",PRE_STATS=collections.Counter(),
        CAS_LOCKS_GUARD=threading.Lock(),CAS_LOCKS={},STORE=store)
    funcs=["job_for","shader_key","label_dir","stage_dir","cache_meta_path","cache_path","cache_outputs","cache_lookup","publish_cache","restore_cache","_nt_cache_dir","_nt_cache_write"]
    load_functions((tools/"dmsh_build.py").read_text(),funcs,e)
    d=types.SimpleNamespace(**e)
    def isolated(r):
        pkg=w/"pkg"
        rows,f,_=after.write_packages(pkg,{key:r})
        facts.update(f)
        name=rows[0][0]
        record=(pkg/name).read_bytes()
        j,_=d.job_for(key,name,record,str(w))
        return d.shader_key(key,name,record),j,record,name
    digestA,jobA,recA,name=isolated(A)
    digestB,jobB,recB,_=isolated(B)
    assert {k for k in jobA if jobA[k]!=jobB[k]}=={"shared"}
    assert (jobA["shared"],jobB["shared"])==(16,32)
    digest_facts_only=d.shader_key(key,name,recA)
    facts[key]["shared"]=16
    digest_record_only=d.shader_key(key,name,recB)
    assert len({digestA,digestB,digest_record_only,digest_facts_only})==4
    def output(suffix):return out/(key+"_b."+suffix)
    def put(n,digest):
        output("json").write_text(json.dumps({"shared":n}))
        for ext in ["metal","metallib"]:output(ext).write_text(f"fixture {n}")
        d.publish_cache(key,digest,"rule","code")
        for path in out.iterdir():path.unlink()
    put(16,digestA)
    for digest in [digestB,digest_facts_only,digest_record_only]:
        assert not d.cache_lookup(key,digest,"rule","code")[0] and not d.restore_cache(key,digest)
    assert not list(out.iterdir())
    put(32,digestB)
    for n,digest in [(16,digestA),(32,digestB),(16,digestA)]:
        assert d.cache_lookup(key,digest,"rule","code")[0] and d.restore_cache(key,digest)
        assert json.loads(output("json").read_bytes())=={"shared":n}
        assert all(output(ext).read_text()==f"fixture {n}" for ext in ["metal","metallib"])
    store.close()
    print("SQLite cache: same shader key",key,"shared=16/32, four distinct digests, 3 misses, restored 16/32/16")
