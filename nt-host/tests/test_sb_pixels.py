"""Headless Stellar Blade coordinate regression. Pass candidate/dm/host/front_mac.m."""
from pathlib import Path
import argparse, os, re, subprocess, tempfile


def extract(s):
    helpers = s[s.index('static bool nt_front_pointer_uv('):s.index('@interface DmGameView')]
    methods = []
    for name in ('mouseMoved', 'mouseDragged', 'mouseDown', 'mouseUp', 'rightMouseDown',
                 'rightMouseUp', 'rightMouseDragged', 'otherMouseDown', 'otherMouseUp',
                 'otherMouseDragged', 'scrollWheel'):
        signature = '- (void)' + name + ':(NSEvent *)e {'
        src = s.split(signature, 1)[1].split('\n- (', 1)[0]
        if name.startswith('right') or name == 'otherMouseDragged':
            branch = re.search(r'if \([^;\n]+?\) \[self mouse(?:Down|Up|Dragged):e\];', src)[0]
        else:
            start = src.index('if (nt_sb_kbm_active()) {')
            branch = src[start:src.index('\n    }', start)+6]
        methods.append(signature + '\n' + branch + '\n}')
    return helpers, '\n'.join(methods)


# Only event values, view/window geometry, focus and cursor capture are simulated.
# Location is already in view coordinates, including bounds.origin.
MODEL = r'''
#import <Foundation/Foundation.h>
#import <AppKit/NSEvent.h>
#include "nt_hid_kbm.h"
#include "nt_mario_mouse.h"
@interface Input : NSObject
@property NSPoint locationInWindow;
@property NSEventType type;
@property NSEventPhase momentumPhase;
@property NSInteger buttonNumber;
@property CGFloat deltaX,deltaY,scrollingDeltaX,scrollingDeltaY;
@property BOOL hasPreciseScrollingDeltas;
@end
@implementation Input @end
@interface Surface : NSObject
@property CGSize drawableSize;
@end
@implementation Surface @end
@interface View : NSObject
@property NSRect bounds;
@property(strong) Surface *layer;
- (View *)window;
- (BOOL)isActive;
- (BOOL)isKeyWindow;
- (NSPoint)convertPoint:(NSPoint)p fromView:(id)unused;
@end
#define NSEvent Input
#define NSView View
#define CALayer Surface
#define CAMetalLayer Surface
#undef NSApp
#define NSApp app
static View *app;
static _Atomic double g_picture_aspect = 16.0 / 9.0;
static struct { int kbd_on; } g_in = {1};
static NtHidKbmState g_nt_hid_kbm;
static int g_nt_hid_kbm_captured, g_mouse_look_enabled;
static bool nt_sb_kbm_active(void){ return true; }
static bool nt_sw2_jmouse_active(void){ return false; }
static bool nt_mario_mouse_mode(void){ return false; }
static bool nt_overlay_input_blocked(void){ return false; }
static bool s2pad_blocked(void){ return false; }
static void nt_sb_kbm_capture(void){ g_nt_hid_kbm_captured=1; }
static void display_sleep_touch(void){}
@HELPERS@
@implementation View
- (View *)window { return self; }
- (BOOL)isActive { return YES; }
- (BOOL)isKeyWindow { return YES; }
- (NSPoint)convertPoint:(NSPoint)p fromView:(id)unused { return p; }
@METHODS@
@end
static NtHidMouseState poll(void){
    NtHidMouseState m;
    nt_hid_kbm_poll_mouse_s(&g_nt_hid_kbm,&m);
    return m;
}
typedef struct { double scale,ox,oy,dw,dh,left,top,w,h; } Screen;
static Input *event(Screen t,double x,double y,NSEventType type){
    Input *e=[Input new];
    e.type=type;
    e.locationInWindow=NSMakePoint(t.ox+(t.left+x)/t.scale,t.oy+(t.dh-t.top-y)/t.scale);
    e.buttonNumber=(type==NSEventTypeRightMouseDown || type==NSEventTypeRightMouseUp ||
                    type==NSEventTypeRightMouseDragged) ? 1 : 2;
    if(type==NSEventTypeLeftMouseDown || type==NSEventTypeLeftMouseUp ||
       type==NSEventTypeLeftMouseDragged) e.buttonNumber=0;
    return e;
}
enum { MOVE, DRAG, DOWN, UP, SCROLL, BAR, CAPTURE, RELATIVE, SWITCH, N };
static unsigned count[N],fail[N];
static void check(int kind,bool ok){
    count[kind]++; fail[kind]+=!ok;
}
static void reset(void){
    g_nt_hid_kbm_captured=0;
    nt_hid_kbm_reset_s(&g_nt_hid_kbm);
}
static bool at(NtHidMouseState m,int x,int y){ return m.x==x && m.y==y; }
static void display(View *v,Screen t){
    v.bounds=NSMakeRect(t.ox,t.oy,t.dw/t.scale,t.dh/t.scale);
    v.layer.drawableSize=CGSizeMake(t.dw,t.dh);
}
static void test(View *v,Screen t){
    display(v,t);
    for(int i=0;i<4;i++){
        reset();
        double x=(i&1)? t.w-.5:.5, y=(i&2)? t.h-.5:.5;
        int ax=llround(x*1920/t.w), ay=llround(y*1080/t.h);
        [v mouseMoved:event(t,x,y,NSEventTypeMouseMoved)];
        NtHidMouseState m=poll();
        if(!at(m,ax,ay) && !fail[MOVE])
            printf("first move %.0fx expected (%d,%d), got (%d,%d)\n", t.scale,ax,ay,m.x,m.y);
        check(MOVE,at(m,ax,ay));
        [v rightMouseDown:event(t,t.w-x,t.h-y,NSEventTypeRightMouseDown)];
        m=poll(); check(DOWN,at(m,1920-ax,1080-ay) && m.buttons==NT_HID_MOUSE_RIGHT);
        [v rightMouseDragged:event(t,x,y,NSEventTypeRightMouseDragged)];
        m=poll(); check(DRAG,at(m,ax,ay) && m.buttons==NT_HID_MOUSE_RIGHT);
        double bx=t.left? ((i&1)?t.w+.5:-.5):x;
        double by=t.top? ((i&2)?t.h+.5:-.5):y;
        [v rightMouseDragged:event(t,bx,by,NSEventTypeRightMouseDragged)];
        NtHidMouseState outside=poll();
        check(BAR,at(outside,m.x,m.y) && outside.buttons==NT_HID_MOUSE_RIGHT);
        [v rightMouseUp:event(t,bx,by,NSEventTypeRightMouseUp)];
        m=poll(); check(UP,!m.buttons);
        [v otherMouseDown:event(t,t.w-x,t.h-y,NSEventTypeOtherMouseDown)];
        m=poll(); check(DOWN,at(m,1920-ax,1080-ay) && m.buttons==NT_HID_MOUSE_MIDDLE);
        [v otherMouseDragged:event(t,x,y,NSEventTypeOtherMouseDragged)];
        m=poll(); check(DRAG,at(m,ax,ay) && m.buttons==NT_HID_MOUSE_MIDDLE);
        [v otherMouseUp:event(t,bx,by,NSEventTypeOtherMouseUp)];
        m=poll(); check(UP,!m.buttons);
        Input *wheel=event(t,t.w-x,t.h-y,NSEventTypeScrollWheel);
        wheel.scrollingDeltaY=20; wheel.hasPreciseScrollingDeltas=YES;
        [v scrollWheel:wheel];
        m=poll(); check(SCROLL,at(m,1920-ax,1080-ay) && m.wheel_delta_y==2);
        Input *bar=event(t,bx,by,NSEventTypeMouseMoved);
        bar.deltaX=7; [v mouseMoved:bar];
        NtHidMouseState b=poll(); check(BAR,at(b,m.x,m.y) && !b.delta_x);
        bar.type=NSEventTypeScrollWheel; bar.scrollingDeltaY=3; [v scrollWheel:bar];
        check(BAR,!poll().wheel_delta_y);
        [v rightMouseDown:event(t,bx,by,NSEventTypeRightMouseDown)];
        check(BAR,!poll().buttons); reset();
        [v otherMouseDown:event(t,bx,by,NSEventTypeOtherMouseDown)];
        check(BAR,!poll().buttons); reset();
        [v mouseDown:event(t,bx,by,NSEventTypeLeftMouseDown)];
        check(BAR,!poll().buttons && !g_nt_hid_kbm_captured); reset();
        [v mouseDown:event(t,x,y,NSEventTypeLeftMouseDown)];
        m=poll(); check(CAPTURE,g_nt_hid_kbm_captured && at(m,ax,ay) && m.buttons==NT_HID_MOUSE_LEFT);
        for(int drag=0;drag<2;drag++){
            Input *rel=event(t,bx,by,drag?NSEventTypeLeftMouseDragged:NSEventTypeMouseMoved);
            rel.deltaX=(i&1)?-5:5; rel.deltaY=(i&2)?-3:3;
            if(drag) [v mouseDragged:rel]; else [v mouseMoved:rel];
            b=poll();
            check(RELATIVE,b.delta_x==rel.deltaX && b.delta_y==rel.deltaY &&
                  at(b,m.x+rel.deltaX,m.y+rel.deltaY) && b.buttons==NT_HID_MOUSE_LEFT);
            m=b;
        }
        [v mouseUp:event(t,bx,by,NSEventTypeLeftMouseUp)];
        check(UP,!poll().buttons);
    }
}
static void transition(View *v,Screen from,Screen to){
    reset();
    [v rightMouseDown:event(from,from.w*.25,from.h*.25,NSEventTypeRightMouseDown)];
    display(v,to);
    [v rightMouseDragged:event(to,to.w*.75,to.h*.75,NSEventTypeRightMouseDragged)];
    NtHidMouseState m=poll();
    check(SWITCH,at(m,1440,810) && m.buttons==NT_HID_MOUSE_RIGHT && !g_nt_hid_kbm_captured);
    [v rightMouseUp:event(to,to.w*.75,to.h*.75,NSEventTypeRightMouseUp)];
    check(SWITCH,!poll().buttons);
}
int main(void){ @autoreleasepool {
    nt_hid_kbm_init(&g_nt_hid_kbm);
    View *v=app=[View new]; v.layer=[Surface new];
    // Independent pixel rectangles from present_viewport, including asymmetric bars.
    Screen a={2,13,17,3016,1890,0,96,3016,1697}, b={1,-5,9,1921,900,160,0,1600,900};
    for(int pass=0;pass<2;pass++){
        test(v,a); transition(v,a,b);
        test(v,b); transition(v,b,a);
    }
    const char *names[N]={"move","drag","down","up","wheel","bars","capture","relative","switch"};
    unsigned failed=0,total=0;
    for(int j=0;j<N;j++){
        printf("%s=%u/%u ",names[j],count[j]-fail[j],count[j]);
        total+=count[j]; failed+=fail[j];
    }
    printf("\nheadless model 2x/1x twice, %u checks, %u failed\n",total,failed);
    return failed?1:0;
} }
'''


def run(front):
    helpers, methods = extract(front.read_text())
    source = MODEL.replace('@HELPERS@', helpers).replace('@METHODS@', methods)
    with tempfile.TemporaryDirectory(prefix='nt-sb-pixels-') as name:
        d = Path(name)
        (d/'view.m').write_text(source)
        env = dict(PATH='/usr/bin:/bin', HOME=name, CFFIXED_USER_HOME=name, TMPDIR=name+'/',
                   CLANG_MODULE_CACHE_PATH=str(d/'modules'))
        if os.getenv('DEVELOPER_DIR'):
            env['DEVELOPER_DIR'] = os.getenv('DEVELOPER_DIR')
        subprocess.run(['clang','-std=gnu11','-fobjc-arc','-fsanitize=address,undefined',
                        '-fno-sanitize-recover=all','-I',front.parent,'view.m',
                        '-framework','Foundation','-o','view'],env=env,cwd=d,check=True,timeout=90)
        return subprocess.run([d/'view'],cwd=d,env=env,timeout=15).returncode


if __name__ == '__main__':
    a = argparse.ArgumentParser(description=__doc__)
    a.add_argument('front_mac', type=Path)
    raise SystemExit(run(a.parse_args().front_mac.resolve()))
