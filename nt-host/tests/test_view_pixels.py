"""Test drawable corner hits and touch start on a detached Metal view. No visible window."""
from pathlib import Path
import argparse, tempfile, subprocess, os

def between(s, a, b):
    i = s.index(a)
    return s[i:s.index(b,i+len(a))]

def run(front, headers, fixtures):
    s = front.read_text()
    # Only the shared UV and panel helpers. Game-specific handlers follow.
    end = s.index('\n}', s.index('static bool nt_front_panel_hit(')) + 2
    helper = s[s.index('static bool nt_front_pointer_uv('):end]
    touch = between(s,'    if ([self nt_lego_pda_touch_event:e]) return;', '\n}\n- (void)mouseUp:')
    touch = touch.split('\n',1)[1]
    if 'nt_front_pointer_uv(self' not in touch or s.count('nt_front_panel_hit(self,') != 6:
        raise ValueError('Check production input routing')
    if 'nt_mario_mouse_set_view(' in s or s.count('nt_mario_mouse_set_point(hit,') != 2:
        raise ValueError('Point conversion must not run twice')
    prelude = between((fixtures/'test_m5b_front.m').read_text(), '#define NT_MARIO_M5B_TEST', 'static int checks')
    prog = r'''
#import <Cocoa/Cocoa.h>
#import <QuartzCore/CAMetalLayer.h>
#include <assert.h>
''' + prelude + '''
static _Atomic double g_picture_aspect = 16.0 / 9.0;
''' + helper + r'''
static struct { int kbd_on; } g_in = {1};
typedef struct { int id_; float x,y; } dm_touch;
static dm_touch last_touch;
static int touches, g_mouse_down;
static void display_sleep_touch(void) {}
static void dm_touch_set(const dm_touch *t,int n) { assert(n==1); last_touch=*t; touches++; }
@interface PixelView : NSView
- (void)touch:(NSEvent *)e;
@end
@implementation PixelView
- (void)touch:(NSEvent *)e {
''' + touch + r'''
}
@end
static NSEvent *event(PixelView *view, double x, double y, NSEventType type){
    NSPoint pos = [view convertPoint:NSMakePoint(x+NSMinX(view.bounds),y+NSMinY(view.bounds)) toView:nil];
    return [NSEvent mouseEventWithType:type location:pos modifierFlags:0 timestamp:0 windowNumber:0
                            context:nil eventNumber:1 clickCount:1 pressure:1];
}
int main(void) { @autoreleasepool {
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
    PixelView *v=[[PixelView alloc] initWithFrame:NSMakeRect(0,0,1508,945)];
    CAMetalLayer *metal=[CAMetalLayer layer];
    v.layer=metal; v.wantsLayer=YES;
    assert(!v.window);
    for(int repeat=0;repeat<2;repeat++) {
        v.frame=NSMakeRect(0,0,1508,945);
        v.bounds=NSMakeRect(13,17,1508,945);
        metal.contentsScale=2;
        metal.drawableSize=CGSizeMake(3016,1890);
        nt_mouse_point hit;
        NSEvent *edge=event(v,0.25,896.75,NSEventTypeLeftMouseDown);
        NSEvent *bar=event(v,0.25,897.25,NSEventTypeLeftMouseDown);
        assert(nt_front_panel_hit(v,edge,&hit) && hit.x==.5 && hit.y==.5);
        nt_mario_mouse_set_point(hit,1);
        nt_mario_mouse_set_point(hit,0);
        nt_mouse_sample click=nt_mouse_take(&g_nt_mario_m5b.capture);
        assert(click.active && click.buttons==1 && click.point.x==.5 && click.point.y==.5);
        assert(!nt_mouse_take(&g_nt_mario_m5b.capture).buttons);
        assert(!nt_front_panel_hit(v,bar,&hit));
        assert(nt_front_panel_hit(v,event(v,1507.75,48.75,NSEventTypeMouseMoved),&hit));
        assert(hit.x==1279.5 && hit.y==719.5);
        assert(!nt_front_panel_hit(v,event(v,1507.75,48.25,NSEventTypeMouseMoved),&hit));
        touches=g_mouse_down=0;
        [v touch:bar];
        [v touch:event(v,500,500,NSEventTypeLeftMouseDragged)];
        assert(!touches && !g_mouse_down);
        [v touch:edge];
        assert(touches==1 && g_mouse_down && last_touch.y>0 && last_touch.y<.001);
        [v touch:event(v,500,0,NSEventTypeLeftMouseDragged)];
        assert(touches==2 && last_touch.y==.999f);
        g_mouse_down=0;
        v.frame=NSMakeRect(0,0,1921,900);
        v.bounds=NSMakeRect(-5,9,1921,900);
        metal.contentsScale=1;
        metal.drawableSize=CGSizeMake(1921,900);
        assert(!nt_front_panel_hit(v,event(v,159.5,300,NSEventTypeMouseMoved),&hit));
        assert(nt_front_panel_hit(v,event(v,160.5,300,NSEventTypeMouseMoved),&hit));
        assert(nt_front_panel_hit(v,event(v,1759.5,300,NSEventTypeMouseMoved),&hit));
        assert(!nt_front_panel_hit(v,event(v,1760.5,300,NSEventTypeMouseMoved),&hit));
        assert(!v.window);
    }
    puts("PASS detached AppKit view, offset bounds, 2x/1x twice, four edges, panel down/up, rejected bar start and retained drag");
    return 0;
} }
'''
    with tempfile.TemporaryDirectory(prefix='nt-pixels-') as name:
        d=Path(name)
        (d/'view.m').write_text(prog)
        env=dict(PATH='/usr/bin:/bin',HOME=name,CFFIXED_USER_HOME=name,TMPDIR=name+'/',CLANG_MODULE_CACHE_PATH=str(d/'modules'))
        if os.getenv('DEVELOPER_DIR'):env['DEVELOPER_DIR']=os.getenv('DEVELOPER_DIR')
        subprocess.run(['clang','-std=gnu11','-fobjc-arc','-fsanitize=address,undefined','-fno-sanitize-recover=all',
                        '-I',headers,'-I',front.parent,'view.m','-framework','AppKit','-framework','QuartzCore',
                        '-framework','Metal','-o','view'],env=env,cwd=d,check=True,timeout=90)
        subprocess.run([d/'view'],cwd=d,env=env,check=True,timeout=18)

if __name__=='__main__':
    a=argparse.ArgumentParser(description=__doc__)
    a.add_argument('front_mac',type=Path)
    a.add_argument('--headers',type=Path)
    a.add_argument('--tests',type=Path,default=Path(__file__).resolve().parent)
    args=a.parse_args()
    run(args.front_mac.resolve(),(args.headers or args.front_mac.parent).resolve(),args.tests.resolve())
