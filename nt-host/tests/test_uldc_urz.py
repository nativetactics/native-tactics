"""Reproduce the addressing instructions from f7d88a9e on the project's sm86 translator."""
from pathlib import Path
import tempfile,subprocess,sys,os,json,struct
here=Path(__file__).resolve().parent
tools=Path(sys.argv[1]).resolve()/'dm/gfx/tools'
x=Path(sys.argv[2]).resolve() if len(sys.argv)>2 else tools/'dmsh_xlate_bin/dmsh_xlate'
def op(a,b=0,c=0): return struct.pack('<4I',a,b,c,0x000fe200)
start=op(0x000f7919,0,0x2100)
end=op(0x00047ab9,0x100<<6,5<<9)+op(0xff007986,(0x18<<8)|49,0x0810a904)+op(0x794d,0,0x3800000)
with tempfile.TemporaryDirectory(prefix="nt-test-") as name:
 w=Path(name)
 jobs=[]
 for key,rd,addr in [('indexed',0x0f317b82,0x013ff880),('fixed',0xff317b82,0x013ff880),('positive',0x0f317b82,0x01000780)]:
    (w/(key+'.bin')).write_bytes(start+op(rd,addr,0x400)+end)
    jobs.append(dict(key=key,stage='cs',arch='sm86',tex={},img={},attr={},fout={},local=[32,1,1],nvn2_cs=True,code=key+'.bin',debug=True,reduced=True))
 for key,reg in [('uniform',4),('urz',63),('direct',63),('urzlow',63),('directlow',63)]:
    seq=op(0x00047ab9,0x100<<6,4<<9)+op(0x057ab9 if key.startswith('direct') else (reg<<24)|0x057abb,0x01000800 if key.endswith("low") else 0x013ff800,4<<9)+op(0x00317c02,5,0x08000f00)
    (w/(key+'.bin')).write_bytes(seq+end)
    jobs.append(dict(key=key,stage='cs',arch='sm86',tex={},img={},attr={},fout={},local=[32,1,1],nvn2_cs=True,code=key+'.bin',debug=True,reduced=True))
 (w/'jobs.json').write_text(json.dumps(jobs))
 def run(*cmd):
    return subprocess.run(cmd,cwd=w,env=dict(os.environ,HOME=name,TMPDIR=name+'/'),capture_output=True,check=True,text=True,timeout=30).stdout
 print('translator',run(x,'--source-sha').strip());print(run(x,'jobs.json','.'))
 failures=[]
 for job in jobs:
    key=job['key']
    spv=key+'.spv'
    if not (w/spv).exists():
        raise AssertionError(key)
    run('spirv-val',spv)
    src=run('spirv-dis',spv)
    accesses=[line.strip() for line in src.splitlines() if 'OpAccessChain ' in line and ' %cp_c4 ' in line]
    signed={'indexed':'%int_n30','positive':'%int_30','uniform':'%int_n32'}
    target=signed.get(key,'%int_2' if key.endswith('low') else '%int_4094')
    adds=[line.strip() for line in src.splitlines() if 'OpIAdd %int' in line]
    ok=len(accesses)==1 and (any(v.endswith(' '+target) for v in adds) if key in signed else target+' %int_0' in accesses[0])
    if not ok:failures.append(key)
    print(key,'PASS' if ok else 'FAIL','expected',target,'adds',adds,'reads',accesses)
 if failures: raise SystemExit('mismatch: '+str(failures))
