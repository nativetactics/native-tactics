/* Mario M5b Slice 3: HUD Space/Cached + TACTICAM native-request bridge.
 * Owner TU = loader.c with NT_MARIO_TACTICAM_OWNER (after relocate / m5b post_load).
 * Opt-in: DM_UI_NATIVE_REQUEST=1 or STM_UI_NATIVE_REQUEST=1.
 * STUB slots NT5BTAC1/NT5BTAC2 stay 0 (transparent BL 1aa5b0) when unset.
 * Logic mirrors src25/mario_point_input.h (TTL 150 ms, snap ≤50 ms, press ≤2 s).
 */
#pragma once

#include <math.h>
#include <stdint.h>
#include <string.h>
#ifndef UINT64_MAX
#define UINT64_MAX ((uint64_t)-1)
#endif

enum { NT_MARIO_TAC1_MAGIC = 0x4E54354254414331ull }; /* NT5BTAC1 */
enum { NT_MARIO_TAC2_MAGIC = 0x4E54354254414332ull }; /* NT5BTAC2 */

enum { NT_TT_TTL_NS = 150000000ull };
enum { NT_TT_SNAP_MAX_AGE_NS = 50000000ull };
enum { NT_TT_PRESS_MAX_AGE_NS = 2000000000ull };
enum { NT_TT_GEN_GAP_NS = 100000000ull };
enum { NT_TT_HUD_MAX_AGE_TICKS = 2 };
enum { NT_TT_PANEL_W = 1280, NT_TT_PANEL_H = 720 };

enum { NT_TT_HUD_SPACE_SLOT = 0x2f70c80ull };   /* 2f70c08+15*8 */
enum { NT_TT_HUD_CACHED_SLOT = 0x2f67760ull }; /* 2f676e8+15*8 */
enum { NT_TT_HUD_SPACE_ORIG = 0xbffa34ull };
enum { NT_TT_HUD_CACHED_ORIG = 0xd4e80cull };
enum { NT_TT_GA_CHECK_SLOT = 0x2ef9e10ull };   /* 2ef9df8+0x18 → 8a854c */
enum { NT_TT_GA_CHECK_ORIG = 0x8a854cull };
enum { NT_TT_VIEW_SLOT = 0x30689f0ull };       /* → 169c860 */
enum { NT_TT_VIEW_ORIG = 0x169c860ull };
enum { NT_TT_GA_VTABLE = 0x2ef9df8ull };
enum { NT_TT_UPDATE_ORIG = 0x1aa5b0ull };
enum { NT_TT_SET_ORIG = 0x1abfd0ull };
enum { NT_TT_ENABLE_GOT = 0x317ab00ull };
enum { NT_TT_DISABLE_GOT = 0x317ab50ull };
enum { NT_TT_ENCOUNTER_MGR_GOT = 0x3178458ull };
enum { NT_TT_GA_TAG_GOT = 0x3173ab0ull };
enum { NT_TT_CTX_GOT = 0x316ade0ull };
enum { NT_TT_RECV_OFF = 0x8afc88ull };
enum { NT_TT_FILTER_OFF = 0x1aa430ull };
/* src25 mario_point_input.h:177 — guest App → window → rect for HUD scale. */
enum { NT_TT_APP_GOT = 0x34132b0ull };
enum { NT_TT_APP_WINDOW_OFF = 0x318ull };
enum { NT_TT_WINDOW_RECT_OFF = 0x30ull };

/* Overlay 21ax / src25: MacHudRegion:MacRequestEnterPreparation */
#define NT_TT_HUD_REGION "MacHudRegion:MacRequestEnterPreparation"

void nt_mario_tacticam_post_load(void);
/* Combat/Exploration HUD overlap probe for M5c (TACTICAM region + empty flag). */
int nt_mario_tacticam_pointer_over_hud(float x, float y, int active);
/* R68: AppKit clear() epoch — park mouse; note_mouse_epoch rejects older samples. */
void nt_mario_tacticam_set_capture_epoch(uint64_t epoch);
void nt_mario_tacticam_note_mouse_epoch(float x, float y, uint8_t buttons, int active,
                                       uint64_t sample_epoch);

/* Pure helpers (unit-tested). */
static inline int nt_tt_action_index(const char *name) {
    if (!name) return -1;
    if (!strcmp(name, "EnableTacticalCamera")) return 0;
    if (!strcmp(name, "DisableTacticalCamera")) return 1;
    return -1;
}

static inline int nt_tt_action_view(int action) {
    return action == 1 ? 1 : 0; /* Disable needs view=1, Enable view=0 */
}

static inline int nt_tt_allowlisted(const char *name) {
    return nt_tt_action_index(name) >= 0;
}

static inline int nt_tt_age_ok(uint64_t now, uint64_t at, uint64_t max_age) {
    if (!at || now < at) return 0;
    return (now - at) <= max_age;
}

static inline int nt_tt_hud_name_ok(const char *name) {
    return name && !strcmp(name, NT_TT_HUD_REGION);
}

static inline int nt_tt_hud_geom_fresh(uint64_t mouse_tick, uint64_t region_tick) {
    return region_tick != 0 && mouse_tick >= region_tick &&
           (mouse_tick - region_tick) <= (uint64_t)NT_TT_HUD_MAX_AGE_TICKS;
}

/* Both HUD vtable slots must match expected originals before any write (R57). */
static inline int nt_tt_hud_slots_match(uintptr_t space_have, uintptr_t space_want,
                                        uintptr_t cached_have, uintptr_t cached_want) {
    return space_have == space_want && cached_have == cached_want;
}

/* src25 mario_point_input.h:78–89 — ray through inverse, not affine XY shortcut. */
static inline int nt_tt_hud_local_point(const float *m, float x, float y, float *u, float *v) {
    float a[4], b[4];
    for (unsigned j = 0; j < 4; j++) {
        a[j] = fmaf(m[4 + j], y, m[j] * x) + m[12 + j];
        b[j] = a[j] + m[8 + j];
    }
    const float epsilon = 1.1920928955078125e-07f;
    if (!isfinite(a[3]) || !isfinite(b[3]) || fabsf(a[3]) <= epsilon || fabsf(b[3]) <= epsilon)
        return 0;
    for (unsigned j = 0; j < 3; j++) {
        a[j] /= a[3];
        b[j] /= b[3];
    }
    float dz = b[2] - a[2];
    if (!isfinite(dz) || fabsf(dz) <= epsilon) return 0;
    float t = -a[2] / dz;
    *u = fmaf(t, b[0] - a[0], a[0]);
    *v = fmaf(t, b[1] - a[1], a[1]);
    return isfinite(*u) && isfinite(*v);
}

/* Panel XY (Y down) → UI with Y inversion and scale (src25:121–125,174–186). */
static inline void nt_tt_panel_to_ui(float pointer_x, float pointer_y, float panel_x, float panel_y,
                                    float ui_x, float ui_y, float sx, float sy, float *out_x,
                                    float *out_y) {
    *out_x = ui_x + (pointer_x - panel_x) * sx;
    *out_y = ui_y - (pointer_y - panel_y) * sy;
}

/* R59: guest window/viewport scale (src25:177–182). e.g. 2560×1440 → 2×2. */
static inline int nt_tt_window_scale(int32_t left, int32_t top, int32_t right, int32_t bottom,
                                     float *sx, float *sy) {
    if (right <= left || bottom <= top || !sx || !sy) return 0;
    *sx = (float)(right - left) / (float)NT_TT_PANEL_W;
    *sy = (float)(bottom - top) / (float)NT_TT_PANEL_H;
    return 1;
}

/* R59: mouse_serial bumps only on real change; mouse_tick every note → stable cal reachable. */
static inline int nt_tt_mouse_sample_changed(float ox, float oy, uint8_t ob, int oa, float nx,
                                             float ny, uint8_t nb, int na) {
    return ox != nx || oy != ny || ob != nb || oa != na;
}

static inline int nt_tt_cal_stable(uint64_t seen_serial, uint64_t seen_tick, uint64_t mouse_serial,
                                   uint64_t mouse_tick) {
    return seen_serial == mouse_serial && seen_tick + 1 == mouse_tick;
}

/* Match VM_PROT_READ|VM_PROT_WRITE; HUD install writes only on originally RW pages (R59). */
enum { NT_TT_PROT_READ = 1, NT_TT_PROT_WRITE = 2 };
static inline int nt_tt_prot_is_rw(int prot) {
    return (prot & NT_TT_PROT_READ) && (prot & NT_TT_PROT_WRITE);
}

static inline int nt_tt_hud_version_matches(unsigned current, unsigned v0) {
    return current == v0;
}

static inline int nt_tt_pointer_hits_region(float pointer_x, float pointer_y, int mouse_active,
                                           int cal_valid, float panel_x, float panel_y, float ui_x,
                                           float ui_y, float sx, float sy, const char *name,
                                           const float *inverse, float width, float height,
                                           uint64_t mouse_tick, uint64_t region_tick) {
    if (!mouse_active || !nt_tt_hud_name_ok(name)) return 0;
    if (!nt_tt_hud_geom_fresh(mouse_tick, region_tick)) return 0;
    if (!cal_valid || !inverse) return 0;
    float x, y;
    nt_tt_panel_to_ui(pointer_x, pointer_y, panel_x, panel_y, ui_x, ui_y, sx, sy, &x, &y);
    float u, v;
    if (!nt_tt_hud_local_point(inverse, x, y, &u, &v)) return 0;
    return u >= 0.f && v >= 0.f && u <= width && v <= height;
}

#ifdef NT_MARIO_TACTICAM_OWNER

#ifndef NT_MARIO_TACTICAM_TEST
#include "dm.h"
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#endif

#ifndef NT_MARIO_TACTICAM_TEST
typedef struct {
    const char *request;
    const char *name;
    uint64_t got;
    int view;
} nt_tt_action;

static const nt_tt_action g_nt_tt_actions[2] = {
    {"EnableTacticalCamera", "EnableTacticalCamera", NT_TT_ENABLE_GOT, 0},
    {"DisableTacticalCamera", "DisableTacticalCamera", NT_TT_DISABLE_GOT, 1},
};

typedef struct {
    uint8_t *manager;
    int action;
    uint64_t at;
    uintptr_t encounter;
    uint32_t gen;
    unsigned turn_epoch; /* M5c P2 gate epoch at request time */
} nt_tt_request;

typedef struct {
    uintptr_t encounter;
    int view;
    uint64_t at;
    uint32_t gen;
} nt_tt_snapshot;

typedef struct {
    uint64_t at;
    int view, valid;
    unsigned version;
    unsigned turn_epoch; /* M5c P2 gate epoch at press time */
} nt_tt_press;

typedef struct {
    char name[64];
    float inverse[16];
    float width, height;
    float hover_x, hover_y;
    uint64_t hover_tick, tick;
    int hover_ready, native_hover;
    uint8_t *widget;
} nt_tt_hud_region;

typedef struct {
    uint8_t *ui;
    float panel_x, panel_y, ui_x, ui_y, sx, sy;
    uint64_t seen_serial, seen_tick;
    int valid;
} nt_tt_hud_cal;

static struct {
    int installed, enabled, trace;
    uint8_t *main_base;
    uintptr_t hud_space_orig, hud_cached_orig;
    pthread_mutex_t mu;
    nt_tt_request request;
    int pending;
    nt_tt_snapshot snap;
    uintptr_t gen_enc;
    uint64_t gen_at;
    uint32_t gen;
    nt_tt_press press;
    nt_tt_hud_region hud;
    int hud_empty;
    unsigned hud_version;
    nt_tt_hud_cal cal;
    /* Latest mouse panel sample (filled by m5b tick publish hook). */
    float mouse_x, mouse_y;
    uint8_t mouse_buttons;
    int mouse_active;
    uint64_t mouse_serial, mouse_tick;
    uint64_t capture_epoch; /* mirrored from M5b/M5c clear(); note_mouse_epoch parks if stale */
} g_nt_tt = {
    .mu = PTHREAD_MUTEX_INITIALIZER,
    .hud_empty = 1,
};

static inline uint64_t nt_tt_now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000000ull + (uint64_t)t.tv_nsec;
}

static inline int nt_tt_env_on(void) {
    const char *a = getenv("DM_UI_NATIVE_REQUEST");
    const char *b = getenv("STM_UI_NATIVE_REQUEST");
    return (a && a[0] == '1' && !a[1]) || (b && b[0] == '1' && !b[1]);
}

static inline int nt_tt_build_ok(void) {
    const char *b = dm_main_build();
    return b && !strcmp(b, "3b39e0c06b8841f1baf0ea4d54286bfe");
}

/* R68: clear() raised capture_epoch — park immediately under tt mu. */
void nt_mario_tacticam_set_capture_epoch(uint64_t epoch) {
    pthread_mutex_lock(&g_nt_tt.mu);
    if (epoch > g_nt_tt.capture_epoch) {
        g_nt_tt.capture_epoch = epoch;
        if (g_nt_tt.mouse_active || g_nt_tt.mouse_buttons) g_nt_tt.mouse_serial++;
        g_nt_tt.mouse_active = 0;
        g_nt_tt.mouse_buttons = 0;
        g_nt_tt.mouse_x = -4096.f;
        g_nt_tt.mouse_y = -4096.f;
    }
    pthread_mutex_unlock(&g_nt_tt.mu);
}

/* Called from m5b mouse tick (same process) to feed HUD hit-tests.
 * R59: mouse_serial only on real (x,y,buttons,active) change; mouse_tick every call.
 * R68: sample_epoch < capture_epoch → park (clear between M5c publish and TACTICAM). */
void nt_mario_tacticam_note_mouse_epoch(float x, float y, uint8_t buttons, int active,
                                       uint64_t sample_epoch) {
    pthread_mutex_lock(&g_nt_tt.mu);
    if (sample_epoch < g_nt_tt.capture_epoch) {
        if (g_nt_tt.mouse_active || g_nt_tt.mouse_buttons) g_nt_tt.mouse_serial++;
        g_nt_tt.mouse_active = 0;
        g_nt_tt.mouse_buttons = 0;
        g_nt_tt.mouse_x = -4096.f;
        g_nt_tt.mouse_y = -4096.f;
        g_nt_tt.mouse_tick++;
        pthread_mutex_unlock(&g_nt_tt.mu);
        return;
    }
    if (nt_tt_mouse_sample_changed(g_nt_tt.mouse_x, g_nt_tt.mouse_y, g_nt_tt.mouse_buttons,
                                   g_nt_tt.mouse_active, x, y, buttons, active))
        g_nt_tt.mouse_serial++;
    g_nt_tt.mouse_x = x;
    g_nt_tt.mouse_y = y;
    g_nt_tt.mouse_buttons = buttons;
    g_nt_tt.mouse_active = active;
    g_nt_tt.mouse_tick++;
    pthread_mutex_unlock(&g_nt_tt.mu);
}

void nt_mario_tacticam_note_mouse(float x, float y, uint8_t buttons, int active) {
    nt_mario_tacticam_note_mouse_epoch(x, y, buttons, active, UINT64_MAX);
}

int nt_mario_tacticam_pointer_over_hud(float x, float y, int active) {
    nt_tt_hud_region r;
    nt_tt_hud_cal cal;
    int empty;
    uint64_t mouse_tick;
    pthread_mutex_lock(&g_nt_tt.mu);
    empty = g_nt_tt.hud_empty;
    r = g_nt_tt.hud;
    cal = g_nt_tt.cal;
    mouse_tick = g_nt_tt.mouse_tick;
    pthread_mutex_unlock(&g_nt_tt.mu);
    if (empty || !g_nt_tt.enabled) return 0;
    return nt_tt_pointer_hits_region(x, y, active, cal.valid, cal.panel_x, cal.panel_y, cal.ui_x,
                                     cal.ui_y, cal.sx, cal.sy, r.name, r.inverse, r.width,
                                     r.height, mouse_tick, r.tick);
}

static uintptr_t nt_tt_encounter_id(uint8_t *base) {
    uint8_t **slot = *(uint8_t ***)(base + NT_TT_ENCOUNTER_MGR_GOT);
    uint8_t *mgr = slot ? *slot : NULL;
    return mgr ? *(uintptr_t *)(mgr + 0x30) : 0;
}

static int nt_tt_view_now(uint8_t *base) {
    uint8_t cell[0x20] __attribute__((aligned(16))) = {0};
    uint8_t frame[0x30] __attribute__((aligned(16))) = {0};
    cell[0] = 0xa5;
    *(uint32_t *)(cell + 0x1c) = 1;
    *(uint8_t **)(frame + 0x20) = cell;
    ((void (*)(void *, uint8_t *))(base + NT_TT_VIEW_ORIG))(NULL, frame);
    return cell[0] <= 1 ? cell[0] : -1;
}

static void nt_tt_press_poll(void) {
    static uint32_t prev;
    float x, y;
    uint8_t buttons;
    int active, empty;
    nt_tt_hud_region r;
    nt_tt_hud_cal cal;
    nt_tt_snapshot snap;
    unsigned hud_version;
    uint64_t mouse_tick, now;
    /* R57: mouse, geometry, calibration, HUD version and snap under one mutex. */
    pthread_mutex_lock(&g_nt_tt.mu);
    x = g_nt_tt.mouse_x;
    y = g_nt_tt.mouse_y;
    buttons = g_nt_tt.mouse_buttons;
    active = g_nt_tt.mouse_active;
    empty = g_nt_tt.hud_empty;
    r = g_nt_tt.hud;
    cal = g_nt_tt.cal;
    snap = g_nt_tt.snap;
    hud_version = g_nt_tt.hud_version;
    mouse_tick = g_nt_tt.mouse_tick;
    now = nt_tt_now();
    pthread_mutex_unlock(&g_nt_tt.mu);
    uint32_t b = active ? buttons : 0;
    int edge = (b & 1) && !(prev & 1);
    prev = b;
    extern int nt_mario_m5c_p2_blocks_p1(void);
    extern unsigned nt_mario_m5c_turn_epoch(void);
    unsigned turn_now = nt_mario_m5c_turn_epoch();
    if (nt_mario_m5c_p2_blocks_p1()) {
        pthread_mutex_lock(&g_nt_tt.mu);
        g_nt_tt.press.valid = 0;
        pthread_mutex_unlock(&g_nt_tt.mu);
        return;
    }
    if (!edge) return;
    int hit = !empty &&
              nt_tt_pointer_hits_region(x, y, active, cal.valid, cal.panel_x, cal.panel_y, cal.ui_x,
                                       cal.ui_y, cal.sx, cal.sy, r.name, r.inverse, r.width,
                                       r.height, mouse_tick, r.tick);
    pthread_mutex_lock(&g_nt_tt.mu);
    if (!hit) {
        g_nt_tt.press.valid = 0;
    } else {
        uint64_t age = snap.at && now > snap.at ? now - snap.at : (snap.at ? 0 : UINT64_MAX);
        int view = snap.at && age <= NT_TT_SNAP_MAX_AGE_NS ? snap.view : -1;
        g_nt_tt.press = (nt_tt_press){now, view, 1, hud_version, turn_now};
    }
    pthread_mutex_unlock(&g_nt_tt.mu);
}

static uint8_t *nt_tt_frame_actions(uint8_t *base, uint8_t *frame) {
    uint8_t *list = *(uint8_t **)(frame + 0x830);
    if (!list) return NULL;
    uint8_t *data = *(uint8_t **)list;
    int n = *(int *)(list + 8);
    void *tag = *(void **)(base + NT_TT_GA_TAG_GOT);
    if (!data || !tag || n <= 0 || n > 64) return NULL;
    for (int i = 0; i < n; i++) {
        uint8_t *e = data + (size_t)i * 0x20;
        if (*(void **)(e + 0x18) == tag) {
            uint8_t *m = *(uint8_t **)e;
            return m && *(uintptr_t *)m == (uintptr_t)(base + NT_TT_GA_VTABLE) ? m : NULL;
        }
    }
    return NULL;
}

static void nt_tt_ui_request(uint8_t *base, uint8_t *frame, const char *name) {
    extern int nt_mario_m5c_p2_blocks_p1(void);
    extern unsigned nt_mario_m5c_turn_epoch(void);
    unsigned turn_now = nt_mario_m5c_turn_epoch();
    if (nt_mario_m5c_p2_blocks_p1()) {
        pthread_mutex_lock(&g_nt_tt.mu);
        g_nt_tt.press.valid = 0;
        pthread_mutex_unlock(&g_nt_tt.mu);
        LOG("[stm-ui-request] %s denied: player 2's turn (P1 TACTICAM)", name);
        return;
    }
    int a = nt_tt_action_index(name);
    if (a < 0) {
        LOG("[stm-ui-request] %s denied: action not in allowlist", name);
        return;
    }
    uint8_t *m = nt_tt_frame_actions(base, frame);
    if (!m) {
        LOG("[stm-ui-request] %s denied: no GameActions receiver in UI frame", name);
        return;
    }
    nt_tt_press pr;
    uint64_t pnow;
    pthread_mutex_lock(&g_nt_tt.mu);
    pnow = nt_tt_now();
    pr = g_nt_tt.press;
    g_nt_tt.press.valid = 0;
    pthread_mutex_unlock(&g_nt_tt.mu);
    const char *pwhy =
        !pr.valid || pnow < pr.at || pnow - pr.at > NT_TT_PRESS_MAX_AGE_NS
            ? "no press in region before release"
        : pr.view < 0                         ? "view at press unknown"
        : g_nt_tt_actions[a].view != pr.view ? "view changed between press and release"
        : pr.turn_epoch != turn_now           ? "turn epoch changed since press"
                                              : NULL;
    if (pwhy) {
        LOG("[stm-ui-request] %s denied: %s", g_nt_tt_actions[a].name, pwhy);
        return;
    }
    uintptr_t enc = nt_tt_encounter_id(base);
    pthread_mutex_lock(&g_nt_tt.mu);
    int replaced = g_nt_tt.pending;
    uint32_t gen = g_nt_tt.gen;
    g_nt_tt.request = (nt_tt_request){m, a, nt_tt_now(), enc, gen, turn_now};
    g_nt_tt.pending = 1;
    pthread_mutex_unlock(&g_nt_tt.mu);
    if (replaced) LOG("[stm-ui-request] earlier request denied: superseded by a new click");
}

static int nt_tt_group_inputs_only(const uint8_t *grp, int n, int depth) {
    if (n < 0 || n > 16 || depth > 4 || (n && !grp)) return 0;
    for (int i = 0; i < n; i++) {
        const uint8_t *g = grp + (size_t)i * 0xb0;
        if (*(const int *)(g + 0x58) || *(const int *)(g + 0x68) || *(const int *)(g + 0x78))
            return 0;
        int sub = *(const int *)(g + 0x38);
        if (sub && !nt_tt_group_inputs_only(*(const uint8_t *const *)(g + 0x30), sub, depth + 1))
            return 0;
    }
    return 1;
}

static const char *nt_tt_entry(uint8_t *base, uint8_t *self, void **ctx, unsigned ui,
                               unsigned cine, uint8_t *e, char *why, size_t wn) {
    int ng = *(int *)(e + 0x38), nl = *(int *)(e + 0x58), nx = *(int *)(e + 0x78),
        ns = *(int *)(e + 0x68);
    if (nl || nx) {
        snprintf(why, wn, "unsupported entry lists +0x50=%d +0x70=%d", nl, nx);
        return why;
    }
    if (ng && !nt_tt_group_inputs_only(*(const uint8_t *const *)(e + 0x30), ng, 0)) {
        snprintf(why, wn, "entry group +0x30 (n=%d) has non-input terms", ng);
        return why;
    }
    if (!(((int (*)(uint8_t *, uint8_t *, unsigned, unsigned))(base + NT_TT_FILTER_OFF))(
              self, e, ui, cine) &
          1)) {
        snprintf(why, wn, "UI/cinematic filter 0x1aa430 (ui=%u cine=%u)", ui, cine);
        return why;
    }
    uint8_t *conds = *(uint8_t **)(e + 0x60);
    if (ns < 0 || ns > 32 || (ns && !conds)) {
        snprintf(why, wn, "state list bounds n=%d", ns);
        return why;
    }
    for (int j = 0; j < ns; j++) {
        uint8_t *c = conds + (size_t)j * 0x40, *state = c + 0x30;
        uint16_t f = *(uint16_t *)(c + 0x29);
        int sid = *(int *)(state + 8);
        unsigned ign = f & 0xfd00u;
        if (f & 0x02fau) {
            snprintf(why, wn, "state %d has unsupported flags %#x (known-unused %#x ignored)", sid,
                     (unsigned)f, ign);
            return why;
        }
        int v = ((int (*)(uint8_t *, void **, void *))(base + NT_TT_GA_CHECK_ORIG))(self, ctx,
                                                                                    state) &
                1;
        if (!(v ^ (f & 1))) {
            snprintf(why, wn, "state %d false%s", sid, (f & 1) ? " (inverted)" : "");
            return why;
        }
    }
    return NULL;
}

static uint8_t *nt_tt_context(uint8_t *base) {
    uint8_t *slot = *(uint8_t **)(base + NT_TT_CTX_GOT);
    return slot ? *(uint8_t **)slot : NULL;
}

static const char *nt_tt_evaluate(uint8_t *base, uint8_t *self, void **ctx, unsigned ui,
                                  unsigned cine, const nt_tt_action *act, char *why, size_t wn) {
    extern int nt_mario_m5c_p2_blocks_p1(void);
    if (nt_mario_m5c_p2_blocks_p1()) return "player 2's turn (player 1 pointer)";
    if (*(uintptr_t *)self != (uintptr_t)(base + NT_TT_GA_VTABLE))
        return "receiver vtable is not GameActions";
    uint8_t *c = nt_tt_context(base);
    int p = 0;
    uint8_t *recv =
        c ? ((uint8_t * (*)(uint8_t *, int *, int))(base + NT_TT_RECV_OFF))(c, &p, 1) : NULL;
    if (recv != self) return "manager is not the current UI receiver";
    p = 0;
    if ((c ? ((uint8_t * (*)(uint8_t *, int *, int))(base + NT_TT_RECV_OFF))(c, &p, 0) : NULL) !=
        self)
        return "manager is not the consumer receiver 0x8afc88(ctx,0,0)";
    if (!*(void **)(self + 0x628)) return "no evaluator (+0x628 NULL, CheckState would pass unchecked)";
    uint8_t *eo = *(uint8_t **)(base + act->got);
    if (!eo) return "action enum object missing";
    int action = *(int *)(eo + 8), nflags = *(int *)(self + 0x50);
    uint8_t *flags = *(uint8_t **)(self + 0x48);
    if (!flags || action < 0 || action >= nflags || nflags > 4096)
        return "action enum outside the flag table";
    if (flags[action]) return "already active this tick (native input raised it)";
    uint8_t *ents = *(uint8_t **)(self + 0x38);
    int cnt = *(int *)(self + 0x40);
    if (!ents || cnt <= 0 || cnt > 4096) return "entry table bounds";
    char tmp[112];
    const char *first = NULL;
    for (int i = 0; i < cnt; i++) {
        uint8_t *e = ents + (size_t)i * 0xa8;
        if (*(int *)(e + 0x88) != action) continue;
        const char *r = nt_tt_entry(base, self, ctx, ui, cine, e, tmp, sizeof tmp);
        if (!r) return NULL;
        if (!first) {
            snprintf(why, wn, "%s", r);
            first = why;
        }
    }
    return first ? first : "no entry for the action";
}

static void nt_tt_actions_update(uint8_t *self, void **ctx, unsigned ui, unsigned cine) {
    uint8_t *base = g_nt_tt.main_base;
    if (!base || !g_nt_tt.enabled) {
        if (base)
            ((void (*)(uint8_t *, void **, unsigned, unsigned))(base + NT_TT_UPDATE_ORIG))(
                self, ctx, ui, cine);
        return;
    }
    ((void (*)(uint8_t *, void **, unsigned, unsigned))(base + NT_TT_UPDATE_ORIG))(self, ctx, ui,
                                                                                    cine);
    nt_tt_press_poll();
    nt_tt_request q = {0};
    nt_tt_snapshot snap = {0};
    int have = 0, expired = 0;
    uint64_t now, age = 0, snap_age = 0;
    pthread_mutex_lock(&g_nt_tt.mu);
    now = nt_tt_now();
    if (g_nt_tt.pending) {
        age = now > g_nt_tt.request.at ? now - g_nt_tt.request.at : 0;
        snap_age = now > g_nt_tt.snap.at ? now - g_nt_tt.snap.at : 0;
        if (age > NT_TT_TTL_NS) {
            q = g_nt_tt.request;
            g_nt_tt.pending = 0;
            expired = 1;
        } else if (g_nt_tt.request.manager == self && g_nt_tt.snap.at > g_nt_tt.request.at &&
                   snap_age <= NT_TT_SNAP_MAX_AGE_NS) {
            q = g_nt_tt.request;
            snap = g_nt_tt.snap;
            g_nt_tt.pending = 0;
            have = 1;
        }
    }
    pthread_mutex_unlock(&g_nt_tt.mu);
    if (expired) {
        LOG("[stm-ui-request] %s denied: expired after %.0f ms", g_nt_tt_actions[q.action].name,
            (double)age / 1e6);
        return;
    }
    if (!have) return;
    {
        extern int nt_mario_m5c_p2_blocks_p1(void);
        extern unsigned nt_mario_m5c_turn_epoch(void);
        unsigned te = nt_mario_m5c_turn_epoch();
        if (nt_mario_m5c_p2_blocks_p1() || q.turn_epoch != te) {
            LOG("[stm-ui-request] %s denied: turn epoch/gate changed",
                g_nt_tt_actions[q.action].name);
            return;
        }
    }
    const nt_tt_action *act = &g_nt_tt_actions[q.action];
    char why[112];
    const char *r = nt_tt_evaluate(base, self, ctx, ui & 1, cine & 1, act, why, sizeof why);
    const char *stale =
        r                         ? NULL
        : !q.encounter            ? "no Encounter at click"
        : snap.encounter != q.encounter ? "Encounter changed between click and tick"
        : snap.gen != q.gen       ? "generation changed"
        : snap.view < 0           ? "tactical view unknown at tick"
        : snap.view != act->view
            ? (act->view ? "tactical view not active at tick" : "tactical view already active at tick")
            : NULL;
    if (r || stale) {
        LOG("[stm-ui-request] %s denied: %s", act->name, r ? r : stale);
        return;
    }
    uint64_t set_now = nt_tt_now();
    uint64_t set_age = set_now > q.at ? set_now - q.at : 0;
    uint64_t set_snap_age = set_now > snap.at ? set_now - snap.at : 0;
    const char *late = set_age > NT_TT_TTL_NS             ? "expired before Set"
                       : set_snap_age > NT_TT_SNAP_MAX_AGE_NS ? "snapshot too old before Set"
                                                              : NULL;
    if (late) {
        LOG("[stm-ui-request] %s denied: %s", act->name, late);
        return;
    }
    ((void (*)(uint8_t *, void *))(base + NT_TT_SET_ORIG))(self, *(void **)(base + act->got));
    pthread_mutex_lock(&g_nt_tt.mu);
    if (g_nt_tt.snap.at == snap.at) g_nt_tt.snap.at = 0;
    g_nt_tt.hud_version++;
    g_nt_tt.hud_empty = 1;
    pthread_mutex_unlock(&g_nt_tt.mu);
    LOG("[stm-ui-request] %s accepted after %.0f ms", act->name, (double)age / 1e6);
}

static int nt_tt_guest_window_scale(uint8_t *base, float *sx, float *sy) {
    uint8_t *app = *(uint8_t **)(base + NT_TT_APP_GOT);
    uint8_t *window = app ? *(uint8_t **)(app + NT_TT_APP_WINDOW_OFF) : NULL;
    const int32_t *rect = window ? (const int32_t *)(window + NT_TT_WINDOW_RECT_OFF) : NULL;
    if (!rect) return 0;
    return nt_tt_window_scale(rect[0], rect[1], rect[2], rect[3], sx, sy);
}

static void nt_mario_hud_space_execute(uint8_t *node, uint8_t *frame) {
    uint8_t *base = g_nt_tt.main_base;
    /* R57: when bridge off, call original only — no guest frame parse. */
    if (!g_nt_tt.enabled) {
        if (g_nt_tt.hud_space_orig)
            ((void (*)(uint8_t *, uint8_t *))g_nt_tt.hud_space_orig)(node, frame);
        return;
    }
    unsigned tt_v0 = 0;
    char name[64] = {0};
    pthread_mutex_lock(&g_nt_tt.mu);
    tt_v0 = g_nt_tt.hud_version;
    pthread_mutex_unlock(&g_nt_tt.mu);
    if (*(void **)(frame + 0x28)) {
        uint8_t *value = ((uint8_t * (*)(uint8_t *))(base + 0x1eca8))(frame);
        const char *text = value ? (value[0xf] ? *(const char **)value : (const char *)value) : NULL;
        if (text && !strncmp(text, "MacHudRegion:", 13)) snprintf(name, sizeof name, "%s", text);
    }
    ((void (*)(uint8_t *, uint8_t *))g_nt_tt.hud_space_orig)(node, frame);
    if (!name[0] || frame[0x824] || !nt_tt_hud_name_ok(name)) return;
    uint8_t **context = *(uint8_t ***)(frame + 0x840), *cache = context ? *context : NULL;
    uint8_t *widget = cache ? *(uint8_t **)cache : NULL;
    if (!widget) return;
    uint8_t *ui = *(uint8_t **)(widget + 0x158);
    if (!ui) return; /* R62/src25:172-173: do not publish snapshot/geo without live UI calibration. */

    /* R59/R62: compute calibration / snapshot / geometry locally, publish under one mu. */
    nt_tt_hud_cal cal = {0};
    int have_cal = 1;
    {
        float mx, my;
        uint64_t mser, mtick;
        pthread_mutex_lock(&g_nt_tt.mu);
        cal = g_nt_tt.cal;
        mx = g_nt_tt.mouse_x;
        my = g_nt_tt.mouse_y;
        mser = g_nt_tt.mouse_serial;
        mtick = g_nt_tt.mouse_tick;
        pthread_mutex_unlock(&g_nt_tt.mu);
        if (cal.ui != ui) {
            memset(&cal, 0, sizeof cal);
            cal.ui = ui;
        }
        if (cal.seen_tick != mtick) {
            if (nt_tt_cal_stable(cal.seen_serial, cal.seen_tick, mser, mtick)) {
                float sx = 1.f, sy = 1.f;
                if (nt_tt_guest_window_scale(base, &sx, &sy)) {
                    cal.panel_x = mx;
                    cal.panel_y = my;
                    cal.ui_x = *(float *)(ui + 0x5d8);
                    cal.ui_y = *(float *)(ui + 0x5dc);
                    cal.sx = sx;
                    cal.sy = sy;
                    cal.valid = 1;
                }
            }
            cal.seen_serial = mser;
            cal.seen_tick = mtick;
        }
    }

    uint64_t t0 = nt_tt_now();
    uintptr_t e = nt_tt_encounter_id(base);
    int view = nt_tt_view_now(base);
    if (nt_tt_encounter_id(base) != e) view = -1;
    uint64_t now = nt_tt_now();

    nt_tt_hud_region r;
    uint64_t mouse_tick;
    uint32_t gen;
    uintptr_t gen_enc;
    uint64_t gen_at;
    pthread_mutex_lock(&g_nt_tt.mu);
    r = g_nt_tt.hud;
    mouse_tick = g_nt_tt.mouse_tick;
    gen = g_nt_tt.gen;
    gen_enc = g_nt_tt.gen_enc;
    gen_at = g_nt_tt.gen_at;
    pthread_mutex_unlock(&g_nt_tt.mu);

    int fresh = !r.name[0];
    if (fresh) snprintf(r.name, sizeof r.name, "%s", name);
    const float *inverse = ((float *(*)(uint8_t *))(base + 0xc35208))(widget);
    r.widget = widget;
    memcpy(r.inverse, inverse, sizeof r.inverse);
    r.width = *(float *)(widget + 0x10);
    r.height = *(float *)(widget + 0x14);
    r.tick = mouse_tick;

    uint32_t new_gen = gen;
    if (!gen_at || e != gen_enc || now < gen_at || now - gen_at >= NT_TT_GEN_GAP_NS)
        new_gen = gen + 1;
    nt_tt_snapshot snap = {e, view, t0, new_gen};

    int published = 0;
    pthread_mutex_lock(&g_nt_tt.mu);
    if (nt_tt_hud_version_matches(g_nt_tt.hud_version, tt_v0)) {
        if (have_cal) g_nt_tt.cal = cal;
        g_nt_tt.gen = new_gen;
        g_nt_tt.gen_enc = e;
        g_nt_tt.gen_at = now;
        g_nt_tt.snap = snap;
        g_nt_tt.hud = r;
        g_nt_tt.hud_empty = 0;
        published = 1;
    }
    pthread_mutex_unlock(&g_nt_tt.mu);
    if (fresh && published) LOG("[mario-hud] native region registered %s", name);
}

static void nt_mario_hud_cached_exists(uint8_t *node, uint8_t *frame) {
    uint8_t *base = g_nt_tt.main_base;
    /* R59: like Space — when !enabled call original before any guest parse. */
    if (!g_nt_tt.enabled) {
        if (g_nt_tt.hud_cached_orig)
            ((void (*)(uint8_t *, uint8_t *))g_nt_tt.hud_cached_orig)(node, frame);
        return;
    }
    uint8_t *name = ((uint8_t * (*)(uint8_t *))(base + 0x1eca8))(frame);
    const char *text = name ? (name[0xf] ? *(const char **)name : (const char *)name) : NULL;
    int mouse_on;
    pthread_mutex_lock(&g_nt_tt.mu);
    mouse_on = g_nt_tt.mouse_active;
    pthread_mutex_unlock(&g_nt_tt.mu);
    if (text && !strncmp(text, "MacRequest:", 11) && mouse_on)
        nt_tt_ui_request(base, frame, text + 11);
    ((void (*)(uint8_t *, uint8_t *))g_nt_tt.hud_cached_orig)(node, frame);
}

static inline void nt_tt_die_mprotect(const char *what) {
    LOG("[RED] mario-tt: %s failed — refusing to start with unbound/unsafe STUB", what);
    exit(1);
}

static inline int nt_tt_bind_one(module_t *m, uint64_t magic, void *fn, const char *tag) {
    if (!m || !m->base || m->patch_off <= 0) {
        LOG("[RED] mario-tt: no patch window for %s", tag);
        exit(1);
    }
    uint8_t *pat = (uint8_t *)m->base + (uint64_t)m->patch_off;
    uint64_t plen = m->patch_len ? m->patch_len : (m->size - (uint64_t)m->patch_off);
    size_t pgsz = (size_t)getpagesize();
    for (uint64_t off = 0; off + 16 <= plen; off += 8) {
        uint64_t v;
        memcpy(&v, pat + off, 8);
        if (v != magic) continue;
        uint8_t *slot = pat + off + 8;
        uintptr_t page = (uintptr_t)(pat + off) & ~(uintptr_t)(pgsz - 1);
        uintptr_t end = ((uintptr_t)(pat + off + 16) + pgsz - 1) & ~(uintptr_t)(pgsz - 1);
        size_t span = (size_t)(end - page);
        if (mprotect((void *)page, span, PROT_READ | PROT_WRITE))
            nt_tt_die_mprotect("mprotect RW for tt slot");
        uint64_t fp = (uint64_t)(uintptr_t)fn;
        memcpy(slot, &fp, 8);
        sys_icache_invalidate(slot, 8);
        __builtin___clear_cache((char *)slot, (char *)slot + 8);
        if (mprotect((void *)page, span, PROT_READ | PROT_EXEC))
            nt_tt_die_mprotect("mprotect RX restore after tt bind");
        LOG("mario-tt: %s bound at patch+%#llx", tag, (unsigned long long)off);
        return 1;
    }
    LOG("[RED] mario-tt: marker for %s not found", tag);
    exit(1);
}

/* Read page protection via mach_vm_region (R57/R62: verify full 8-byte slot coverage). */
static inline int nt_tt_page_prot(uintptr_t addr, vm_prot_t *prot_out) {
    if (addr > UINTPTR_MAX - 8) return 0;
    mach_vm_address_t ra = addr;
    mach_vm_size_t rs = 0;
    vm_region_basic_info_data_64_t bi;
    mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t obj = MACH_PORT_NULL;
    if (mach_vm_region(mach_task_self(), &ra, &rs, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&bi,
                       &cnt, &obj) != KERN_SUCCESS)
        return 0;
    if (obj != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), obj);
    if (ra > (mach_vm_address_t)addr || rs < 8 || ((mach_vm_address_t)addr - ra) > rs - 8)
        return 0;
    *prot_out = bi.protection;
    return 1;
}

/* R59: write only on pages already RW — no mprotect and no protection rollback. */
static inline int nt_tt_write_vtable_slot_rw(uint8_t *base, uint64_t slot_rva, void *fn,
                                            const char *tag) {
    uintptr_t *slot = (uintptr_t *)(base + slot_rva);
    *slot = (uintptr_t)fn;
    sys_icache_invalidate(slot, 8);
    LOG("mario-tt: %s vtable hooked (originally RW, no mprotect)", tag);
    return 1;
}

void nt_mario_tacticam_post_load(void) {
    if (g_nt_tt.installed) return;
    g_nt_tt.installed = 1;
    if (!nt_tt_build_ok()) return;
    if (!nt_tt_env_on()) {
        LOG("mario-tt: UI native request off — NT5BTAC1/2 slots left 0 (transparent)");
        return;
    }
    const char *tr = getenv("STM_UI_NATIVE_REQUEST_TRACE");
    if (!tr) tr = getenv("DM_UI_NATIVE_REQUEST_TRACE");
    g_nt_tt.trace = tr && tr[0] == '1' && !tr[1];

    for (int i = 0; i < g_nmod; i++) {
        if (strcmp(g_mod[i].name, "main")) continue;
        module_t *m = &g_mod[i];
        uint8_t *base = (uint8_t *)m->base;
        g_nt_tt.main_base = base;

        /* Verify related slots before hooking (R43). */
        uintptr_t check = *(uintptr_t *)(base + NT_TT_GA_CHECK_SLOT);
        uintptr_t view = *(uintptr_t *)(base + NT_TT_VIEW_SLOT);
        if (check != (uintptr_t)(base + NT_TT_GA_CHECK_ORIG) ||
            view != (uintptr_t)(base + NT_TT_VIEW_ORIG)) {
            LOG("[RED] mario-tt: CheckState/view slot mismatch — bridge NOT installed");
            return;
        }

        uintptr_t *space_slot = (uintptr_t *)(base + NT_TT_HUD_SPACE_SLOT);
        uintptr_t *cached_slot = (uintptr_t *)(base + NT_TT_HUD_CACHED_SLOT);
        uintptr_t space_want = (uintptr_t)(base + NT_TT_HUD_SPACE_ORIG);
        uintptr_t cached_want = (uintptr_t)(base + NT_TT_HUD_CACHED_ORIG);
        /* R59: both slots must sit in originally RW regions BEFORE reading signatures. */
        vm_prot_t space_prot = 0, cached_prot = 0;
        if (!nt_tt_page_prot((uintptr_t)space_slot, &space_prot) ||
            !nt_tt_page_prot((uintptr_t)cached_slot, &cached_prot)) {
            LOG("[RED] mario-tt: mach_vm_region failed for HUD pages — bridge NOT installed");
            return;
        }
        if (!nt_tt_prot_is_rw((int)space_prot) || !nt_tt_prot_is_rw((int)cached_prot)) {
            LOG("[RED] mario-tt: HUD pages not originally RW — bridge NOT installed (no write)");
            return;
        }
        if (!nt_tt_hud_slots_match(*space_slot, space_want, *cached_slot, cached_want)) {
            LOG("[RED] mario-tt: HUD Space/Cached signature mismatch — bridge NOT installed "
                "(no partial write)");
            return;
        }

        g_nt_tt.hud_space_orig = space_want;
        g_nt_tt.hud_cached_orig = cached_want;
        /* Both pages RW: write without mprotect / without protection rollback. */
        (void)nt_tt_write_vtable_slot_rw(base, NT_TT_HUD_SPACE_SLOT,
                                         (void *)nt_mario_hud_space_execute, "HUD Space");
        (void)nt_tt_write_vtable_slot_rw(base, NT_TT_HUD_CACHED_SLOT,
                                         (void *)nt_mario_hud_cached_exists, "HUD Cached");

        nt_tt_bind_one(m, NT_MARIO_TAC1_MAGIC, (void *)nt_tt_actions_update, "NT5BTAC1");
        nt_tt_bind_one(m, NT_MARIO_TAC2_MAGIC, (void *)nt_tt_actions_update, "NT5BTAC2");
        g_nt_tt.enabled = 1;
        LOG("mario-tt: TACTICAM bridge on (TTL 150ms, snap 50ms, press 2s)%s",
            g_nt_tt.trace ? ", trace" : "");
        return;
    }
}

#else /* NT_MARIO_TACTICAM_TEST */
void nt_mario_tacticam_set_capture_epoch(uint64_t epoch) { (void)epoch; }
void nt_mario_tacticam_note_mouse_epoch(float x, float y, uint8_t buttons, int active,
                                       uint64_t sample_epoch) {
    (void)x;
    (void)y;
    (void)buttons;
    (void)active;
    (void)sample_epoch;
}
void nt_mario_tacticam_note_mouse(float x, float y, uint8_t buttons, int active) {
    (void)x;
    (void)y;
    (void)buttons;
    (void)active;
}
int nt_mario_tacticam_pointer_over_hud(float x, float y, int active) {
    (void)x;
    (void)y;
    (void)active;
    return 0;
}
void nt_mario_tacticam_post_load(void) {}
#endif /* !NT_MARIO_TACTICAM_TEST */

#endif /* NT_MARIO_TACTICAM_OWNER */

#if !defined(NT_MARIO_TACTICAM_OWNER) && !defined(NT_MARIO_TACTICAM_HUD_STUB)
#define NT_MARIO_TACTICAM_HUD_STUB 1
__attribute__((weak)) int nt_mario_tacticam_pointer_over_hud(float x, float y, int active) {
    (void)x;
    (void)y;
    (void)active;
    return 0;
}
#endif
