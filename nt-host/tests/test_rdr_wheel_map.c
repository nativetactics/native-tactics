#define NT_RDR_WHEEL_MAP_OWNER
#include "nt_rdr_wheel_map.h"
#include <assert.h>
#include <stdio.h>

#define T UINT64_C(500000000)

static bool event(NtRdrPointerEvent kind, unsigned button, float dx, float dy, float scroll, uint64_t now) {
    return nt_rdr_wheel_map_event(kind, button, 0, 0, dx, dy, scroll, now);
}

static bool near(float a, float b) { return fabsf(a - b) < 0.001f; }

int main(void) {
    assert(!nt_rdr_wheel_map_enabled(NULL, NULL));
    assert(nt_rdr_wheel_map_enabled(NULL, "1"));
    assert(nt_rdr_wheel_map_enabled("1", "0"));
    assert(!nt_rdr_wheel_map_enabled("0", "1"));
    assert(!nt_rdr_wheel_map_enabled("", "1"));
    assert(!event(NT_RDR_POINTER_MOVE, 0, 0, 0, 0, T));
    assert(nt_rdr_wheel_map_context(T) == NT_RDR_MOUSE_NONE);

    NtRdrStick stick = {0};
    assert(nt_rdr_wheel_sample(T, &stick));
    assert(nt_rdr_wheel_map_context(T - 1) == NT_RDR_MOUSE_WHEEL);
    assert(nt_rdr_wheel_map_context(T + 1) == NT_RDR_MOUSE_WHEEL);
    assert(!event(NT_RDR_POINTER_MOVE, 0, 0, 0, 0, T + 1));
    atomic_store(&g_nt_rdr_wheel_map_active, true);
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_MOVE, 0, .1f, .03f, 0, 0, 0, T + 1));
    assert(!nt_rdr_wheel_sample(T + 2, &stick));
    assert(stick.x == 0 && stick.y == 0);
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_MOVE, 0, .4f, -.3f, 0, 0, 0, T + 3));
    nt_rdr_wheel_sample(T + 4, &stick);
    assert(near(stick.x, .8f) && near(stick.y, .6f));
    stick = (NtRdrStick){0};
    nt_rdr_wheel_sample(T + 5, &stick);
    assert(near(stick.x, .8f)); // A stationary pointer keeps its sector.
    stick = (NtRdrStick){-0.3f, 0};
    nt_rdr_wheel_sample(T + 6, &stick);
    assert(near(stick.x, -.3f));
    stick = (NtRdrStick){0};
    nt_rdr_wheel_sample(T + 7, &stick);
    assert(stick.x == 0 && stick.y == 0); // Old cursor input does not resume after the pad.
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_MOVE, 0, 0, .4f, 0, -40, 0, T + 8));
    nt_rdr_wheel_sample(T + 9, &stick);
    assert(near(stick.y, -1));
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_MOVE, 0, 0, -.4f, 0, 40, 0, T + 10));
    stick = (NtRdrStick){0};
    nt_rdr_wheel_sample(T + 10, &stick);
    assert(near(stick.y, 1));
    assert(nt_rdr_wheel_map_context(T + 11 + NT_RDR_CONTEXT_NS) == NT_RDR_MOUSE_NONE);

    uint8_t pad[] = {128, 128, 128, 128};
    NtRdrMapInput map = {0};
    assert(nt_rdr_map_sample(T + 11, pad, &map));
    assert(nt_rdr_wheel_map_context(T + 11) == NT_RDR_MOUSE_MAP);
    assert(event(NT_RDR_POINTER_MOVE, 1, 12, -6, 0, T + 12));
    nt_rdr_map_sample(T + 13, pad, &map);
    assert(map.pan.x == 0 && map.pan.y == 0); // No drag without a button down.
    assert(event(NT_RDR_POINTER_DOWN, 1, 0, 0, 0, T + 14));
    assert(event(NT_RDR_POINTER_MOVE, 1, 12, -6, 0, T + 15));
    assert(event(NT_RDR_POINTER_UP, 1, 0, 0, 0, T + 16));
    assert(event(NT_RDR_POINTER_SCROLL, 0, 0, 0, .5f, T + 17));
    nt_rdr_map_sample(T + 18, pad, &map);
    assert(near(map.pan.x, -.5f) && near(map.pan.y, -.25f) && map.zl == 128 && map.zr == 0);
    map = (NtRdrMapInput){0};
    nt_rdr_map_sample(T + 19, pad, &map);
    assert(map.pan.x == 0 && map.pan.y == 0 && !map.zl && !map.zr);

    assert(event(NT_RDR_POINTER_DOWN, 2, 0, 0, 0, T + 20));
    assert(event(NT_RDR_POINTER_MOVE, 2, -60, 12, 0, T + 21));
    assert(event(NT_RDR_POINTER_SCROLL, 0, 0, 0, -1.5f, T + 22));
    nt_rdr_map_sample(T + 23, pad, &map);
    assert(map.pan.x == 1 && near(map.pan.y, .5f) && !map.zl && map.zr == 255);
    map = (NtRdrMapInput){0};
    nt_rdr_map_sample(T + 24, pad, &map);
    assert(!map.zl && map.zr == 128 && map.pan.x == 0);

    for (unsigned axis = 0; axis < 4; axis++) {
        pad[axis] = 160;
        assert(event(NT_RDR_POINTER_MOVE, 2, -60, 12, 0, T + 25 + axis));
        assert(event(NT_RDR_POINTER_SCROLL, 0, 0, 0, -1.f, T + 25 + axis));
        map = (NtRdrMapInput){{.25f, .5f}, 0, 0};
        nt_rdr_map_sample(T + 25 + axis, pad, &map);
        assert(map.pan.x == .25f && map.pan.y == .5f && !map.zl && !map.zr);
        pad[axis] = 128;
    }
    assert(event(NT_RDR_POINTER_SCROLL, 0, 0, 0, -1, T + 30));
    map = (NtRdrMapInput){{0}, 255, 0};
    nt_rdr_map_sample(T + 31, pad, &map);
    assert(map.zl == 255 && !map.zr);
    map = (NtRdrMapInput){0};
    nt_rdr_map_sample(T + 32, pad, &map);
    assert(!map.zl && !map.zr);

    nt_rdr_wheel_map_clear();
    assert(nt_rdr_wheel_map_context(T + 33) == NT_RDR_MOUSE_MAP);
    nt_rdr_map_sample(T + 34, pad, &map);
    assert(event(NT_RDR_POINTER_MOVE, 2, 24, 24, 0, T + 35));
    nt_rdr_map_sample(T + 36, pad, &map);
    assert(map.pan.x == 0 && map.pan.y == 0);
    assert(!event(NT_RDR_POINTER_SCROLL, 0, 0, 0, 1, T + 37 + NT_RDR_CONTEXT_NS));

    const uint64_t wheel = T + 2 * NT_RDR_CONTEXT_NS;
    assert(nt_rdr_wheel_sample(wheel, &stick));
    assert(event(NT_RDR_POINTER_SCROLL, 0, 0, 0, -.5f, wheel + 1));
    assert(nt_rdr_wheel_cycle(wheel + 2, true, false) == 0);
    assert(event(NT_RDR_POINTER_SCROLL, 0, 0, 0, -1.5f, wheel + 3));
    uint64_t first = wheel + 4;
    assert(nt_rdr_wheel_cycle(first, true, false) == -1);
    assert(nt_rdr_wheel_cycle(first + 1, true, false) == -1);
    assert(nt_rdr_wheel_cycle(first + NT_RDR_CYCLE_EDGE_NS, true, false) == 0);
    uint64_t second = first + 2 * NT_RDR_CYCLE_EDGE_NS;
    assert(nt_rdr_wheel_cycle(second, true, false) == -1);
    assert(nt_rdr_wheel_cycle(second + 1, false, false) == 0);
    assert(nt_rdr_wheel_cycle(second + 2, true, false) == 0);
    assert(event(NT_RDR_POINTER_SCROLL, 0, 0, 0, 1.f, second + 3));
    assert(nt_rdr_wheel_cycle(second + 4, true, false) == 1);
    assert(nt_rdr_wheel_cycle(second + 5, true, true) == 0);
    assert(nt_rdr_wheel_cycle(second + 6, true, false) == 0);
    assert(nt_rdr_wheel_cycle(second + NT_RDR_CONTEXT_NS, true, false) == 0);

    // Map cursor projection (Windows 0.33*mapHeight), click-to-waypoint, retarget A->B, toggle-off, zoom, drag
    const uint64_t m0 = second + 4 * NT_RDR_CONTEXT_NS;
    map = (NtRdrMapInput){0};
    assert(nt_rdr_map_sample(m0, pad, &map));
    float cpos[2] = {0, 0}, ctgt[2] = {0, 0}, calpha = 0.f;
    const float cam_wide[3] = {100.f, -200.f, 2000.f}; // halfH = 660.0
    // Click A at (-0.5, 0.25)
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_DOWN, 1, -0.5f, 0.25f, 0, 0, 0, m0 + 1));
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_UP, 1, 0, 0, 0, 0, 0, m0 + 2));
    nt_rdr_map_cursor_sample(m0 + 3, cpos, ctgt, &calpha, cam_wide);
    assert(near(cpos[0], 100.f - 0.5f * 660.f) && near(cpos[1], -200.f + 0.25f * 660.f));
    assert(near(ctgt[0], cpos[0]) && near(ctgt[1], cpos[1]) && near(calpha, 1.f));
    assert(nt_rdr_map_waypoint_click(m0 + 4)); // pulses DM_BTN_A
    assert(!nt_rdr_map_waypoint_click(m0 + 2 + NT_RDR_MAP_CLICK_PULSE_NS)); // pulse ends

    // Click B at (0.5, -0.25) -> retargets from A to B in one click
    const uint64_t m1 = m0 + 2 + NT_RDR_MAP_CLICK_PULSE_NS + 10;
    assert(nt_rdr_map_sample(m1, pad, &map) == false);
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_DOWN, 1, 0.5f, -0.25f, 0, 0, 0, m1 + 1));
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_UP, 1, 0, 0, 0, 0, 0, m1 + 2));
    nt_rdr_map_cursor_sample(m1 + 3, cpos, ctgt, &calpha, cam_wide);
    assert(near(cpos[0], 100.f + 0.5f * 660.f) && near(cpos[1], -200.f - 0.25f * 660.f));
    assert(nt_rdr_map_waypoint_click(m1 + 4));
    assert(nt_rdr_map_waypoint_retarget(m1 + 5) == 1); // distinct B -> move waypoint!

    // Click again right ON B -> toggles off (returns 0)
    const uint64_t m2 = m1 + 2 + NT_RDR_MAP_CLICK_PULSE_NS + 10;
    assert(nt_rdr_map_sample(m2, pad, &map) == false);
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_DOWN, 1, 0.5f, -0.25f, 0, 0, 0, m2 + 1));
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_UP, 1, 0, 0, 0, 0, 0, m2 + 2));
    nt_rdr_map_cursor_sample(m2 + 3, cpos, ctgt, &calpha, cam_wide);
    assert(nt_rdr_map_waypoint_retarget(m2 + 4) == 0); // same spot -> toggle off!

    // Zoomed-in camera (mapHeight = 800 -> halfH = 264) projects accurately
    const float cam_zoom[3] = {100.f, -200.f, 800.f};
    const uint64_t m3 = m2 + 2 + NT_RDR_MAP_CLICK_PULSE_NS + 10;
    assert(nt_rdr_map_sample(m3, pad, &map) == false);
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_MOVE, 0, 0.5f, 0.5f, 0, 0, 0, m3 + 1));
    nt_rdr_map_cursor_sample(m3 + 2, cpos, ctgt, &calpha, cam_zoom);
    assert(near(cpos[0], 100.f + 0.5f * 264.f) && near(cpos[1], -200.f + 0.5f * 264.f));

    // Drag (> 5pt) does NOT trigger waypoint click on UP
    const uint64_t m4 = m3 + 20;
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_DOWN, 1, 0.f, 0.f, 0, 0, 0, m4 + 1));
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_MOVE, 1, 0.1f, 0.f, 12.f, 0.f, 0, m4 + 2));
    assert(nt_rdr_wheel_map_event(NT_RDR_POINTER_UP, 1, 0, 0, 0, 0, 0, m4 + 3));
    assert(!nt_rdr_map_waypoint_click(m4 + 4));

    // A stick taking over the map cancels a queued mouse confirmation and retarget.
    const uint64_t handover = m4 + 10;
    assert(event(NT_RDR_POINTER_DOWN, 1, 0, 0, 0, handover));
    assert(event(NT_RDR_POINTER_UP, 1, 0, 0, 0, handover + 1));
    assert(nt_rdr_map_waypoint_click(handover + 2));
    pad[0] = 160;
    nt_rdr_map_sample(handover + 3, pad, &map);
    assert(!nt_rdr_map_waypoint_click(handover + 4));
    assert(g_nt_rdr_pointer.map_waypoint_retarget_until == 0);

    // A trigger taking over mid-click cancels the later mouse release as well.
    pad[0] = 128;
    assert(event(NT_RDR_POINTER_DOWN, 1, 0, 0, 0, handover + 5));
    map = (NtRdrMapInput){{0}, 0, 255};
    nt_rdr_map_sample(handover + 6, pad, &map);
    map = (NtRdrMapInput){0};
    nt_rdr_map_sample(handover + 7, pad, &map);
    assert(event(NT_RDR_POINTER_UP, 1, 0, 0, 0, handover + 8));
    assert(!nt_rdr_map_waypoint_click(handover + 9));
    assert(event(NT_RDR_POINTER_DOWN, 1, 0, 0, 0, handover + 10));
    assert(event(NT_RDR_POINTER_UP, 1, 0, 0, 0, handover + 11));
    assert(nt_rdr_map_waypoint_click(handover + 12));

    puts("test_rdr_wheel_map: PASS (flags, context, dead zone, drag, zoom, pad priority, wheel cycling, map waypoint and pad handover)");
}
