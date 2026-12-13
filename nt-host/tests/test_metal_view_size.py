"""Exercise rt_view_fmt_predict, attach, tex_by_id and clear_tex on synthetic Metal textures."""
import argparse, json, os, re, resource, subprocess as sp, tempfile
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

here=Path(__file__).resolve().parent
ap=argparse.ArgumentParser(description=__doc__)
ap.add_argument("tree",type=Path)
ap.add_argument("--patched",action="store_true")
ap.add_argument("--compile",action="store_true")
args=ap.parse_args()
root=args.tree.resolve()
gfx=root/"dm/gfx"
nvn=gfx/"nvn"
host=root/"dm/host"
tests=gfx/"tests"
resource.setrlimit(resource.RLIMIT_CORE,(0,0))
patch=json.loads((here.parent/"patches/99zzzz_view_size.json").read_text())
src=(root/patch["file"]).read_text()

def instrument(s):
    anchor="static int tex_need_pfv(MTLPixelFormat base, MTLPixelFormat view)"
    assert s.count(anchor)==1
    s=s.replace(anchor,"""static int caught[3];
static int intercept96(int path, MTLPixelFormat source, MTLPixelFormat target) {
    if((source == MTLPixelFormatRGBA16Uint && target == MTLPixelFormatRGBA8Unorm) ||
       (source == MTLPixelFormatRGBA8Unorm && target == MTLPixelFormatRGBA16Uint)) {
        caught[path]++;
        return 1;
    }
    return 0;
}
"""+anchor)
    def replace(s,prefix,call,check):
        assert s.count(prefix+call)==1, call
        return s.replace(prefix+call,prefix+"("+check+" ? nil : "+call+")")
    s=replace(s,"id<MTLTexture> vw = ","[base newTextureViewWithPixelFormat:pf]","intercept96(0,base.pixelFormat,pf)")
    a="            v = need_sw ? [root newTextureViewWithPixelFormat:(MTLPixelFormat)pf"
    assert s.count(a)==1
    s=s.replace(a,a.replace("need_sw ?","intercept96(1,root.pixelFormat,(MTLPixelFormat)pf) ? nil : need_sw ?"))
    return replace(s,"id<MTLTexture> v = ","[t newTextureViewWithPixelFormat:(MTLPixelFormat)vpf]","intercept96(2,t.pixelFormat,(MTLPixelFormat)vpf)")

with tempfile.TemporaryDirectory(prefix="nt-views-") as work:
    tmp=Path(work)
    env=dict(PATH="/usr/bin:/bin",DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer",TMPDIR=work+"/",CLANG_MODULE_CACHE_PATH=work+"/modules",HOME=work,CFFIXED_USER_HOME=work)
    cc=["clang","-O1","-Wno-unused-function","-Wno-deprecated-declarations","-Wno-incompatible-pointer-types","-fobjc-arc"]
    for path in [tmp,nvn,nvn/"include",host/"gen/010085500130A000",host/"gen/msl-macosx",tests]:
        cc+=["-I",path]
    sources=[host/"crash.c",host/"hle_bigstack.c",tests/"t_host_stubs.c"]
    sources+=sorted(f for f in nvn.iterdir() if f.suffix in (".m",".c",".S") and f.name!="nvn_mtl.m")
    sources+=sorted(f for f in (gfx/"tex").iterdir() if f.suffix in (".m",".c"))
    def compile(source):
        obj=tmp/(source.name+".o")
        sp.run(cc+["-c",source,"-o",obj],env=env,cwd=tmp,check=True,timeout=140)
        return obj
    if not args.compile:
        with ThreadPoolExecutor(max_workers=3) as workers:
            common=list(workers.map(compile,sources))
    fw="Metal MetalFX Foundation IOKit QuartzCore ImageIO CoreGraphics UniformTypeIdentifiers"
    for negative in ([False] if args.patched else [True,False]):
        m=src
        if negative:
            m=instrument(src)
        elif not args.patched:
            for e in patch["replacements"]:
                assert m.count(e["old"])==1
                m=m.replace(e["old"],e["new"])
        (tmp/"probe96.m").write_text(f"#define NEGATIVE {int(negative)}\n"+m)
        if args.compile:
            sp.run(cc+["-fsyntax-only",here/"t_view96.m"],cwd=tmp,env=env,check=True,timeout=50)
            continue
        name="before" if negative else "after"
        objects=[compile(here/"t_view96.m")]+common
        sp.run(cc+["-o",name]+objects+[x for f in fw.split() for x in ("-framework",f)],cwd=tmp,env=env,check=True,timeout=90)
        log=tmp/(name+".log")
        with log.open("w") as stream:
            r=sp.run([tmp/name],cwd=tmp,env=dict(env,MTL_DEBUG_LAYER="1",DM_GPU_KEEP="0"),stdout=stream,stderr=sp.STDOUT,timeout=65)
        out=log.read_text()
        print(name,r.returncode,"\n".join(l for l in out.splitlines() if l.startswith(("FAIL","invalid requests","t_view96"))),out.splitlines()[-1],flush=True)
        assert not r.returncode and "FAIL" not in out and "0 failed" in out,log
