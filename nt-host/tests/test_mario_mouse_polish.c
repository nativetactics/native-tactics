#include <assert.h>
#include <math.h>
#include <stdio.h>
#include "nt_mario_mouse.h"

static void test_dynamic_extent(void) {
    assert(nt_mario_pack_extent(0, 720) == 0);
    assert(nt_mario_pack_extent(32, 720) == 0);
    assert(nt_mario_pack_extent(16384, 720) == 0);
    assert(nt_mario_pack_extent(1280, 100) == 0);  /* aspect > 8 */

    uint64_t p1080 = nt_mario_pack_extent(1920, 1080);
    nt_mouse_rect r1080 = nt_mario_extent_rect(p1080);
    assert(r1080.left == 0 && r1080.top == 0 && r1080.right == 1920 && r1080.bottom == 1080);

    uint64_t p1440 = nt_mario_pack_extent(2560, 1440);
    nt_mouse_rect r1440 = nt_mario_extent_rect(p1440);
    assert(r1440.right == 2560 && r1440.bottom == 1440);

    nt_mouse_rect fallback = nt_mario_extent_rect(0);
    assert(fallback.right == NT_MOUSE_PANEL_W && fallback.bottom == NT_MOUSE_PANEL_H);
}

static void test_trackpad_scroll(void) {
    double acc = 0.0;
    /* Momentum events are always ignored. */
    assert(nt_mario_trackpad_scroll(&acc, 50.0, true, true, false) == 0.0);
    assert(acc == 0.0);

    /* Precise trackpad accumulates to 12.0 threshold. */
    assert(nt_mario_trackpad_scroll(&acc, 5.0, true, false, true) == 0.0);
    assert(nt_mario_trackpad_scroll(&acc, 5.0, true, false, false) == 0.0);
    assert(nt_mario_trackpad_scroll(&acc, 4.0, true, false, false) == 1.0);
    assert(fabs(acc - 2.0) < 1e-6);

    /* Direction reversal resets residual accumulator. */
    assert(nt_mario_trackpad_scroll(&acc, -12.0, true, false, false) == -1.0);
    assert(fabs(acc) < 1e-6);

    /* Phase began resets accumulator. */
    assert(nt_mario_trackpad_scroll(&acc, 10.0, true, false, false) == 0.0);
    assert(nt_mario_trackpad_scroll(&acc, 3.0, true, false, true) == 0.0);
    assert(fabs(acc - 3.0) < 1e-6);

    /* Discrete mouse wheel passes through clamped to [-6, 6]. */
    assert(nt_mario_trackpad_scroll(&acc, 1.0, false, false, false) == 1.0);
    assert(nt_mario_trackpad_scroll(&acc, -10.0, false, false, false) == -6.0);
    assert(nt_mario_trackpad_scroll(&acc, NAN, false, false, false) == 0.0);
}

static void test_focus_clear_parks_channels(void) {
    nt_mouse_capture cap = {0};
    nt_mouse_history hist = {0};
    nt_mouse_point pt = {640.5f, 360.5f};
    nt_mouse_set(&cap, pt, 1);
    nt_mouse_sample s1 = nt_mouse_take(&cap);
    assert(s1.active && s1.buttons == 1);

    nt_mouse_clear(&cap);
    nt_mouse_sample s2 = nt_mouse_take(&cap);
    assert(!s2.active && s2.buttons == 0 && s2.epoch == s1.epoch + 1);

    float out[NT_MOUSE_CHANNELS];
    nt_mouse_channels(&hist, s2, nt_mario_extent_rect(nt_mario_pack_extent(2560, 1440)), out);
    assert(out[1] == 0.f && out[12] == NT_MOUSE_PARKED && out[13] == NT_MOUSE_PARKED);
}

int main(void) {
    test_dynamic_extent();
    test_trackpad_scroll();
    test_focus_clear_parks_channels();
    puts("test_mario_mouse_polish: ALL PASS");
    return 0;
}
