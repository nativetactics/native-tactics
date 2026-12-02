// Native Tactics M4 host QoL helpers (derived overlay). Pure, so unit tests compile without AppKit/HID.
#pragma once
#include <math.h>
#include <stdint.h>
#include <stdlib.h>

#define NT_STICK_MAX 32767
#define NT_STICK_MAX_SQ (32767LL * 32767LL)
#define NT_DISPLAY_IDLE_S 60.0
#define NT_HOME_HOLD_S 2.0

/* macOS virtual key codes in the mapped Mac keyboard layout are 0...127.
 * Each physical key owns its mask, including when two keys share one action.
 */
enum { NT_KBD_KEYS = 128 };
typedef struct { uint64_t held[NT_KBD_KEYS]; } nt_key_buttons;

static inline void nt_key_set(nt_key_buttons *keys, unsigned code, uint64_t mask) {
    if (code < NT_KBD_KEYS) keys->held[code] = mask;
}

static inline uint64_t nt_key_mask(const nt_key_buttons *keys) {
    uint64_t mask = 0;
    for (unsigned i = 0; i < NT_KBD_KEYS; i++) mask |= keys->held[i];
    return mask;
}

/* Exact circular clamp after independent-axis rounding (src25/gamepad.m). */
static inline void nt_clamp_stick_circle(int32_t *x, int32_t *y) {
    uint64_t radius_sq = (uint64_t)((int64_t)*x * *x) + (uint64_t)((int64_t)*y * *y);
    if (radius_sq <= NT_STICK_MAX_SQ) return;
    double fx = (double)*x, fy = (double)*y;
    double scale = (double)NT_STICK_MAX / hypot(fx, fy);
    int32_t cx = (int32_t)llrint(fx * scale), cy = (int32_t)llrint(fy * scale);
    while ((int64_t)cx * cx + (int64_t)cy * cy > NT_STICK_MAX_SQ) {
        int ax = abs(cx), ay = abs(cy);
        /* On a diagonal move both axes one unit toward zero to preserve the angle. */
        if (ax >= ay) cx += cx > 0 ? -1 : 1;
        if (ay >= ax) cy += cy > 0 ? -1 : 1;
    }
    *x = cx;
    *y = cy;
}

static inline void nt_clamp_stick_pair(int32_t a[4]) {
    nt_clamp_stick_circle(&a[0], &a[1]);
    nt_clamp_stick_circle(&a[2], &a[3]);
}

/* Fullscreen presentation: drop exclusive Hide* and add AutoHide* (src25/frontend.m). */
enum {
    NT_PRES_HIDE_MENU = 1u << 0,
    NT_PRES_HIDE_DOCK = 1u << 1,
    NT_PRES_AUTO_HIDE_MENU = 1u << 2,
    NT_PRES_AUTO_HIDE_DOCK = 1u << 3,
    NT_PRES_FULLSCREEN = 1u << 4,
};

static inline unsigned nt_fullscreen_presentation_options(unsigned proposed) {
    return (proposed & ~(NT_PRES_HIDE_MENU | NT_PRES_HIDE_DOCK))
         | NT_PRES_FULLSCREEN | NT_PRES_AUTO_HIDE_MENU | NT_PRES_AUTO_HIDE_DOCK;
}

/* R48: display-sleep idle snapshots are per input source (keyboard vs each pad slot).
 * Repeating P1 non-zero interleaved with P2 zero must not refresh forever.
 * R50: under DM_PAD_MERGE game slot is always 0 — history must key on physical device. */
enum { NT_DS_SRC_KB = 0, NT_DS_SRC_PAD0 = 1, NT_DS_SRC_N = 1 + 8 };
enum { NT_PHYS_N = 8 };

typedef struct {
    uint64_t btn;
    int32_t lx, ly, rx, ry;
    int have;
} nt_ds_snap;

typedef struct {
    const void *owner[NT_PHYS_N];
} nt_phys_map;

static inline int nt_phys_of(const nt_phys_map *m, const void *owner) {
    for (int i = 0; owner && i < NT_PHYS_N; i++) if (m->owner[i] == owner) return i;
    return -1;
}

static inline int nt_phys_take(nt_phys_map *m, const void *owner) {
    int p = nt_phys_of(m, owner);
    if (p >= 0 || !owner) return p;
    for (int i = 0; i < NT_PHYS_N; i++) if (!m->owner[i]) { m->owner[i] = owner; return i; }
    return -1;
}

static inline int nt_phys_free(nt_phys_map *m, const void *owner) {
    int p = nt_phys_of(m, owner);
    if (p >= 0) m->owner[p] = NULL;
    return p;
}

static inline void nt_phys_reset(nt_phys_map *m) {
    for (int i = 0; i < NT_PHYS_N; i++) m->owner[i] = NULL;
}

static inline int nt_ds_src_phys(int phys) {
    return NT_DS_SRC_PAD0 + (phys >= 0 && phys < NT_PHYS_N ? phys : 0);
}

/* Returns 1 if this source's report changed AND is non-zero (caller should touch idle timer). */
static inline int nt_ds_touch_changed(nt_ds_snap *s, uint64_t btn,
                                      int32_t lx, int32_t ly, int32_t rx, int32_t ry) {
    if (s->have && btn == s->btn && lx == s->lx && ly == s->ly && rx == s->rx && ry == s->ry)
        return 0;
    s->have = 1;
    s->btn = btn;
    s->lx = lx;
    s->ly = ly;
    s->rx = rx;
    s->ry = ry;
    return (btn || lx || ly || rx || ry) ? 1 : 0;
}

static inline void nt_ds_reset_all(nt_ds_snap snaps[NT_DS_SRC_N]) {
    for (int i = 0; i < NT_DS_SRC_N; i++) snaps[i].have = 0;
}

static inline void nt_ds_reset_one(nt_ds_snap snaps[NT_DS_SRC_N], int src) {
    if (src >= 0 && src < NT_DS_SRC_N) snaps[src].have = 0;
}
