#include <stdio.h>
#include "nt_mario_mouse.h"

static int checks, failures;

static void check(bool result, const char *label) {
    checks++;
    if (result) return;
    failures++;
    fprintf(stderr, "FAIL: %s\n", label);
}

static void check_channels(const float actual[NT_MOUSE_CHANNELS],
                           const float expected[NT_MOUSE_CHANNELS], const char *label) {
    checks++;
    for (unsigned i = 0; i < NT_MOUSE_CHANNELS; i++) {
        if (actual[i] == expected[i]) continue;
        failures++;
        fprintf(stderr, "FAIL: %s at channel %u: %.2f != %.2f\n",
                label, i, actual[i], expected[i]);
    }
}

static const nt_mouse_rect panel = {0, 0, 1280, 720};

static void test_view(void) {
    const double aspect = 16.0 / 9.0;
    nt_mouse_point first, second;
    // Match present_viewport when the picture occupies the entire drawable.
    for (int i = 0; i < 4; ++i) {
        double x = i & 1 ? 1499.75 : 0.25;
        double y = i & 2 ? 849.75 : 0.25;
        check(nt_mouse_view_point(x, y, 1500, 850, aspect, &second) &&
              second.x == (i & 1 ? 1279.5f : 0.5f) &&
              second.y == (i & 2 ? 0.5f : 719.5f), "full viewport within Metal aspect tolerance");
    }
    check(!nt_mouse_view_point(750, 0.25, 1500, 860, aspect, &second), "actual letterbox is not clickable");
    check(!nt_mouse_view_point(0.25, 425, 1540, 850, aspect, &second), "actual pillarbox is not clickable");
    check(nt_mouse_view_point(320, 180, 640, 360, aspect, &first), "logical view hit");
    check(nt_mouse_view_point(640, 360, 1280, 720, aspect, &second), "resized view hit");
    check(first.x == 640.5f && first.y == 360.5f, "logical pixel centre");
    check(first.x == second.x && first.y == second.y, "same fraction resolves after resize");
    check(nt_mouse_view_point(480, 120, 640, 360, aspect, &second) &&
          second.x == 960.5f && second.y == 480.5f, "AppKit Y converted to downwards");
    check(nt_mouse_view_point(320, 360, 640, 360, aspect, &second) &&
          second.y == 0.5f, "top edge starts at first pixel");
    check(nt_mouse_view_point(640, 0, 640, 360, aspect, &second) &&
          second.x == 1279.5f && second.y == 719.5f, "bottom right stays within panel");
    check(!nt_mouse_view_point(90, 360, 1600, 720, aspect, &second), "side letterbox is outside");
    check(!nt_mouse_view_point(640, 20, 1280, 800, aspect, &second), "bottom letterbox is outside");
    check(!nt_mouse_view_point(NAN, 20, 1280, 800, aspect, &second), "invalid point rejected");
    check(!nt_mouse_view_point(0, 0, 0, 800, aspect, &second), "empty view rejected");
}

static void test_pointer_channels(void) {
    nt_mouse_capture capture = {0};
    nt_mouse_history history = {0};
    nt_mouse_rect rect = {100, 200, 2660, 1640};
    float out[NT_MOUSE_CHANNELS];
    nt_mouse_set(&capture, (nt_mouse_point){640.5f, 360.5f}, 0x83);
    nt_mouse_channels(&history, nt_mouse_take(&capture), rect, out);
    check_channels(out, (float[NT_MOUSE_CHANNELS]){1, 1, 1, [8] = 1, [12] = 1381, 921},
                   "first tick, three independent buttons and native coordinates");

    nt_mouse_set(&capture, (nt_mouse_point){642.5f, 359.5f}, 0x83);
    nt_mouse_channels(&history, nt_mouse_take(&capture), rect, out);
    check_channels(out, (float[NT_MOUSE_CHANNELS]){
        1, 1, 1, [8] = 1, [9] = 4, -2, 0, 1385, 919
    }, "move delta in native coordinates");
    nt_mouse_channels(&history, nt_mouse_take(&capture), rect, out);
    check_channels(out, (float[NT_MOUSE_CHANNELS]){1, 1, 1, [8] = 1, [12] = 1385, 919},
                   "idle tick keeps held buttons, consumes delta");

    nt_mouse_point same = {642.5f, 359.5f};
    nt_mouse_set(&capture, same, 0);
    nt_mouse_set(&capture, same, 0x04);
    nt_mouse_set(&capture, same, 0);
    nt_mouse_channels(&history, nt_mouse_take(&capture), rect, out);
    check_channels(out, (float[NT_MOUSE_CHANNELS]){1, [3] = 1, [12] = 1385, 919},
                   "press and release between ticks yields one click");
    nt_mouse_channels(&history, nt_mouse_take(&capture), rect, out);
    check_channels(out, (float[NT_MOUSE_CHANNELS]){1, [12] = 1385, 919},
                   "short click clears on the next tick");
    nt_mouse_channels(&history, nt_mouse_take(&capture), panel, out);
    check_channels(out, (float[NT_MOUSE_CHANNELS]){1, [12] = 642.5f, 359.5f},
                   "guest resize rebases without synthetic movement");

    nt_mouse_rect invalid = {INT32_MIN, 0, INT32_MAX, 0};
    nt_mouse_channels(&history, nt_mouse_take(&capture), invalid, out);
    check_channels(out, (float[NT_MOUSE_CHANNELS]){1, [12] = 642.5f, 359.5f},
                   "invalid rectangle falls back without integer overflow");
}

static void test_wheel_and_focus(void) {
    nt_mouse_capture capture = {0};
    nt_mouse_history history = {0};
    float out[NT_MOUSE_CHANNELS];
    nt_mouse_set(&capture, (nt_mouse_point){0.5f, 0.5f}, 0);
    nt_mouse_add_wheel(&capture, 0.5);
    check(nt_mouse_take(&capture).wheel_notches == 0, "partial notch waits");
    nt_mouse_add_wheel(&capture, INFINITY);
    nt_mouse_add_wheel(&capture, 0.75);
    nt_mouse_sample sample = nt_mouse_take(&capture);
    check(sample.wheel_notches == 1 && capture.wheel_lines == 0.25, "notch consumed with remainder");
    for (int i = 0; i < NT_MOUSE_WHEEL_TICKS + 1; i++) {
        nt_mouse_channels(&history, i ? nt_mouse_take(&capture) : sample, panel, out);
        check_channels(out, (float[NT_MOUSE_CHANNELS]){
            1, [11] = i < NT_MOUSE_WHEEL_TICKS, 0.5f, 0.5f
        }, "one notch produces exactly eight wheel ticks");
    }
    nt_mouse_add_wheel(&capture, 100);
    nt_mouse_channels(&history, nt_mouse_take(&capture), panel, out);
    check(history.wheel_ticks == NT_MOUSE_WHEEL_MAX_TICKS - 1, "wheel tail capped");
    nt_mouse_add_wheel(&capture, -1.5);
    nt_mouse_channels(&history, nt_mouse_take(&capture), panel, out);
    check(out[11] == -1 && history.wheel_ticks == NT_MOUSE_WHEEL_TICKS - 1,
          "reversal drops the previous direction's tail");

    nt_mouse_set(&capture, (nt_mouse_point){11.5f, 6.5f}, 1);
    nt_mouse_clear(&capture);
    nt_mouse_set(&capture, (nt_mouse_point){50.5f, 60.5f}, 0);
    nt_mouse_channels(&history, nt_mouse_take(&capture), panel, out);
    check_channels(out, (float[NT_MOUSE_CHANNELS]){1, [12] = 50.5f, 60.5f},
                   "focus round trip between ticks clears click, delta and wheel tail");
    nt_mouse_clear(&capture);
    nt_mouse_add_wheel(&capture, 1);
    nt_mouse_channels(&history, nt_mouse_take(&capture), panel, out);
    check_channels(out, (float[NT_MOUSE_CHANNELS]){1, [12] = NT_MOUSE_PARKED, NT_MOUSE_PARKED},
                   "inactive pointer is parked and all inputs are clear");
}

static void test_leave_bounds_park(void) {
    /* R57: Down→Up inside → leave_bounds → take() active click, next take() parked. */
    nt_mouse_capture capture = {0};
    nt_mouse_set(&capture, (nt_mouse_point){100.5f, 200.5f}, 1);
    nt_mouse_set(&capture, (nt_mouse_point){100.5f, 200.5f}, 0); /* Up keeps pending_down */
    check(capture.pending_down == 1, "Up queues pending_down");
    nt_mouse_leave_bounds(&capture);
    check(capture.active && capture.pending_down == 1 && capture.park_after_take,
          "leave_bounds keeps pending + park_after_take");
    nt_mouse_sample first = nt_mouse_take(&capture);
    check(first.active && (first.buttons & 1), "first take publishes active click");
    check(!capture.active && !capture.park_after_take, "after take capture parked");
    nt_mouse_sample second = nt_mouse_take(&capture);
    check(!second.active, "second take without AppKit event is inactive");
}

static void test_reenter_before_take(void) {
    /* R59: Down→Up→leave → set(inside before take) clears park; take#2 stays active. */
    nt_mouse_capture capture = {0};
    nt_mouse_set(&capture, (nt_mouse_point){100.5f, 200.5f}, 1);
    nt_mouse_set(&capture, (nt_mouse_point){100.5f, 200.5f}, 0);
    nt_mouse_leave_bounds(&capture);
    check(capture.park_after_take == 1 && capture.pending_down == 1,
          "leave queues park_after_take");
    nt_mouse_set(&capture, (nt_mouse_point){110.5f, 210.5f}, 0); /* re-enter before take */
    check(capture.park_after_take == 0 && capture.pending_down == 1 && capture.active,
          "re-enter clears park, keeps pending_down");
    nt_mouse_sample first = nt_mouse_take(&capture);
    check(first.active && (first.buttons & 1), "take #1 active+click");
    check(capture.active && !capture.park_after_take, "after take #1 still active (no park)");
    nt_mouse_sample second = nt_mouse_take(&capture);
    check(second.active, "take #2 stays active, does NOT park");
}

int main(void) {
    test_view();
    test_pointer_channels();
    test_wheel_and_focus();
    test_leave_bounds_park();
    test_reenter_before_take();
    printf("test_m5b_mouse: %d checks, %d channel or condition failures\n", checks, failures);
    return failures != 0;
}
