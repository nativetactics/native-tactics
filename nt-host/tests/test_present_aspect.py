"""Exercise the actual present-to-pointer aspect handoff without a display or GPU."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile


def part(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i + len(start))]


def render(tree, patch):
    path = 'dm/gfx/nvn/nvn_mtl.m'
    m = (tree/path).read_text()
    if patch:
        spec = json.loads(patch.read_text())
        if spec['file'] != path:
            raise ValueError('Expected an nvn_mtl.m patch')
        for change in spec['replacements']:
            if m.count(change['old']) != 1:
                raise ValueError('Expected exactly one pre-patch block')
            m = m.replace(change['old'], change['new'])
    front = (tree/'dm/host/front_mac.m').read_text()
    shape = part(m, 'static MTLViewport present_viewport(', '// The valid source rectangle of a present')
    notify = part(m, "    // The picture's shape for the front end's layout", '    // A texture made on first resolution')
    callback = part(front, 'static _Atomic double g_picture_aspect', 'static int nt_mario_mouse_mode(')
    return SOURCE.replace('@SHAPE@', shape).replace('@NOTIFY@', notify).replace('@FRONT@', callback)


SOURCE = r'''
#import <Metal/Metal.h>
#include <stdatomic.h>
#include "nt_mario_mouse.h"
// Only the source texture properties, XCOM callback counter and logging are synthetic.
@interface Texture : NSObject
@property NSUInteger width,height;
@end
@implementation Texture @end
static unsigned reports,lines;
static void nt_xcom_mouse_shape(int w,int h){ reports++; }
#define MLOG(...) (++lines)
@SHAPE@
@FRONT@
static void notify(id<MTLTexture> src,const int *crop){
@NOTIFY@
}
typedef struct { int w,h,nw,nh,dw,dh,scale; } Step;
static unsigned errors,transitions,checks,controls;
static int inside(double x,double y,Step t){
    double u,v,s=t.scale;
    nt_mouse_point hit;
    return nt_mouse_uv(x/s,(t.dh-y)/s,t.dw/s,t.dh/s,t.dw,t.dh,g_picture_aspect,true,&u,&v)
           && nt_mouse_panel_uv(u,v,&hit);
}
static void check(Step t,int route){
    static const char *names[]={"layer","texture","crop"};
    Texture *src=[Texture new];
    src.width=t.w; src.height=t.h;
    int crop[4]={0,0,t.w,t.h};
    const int *region=route==2?crop:NULL;
    mtl_present_screen(route?t.w:0,route?t.h:0);
    mtl_present_layer(t.w,t.h);
    notify((id)src,region);
    unsigned logged=lines,called=reports;
    // Keep the layer unchanged on the texture and crop paths to catch a fallback.
    if(route==0) mtl_present_layer(t.nw,t.nh);
    if(route==1){ src.width=t.nw; src.height=t.nh; }
    if(route==2){ src.width=4096; src.height=4096; crop[2]=t.nw; crop[3]=t.nh; }
    notify((id)src,region);
    double w,h;
    present_shape((id)src,region,&w,&h);
    MTLViewport p=present_viewport(w,h,t.dw,t.dh);
    bool stale=g_picture_aspect!=w/h;
    if(stale || w!=t.nw || h!=t.nh || lines!=logged || reports!=called+1) controls++;
    called=reports;
    notify((id)src,region);
    if(lines!=logged || reports!=called) controls++;
    // Test the pixel centres immediately inside and outside each edge.
    int misses=0;
    for(int axis=0;axis<2;axis++) for(int end=0;end<2;end++) for(int in=0;in<2;in++){
        double edge=axis?p.originY+end*p.height:p.originX+end*p.width;
        double point=edge+(end==in?-.5:.5);
        // Keep the sample on the same display. Skip outer window points.
        if(point<0 || point>=(axis?t.dh:t.dw)) continue;
        int got=inside(axis?t.dw/2.:point,axis?point:t.dh/2.,t);
        checks++;
        if(got!=in) misses++;
    }
    transitions++;
    errors+=misses;
    if(route==0 && (stale || misses)){
        MTLViewport old=present_viewport(g_picture_aspect,1,t.dw,t.dh);
        printf("%s %dx%d->%dx%d on %dx%d @%dx Metal=(%.0f,%.0f %.0fx%.0f) pointer=(%.0f,%.0f %.0fx%.0f) errors=%d\n",
            names[route],t.w,t.h,t.nw,t.nh,t.dw,t.dh,t.scale,p.originX,p.originY,p.width,p.height,
            old.originX,old.originY,old.width,old.height,misses);
    }
}
int main(void){ @autoreleasepool {
    Step cases[]={
        {1920,1080,1921,1080,3016,1890,2},
        {1080,1920,1080,1921,1890,3016,2},
        {1920,1080,1919,1080,3440,1440,1},
        {1920,1080,1920,1081,1600,1200,1},
        {1920,1080,1919,1080,3590,2000,2}, // crosses the 1% viewport threshold
        {1080,1920,1080,1919,2000,3590,2}
    };
    for(int r=0;r<3;r++) for(int i=0;i<sizeof cases/sizeof *cases;i++) check(cases[i],r);
    printf("layer/texture/crop: %u transitions, %u edge checks, %u misses, %u notification failures, %u logs\n",
           transitions,checks,errors,controls,lines);
    return errors || controls;
} }
'''


def run(tree, patch):
    with tempfile.TemporaryDirectory(prefix='nt-aspect-') as name:
        d=Path(name)
        (d/'view.m').write_text(render(tree,patch))
        env=dict(PATH='/usr/bin:/bin',HOME=name,CFFIXED_USER_HOME=name,TMPDIR=name+'/',
                 CLANG_MODULE_CACHE_PATH=str(d/'modules'))
        if os.getenv('DEVELOPER_DIR'):
            env['DEVELOPER_DIR']=os.getenv('DEVELOPER_DIR')
        subprocess.run(['clang','-std=gnu11','-fobjc-arc','-fsanitize=address,undefined',
                        '-fno-sanitize-recover=all','-I',tree/'dm/host','view.m',
                        '-framework','Foundation','-o','view'],env=env,cwd=d,check=True,timeout=90)
        return subprocess.run([d/'view'],cwd=d,env=env,timeout=15).returncode


if __name__=='__main__':
    a=argparse.ArgumentParser(description=__doc__)
    a.add_argument('tree',type=Path)
    a.add_argument('--patch',type=Path,help='Apply one candidate JSON patch in memory only')
    args=a.parse_args()
    raise SystemExit(run(args.tree.resolve(),args.patch))
