#!/usr/bin/env python3
"""Exercise the merged LEGO AppKit mouse handlers with the real PDA input state."""

import argparse
import re
import subprocess
import tempfile
from pathlib import Path


FIXTURE = r"""
#import <Cocoa/Cocoa.h>
#import <QuartzCore/CAMetalLayer.h>
#include "nt_lego_pointer_geometry.h"
#include "nt_lego_pda.h"
#include "nt_mario_mouse.h"

static NtLegoPdaInput pda;
static uint64_t event_time;
static bool pda_enabled, camera_enabled, g_lego_camera_drag;
static bool accepts_input = true, app_active = true, overlay_blocked;
static bool scanner_scroll_active, map_scroll_active;
static double scanner_scroll_units;
static float down_x, down_y, wheel_x, wheel_y, touch_x, touch_y;
static struct { bool kbd_on; } g_in = {true};
static double g_picture_aspect = 16.0 / 9.0;
static int scanner_scroll_events, map_scroll_events;
static int g_mouse_down, g_mouse_look_captured, g_rdr_map_buttons, g_mouse_look_enabled;
static int touches, lifts, rdr_moves, failures;
static int camera_moves, camera_cancels, camera_ups;
enum { NT_RDR_UI_MOVE, NT_RDR_MOUSE_WHEEL, NT_XCOM_EV_RMB_DOWN, NT_XCOM_EV_RMB_UP, NT_XCOM_EV_MOVE,
       NT_RDR_POINTER_DOWN, NT_RDR_POINTER_UP, NT_RDR_POINTER_MOVE };

static bool nt_lego_pda_enabled(void) { return pda_enabled; }
static void nt_lego_pda_cancel(void) { nt_lego_pda_abort(&pda); }
typedef struct { int id; float x, y; } dm_touch;
static void display_sleep_touch(void) {}
static void dm_touch_set(const dm_touch *touch, int count) {
    if (count == 1) {
        if (!touch || touch->id) abort();
        ++touches;
        touch_x = touch->x;
        touch_y = touch->y;
        nt_lego_pda_input(&pda, ++event_time, true, touch_x, touch_y);
        return;
    }
    if (count != 0) abort();
    ++lifts;
    nt_lego_pda_input(&pda, ++event_time, false, 0, 0);
}
static uint64_t now_ns(void) { return event_time; }
static int nt_rdr_wheel_map_context(uint64_t t) { (void)t; return NT_RDR_MOUSE_WHEEL; }
static void nt_rdr_wheel_map_clear(void) { abort(); }
static void nt_rdr_ui_mouse_feed(int kind, int x, int y, uint64_t t) {
    if (kind != NT_RDR_UI_MOVE || x != -1 || y != -1 || t != event_time) abort();
    ++rdr_moves;
}
static bool nt_mario_mouse_mode(void) { return false; }
static void nt_mario_mouse_reset_local(void) {}
static bool nt_sb_kbm_active(void) { return false; }
static bool nt_sw2_jmouse_active(void) { return false; }
static bool nt_lego_camera_mouse_enabled(void) { return camera_enabled; }
static bool s2pad_blocked(void) { return false; }
static bool nt_overlay_input_blocked(void) { return overlay_blocked; }
static bool nt_lego_camera_mouse_begin(float x, float y) { down_x = x; down_y = y; return true; }
static void nt_lego_camera_mouse_drag(double dx, double dy) { (void)dx; (void)dy; ++camera_moves; }
static void nt_lego_camera_mouse_end(void) { ++camera_ups; }
static void nt_lego_camera_abort_drag(void) { g_lego_camera_drag = false; ++camera_cancels; }
static bool nt_lego_scanner_scroll_at(float x, float y, double units) {
    if (!scanner_scroll_active || units == 0.0) return false;
    wheel_x = x;
    wheel_y = y;
    scanner_scroll_units = units;
    ++scanner_scroll_events;
    return true;
}
static bool nt_lego_map_scroll_at(float x, float y, double units) {
    if (!map_scroll_active || units == 0.0) return false;
    wheel_x = x;
    wheel_y = y;
    ++map_scroll_events;
    return true;
}

@interface FixtureWindow : NSObject
- (BOOL)isKeyWindow;
- (BOOL)isActive;
@end
@implementation FixtureWindow
- (BOOL)isKeyWindow { return accepts_input; }
- (BOOL)isActive { return app_active; }
@end
static FixtureWindow *fixture_window;
#undef NSApp
#define NSApp fixture_window

@interface FixturePointer : NSObject
@property NSPoint locationInWindow;
@property NSEventType type;
@property CGFloat deltaX, deltaY;
@property CGFloat scrollingDeltaY;
@property BOOL hasPreciseScrollingDeltas;
@property NSEventPhase momentumPhase;
- (NSWindow *)window;
@end
@implementation FixturePointer
- (NSWindow *)window { return (NSWindow *)fixture_window; }
@end

@interface FixtureView : NSView
@end
@implementation FixtureView
- (NSWindow *)window { return (NSWindow *)fixture_window; }
- (NSPoint)convertPoint:(NSPoint)point fromView:(NSView *)view { if (view) abort(); return point; }
- (BOOL)nt_xcom_mouse_event:(NSEvent *)event kind:(int)kind { (void)event; (void)kind; return NO; }
- (BOOL)nt_rdr_wheel_map_event:(NSEvent *)event kind:(int)kind { (void)event; (void)kind; return NO; }
@TRACKING@
@EXIT@
@POINT@
@TOUCH@
@LEFT_RELEASE@
@RIGHT@
@SCROLL@
@end

static NSEvent *right_event(NSEventType type, CGFloat x) {
    FixturePointer *event = [FixturePointer new];
    event.type = type;
    event.locationInWindow = NSMakePoint(x, 125);
    return (NSEvent *)event;
}

static NSEvent *camera_drag(CGFloat x) {
    FixturePointer *event = (FixturePointer *)right_event(NSEventTypeRightMouseDragged, x);
    event.deltaX = 15;
    return (NSEvent *)event;
}

static void check(bool valid, const char *description) {
    if (!valid) { fprintf(stderr, "FAIL %s\n", description); ++failures; }
}

int main(void) {
    @autoreleasepool {
        FixtureView *view = [[FixtureView alloc] initWithFrame:NSMakeRect(0, 0, 400, 180)];
        const void *owner = (__bridge const void *)view;
        NSEvent *exit_event = [NSEvent enterExitEventWithType:NSEventTypeMouseExited location:NSZeroPoint
                                               modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                                 eventNumber:1 trackingNumber:1 userData:NULL];
        if (!exit_event) return 2;
        [view updateTrackingAreas];
        check(view.trackingAreas.count == 1, "register one tracking area");
        check(!(view.trackingAreas.firstObject.options & NSTrackingEnabledDuringMouseDrag),
              "unchanged tracking options for other games");
        g_mouse_down = 1;
        [view mouseExited:exit_event];
        check(g_mouse_down && !lifts && rdr_moves == 1, "keep the normal exit path for other games");

        pda_enabled = true;
        [view updateTrackingAreas];
        check(view.trackingAreas.count == 1 &&
              (view.trackingAreas.firstObject.options & NSTrackingEnabledDuringMouseDrag),
              "track exit with the mouse button held");
        bool cancel;
        nt_lego_pda_read(&pda, owner, ++event_time, true, &cancel);
        nt_lego_pda_input(&pda, ++event_time, true, 0.3f, 0.6f);
        [view mouseExited:exit_event];
        check(!g_mouse_down && lifts == 1 && rdr_moves == 2, "exit drops the captured gesture");
        if (g_mouse_down) dm_touch_set(NULL, 0);
        check(!nt_lego_pda_read(&pda, owner, ++event_time, true, &cancel).count,
              "later release after reentry cannot dispatch the old click");

        nt_lego_pda_input(&pda, ++event_time, true, 0.3f, 0.6f);
        dm_touch_set(NULL, 0);
        check(nt_lego_pda_read(&pda, owner, ++event_time, true, &cancel).count == 1,
              "new click still works");
        check(!nt_lego_pda_read(&pda, owner, ++event_time, true, &cancel).count,
              "new click is delivered once");

        pda_enabled = false;
        camera_enabled = true;
        [view updateTrackingAreas];
        check(view.trackingAreas.firstObject.options & NSTrackingEnabledDuringMouseDrag,
              "track exit during camera-only gestures");
        fixture_window = [FixtureWindow new];
        [view rightMouseDown:right_event(NSEventTypeRightMouseDown, 0)];
        [view rightMouseDragged:camera_drag(100)];
        check(!camera_moves, "entering from the letterbox cannot start a camera drag");
        [view rightMouseDown:right_event(NSEventTypeRightMouseDown, 100)];
        check(down_x > 0.18f && down_x < 0.20f && down_y > 0.30f && down_y < 0.32f,
              "RMB point is normalized once inside the aspect-fit picture with Y down");
        [view rightMouseUp:right_event(NSEventTypeRightMouseUp, 100)];
        [view rightMouseDown:right_event(NSEventTypeRightMouseDown, 100)];
        [view rightMouseDragged:right_event(NSEventTypeRightMouseDragged, 100)];
        check(camera_moves == 1, "right drag inside the image feeds the camera");
        [view rightMouseDragged:camera_drag(300)];
        check(camera_moves == 2, "camera movement inside the image reaches the drag queue");
        check(down_x < 0.2f, "crossing the middle does not start a new drag");
        [view rightMouseDragged:right_event(NSEventTypeRightMouseDragged, 0)];
        [view rightMouseDragged:right_event(NSEventTypeRightMouseDragged, 100)];
        check(camera_moves == 2 && camera_cancels == 1, "leaving the picture cancels until another press");
        [view rightMouseDown:right_event(NSEventTypeRightMouseDown, 100)];
        [view mouseExited:exit_event];
        check(!g_lego_camera_drag && camera_cancels == 2, "exiting the window cancels an active camera drag");
        [view rightMouseDown:right_event(NSEventTypeRightMouseDown, 100)];
        [view rightMouseUp:right_event(NSEventTypeRightMouseUp, 100)];
        [view rightMouseDragged:right_event(NSEventTypeRightMouseDragged, 100)];
        check(camera_moves == 2 && camera_cancels == 2 && camera_ups == 2,
              "normal release ends the drag without cancelling its last delta");

        FixturePointer *scroll = [FixturePointer new];
        scroll.locationInWindow = NSMakePoint(100, 125);
        scroll.scrollingDeltaY = 2;
        NSEvent *event = (NSEvent *)scroll;
        check(![view nt_lego_pda_scroll_event:event] && !scanner_scroll_events,
              "wheel passes through when the scanner is closed");
        scanner_scroll_active = true;
        check([view nt_lego_pda_scroll_event:event] && scanner_scroll_units == 2,
              "positive discrete vertical wheel reaches the scanner");
        const float initial_wheel_x = wheel_x;
        scroll.locationInWindow = NSMakePoint(300, 125);
        scroll.hasPreciseScrollingDeltas = YES;
        scroll.scrollingDeltaY = -6;
        check([view nt_lego_pda_scroll_event:event] && scanner_scroll_units == -0.5,
              "precise negative scroll keeps sign and uses fractional units");
        check(initial_wheel_x < 0.2f && wheel_x > 0.8f && fabsf(wheel_y - down_y) < 0.000001f,
              "wheel uses its own position in the same coordinate system as RMB");
        scroll.momentumPhase = NSEventPhaseChanged;
        check(![view nt_lego_pda_scroll_event:event], "scanner rejects trackpad momentum");
        scroll.momentumPhase = NSEventPhaseNone;
        scroll.locationInWindow = NSZeroPoint;
        check(![view nt_lego_pda_scroll_event:event], "wheel outside the picture falls through");
        scroll.locationInWindow = NSMakePoint(100, 90);
        accepts_input = false;
        check(![view nt_lego_pda_scroll_event:event], "wheel without focus falls through");
        accepts_input = true;
        camera_enabled = false;
        check(![view nt_lego_pda_scroll_event:event] && scanner_scroll_events == 2,
              "non-LEGO wheel does not enter the scanner route");
        pda_enabled = true;
        map_scroll_active = true;
        check([view nt_lego_pda_scroll_event:event] && map_scroll_events == 1 && scanner_scroll_events == 2,
              "map wheel works without relative camera capture and does not also scroll the scanner");
        check(fabsf(wheel_x - initial_wheel_x) < 0.000001f && fabsf(wheel_y - down_y) > 0.01f,
              "map wheel forwards the current normalized pointer coordinates");

        camera_enabled = true;
        g_picture_aspect = 4.0 / 3.0;
        view.bounds = NSMakeRect(40, 20, 400, 180);
        FixturePointer *hit = [FixturePointer new];
        hit.locationInWindow = NSMakePoint(140, 145);
        [view rightMouseDown:(NSEvent *)hit];
        hit.type = NSEventTypeLeftMouseDown;
        check([view nt_lego_pda_touch_event:(NSEvent *)hit] && touches == 1 && g_mouse_down,
              "LMB inside the offset picture starts one contact");
        hit.scrollingDeltaY = 1;
        check([view nt_lego_pda_scroll_event:(NSEvent *)hit] &&
              touch_x == down_x && touch_x == wheel_x && touch_y == down_y && touch_y == wheel_y &&
              fabsf(touch_x - 0.08333f) < 0.001f && fabsf(touch_y - 0.30556f) < 0.001f,
              "LMB, RMB and wheel use the same picture point with a shifted origin and aspect");
        [view rightMouseUp:(NSEvent *)hit];
        hit.type = NSEventTypeRightMouseDragged;
        hit.locationInWindow = NSMakePoint(110, 145);
        check([view nt_lego_pda_touch_event:(NSEvent *)hit] && touches == 1 && g_mouse_down,
              "RMB fallback cannot move or cancel a held LMB contact");
        hit.type = NSEventTypeLeftMouseDragged;
        check([view nt_lego_pda_touch_event:(NSEvent *)hit] && touches == 1 && !g_mouse_down,
              "drag into a black bar cancels the existing touch");
        hit.locationInWindow = NSMakePoint(140, 145);
        [view nt_lego_pda_touch_event:(NSEvent *)hit];
        check(touches == 1, "reentry without a new press cannot start a second touch");
        hit.type = NSEventTypeLeftMouseDown;
        overlay_blocked = true;
        [view nt_lego_pda_touch_event:(NSEvent *)hit];
        overlay_blocked = false;
        app_active = false;
        [view nt_lego_pda_touch_event:(NSEvent *)hit];
        check(touches == 1, "overlay and inactive app block new PDA contacts");
        app_active = true;
        [view nt_lego_pda_touch_event:(NSEvent *)hit];
        check(touches == 2 && g_mouse_down, "new press resumes the contact after focus returns");
        const int lifts_before_overlay = lifts;
        overlay_blocked = true;
        hit.type = NSEventTypeLeftMouseUp;
        [view mouseUp:(NSEvent *)hit];
        check(!g_mouse_down && touches == 2 && lifts == lifts_before_overlay + 1 &&
              !nt_lego_pda_read(&pda, owner, ++event_time, true, &cancel).count,
              "release over an overlay cancels once and drops the stale click");
        fixture_window = nil;
    }
    if (failures) return 1;
    puts("LEGO AppKit pointer geometry, focus, camera, prompt source and PDA wheel passed");
    return 0;
}
"""


def extract_method(source, selector, return_type="void"):
    match = re.search(r"^- \(" + return_type + r"\)" + selector + r"[^\n]*\{\n.*?^\}", source, re.M | re.S)
    if not match:
        raise ValueError(f"{selector} is missing from the merged AppKit source")
    return match[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("front_mac", type=Path)
    args = parser.parse_args()
    front_mac = args.front_mac.read_text()
    tracking = extract_method(front_mac, "updateTrackingAreas")
    pointer_exit = extract_method(front_mac, "mouseExited:")
    event_point = "\n".join(extract_method(front_mac, method, "BOOL") for method in (
        "nt_lego_pointer_event_point:", "nt_lego_camera_accepts_event:"))
    pda_touch = extract_method(front_mac, "nt_lego_pda_touch_event:", "BOOL")
    left_dispatch = "    if ([self nt_lego_pda_touch_event:e]) return;"
    if left_dispatch not in extract_method(front_mac, "mouseDragged:"):
        parser.error("AppKit left drag must use the shared LEGO picture geometry")
    mouse_up = extract_method(front_mac, "mouseUp:")
    release_tail = mouse_up[mouse_up.index("    if (nt_lego_pda_enabled()") :]
    left_release = "- (void)mouseDragged:(NSEvent *)e {\n" + left_dispatch + "\n}\n"
    left_release += "- (void)mouseUp:(NSEvent *)e {\n" + release_tail
    right_mouse = "\n".join(extract_method(front_mac, method) for method in (
        "rightMouseDown:", "rightMouseDragged:", "rightMouseUp:"))
    pda_scroll = extract_method(front_mac, "nt_lego_pda_scroll_event:", "BOOL")
    left_mouse = extract_method(front_mac, "mouseDown:")
    scroll_route = extract_method(front_mac, "scrollWheel:")
    accepted = scroll_route.index("if ([self nt_lego_pda_scroll_event:e])")
    mario = scroll_route.index("if (!nt_mario_mouse_mode()", accepted)
    if scroll_route.rfind("nt_rdr_", 0, accepted) < 0:
        parser.error("merged AppKit source must keep the original wheel routing order")
    if any("nt_lego_prompts_" in route for route in (left_mouse, pda_touch, right_mouse, pda_scroll, scroll_route[accepted:mario])):
        parser.error("a pointer event changed prompts before the game accepted it for a player")
    baseline_tracking = tracking.replace(
        "    if (nt_lego_pda_enabled() || nt_lego_camera_mouse_enabled()) o |= NSTrackingEnabledDuringMouseDrag;\n", "")
    baseline_exit = re.sub(r"^    if \(g_mouse_down && nt_lego_pda_enabled\(\)\) \{\n.*?^    \}\n",
                           "", pointer_exit, count=1, flags=re.M | re.S)
    if tracking == baseline_tracking or pointer_exit == baseline_exit:
        parser.error("merged AppKit source must contain the pointer exit fix")
    headers = Path(__file__).resolve().parents[1] / "headers"
    with tempfile.TemporaryDirectory(prefix="nt-lego-appkit-") as directory:
        work = Path(directory)
        for name, tracking_method, exit_method in (
            ("baseline", baseline_tracking, baseline_exit),
            ("candidate", tracking, pointer_exit),
        ):
            source = work / f"{name}.m"
            source.write_text(FIXTURE.replace("@TRACKING@", tracking_method)
                              .replace("@EXIT@", exit_method).replace("@RIGHT@", right_mouse)
                              .replace("@POINT@", event_point)
                              .replace("@TOUCH@", pda_touch)
                              .replace("@LEFT_RELEASE@", left_release)
                              .replace("@SCROLL@", pda_scroll))
            executable = work / name
            subprocess.run(
                ["clang", "-O1", "-g", "-fobjc-arc", "-fsanitize=address,undefined",
                 "-I", str(args.front_mac.resolve().parent), "-I", str(headers), "-I", str(headers.parent / "include"),
                 "-framework", "Cocoa", "-framework", "QuartzCore", str(source), "-o", str(executable)],
                check=True,
            )
            result = subprocess.run([executable], text=True, capture_output=True)
            print(f"{name}: {result.stderr}{result.stdout}", end="", flush=True)
            if name == "baseline":
                if result.returncode != 1 or "FAIL later release after reentry" not in result.stderr:
                    raise RuntimeError("baseline did not reproduce the stale click")
            else:
                result.check_returncode()


if __name__ == "__main__":
    main()
