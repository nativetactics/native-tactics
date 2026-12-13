"""Inject ULDC and MOV into an Orin harness. Expected data is synthetic, not an Orin recording."""
import os,subprocess,sys,tempfile,struct
from pathlib import Path
here=Path(__file__).resolve().parent
dm=Path(sys.argv[1]).resolve()/'dm'
sys.path[:0]=[str(dm/p) for p in ('gfx/tests','tools/tests','gfx/tools')]
with tempfile.TemporaryDirectory(prefix="nt-test-") as work:
    w=Path(work)
    variants=[Path(x).resolve() for x in sys.argv[2:]]
    if not variants:variants=[dm/'gfx/tools/dmsh_xlate_bin/dmsh_xlate']
    os.chdir(work)
    os.environ.update(HOME=work,TMPDIR=work+'/',CLANG_MODULE_CACHE_PATH=work+'/cache',
                      DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer', DMSH_TEST_XLATE=str(variants[0]),
                      DMSH_TEST_GPU='1', DMSH_TEST_METAL='1')
    import test_dmsh_ampere_orin as a
    steps,xc=a.chain_rewrites()
    op=next(o for o in a.load_fixture()['ops'] if o['name']=='f2i_s32_rni')
    (w/'run.m').write_text(a.RUNNER)
    subprocess.run(['clang','-fobjc-arc','-O1','run.m','-framework','Metal','-framework','Foundation','-o','run'],check=True)
    failed=[]
    for j,x in enumerate(variants):
        os.environ['DMSH_TEST_XLATE']=str(x)
        for opcode in (0x057ab9,0x3f057abb):
            for off in (0x20,0xffe0):
                name=f'v{j}_{opcode:x}_{off:x}'
                program=bytearray(op['program'])
                # ULDC UR5, c[4][offset] or c[4][URZ+offset], MOV R7, UR5, STS [R8+4], R7.
                struct.pack_into('<4I',program,30*16,opcode,(4<<22)|(off<<6),4<<9,0x000fe200)
                struct.pack_into('<4I',program,31*16,0x00077c02,5,0x08000f00,0x004e2800)
                expected=0x6a2c0000|off
                job=dict(name=name,ins='u',outs='u',cases=64,program=bytes(program),rows_in=[[i] for i in range(64)],cbuf=(4,off,expected))
                stage,out=a.run_op(job,w,w/'run',steps,xc,dict(os.environ))
                ok=stage=='ok' and out==[[expected]]*64
                if not ok:failed.append(name)
                print(name,x.name,stage,'PASS 64/64' if ok else str(out)[:185],flush=True)
    if failed:raise SystemExit('failed: '+str(failed))
