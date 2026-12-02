/* AppKit produces mouse events; the guest consumes them only in the native
 * weapon-wheel selection and WorldMap input paths. */
#pragma once

#include "nt_rdr_mouse.h"
#include <stdbool.h>
#include <pthread.h>

typedef enum { NT_RDR_MOUSE_NONE, NT_RDR_MOUSE_WHEEL, NT_RDR_MOUSE_MAP } NtRdrMouseContext;
typedef enum { NT_RDR_POINTER_MOVE, NT_RDR_POINTER_DOWN, NT_RDR_POINTER_UP, NT_RDR_POINTER_SCROLL } NtRdrPointerEvent;

static inline bool nt_rdr_wheel_map_enabled(const char *value, const char *ui_mouse) {
    const char *flag = value ? value : ui_mouse;
    return flag && !strcmp(flag, "1");
}

bool nt_rdr_wheel_map_active(void);
NtRdrMouseContext nt_rdr_wheel_map_context(uint64_t now);
NtRdrMouseContext nt_rdr_wheel_map_event(NtRdrPointerEvent event, unsigned button, float x, float y,
                                        float dx, float dy, float scroll, uint64_t now);
void nt_rdr_wheel_map_clear(void);
int nt_rdr_wheel_cycle(uint64_t now, bool wheel_held, bool direction_held);
bool nt_rdr_map_waypoint_click(uint64_t now);

#ifdef NT_RDR_WHEEL_MAP_OWNER
#define NT_RDR_CONTEXT_NS UINT64_C(120000000)
#define NT_RDR_CYCLE_EDGE_NS UINT64_C(55000000)
#define NT_RDR_MAP_CLICK_PULSE_NS UINT64_C(80000000)
#define NT_RDR_MAP_RETARGET_NS UINT64_C(350000000)
#define NT_RDR_MAP_DRAG_THRESHOLD_PT 5.0f
/* Matches Windows RDR.exe 0x1405fdc6f (0x141d70930 = 0.330000013f). */
#define NT_RDR_MAP_HALF_HEIGHT_FACTOR 0.330000013f

typedef struct { float x, y; } NtRdrStick;
typedef struct { NtRdrStick pan; uint32_t zl, zr; } NtRdrMapInput;
_Static_assert(sizeof(NtRdrMapInput) == 16, "RDR map stub layout");

static atomic_bool g_nt_rdr_wheel_map_active;
static pthread_mutex_t g_nt_rdr_wheel_map_lock = PTHREAD_MUTEX_INITIALIZER;
static struct {
    NtRdrMouseContext context;
    uint64_t seen, map_input_time;
    unsigned held;
    bool wheel_moved;
    NtRdrStick cursor, drag;
    float scroll;
    float wheel_scroll;
    int wheel_step;
    uint64_t wheel_edge_until;
    /* Map cursor & waypoint click state */
    bool map_cursor_valid;
    NtRdrStick map_cursor;
    bool map_click_candidate;
    NtRdrStick map_down_pos;
    float map_drag_dist;
    NtRdrStick map_click_pos;
    uint64_t map_waypoint_pulse_until;
    uint64_t map_waypoint_retarget_until;
    bool map_has_last_wp;
    NtRdrStick map_last_cursor_world;
    NtRdrStick map_last_wp_world;
    float map_last_half_h;
} g_nt_rdr_pointer;

static bool nt_rdr_mouse_recent(uint64_t now, uint64_t event) {
    return event && (now <= event || now - event <= NT_RDR_CONTEXT_NS);
}

static void nt_rdr_wheel_clear_steps(void) {
    g_nt_rdr_pointer.wheel_scroll = 0;
    g_nt_rdr_pointer.wheel_step = 0;
    g_nt_rdr_pointer.wheel_edge_until = 0;
}

static void nt_rdr_map_clear_click(void) {
    g_nt_rdr_pointer.map_click_candidate = false;
    g_nt_rdr_pointer.map_drag_dist = 0;
    g_nt_rdr_pointer.map_waypoint_pulse_until = 0;
    g_nt_rdr_pointer.map_waypoint_retarget_until = 0;
}

static void nt_rdr_pointer_reset(void) {
    g_nt_rdr_pointer.held = 0;
    g_nt_rdr_pointer.wheel_moved = false;
    g_nt_rdr_pointer.cursor = (NtRdrStick){0};
    g_nt_rdr_pointer.drag = (NtRdrStick){0};
    g_nt_rdr_pointer.scroll = 0;
    g_nt_rdr_pointer.map_input_time = 0;
    g_nt_rdr_pointer.map_cursor_valid = false;
    g_nt_rdr_pointer.map_cursor = (NtRdrStick){0};
    nt_rdr_map_clear_click();
    nt_rdr_wheel_clear_steps();
}

static bool nt_rdr_pointer_seen(NtRdrMouseContext context, uint64_t now) {
    bool opened = context != g_nt_rdr_pointer.context || !nt_rdr_mouse_recent(now, g_nt_rdr_pointer.seen);
    if (opened) nt_rdr_pointer_reset();
    g_nt_rdr_pointer.context = context;
    g_nt_rdr_pointer.seen = now;
    return opened;
}

bool nt_rdr_wheel_map_active(void) { return atomic_load(&g_nt_rdr_wheel_map_active); }

NtRdrMouseContext nt_rdr_wheel_map_context(uint64_t now) {
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    NtRdrMouseContext context = nt_rdr_mouse_recent(now, g_nt_rdr_pointer.seen)
        ? g_nt_rdr_pointer.context : NT_RDR_MOUSE_NONE;
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
    return context;
}

void nt_rdr_wheel_map_clear(void) {
    if (!nt_rdr_wheel_map_active()) return;
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    nt_rdr_pointer_reset();
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
}

static float nt_rdr_pointer_limit(float value) { return fmaxf(-1.f, fminf(1.f, value)); }

/* x/y are measured from the picture center in half-picture heights, positive up.
 * AppKit deltas dx/dy are in view points, positive right/down. */
NtRdrMouseContext nt_rdr_wheel_map_event(NtRdrPointerEvent event, unsigned button, float x, float y,
                                        float dx, float dy, float scroll, uint64_t now) {
    if (!nt_rdr_wheel_map_active() || !isfinite(x) || !isfinite(y) ||
        !isfinite(dx) || !isfinite(dy) || !isfinite(scroll)) return NT_RDR_MOUSE_NONE;
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    NtRdrMouseContext used = NT_RDR_MOUSE_NONE;
    if (nt_rdr_mouse_recent(now, g_nt_rdr_pointer.seen)) {
        if (g_nt_rdr_pointer.context == NT_RDR_MOUSE_WHEEL) {
            if (event == NT_RDR_POINTER_MOVE) {
                g_nt_rdr_pointer.cursor = (NtRdrStick){x, y};
                g_nt_rdr_pointer.wheel_moved = true;
                used = NT_RDR_MOUSE_WHEEL;
            } else if (event == NT_RDR_POINTER_SCROLL) {
                g_nt_rdr_pointer.wheel_scroll = fmaxf(-3.f, fminf(3.f, g_nt_rdr_pointer.wheel_scroll + scroll));
                used = NT_RDR_MOUSE_WHEEL;
            }
        } else {
            if (!nt_rdr_mouse_recent(now, g_nt_rdr_pointer.map_input_time)) {
                g_nt_rdr_pointer.drag = (NtRdrStick){0};
                g_nt_rdr_pointer.scroll = 0;
            }
            if (event == NT_RDR_POINTER_DOWN) {
                g_nt_rdr_pointer.held |= button;
                g_nt_rdr_pointer.map_cursor = (NtRdrStick){x, y};
                g_nt_rdr_pointer.map_cursor_valid = true;
                if (button == 1) {
                    g_nt_rdr_pointer.map_down_pos = (NtRdrStick){x, y};
                    g_nt_rdr_pointer.map_drag_dist = 0;
                    g_nt_rdr_pointer.map_click_candidate = true;
                }
            }
            if (event == NT_RDR_POINTER_UP) {
                g_nt_rdr_pointer.held &= ~button;
                if (button == 1 && g_nt_rdr_pointer.map_click_candidate) {
                    g_nt_rdr_pointer.map_click_pos = g_nt_rdr_pointer.map_down_pos;
                    g_nt_rdr_pointer.map_cursor = g_nt_rdr_pointer.map_down_pos;
                    g_nt_rdr_pointer.map_cursor_valid = true;
                    g_nt_rdr_pointer.map_waypoint_pulse_until = now + NT_RDR_MAP_CLICK_PULSE_NS;
                    g_nt_rdr_pointer.map_waypoint_retarget_until = now + NT_RDR_MAP_RETARGET_NS;
                    g_nt_rdr_pointer.map_click_candidate = false;
                }
            }
            if (event == NT_RDR_POINTER_MOVE) {
                g_nt_rdr_pointer.map_cursor = (NtRdrStick){x, y};
                g_nt_rdr_pointer.map_cursor_valid = true;
                if (g_nt_rdr_pointer.held & button) {
                    if (button == 1 && g_nt_rdr_pointer.map_click_candidate) {
                        g_nt_rdr_pointer.map_drag_dist += hypotf(dx, dy);
                        if (g_nt_rdr_pointer.map_drag_dist >= NT_RDR_MAP_DRAG_THRESHOLD_PT) {
                            g_nt_rdr_pointer.map_click_candidate = false;
                        }
                    }
                    g_nt_rdr_pointer.drag.x = nt_rdr_pointer_limit(g_nt_rdr_pointer.drag.x - dx / 24.f);
                    g_nt_rdr_pointer.drag.y = nt_rdr_pointer_limit(g_nt_rdr_pointer.drag.y + dy / 24.f);
                }
            }
            if (event == NT_RDR_POINTER_SCROLL)
                g_nt_rdr_pointer.scroll = fmaxf(-8.f, fminf(8.f, g_nt_rdr_pointer.scroll + scroll));
            g_nt_rdr_pointer.map_input_time = now;
            used = NT_RDR_MOUSE_MAP;
        }
    }
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
    return used;
}

int nt_rdr_wheel_cycle(uint64_t now, bool wheel_held, bool direction_held) {
    if (!nt_rdr_wheel_map_active()) return 0;
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    if (!wheel_held || direction_held || g_nt_rdr_pointer.context != NT_RDR_MOUSE_WHEEL ||
        !nt_rdr_mouse_recent(now, g_nt_rdr_pointer.seen)) {
        nt_rdr_wheel_clear_steps();
    } else if (now >= g_nt_rdr_pointer.wheel_edge_until) {
        if (g_nt_rdr_pointer.wheel_step) {
            /* The game must read a release before the next press in the same direction. */
            g_nt_rdr_pointer.wheel_step = 0;
            g_nt_rdr_pointer.wheel_edge_until = now + NT_RDR_CYCLE_EDGE_NS;
        } else if (fabsf(g_nt_rdr_pointer.wheel_scroll) >= 1.f) {
            int step = g_nt_rdr_pointer.wheel_scroll > 0 ? 1 : -1;
            g_nt_rdr_pointer.wheel_scroll -= (float)step;
            g_nt_rdr_pointer.wheel_step = step;
            g_nt_rdr_pointer.wheel_edge_until = now + NT_RDR_CYCLE_EDGE_NS;
        }
    }
    int step = g_nt_rdr_pointer.wheel_step;
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
    return step;
}

bool nt_rdr_map_waypoint_click(uint64_t now) {
    if (!nt_rdr_wheel_map_active()) return false;
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    bool active = g_nt_rdr_pointer.context == NT_RDR_MOUSE_MAP &&
                  nt_rdr_mouse_recent(now, g_nt_rdr_pointer.seen) &&
                  g_nt_rdr_pointer.map_waypoint_pulse_until != 0 &&
                  now < g_nt_rdr_pointer.map_waypoint_pulse_until;
    if (active && !g_nt_rdr_pointer.map_has_last_wp && g_nt_rdr_pointer.map_last_half_h > 0.f) {
        g_nt_rdr_pointer.map_last_wp_world = g_nt_rdr_pointer.map_last_cursor_world;
        g_nt_rdr_pointer.map_has_last_wp = true;
    }
    if (!active && g_nt_rdr_pointer.map_waypoint_pulse_until != 0 &&
        now >= g_nt_rdr_pointer.map_waypoint_pulse_until) {
        g_nt_rdr_pointer.map_waypoint_pulse_until = 0;
    }
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
    return active;
}

static bool nt_rdr_wheel_sample(uint64_t now, NtRdrStick *stick) {
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    bool opened = nt_rdr_pointer_seen(NT_RDR_MOUSE_WHEEL, now);
    if (hypotf(stick->x, stick->y) >= 0.2f) {
        g_nt_rdr_pointer.wheel_moved = false;
        g_nt_rdr_pointer.cursor = (NtRdrStick){0};
    }
    if (g_nt_rdr_pointer.wheel_moved) {
        NtRdrStick cursor = g_nt_rdr_pointer.cursor;
        const float length = hypotf(cursor.x, cursor.y);
        /* The guest wheel reads positive Y down. Pointer coordinates go up. */
        *stick = length >= 0.16f ? (NtRdrStick){cursor.x / length, -cursor.y / length} : (NtRdrStick){0};
    }
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
    return opened;
}

static bool nt_rdr_map_pad(const uint8_t sticks[4], const NtRdrMapInput *input) {
    if (input->zl || input->zr) return true;
    for (size_t i = 0; i < 4; i += 2) {
        const float x = (sticks[i] - 127.5f) / 127.5f;
        const float y = (sticks[i + 1] - 127.5f) / 127.5f;
        if (x * x + y * y >= 0.15f * 0.15f) return true;
    }
    return false;
}

static bool nt_rdr_map_sample(uint64_t now, const uint8_t sticks[4], NtRdrMapInput *input) {
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    bool opened = nt_rdr_pointer_seen(NT_RDR_MOUSE_MAP, now);
    bool pad_active = nt_rdr_map_pad(sticks, input);
    if (pad_active) {
        g_nt_rdr_pointer.map_cursor_valid = false;
        nt_rdr_map_clear_click();
        g_nt_rdr_pointer.scroll = 0;
    } else if (nt_rdr_mouse_recent(now, g_nt_rdr_pointer.map_input_time)) {
        if (g_nt_rdr_pointer.drag.x || g_nt_rdr_pointer.drag.y) input->pan = g_nt_rdr_pointer.drag;
        float scroll = g_nt_rdr_pointer.scroll;
        if (scroll) {
            uint32_t level = (uint32_t)fmaxf(1, roundf(fminf(1, fabsf(scroll)) * 255.f));
            if (scroll > 0) input->zl = level;
            else input->zr = level;
            g_nt_rdr_pointer.scroll = scroll - copysignf(fminf(1, fabsf(scroll)), scroll);
        }
    } else {
        g_nt_rdr_pointer.scroll = 0;
    }
    g_nt_rdr_pointer.drag = (NtRdrStick){0};
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
    return opened;
}

/* Called at Switch main+0x12fdd2c (after stick pan, before bounds clamp & 0x12fe240).
 * center_and_height = { mapCenterX, mapCenterY, mapHeight }.
 * Converts normalized picture-center coordinates (x, y) into RDR map space using
 * Windows RDR.exe's exact formula: halfH = mapHeight * 0.33f; cursor = center + pos * halfH. */
static void nt_rdr_map_cursor_sample(uint64_t now, float cursor_pos[2], float cursor_target[2],
                                     float *cursor_alpha, const float center_and_height[3]) {
    const float center_x = center_and_height[0];
    const float center_y = center_and_height[1];
    const float map_height = center_and_height[2];
    if (!isfinite(center_x) || !isfinite(center_y) || !isfinite(map_height) || map_height <= 0.f) return;
    const float half_h = map_height * NT_RDR_MAP_HALF_HEIGHT_FACTOR;

    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    g_nt_rdr_pointer.map_last_half_h = half_h;
    bool pulsing = g_nt_rdr_pointer.map_waypoint_pulse_until != 0 &&
                   now < g_nt_rdr_pointer.map_waypoint_pulse_until;
    bool retargeting = g_nt_rdr_pointer.map_waypoint_retarget_until != 0 &&
                       now < g_nt_rdr_pointer.map_waypoint_retarget_until;
    if (g_nt_rdr_pointer.context == NT_RDR_MOUSE_MAP &&
        g_nt_rdr_pointer.map_cursor_valid &&
        (g_nt_rdr_pointer.held == 0 || pulsing)) {
        NtRdrStick pos = (pulsing || retargeting) ? g_nt_rdr_pointer.map_click_pos : g_nt_rdr_pointer.map_cursor;
        const float cx = center_x + pos.x * half_h;
        const float cy = center_y + pos.y * half_h;
        cursor_pos[0] = cx;
        cursor_pos[1] = cy;
        cursor_target[0] = cx;
        cursor_target[1] = cy;
        *cursor_alpha = 1.0f;
        g_nt_rdr_pointer.map_last_cursor_world = (NtRdrStick){cx, cy};
    } else {
        g_nt_rdr_pointer.map_last_cursor_world = (NtRdrStick){cursor_pos[0], cursor_pos[1]};
    }
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
}

/* Called at Switch main+0x12fe8fc right after native bl 0x12fcf10 removed an existing waypoint.
 * Returns 1 to immediately place a new waypoint at the clicked point B (0x12fe90c),
 * or 0 to keep the native toggle-off behavior (0x12fec38). */
static int nt_rdr_map_waypoint_retarget(uint64_t now) {
    int move = 0;
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    if (g_nt_rdr_pointer.map_waypoint_retarget_until != 0 &&
        now < g_nt_rdr_pointer.map_waypoint_retarget_until) {
        g_nt_rdr_pointer.map_waypoint_retarget_until = 0;
        const float tol = fmaxf(12.0f, 0.04f * g_nt_rdr_pointer.map_last_half_h);
        const float dx = g_nt_rdr_pointer.map_last_cursor_world.x - g_nt_rdr_pointer.map_last_wp_world.x;
        const float dy = g_nt_rdr_pointer.map_last_cursor_world.y - g_nt_rdr_pointer.map_last_wp_world.y;
        if (!g_nt_rdr_pointer.map_has_last_wp || hypotf(dx, dy) >= tol) {
            g_nt_rdr_pointer.map_last_wp_world = g_nt_rdr_pointer.map_last_cursor_world;
            g_nt_rdr_pointer.map_has_last_wp = true;
            move = 1;
        } else {
            g_nt_rdr_pointer.map_has_last_wp = false;
            move = 0;
        }
    } else {
        g_nt_rdr_pointer.map_has_last_wp = false;
    }
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
    return move;
}
#endif
