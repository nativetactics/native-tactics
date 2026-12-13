"""Run extracted Metal viewport geometry and production mouse UVs. No graphics device."""
import argparse
from pathlib import Path
import subprocess
import tempfile


TEST = r'''
#include <stdio.h>
#include <stdlib.h>
#define TARGET_OS_OSX 1
#include "nt_mario_mouse.h"
typedef struct { double originX,originY,width,height,znear,zfar; } MTLViewport;
@PRESENT@

static unsigned cases,pairs,unstable,rect_errors,edge_errors,uv_errors,samples,bars,fill;
static bool same(MTLViewport a,MTLViewport b) {
    return a.originX==b.originX && a.originY==b.originY && a.width==b.width && a.height==b.height;
}
static bool inside(MTLViewport p,double x,double y) {
    return x>=p.originX && y>=p.originY && x<p.originX+p.width && y<p.originY+p.height;
}
static void check(int pw,int ph,int dw,int dh,MTLViewport expected,MTLViewport actual) {
    cases++;
    if(!same(expected,actual)){
        rect_errors++;
        printf("%dx%d on %dx%d: Metal %.0f,%.0f %.0fx%.0f expected %.0f,%.0f %.0fx%.0f\n",
            pw,ph,dw,dh,actual.originX,actual.originY,actual.width,actual.height,
            expected.originX,expected.originY,expected.width,expected.height);
    }
    // Pixel centres on either side of all four picture edges, at 1x and 2x.
    // The points must be in the drawable. On a filled axis there are no bar pixels.
    for(int axis=0;axis<2;axis++) for(int end=0;end<2;end++) for(int in=0;in<2;in++){
        double edge=axis?expected.originY+end*expected.height:expected.originX+end*expected.width;
        double point=edge+(end==in?-.5:.5);
        if(point<0 || point>=(axis?dh:dw)) continue;
        for(int i=0;i<(axis?dw:dh);i++) for(int s=1;s<=2;s++) {
            double x=axis?i+.5:point, y=axis?point:i+.5, u=0,v=0;
            bool valid=nt_mouse_uv(x/s,(dh-y)/s,(double)dw/s,(double)dh/s,
                                   dw,dh,(double)pw/ph,true,&u,&v);
            bool hit=valid && u>=0 && u<=1 && v>=0 && v<=1;
            samples++;
            bars+=!inside(expected,x,y);
            edge_errors+=hit!=inside(actual,x,y);
            uv_errors+=!valid || hit!=inside(expected,x,y) ||
                fabs(u-(x-expected.originX)/expected.width)>1e-10 ||
                fabs(v-(y-expected.originY)/expected.height)>1e-10;
        }
    }
}
static void pair(int pw,int ph,int qw,int qh,int dw,int dh,int w,int h) {
    if(pw*qh!=ph*qw) abort();
    MTLViewport expected={(dw-w)/2,(dh-h)/2,w,h,0,1};
    MTLViewport a=present_viewport(pw,ph,dw,dh), b=present_viewport(qw,qh,dw,dh);
    pairs++; unstable+=!same(a,b); fill+=w==dw && h==dh;
    check(pw,ph,dw,dh,expected,a);
    check(qw,qh,dw,dh,expected,b);
}
int main(void){
    // Exact half pixels from integer ratios: 391.5, 402.5, 451.5. Round up before centring.
    const int t[][7]={{1280,720,1920,1080,696,392,711},
                      {1280,800,1920,1200,644,403,640},
                      {1024,768,1600,1200,602,452,533}};
    for(unsigned i=0;i<sizeof t/sizeof *t;i++){
        const int *p=t[i];
        pair(p[0],p[1],p[2],p[3],p[4],500,p[4],p[5]);
        pair(p[1],p[0],p[3],p[2],500,p[4],p[5],p[4]);
        pair(p[0],p[1],p[2],p[3],800,400,p[6],400);
        // Within 1% of the image ratio: use the entire drawable.
        pair(p[0],p[1],p[2],p[3],p[4],p[5]+2,p[4],p[5]+2);
    }
    printf("cases=%u same-ratio-pairs=%u fill-pairs=%u edge-samples=%u bar-samples=%u\n",
           cases,pairs,fill,samples,bars);
    printf("errors: geometry=%u unstable-pairs=%u Metal-vs-hit=%u UV-vs-reference=%u\n",
           rect_errors,unstable,edge_errors,uv_errors);
    return rect_errors || unstable || edge_errors || uv_errors || !bars;
}
'''


def run(tree):
    text=(tree/'dm/gfx/nvn/nvn_mtl.m').read_text()
    i=text.index('static MTLViewport present_viewport(')
    viewport=text[i:text.index('\n}',i)+2]
    with tempfile.TemporaryDirectory(prefix='nt-viewport-') as name:
        d=Path(name)
        (d/'check.c').write_text(TEST.replace('@PRESENT@',viewport))
        subprocess.run(['clang','-std=c11','-O2','-Wall','-Werror','-I',tree/'dm/host',
                        'check.c','-lm','-o','check'],cwd=d,check=True,timeout=30)
        return subprocess.run([d/'check'],cwd=d,timeout=10).returncode


if __name__=='__main__':
    args=argparse.ArgumentParser(description=__doc__)
    args.add_argument('tree',type=Path)
    raise SystemExit(run(args.parse_args().tree.resolve()))
