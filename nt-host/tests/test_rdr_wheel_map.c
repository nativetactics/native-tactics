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
    assert(near(stick.x, .8f) && near(stick.y, -.6f));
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
    assert(near(stick.y, 1));
    assert(nt_rdr_wheel_map_context(T + 10 + NT_RDR_CONTEXT_NS) == NT_RDR_MOUSE_NONE);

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

    puts("test_rdr_wheel_map: PASS (flags, context, dead zone, both drag buttons, zoom and pad priority)");
}
