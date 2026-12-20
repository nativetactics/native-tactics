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
    shape = part(m, 'static MTLViewport present_viewport(', 'static int present_encode(')
    notify = part(m, '    { extern void nt_xcom_present_source(', '    // A texture made on first resolution')
    # Both GPU routes use this geometry block before encoding. Exercise it with plain objects.
    layout = part(m, '    double dw = dst.width, dh = dst.height, pw, ph;', '    NSUInteger cx = r[0]')
    routes = m[m.index('static MTLViewport present_viewport('):]
    for entry in ('static int present_encode(', 'static int present_encode_m4('):
        code = part(routes, entry, '\n}')
        if code.count(layout) != 1 or code.count('if (!present_crop_rect(src, crop, r)) return 0;') != 1:
            raise ValueError(f'Check the geometry in {entry} separately')
    callback = part(front, 'static _Atomic double g_picture_aspect', 'static int nt_mario_mouse_mode(')
    return SOURCE.replace('@SHAPE@', shape).replace('@NOTIFY@', notify).replace('@FRONT@', callback).replace('@LAYOUT@', layout)


SOURCE = r'''
#import <Metal/Metal.h>
#include <stdatomic.h>
#include "nt_mario_mouse.h"
// Texture properties, source observers and logs are synthetic. No Metal device is created.
@interface Texture : NSObject
@property NSUInteger width,height;
@end
@implementation Texture @end
static unsigned reports,lines;
static int shape_w,shape_h;
static void nt_xcom_mouse_shape(int w,int h){ shape_w=w; shape_h=h; reports++; }
typedef struct { unsigned calls,w,h; bool full; } Source;
static Source xcom,mario;
void nt_xcom_present_source(unsigned w,unsigned h,bool full){ xcom=(Source){xcom.calls+1,w,h,full}; }
void nt_mario_present_source(unsigned w,unsigned h,bool full){ mario=(Source){mario.calls+1,w,h,full}; }
#define MLOG(...) (++lines)
@SHAPE@
@FRONT@
static void notify(id<MTLTexture> src,const int *crop){
@NOTIFY@
}
typedef struct { int w,h,nw,nh,dw,dh,scale; } Step;
static unsigned errors,transitions,checks,controls,source_checks,source_errors;
static MTLViewport layout(Texture *dst){
@LAYOUT@
    return vp;
}
static void observe(Texture *src,const int *crop,NSUInteger x,NSUInteger y,NSUInteger w,NSUInteger h){
    unsigned before_x=xcom.calls, before_m=mario.calls;
    notify((id)src,crop);
    bool full=!x && !y && w==src.width && h==src.height;
    NSUInteger r[4]={0};
    source_checks++;
    if(!present_crop_rect((id)src,crop,r) || r[0]!=x || r[1]!=y || r[2]!=w || r[3]!=h ||
       xcom.calls!=before_x+1 || mario.calls!=before_m+1 || xcom.full!=full || mario.full!=full ||
       xcom.w!=src.width || mario.w!=src.width || xcom.h!=src.height || mario.h!=src.height) source_errors++;
}
static int inside(double x,double y,Step t){
    double u,v,s=t.scale;
    nt_mouse_point hit;
    return nt_mouse_uv(x/s,(t.dh-y)/s,t.dw/s,t.dh/s,t.dw,t.dh,g_picture_aspect,true,&u,&v)
           && nt_mouse_panel_uv(u,v,&hit);
}
static void verify(Step t,int route,Texture *dst,int expected_w,int expected_h){
    static const char *names[]={"layer","texture","crop","default"};
    double w,h;
    present_shape(&w,&h);
    MTLViewport p=layout(dst);
    bool stale=g_picture_aspect!=w/h;
    if(stale || w!=expected_w || h!=expected_h || shape_w!=expected_w || shape_h!=expected_h) controls++;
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
    if(stale || misses){
        MTLViewport old=present_viewport(g_picture_aspect,1,t.dw,t.dh);
        printf("%s %dx%d->%dx%d on %dx%d @%dx Metal=(%.0f,%.0f %.0fx%.0f) pointer=(%.0f,%.0f %.0fx%.0f) errors=%d\n",
            names[route],t.w,t.h,t.nw,t.nh,t.dw,t.dh,t.scale,p.originX,p.originY,p.width,p.height,
            old.originX,old.originY,old.width,old.height,misses);
    }
}
static void check(Step t,int route){
    Texture *src=[Texture new], *dst=[Texture new];
    src.width=t.w; src.height=t.h; dst.width=t.dw; dst.height=t.dh;
    int crop[4]={0,0,t.w,t.h};
    const int *region=route==2?crop:NULL;
    mtl_present_layer(t.w,t.h);
    observe(src,region,0,0,t.w,t.h);
    unsigned logged=lines,called=reports;
    // A texture or crop change selects new texels, not a new output aspect.
    int x=0,y=0;
    if(route!=0){
        src.width=t.nw; src.height=t.nh;
        if(route==2){
            src.width=4096; src.height=4096;
            crop[0]=x=19; crop[1]=y=23; crop[2]=t.nw; crop[3]=t.nh;
        }
        observe(src,region,x,y,t.nw,t.nh);
        if(lines!=logged || reports!=called) controls++;
        verify(t,route,dst,t.w,t.h);
    }
    // Change the layer by one pixel on each of the three source routes.
    // The Mac pointer must follow even when the shape log stays suppressed.
    mtl_present_layer(t.nw,t.nh);
    observe(src,region,x,y,route?t.nw:t.w,route?t.nh:t.h);
    if(lines!=logged || reports!=called+1) controls++;
    verify(t,route,dst,t.nw,t.nh);
    called=reports;
    observe(src,region,x,y,route?t.nw:t.w,route?t.nh:t.h);
    if(lines!=logged || reports!=called) controls++;
}
static void defaults(void){
    Texture *src=[Texture new],*dst=[Texture new];
    src.width=1200; src.height=960; dst.width=3016; dst.height=1890;
    Step t={1200,960,1920,1080,3016,1890,2};
    mtl_present_layer(0,0);
    int zero[4]={0};
    unsigned called=reports;
    observe(src,zero,0,0,1200,960);
    if(reports!=called+1) controls++;
    verify(t,3,dst,1920,1080);
    called=reports;
    int anamorphic[4]={0,0,800,640};
    observe(src,anamorphic,0,0,800,640);
    if(reports!=called) controls++;
    verify(t,3,dst,1920,1080);
    int invalid[][4]={{-1,0,20,20},{0,-1,20,20},{1,0,1200,960},{0,1,1200,960},{0,0,2,0},{0,0,0,1}};
    for(int i=0;i<sizeof invalid/sizeof *invalid;i++){
        NSUInteger r[4]; unsigned logged=lines;
        source_checks++;
        if(present_crop_rect((id)src,invalid[i],r) || lines!=logged+1) source_errors++;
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
    defaults();
    printf("layer/texture/crop/default: %u transitions, %u edge checks, %u misses, %u notification failures, %u logs\n",
           transitions,checks,errors,controls,lines);
    printf("source/crop checks=%u failures=%u\n",source_checks,source_errors);
    return errors || controls || source_errors;
} }
'''


def run(tree, patch):
    with tempfile.TemporaryDirectory(prefix='nt-aspect-',dir=Path(__file__).resolve().parent) as name:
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
