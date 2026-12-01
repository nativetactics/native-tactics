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
                                        bool captured, float dx, float dy, float scroll, uint64_t now);
void nt_rdr_wheel_map_clear(void);

#ifdef NT_RDR_WHEEL_MAP_OWNER
#define NT_RDR_CONTEXT_NS UINT64_C(120000000)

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
} g_nt_rdr_pointer;

static bool nt_rdr_mouse_recent(uint64_t now, uint64_t event) {
    return event && now >= event && now - event <= NT_RDR_CONTEXT_NS;
}

static void nt_rdr_pointer_reset(void) {
    g_nt_rdr_pointer.held = 0;
    g_nt_rdr_pointer.wheel_moved = false;
    g_nt_rdr_pointer.cursor = (NtRdrStick){0};
    g_nt_rdr_pointer.drag = (NtRdrStick){0};
    g_nt_rdr_pointer.scroll = 0;
    g_nt_rdr_pointer.map_input_time = 0;
}

static void nt_rdr_pointer_seen(NtRdrMouseContext context, uint64_t now) {
    if (context != g_nt_rdr_pointer.context || !nt_rdr_mouse_recent(now, g_nt_rdr_pointer.seen))
        nt_rdr_pointer_reset();
    g_nt_rdr_pointer.context = context;
    g_nt_rdr_pointer.seen = now;
}

bool nt_rdr_wheel_map_active(void) { return atomic_load(&g_nt_rdr_wheel_map_active); }

NtRdrMouseContext nt_rdr_wheel_map_context(uint64_t now) {
    if (!nt_rdr_wheel_map_active()) return NT_RDR_MOUSE_NONE;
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
    g_nt_rdr_pointer.seen = 0;
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
}

static float nt_rdr_pointer_limit(float value) { return fmaxf(-1.f, fminf(1.f, value)); }

/* x/y are measured from the picture center in half-picture heights, positive up.
 * AppKit deltas dx/dy are in view points, positive right/down. For a captured
 * mouse the caller supplies scaled deltas as x/y. */
NtRdrMouseContext nt_rdr_wheel_map_event(NtRdrPointerEvent event, unsigned button, float x, float y,
                                        bool captured, float dx, float dy, float scroll, uint64_t now) {
    if (!nt_rdr_wheel_map_active() || !isfinite(x) || !isfinite(y) ||
        !isfinite(dx) || !isfinite(dy) || !isfinite(scroll)) return NT_RDR_MOUSE_NONE;
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    NtRdrMouseContext used = NT_RDR_MOUSE_NONE;
    if (nt_rdr_mouse_recent(now, g_nt_rdr_pointer.seen)) {
        if (g_nt_rdr_pointer.context == NT_RDR_MOUSE_WHEEL) {
            if (event == NT_RDR_POINTER_MOVE) {
                if (captured) {
                    x += g_nt_rdr_pointer.cursor.x;
                    y += g_nt_rdr_pointer.cursor.y;
                    const float length = hypotf(x, y);
                    if (length > 1.f) { x /= length; y /= length; }
                }
                g_nt_rdr_pointer.cursor = (NtRdrStick){x, y};
                g_nt_rdr_pointer.wheel_moved = true;
                used = NT_RDR_MOUSE_WHEEL;
            }
        } else {
            if (!nt_rdr_mouse_recent(now, g_nt_rdr_pointer.map_input_time)) {
                g_nt_rdr_pointer.drag = (NtRdrStick){0};
                g_nt_rdr_pointer.scroll = 0;
            }
            if (event == NT_RDR_POINTER_DOWN) g_nt_rdr_pointer.held |= button;
            if (event == NT_RDR_POINTER_UP) g_nt_rdr_pointer.held &= ~button;
            if (event == NT_RDR_POINTER_MOVE && (g_nt_rdr_pointer.held & button)) {
                g_nt_rdr_pointer.drag.x = nt_rdr_pointer_limit(g_nt_rdr_pointer.drag.x - dx / 24.f);
                g_nt_rdr_pointer.drag.y = nt_rdr_pointer_limit(g_nt_rdr_pointer.drag.y + dy / 24.f);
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

static void nt_rdr_wheel_sample(uint64_t now, NtRdrStick *stick) {
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    nt_rdr_pointer_seen(NT_RDR_MOUSE_WHEEL, now);
    if (hypotf(stick->x, stick->y) >= 0.2f) {
        g_nt_rdr_pointer.wheel_moved = false;
        g_nt_rdr_pointer.cursor = (NtRdrStick){0};
    }
    if (g_nt_rdr_pointer.wheel_moved) {
        NtRdrStick cursor = g_nt_rdr_pointer.cursor;
        const float length = hypotf(cursor.x, cursor.y);
        *stick = length >= 0.16f ? (NtRdrStick){cursor.x / length, cursor.y / length} : (NtRdrStick){0};
    }
    pthread_mutex_unlock(&g_nt_rdr_wheel_map_lock);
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

static void nt_rdr_map_sample(uint64_t now, const uint8_t sticks[4], NtRdrMapInput *input) {
    pthread_mutex_lock(&g_nt_rdr_wheel_map_lock);
    nt_rdr_pointer_seen(NT_RDR_MOUSE_MAP, now);
    if (!nt_rdr_map_pad(sticks, input) && nt_rdr_mouse_recent(now, g_nt_rdr_pointer.map_input_time)) {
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
}
#endif
