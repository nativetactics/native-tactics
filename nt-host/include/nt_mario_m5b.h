/* Mario M5b Slice 2: MIN_Mouse bridge + UI tick + widget inverse
 * (single TU owner = loader.c with NT_MARIO_M5B_OWNER).
 * Producers (front_mac / DM_CTL) call set/wheel/clear/ctl_set under the shared mutex.
 * Consumer nt_mario_mouse_tick runs on the guest input thread after the original tick.
 * DM_MARIO_MOUSE: opt-in on Kingdom Battle, on by default for the supported Sparks build.
 */
#pragma once

#include "nt_mario_mouse.h"
#include "nt_game_title.h"

#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifdef NT_MARIO_M5B_OWNER
#ifndef NT_MARIO_M5B_TEST
#include "dm.h"
#include "dm_input.h"
#include <libkern/OSCacheControl.h>
#include <sys/mman.h>
#include <unistd.h>
#endif
#include <mach/mach.h>
#include <pthread.h>
#include <stdio.h>
#endif

enum { NT_MARIO_MOUSE_LOG_MAX = 10 };
enum { NT_MARIO_MOUSE_MAGIC = 0x4E5435424D4F5553ull }; /* 'NT5BMOUS' */
enum { NT_MARIO_UI_TICK_MAGIC = 0x4E5435425549544Bull }; /* 'NT5BUITK' */
enum { NT_MARIO_INV_MAGIC = 0x4E543542494E5652ull }; /* 'NT5BINVR' */
/* Guest channel setter prologue (v589824): str s0,[x0,#8] ; strb wzr,[x0,#0x1c] */
enum { NT_MARIO_CHAN_SET_OFF = 0xf797f8ull };
enum { NT_MARIO_CHAN_SET_WANT0 = 0xbd000800u, NT_MARIO_CHAN_SET_WANT1 = 0x3900701fu };
/* Guest channel allocator prologue (v589824): stp x22,x21,[sp,#-0x30]! ; stp x20,x19,[sp,#0x10] */
enum { NT_MARIO_CHAN_ALLOC_OFF = 0xf79594ull };
enum { NT_MARIO_CHAN_ALLOC_WANT0 = 0xa9bd57f6u, NT_MARIO_CHAN_ALLOC_WANT1 = 0xa9014ff4u };
enum { NT_MARIO_UI_ORIG_OFF = 0x9f8d90ull };
enum { NT_MARIO_INV_ORIG_OFF = 0xed1348ull };
enum { NT_SPARKS_MOUSE_MAGIC = 0x4e5453504d4f5553ull }; /* 'NTSPMOUS' */
enum { NT_SPARKS_CHAN_ALLOC_OFF = 0x146844 };

bool nt_mario_mouse_enabled(void);
bool nt_sparks_mouse_enabled(void);
void nt_mario_mouse_set_point(nt_mouse_point point, uint8_t buttons);
void nt_mario_mouse_set_view(double x, double y, double width, double height, double aspect,
                             uint8_t buttons);
void nt_mario_mouse_wheel(double lines);
void nt_mario_mouse_clear(void);
void nt_mario_mouse_leave_bounds(void);
void nt_mario_mouse_ctl_set(float panel_x, float panel_y, uint8_t buttons);
uint64_t nt_mario_mouse_capture_epoch(void);
void nt_mario_present_source(unsigned w, unsigned h, bool full);
uint64_t nt_mario_focus_epoch(void);
void nt_mario_mouse_tick(uint64_t input_mgr);
void nt_mario_mouse_ui_tick(uint64_t ui);
void nt_mario_widget_inverse(const float *in, float *out);
void nt_mario_m5b_post_load(void);
void nt_sparks_mouse_post_load(void);

/* R57: per-source stick edge for production HID latch (dm_input_set / script /
 * dm_pad_set_player). Threshold matches hle_hid stick pseudo-buttons (~half travel). */
enum { NT_M5B_STICK_SRC_INPUT = 0, NT_M5B_STICK_SRC_SCRIPT = 1, NT_M5B_STICK_SRC_PAD0 = 2 };
enum { NT_M5B_STICK_SRC_COUNT = NT_M5B_STICK_SRC_PAD0 + 8 }; /* DM_PLAYERS == 8 */

static inline uint64_t nt_m5b_stick_bits(int32_t lx, int32_t ly, int32_t rx, int32_t ry) {
    uint64_t stick = 0;
    if (lx > 2048 || lx < -2048) stick |= 1ull << 16;
    if (ly > 2048 || ly < -2048) stick |= 1ull << 17;
    if (rx > 2048 || rx < -2048) stick |= 1ull << 18;
    if (ry > 2048 || ry < -2048) stick |= 1ull << 19;
    return stick;
}

/* Rising stick bits vs previous mask for this source (R59: atomic — DM_KEYS/DM_CTL race-free). */
static inline uint64_t nt_m5b_stick_rising(_Atomic uint32_t *prev_for_source, uint64_t stick) {
    uint32_t mask = (uint32_t)stick;
    uint32_t prev = atomic_exchange_explicit(prev_for_source, mask, memory_order_acq_rel);
    return stick & ~(uint64_t)prev;
}

/* Pure helpers (also used by AppKit / DM_CTL patches and unit tests). */
static inline int nt_mario_mouse_ctl_parse(const char *args, float *x_out, float *y_out,
                                           uint8_t *buttons_out) {
    if (!args || !x_out || !y_out || !buttons_out) return 0;
    char *end = NULL;
    errno = 0;
    float x = strtof(args, &end);
    if (end == args || !isfinite(x) || errno == ERANGE) return 0;
    /* R54: require explicit whitespace between x, y, buttons (reject "30-50+1"). */
    if (!isspace((unsigned char)*end)) return 0;
    while (isspace((unsigned char)*end)) end++;
    args = end;
    errno = 0;
    float y = strtof(args, &end);
    if (end == args || !isfinite(y) || errno == ERANGE) return 0;
    if (!isspace((unsigned char)*end)) return 0;
    while (isspace((unsigned char)*end)) end++;
    args = end;
    if (!*args) return 0;
    errno = 0;
    char *bend = NULL;
    long buttons = strtol(args, &bend, 10);
    if (bend == args || *bend != '\0' || errno == ERANGE || buttons < 0 || buttons > 255) return 0;
    *x_out = x;
    *y_out = y;
    *buttons_out = (uint8_t)buttons;
    return 1;
}

/* Down inside picture accepts the bit; drag/move never invents new bits. */
static inline uint8_t nt_mario_mouse_on_down(uint8_t accepted, uint8_t bit, int inside) {
    if (!inside || !bit) return accepted;
    return (uint8_t)(accepted | bit);
}

static inline uint8_t nt_mario_mouse_on_up(uint8_t accepted, uint8_t bit) {
    return (uint8_t)(accepted & (uint8_t)~bit);
}

/* Drag mask: only bits already accepted (letterbox→picture drag does not press). */
static inline uint8_t nt_mario_mouse_drag_mask(uint8_t accepted, uint8_t event_bit) {
    (void)event_bit;
    return accepted;
}

#ifdef NT_MARIO_M5B_OWNER

#ifndef NT_MARIO_M5B_TEST
/* Read-only peek — does not clear g_peek_latch (hle_hid.c; R54). */
void dm_input_peek_raw(uint64_t *buttons, int32_t axes[4]);
/* M5b R55: independent pad-event latch (not g_peek_latch). Take + clear. */
int dm_input_take_m5b_pad_event(void);
#endif

typedef struct {
    nt_mouse_capture capture;
    nt_mouse_history history;
    pthread_mutex_t mu;
    uint64_t last_epoch;
    uint8_t last_buttons;
    int last_active;
    float last_xy[2];
    uint64_t last_input_mgr;
    uint64_t last_pad_sig;
    uint32_t current_device; /* 1=mouse, 2=pad; hold until other device event (R54) */
    int log_n;
    uint64_t log_seen[NT_MARIO_MOUSE_LOG_MAX];
    int logged_f8;
    int logged_alloc;
    int installed;
    int setter_ok;
    int alloc_ch_ok;
} nt_mario_m5b_state;

static nt_mario_m5b_state g_nt_mario_m5b = {
    .mu = PTHREAD_MUTEX_INITIALIZER,
    .current_device = 2,
};
static void (*g_sparks_mouse_alloc)(uint8_t *mouse, int count);
static _Atomic bool g_sparks_mouse_bound;
static _Atomic uint64_t g_nt_mario_present_extent;
static _Atomic uint64_t g_nt_mario_focus_epoch;

#ifdef NT_MARIO_M5B_TEST
/* Unit-test hooks: soft channel alloc + injected pad signature. */
static void (*nt_mario_m5b_test_alloc)(uint8_t *mouse, int n) = NULL;
static uint64_t nt_mario_m5b_test_pad_sig = 0;
static int nt_mario_m5b_test_pad_force = 0;
#endif

static inline int nt_mario_m5b_build_ok(void) {
    const char *b = dm_main_build();
    return b && !strcmp(b, "3b39e0c06b8841f1baf0ea4d54286bfe");
}

static inline int nt_mario_m5b_env_on(void) {
    const char *e = getenv("DM_MARIO_MOUSE");
    return e && e[0] == '1' && !e[1];
}

bool nt_mario_mouse_enabled(void) {
    return nt_mario_m5b_env_on() && nt_mario_m5b_build_ok();
}

bool nt_sparks_mouse_enabled(void) {
    return atomic_load_explicit(&g_sparks_mouse_bound, memory_order_acquire);
}

void nt_mario_mouse_set_point(nt_mouse_point point, uint8_t buttons) {
    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    nt_mouse_set(&g_nt_mario_m5b.capture, point, buttons);
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);
}

void nt_mario_mouse_set_view(double x, double y, double width, double height, double aspect,
                             uint8_t buttons) {
    nt_mouse_point point;
    if (!nt_mouse_view_point(x, y, width, height, aspect, &point)) {
        nt_mario_mouse_clear();
        return;
    }
    nt_mario_mouse_set_point(point, buttons);
}

void nt_mario_mouse_wheel(double lines) {
    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    nt_mouse_add_wheel(&g_nt_mario_m5b.capture, lines);
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);
}

void nt_mario_mouse_clear(void) {
    atomic_fetch_add_explicit(&g_nt_mario_focus_epoch, 1, memory_order_acq_rel);
    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    nt_mouse_clear(&g_nt_mario_m5b.capture);
#ifndef NT_MARIO_M5B_TEST
    uint64_t epoch = g_nt_mario_m5b.capture.epoch;
#endif
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);
#ifndef NT_MARIO_M5B_TEST
    extern void nt_mario_m5c_set_capture_epoch(uint64_t epoch);
    nt_mario_m5c_set_capture_epoch(epoch);
#endif
}

void nt_mario_present_source(unsigned w, unsigned h, bool full) {
    if (!full) return;
    if (!nt_mario_mouse_enabled() && !nt_sparks_mouse_enabled()) return;
    uint64_t packed = nt_mario_pack_extent(w, h);
    if (packed) atomic_store_explicit(&g_nt_mario_present_extent, packed, memory_order_relaxed);
}

uint64_t nt_mario_focus_epoch(void) {
    return atomic_load_explicit(&g_nt_mario_focus_epoch, memory_order_acquire);
}

uint64_t nt_mario_mouse_capture_epoch(void) {
    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    uint64_t epoch = g_nt_mario_m5b.capture.epoch;
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);
    return epoch;
}

void nt_mario_mouse_leave_bounds(void) {
    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    nt_mouse_leave_bounds(&g_nt_mario_m5b.capture);
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);
}

void nt_mario_mouse_ctl_set(float panel_x, float panel_y, uint8_t buttons) {
    if (!isfinite(panel_x) || !isfinite(panel_y)) return;
    if (panel_x < 0.f) panel_x = 0.f;
    if (panel_y < 0.f) panel_y = 0.f;
    if (panel_x > (float)(NT_MOUSE_PANEL_W - 1)) panel_x = (float)(NT_MOUSE_PANEL_W - 1);
    if (panel_y > (float)(NT_MOUSE_PANEL_H - 1)) panel_y = (float)(NT_MOUSE_PANEL_H - 1);
    nt_mouse_point point = { panel_x + 0.5f, panel_y + 0.5f };
    nt_mario_mouse_set_point(point, buttons);
}

static inline int nt_mario_m5b_vm_readable(uint64_t addr, size_t n) {
    if (!addr || addr < 0x1000ull) return 0;
    if (addr + n < addr) return 0;
    uint8_t tmp[64];
    size_t left = n;
    uint64_t cur = addr;
    while (left) {
        size_t chunk = left > sizeof tmp ? sizeof tmp : left;
        vm_size_t got = 0;
        if (vm_read_overwrite(mach_task_self(), (vm_address_t)cur, chunk, (vm_address_t)tmp, &got) !=
                KERN_SUCCESS ||
            got != chunk)
            return 0;
        cur += chunk;
        left -= chunk;
    }
    return 1;
}

/* Entire [addr, addr+n) must be readable and writable (R52). */
static inline int nt_mario_m5b_vm_rw(uint64_t addr, size_t n) {
    if (!nt_mario_m5b_vm_readable(addr, n)) return 0;
    uint64_t end = addr + n;
    uint64_t cur = addr;
    while (cur < end) {
        vm_address_t address = (vm_address_t)cur;
        vm_size_t size = 0;
        natural_t depth = 0;
        struct vm_region_submap_info_64 info;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        kern_return_t kr = vm_region_recurse_64(mach_task_self(), &address, &size, &depth,
                                               (vm_region_recurse_info_t)&info, &count);
        if (kr != KERN_SUCCESS || size == 0) return 0;
        if (address > cur) return 0;
        if (!(info.protection & VM_PROT_READ) || !(info.protection & VM_PROT_WRITE)) return 0;
        uint64_t region_end = (uint64_t)address + (uint64_t)size;
        if (region_end <= cur) return 0;
        cur = region_end;
    }
    return 1;
}

static inline uint8_t *nt_mario_m5b_main_base(void) {
    for (int i = 0; i < g_nmod; i++) {
        if (!strcmp(g_mod[i].name, "main") && g_mod[i].base) return (uint8_t *)g_mod[i].base;
    }
    return NULL;
}

static inline nt_mouse_rect nt_mario_m5b_read_rect(uint8_t *main_base) {
    nt_mouse_rect rect =
        nt_mario_extent_rect(atomic_load_explicit(&g_nt_mario_present_extent, memory_order_relaxed));
    if (!main_base) return rect;
    uint64_t app_addr = (uint64_t)(uintptr_t)(main_base + 0x34132b0);
    if (!nt_mario_m5b_vm_readable(app_addr, 8)) return rect;
    uint8_t *application = *(uint8_t **)(main_base + 0x34132b0);
    if (!application || !nt_mario_m5b_vm_readable((uint64_t)(uintptr_t)(application + 0x318), 8))
        return rect;
    uint8_t *native_window = *(uint8_t **)(application + 0x318);
    if (!native_window ||
        !nt_mario_m5b_vm_readable((uint64_t)(uintptr_t)(native_window + 0x30), 16))
        return rect;
    int32_t r[4];
    memcpy(r, native_window + 0x30, sizeof r);
    int64_t w = (int64_t)r[2] - (int64_t)r[0];
    int64_t h = (int64_t)r[3] - (int64_t)r[1];
    if (w > 0 && h > 0 && w <= 8192 && h <= 8192) {
        rect.left = r[0];
        rect.top = r[1];
        rect.right = r[2];
        rect.bottom = r[3];
    }
    return rect;
}

static inline void nt_mario_m5b_chan_set(uint8_t *main_base, uint8_t *c, float val, float dt) {
    float prev = 0.f;
    memcpy(&prev, c + 8, 4);
    memcpy(c + 12, &prev, 4);
    if (main_base && g_nt_mario_m5b.setter_ok) {
        ((void (*)(void *, float, float))(main_base + NT_MARIO_CHAN_SET_OFF))(c, val, dt);
        return;
    }
    /* TEST / unbound setter: mirror current + clear +0x1c; rising edge → +0x10. */
    memcpy(c + 8, &val, 4);
    c[0x1c] = 0;
    if (prev == 0.f && val != 0.f) {
        uint32_t one = 1;
        memcpy(c + 0x10, &one, 4);
    }
}

static inline void nt_mario_m5b_write_channels(uint8_t *main_base, uint8_t *mouse,
                                              const float values[NT_MOUSE_CHANNELS], int changed) {
    if (!nt_mario_m5b_vm_rw((uint64_t)(uintptr_t)(mouse + 8), 1)) return;
    if (!nt_mario_m5b_vm_readable((uint64_t)(uintptr_t)(mouse + 0xc), 4)) return;
    uint32_t count = 0;
    memcpy(&count, mouse + 0xc, 4);
    if (count < NT_MOUSE_CHANNELS) return;
    if (!nt_mario_m5b_vm_readable((uint64_t)(uintptr_t)(mouse + 0x10), 8)) return;
    uint8_t *channels = *(uint8_t **)(mouse + 0x10);
    if (!channels) return;
    size_t need = (size_t)NT_MOUSE_CHANNELS * 32u;
    if (!nt_mario_m5b_vm_rw((uint64_t)(uintptr_t)channels, need)) return;
    /* A real down can immediately follow a suppressed pulse at the same XY. */
    float previous_left;
    memcpy(&previous_left, channels + 32u + 8, sizeof previous_left);
    mouse[8] = (uint8_t)(changed || previous_left != values[1]);
    for (unsigned i = 0; i < NT_MOUSE_CHANNELS; i++) {
        uint8_t *c = channels + 32u * i;
        nt_mario_m5b_chan_set(main_base, c, values[i], 1.f / 60.f);
    }
}

static inline void nt_mario_m5b_log_sample(nt_mouse_sample sample, const float ch[NT_MOUSE_CHANNELS]) {
    const char *elog = getenv("DM_MARIO_MOUSE_LOG");
    if (!(elog && elog[0] == '1' && !elog[1])) return;
    uint32_t bits = 0;
    memcpy(&bits, &ch[12], 4);
    uint64_t key = ((uint64_t)sample.buttons << 40) | ((uint64_t)(sample.active ? 1 : 0) << 39) |
                   ((uint64_t)(sample.wheel_notches & 0xff) << 31) | (bits & 0x7fffffffull);
    for (int i = 0; i < g_nt_mario_m5b.log_n; i++) {
        if (g_nt_mario_m5b.log_seen[i] == key) return;
    }
    if (g_nt_mario_m5b.log_n >= NT_MARIO_MOUSE_LOG_MAX) return;
    int n = g_nt_mario_m5b.log_n++;
    g_nt_mario_m5b.log_seen[n] = key;
    LOG("mario-m5b: mouse active=%d buttons=%u wheel=%d xy=%.1f,%.1f (#%d)", sample.active ? 1 : 0,
        (unsigned)sample.buttons, sample.wheel_notches, (double)ch[12], (double)ch[13], n + 1);
}

static inline void nt_mario_m5b_set_device(uint8_t *input, uint32_t device) {
    if (!input || !nt_mario_m5b_vm_rw((uint64_t)(uintptr_t)(input + 0x64), 4)) return;
    memcpy(input + 0x64, &device, 4);
}

static inline void nt_sparks_mouse_tick(uint8_t *input) {
    if (!nt_sparks_mouse_enabled() || !input ||
        !nt_mario_m5b_vm_readable((uintptr_t)(input + 0xf8), sizeof(uint8_t *))) return;
    uint8_t *mouse = *(uint8_t **)(input + 0xf8);
    if (!mouse || !nt_mario_m5b_vm_rw((uintptr_t)(mouse + 8), 16)) return;

    uint32_t count;
    uint8_t *channels;
    memcpy(&count, mouse + 0xc, sizeof count);
    memcpy(&channels, mouse + 0x10, sizeof channels);
    if (count == 0 && !channels) {
        g_sparks_mouse_alloc(mouse, NT_MOUSE_CHANNELS);
        memcpy(&count, mouse + 0xc, sizeof count);
        memcpy(&channels, mouse + 0x10, sizeof channels);
    }
    if (count < NT_MOUSE_CHANNELS || !channels ||
        !nt_mario_m5b_vm_rw((uintptr_t)channels, NT_MOUSE_CHANNELS * 0x20)) return;

    uint64_t fepoch = atomic_load_explicit(&g_nt_mario_focus_epoch, memory_order_acquire);
    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    nt_mouse_sample sample = nt_mouse_take(&g_nt_mario_m5b.capture);
    const nt_mouse_rect panel =
        nt_mario_extent_rect(atomic_load_explicit(&g_nt_mario_present_extent, memory_order_relaxed));
    float values[NT_MOUSE_CHANNELS];
    if (atomic_load_explicit(&g_nt_mario_focus_epoch, memory_order_acquire) != fepoch) {
        sample = (nt_mouse_sample){.epoch = sample.epoch + 1};
    }
    nt_mouse_channels(&g_nt_mario_m5b.history, sample, panel, values);

    bool changed = false;
    bool mouse_event = values[9] != 0.f || values[10] != 0.f || values[11] != 0.f;
    for (unsigned i = 0; i < NT_MOUSE_CHANNELS; ++i) {
        uint8_t *channel = channels + i * 0x20;
        float previous;
        memcpy(&previous, channel + 8, sizeof previous);
        /* Sparks' MouseInput reads current/previous values at +8/+0xc and the override at +0x1c. */
        memcpy(channel + 0xc, &previous, sizeof previous);
        memcpy(channel + 8, &values[i], sizeof values[i]);
        channel[0x1c] = 0;
        if (previous != values[i]) {
            changed = true;
            if ((i >= 1 && i <= 8) || i >= 12) mouse_event = true;
        }
    }
    mouse[8] = changed || mouse_event;
    if (sample.active && mouse_event) nt_mario_m5b_set_device(input, 1);
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);
}

/* Pad edge via independent M5b latch (R55: not g_peek_latch / applet). */
static inline int nt_mario_m5b_pad_edge(void) {
#ifdef NT_MARIO_M5B_TEST
    if (nt_mario_m5b_test_pad_force) {
        uint64_t sig = nt_mario_m5b_test_pad_sig;
        int changed = (sig != g_nt_mario_m5b.last_pad_sig);
        g_nt_mario_m5b.last_pad_sig = sig;
        return changed && sig != 0;
    }
    return 0;
#else
    (void)g_nt_mario_m5b.last_pad_sig;
    return dm_input_take_m5b_pad_event() != 0;
#endif
}

void nt_mario_mouse_tick(uint64_t input_mgr) {
#ifndef NT_MARIO_M5B_TEST
    /* M5c P2 gate BEFORE mouse/TACTICAM consume so DM_MARIO_P2_GATE=1 works alone. */
    extern int nt_mario_m5c_gate_tick(void);
    (void)nt_mario_m5c_gate_tick();
#endif
    if (!nt_mario_mouse_enabled() || !input_mgr) return;
    if (!nt_mario_m5b_vm_readable(input_mgr + 0xf8, 8)) return;
    uint8_t *input = (uint8_t *)(uintptr_t)input_mgr;
    uint8_t *mouse = *(uint8_t **)(input + 0xf8);
    if (!g_nt_mario_m5b.logged_f8) {
        g_nt_mario_m5b.logged_f8 = 1;
        LOG("mario-m5b: input+0xf8 %s at tick start", mouse ? "present" : "NULL (publish skipped)");
    }
    if (!mouse) return;

    uint8_t *main_base = nt_mario_m5b_main_base();

    /* Switch Mario leaves count=0 until f79594(mouse,14) (src25 game_patches.c).
     * R55: f795bc writes count at +0xc and f79698 writes channels at +0x10 — require RW 12 B first. */
    if (!nt_mario_m5b_vm_rw((uint64_t)(uintptr_t)(mouse + 0xc), 12)) return;
    uint32_t count = 0;
    memcpy(&count, mouse + 0xc, 4);
    if (count == 0 && g_nt_mario_m5b.alloc_ch_ok) {
#ifdef NT_MARIO_M5B_TEST
        if (nt_mario_m5b_test_alloc)
            nt_mario_m5b_test_alloc(mouse, NT_MOUSE_CHANNELS);
        else if (main_base)
            ((void (*)(uint8_t *, int))(main_base + NT_MARIO_CHAN_ALLOC_OFF))(mouse,
                                                                             NT_MOUSE_CHANNELS);
#else
        if (main_base)
            ((void (*)(uint8_t *, int))(main_base + NT_MARIO_CHAN_ALLOC_OFF))(mouse,
                                                                             NT_MOUSE_CHANNELS);
#endif
        memcpy(&count, mouse + 0xc, 4);
        if (!g_nt_mario_m5b.logged_alloc && count >= (uint32_t)NT_MOUSE_CHANNELS) {
            g_nt_mario_m5b.logged_alloc = 1;
            LOG("mario-m5b: allocated 14 channels on input+0xf8");
        }
    }

    /* R52: verify full channel array + changed byte are RW BEFORE take/mutate. */
    if (!nt_mario_m5b_vm_rw((uint64_t)(uintptr_t)(mouse + 8), 1)) return;
    if (count < (uint32_t)NT_MOUSE_CHANNELS) return;
    if (!nt_mario_m5b_vm_readable((uint64_t)(uintptr_t)(mouse + 0x10), 8)) return;
    uint8_t *channels = *(uint8_t **)(mouse + 0x10);
    if (!channels) return;
    size_t need = (size_t)NT_MOUSE_CHANNELS * 32u;
    if (!nt_mario_m5b_vm_rw((uint64_t)(uintptr_t)channels, need)) return;

    uint64_t fepoch = atomic_load_explicit(&g_nt_mario_focus_epoch, memory_order_acquire);
    nt_mouse_rect rect = nt_mario_m5b_read_rect(main_base);

    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    uint8_t prev_buttons = g_nt_mario_m5b.last_buttons;
    int prev_active = g_nt_mario_m5b.last_active;
    nt_mouse_sample sample = nt_mouse_take(&g_nt_mario_m5b.capture);
    if (atomic_load_explicit(&g_nt_mario_focus_epoch, memory_order_acquire) != fepoch) {
        sample = (nt_mouse_sample){.epoch = sample.epoch + 1};
    }
    float ch[NT_MOUSE_CHANNELS];
    nt_mouse_channels(&g_nt_mario_m5b.history, sample, rect, ch);
    int moved = sample.active && (ch[9] != 0.f || ch[10] != 0.f ||
                                  ch[12] != g_nt_mario_m5b.last_xy[0] ||
                                  ch[13] != g_nt_mario_m5b.last_xy[1]);
    int activated = sample.active && !prev_active;
    int button_evt = sample.buttons != prev_buttons;
    int wheel_evt = ch[11] != 0.f;
    int changed = sample.epoch != g_nt_mario_m5b.last_epoch || button_evt || wheel_evt ||
                  activated || moved;
    int mouse_event = sample.active && (activated || moved || button_evt || wheel_evt);
    g_nt_mario_m5b.last_epoch = sample.epoch;
    g_nt_mario_m5b.last_buttons = sample.buttons;
    g_nt_mario_m5b.last_active = sample.active ? 1 : 0;
    if (sample.active) {
        g_nt_mario_m5b.last_xy[0] = ch[12];
        g_nt_mario_m5b.last_xy[1] = ch[13];
    }
    g_nt_mario_m5b.last_input_mgr = input_mgr;
    nt_mario_m5b_log_sample(sample, ch);
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);

#ifndef NT_MARIO_M5B_TEST
    /* Feed TACTICAM / M5c (no-op unless installed). Gate already ticked above. */
    extern int nt_mario_m5c_publish_mouse(float x, float y, uint8_t filtered_buttons, int active,
                                         uint64_t sample_epoch);
    extern void nt_mario_m5c_note_mouse_raw(uint8_t raw_buttons);
    extern int nt_mario_m5c_p2_blocks_p1(void);
    extern int nt_mario_m5c_p1_hold_mouse(void);
    /* Raw buttons before filter — hold-until-release must see physical RMB across P2. */
    uint8_t raw_buttons = sample.buttons;
    uint8_t filtered_buttons = raw_buttons;
    int pub_active = sample.active ? 1 : 0;
    nt_mario_m5c_note_mouse_raw(raw_buttons);
    /* M5c P2 turn gate: park P1 mouse while P2 owns the turn (keep capture; do not clear). */
    if (nt_mario_m5c_p2_blocks_p1()) {
        memset(ch, 0, sizeof ch);
        ch[12] = -4096.f;
        ch[13] = -4096.f;
        changed = 1;
        sample.active = 0;
        sample.buttons = 0;
        filtered_buttons = 0;
        pub_active = 0;
        mouse_event = 0;
    } else if (nt_mario_m5c_p1_hold_mouse()) {
        /* After quiet lifts: suppress held mouse buttons until full release. */
        extern uint32_t nt_mario_m5c_hold_mouse_mask(void);
        uint32_t hm = nt_mario_m5c_hold_mouse_mask();
        filtered_buttons = (uint8_t)(raw_buttons & ~(uint8_t)hm);
        sample.buttons = filtered_buttons;
        if (!sample.buttons) {
            memset(ch, 0, sizeof(float) * 12);
            ch[11] = 0.f;
            if (sample.active) ch[0] = 1.f; /* keep active flag */
            ch[12] = sample.point.x;
            ch[13] = sample.point.y;
        }
        /* ch[0]=active; ch[1]=LMB; ch[2]=RMB — never rewrite ch[0] with button bits. */
        ch[1] = (sample.buttons & 1) ? 1.f : 0.f;
        ch[2] = (sample.buttons & 2) ? 1.f : 0.f;
        changed = 1;
    }
    /* R67/R68: publish under M5c mu with sample.epoch — clear() anywhere parks M5c + TACTICAM. */
    if (!nt_mario_m5c_publish_mouse(sample.point.x, sample.point.y, filtered_buttons, pub_active,
                                    sample.epoch)) {
        memset(ch, 0, sizeof ch);
        ch[12] = ch[13] = NT_MOUSE_PARKED;
        sample.active = 0;
        sample.buttons = 0;
        filtered_buttons = 0;
        pub_active = 0;
        changed = 1;
        mouse_event = 0;
    }
    extern void nt_mario_tacticam_note_mouse_epoch(float x, float y, uint8_t buttons, int active,
                                                   uint64_t sample_epoch);
    nt_mario_tacticam_note_mouse_epoch(sample.point.x, sample.point.y, filtered_buttons, pub_active,
                                       sample.epoch);
#endif

    /* Do not deliver a released click at coordinates from later motion.
     * Keep the original sample for M5c, TACTICAM and device arbitration. */
    if (sample.moved_left_pulse) ch[1] = 0.f;
    nt_mario_m5b_write_channels(main_base, mouse, ch, changed);
    /* Hold device across ticks: set once on event, do not flip pad→mouse on idle capture. */
    if (mouse_event) g_nt_mario_m5b.current_device = 1;
    if (nt_mario_m5b_pad_edge()) g_nt_mario_m5b.current_device = 2;
    nt_mario_m5b_set_device(input, g_nt_mario_m5b.current_device);
}

void nt_mario_mouse_ui_tick(uint64_t ui) {
    (void)ui;
    if (!nt_mario_mouse_enabled()) return;
    /* Runs BEFORE original 9f8d90 (R54). Publish held device; do not re-derive from capture.active. */
    uint64_t input_mgr = g_nt_mario_m5b.last_input_mgr;
    if (!input_mgr) return;
    nt_mario_m5b_set_device((uint8_t *)(uintptr_t)input_mgr, g_nt_mario_m5b.current_device);
}

void nt_mario_widget_inverse(const float *in, float *out) {
    if (!in || !out) return;
    /* Flat 2D affine first (src25 mario_point_input.h); else original ed1348. */
    int flat = 1;
    for (unsigned i = 8; i < 11; i++)
        if (in[i] != 0.f) flat = 0;
    if (in[2] != 0.f || in[6] != 0.f || in[3] != 0.f || in[7] != 0.f || in[11] != 0.f ||
        in[15] != 1.f)
        flat = 0;
    float det = in[0] * in[5] - in[4] * in[1];
    if (flat && isfinite(det) && fabsf(det) > 1e-12f && isfinite(in[12]) && isfinite(in[13]) &&
        isfinite(in[14])) {
        float i00 = in[5] / det, i01 = -in[4] / det, i10 = -in[1] / det, i11 = in[0] / det;
        memset(out, 0, 16 * sizeof *out);
        out[0] = i00;
        out[1] = i10;
        out[4] = i01;
        out[5] = i11;
        out[10] = 1.f;
        out[15] = 1.f;
        out[12] = -(i00 * in[12] + i01 * in[13]);
        out[13] = -(i10 * in[12] + i11 * in[13]);
        out[14] = -in[14];
        return;
    }
    uint8_t *main_base = nt_mario_m5b_main_base();
    if (main_base) {
        ((void (*)(const float *, float *))(main_base + NT_MARIO_INV_ORIG_OFF))(in, out);
        return;
    }
    memset(out, 0, 16 * sizeof *out);
    out[0] = out[5] = out[10] = out[15] = 1.f;
}

static inline int nt_mario_m5b_patch_window(module_t *m, uint8_t **pat_out, uint64_t *len_out) {
    if (!m || !m->base || !m->patch_off) return 0;
    uintptr_t base = (uintptr_t)m->base;
    if (m->patch_off < 0) {
        /* The loader maps patch_len bytes at base+patch_off, then a gap up to base. */
        uint64_t before = 0 - (uint64_t)m->patch_off;
        if (before > base || !m->patch_len || m->patch_len > before) return 0;
        *pat_out = (uint8_t *)(base - before);
        *len_out = m->patch_len;
        return 1;
    }
    uint64_t po = (uint64_t)m->patch_off;
    if (po >= m->size || m->patch_len > m->size - po) return 0;
    *pat_out = (uint8_t *)m->base + po;
    *len_out = m->patch_len ? m->patch_len : m->size - po;
    return 1;
}

#ifndef NT_MARIO_M5B_TEST
static inline void nt_mario_m5b_die_mprotect(const char *what) {
    LOG("[RED] mario-m5b: %s failed — refusing to start with unbound/unsafe STUB", what);
    exit(1);
}

static inline int nt_mario_m5b_try_bind(module_t *m, uint64_t magic, void *fn, const char *tag) {
    uint8_t *pat = NULL;
    uint64_t plen = 0;
    if (!nt_mario_m5b_patch_window(m, &pat, &plen)) {
        LOG("[RED] mario-m5b: no patch window on main (patch_off=%lld patch_len=%llu)",
            (long long)m->patch_off, (unsigned long long)m->patch_len);
        return 0;
    }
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
            nt_mario_m5b_die_mprotect("mprotect RW for m5b slot");
        uint64_t fp = (uint64_t)(uintptr_t)fn;
        memcpy(slot, &fp, 8);
        sys_icache_invalidate(slot, 8);
        __builtin___clear_cache((char *)slot, (char *)slot + 8);
        if (mprotect((void *)page, span, PROT_READ | PROT_EXEC))
            nt_mario_m5b_die_mprotect("mprotect RX restore after m5b bind");
        LOG("mario-m5b: %s bound at patch+%#llx (patch_off=%lld)", tag, (unsigned long long)off,
            (long long)m->patch_off);
        return 1;
    }
    LOG("[RED] mario-m5b: marker for %s not found in main patch window", tag);
    return 0;
}

static inline void nt_mario_m5b_bind_one(module_t *m, uint64_t magic, void *fn, const char *tag) {
    if (!nt_mario_m5b_try_bind(m, magic, fn, tag)) exit(1);
}

static inline void nt_mario_m5b_verify_setter(uint8_t *main_base) {
    if (!main_base) return;
    uint32_t w0 = 0, w1 = 0;
    memcpy(&w0, main_base + NT_MARIO_CHAN_SET_OFF, 4);
    memcpy(&w1, main_base + NT_MARIO_CHAN_SET_OFF + 4, 4);
    if (w0 == NT_MARIO_CHAN_SET_WANT0 && w1 == NT_MARIO_CHAN_SET_WANT1) {
        g_nt_mario_m5b.setter_ok = 1;
        LOG("mario-m5b: channel setter f797f8 prologue OK");
    } else {
        g_nt_mario_m5b.setter_ok = 0;
        LOG("[RED] mario-m5b: f797f8 prologue mismatch (%08x %08x) — using soft channel write",
            w0, w1);
    }
}

static inline void nt_mario_m5b_verify_alloc(uint8_t *main_base) {
    if (!main_base) return;
    uint32_t w0 = 0, w1 = 0;
    memcpy(&w0, main_base + NT_MARIO_CHAN_ALLOC_OFF, 4);
    memcpy(&w1, main_base + NT_MARIO_CHAN_ALLOC_OFF + 4, 4);
    if (w0 == NT_MARIO_CHAN_ALLOC_WANT0 && w1 == NT_MARIO_CHAN_ALLOC_WANT1) {
        g_nt_mario_m5b.alloc_ch_ok = 1;
        LOG("mario-m5b: channel alloc f79594 prologue OK");
    } else {
        g_nt_mario_m5b.alloc_ch_ok = 0;
        LOG("[RED] mario-m5b: f79594 prologue mismatch (%08x %08x) — skip channel alloc", w0, w1);
    }
}

void nt_mario_m5b_post_load(void) {
    if (g_nt_mario_m5b.installed) return;
    g_nt_mario_m5b.installed = 1;
    if (!nt_mario_m5b_build_ok()) return;
    /* R52: when DM_MARIO_MOUSE≠1 leave all slots 0 — no RX write, fully transparent STUBs. */
    if (!nt_mario_m5b_env_on()) {
        LOG("mario-m5b: DM_MARIO_MOUSE off — STUB slots left 0 (transparent)");
        return;
    }
    for (int i = 0; i < g_nmod; i++) {
        if (strcmp(g_mod[i].name, "main")) continue;
        module_t *m = &g_mod[i];
        nt_mario_m5b_verify_setter((uint8_t *)m->base);
        nt_mario_m5b_verify_alloc((uint8_t *)m->base);
        nt_mario_m5b_bind_one(m, NT_MARIO_MOUSE_MAGIC, (void *)nt_mario_mouse_tick, "NT5BMOUS");
        nt_mario_m5b_bind_one(m, NT_MARIO_UI_TICK_MAGIC, (void *)nt_mario_mouse_ui_tick, "NT5BUITK");
        nt_mario_m5b_bind_one(m, NT_MARIO_INV_MAGIC, (void *)nt_mario_widget_inverse, "NT5BINVR");
        LOG("mario-m5b: DM_MARIO_MOUSE=1 (AppKit/DM_CTL → MIN_Mouse + UI tick + widget inverse)");
        return;
    }
}

void nt_sparks_mouse_post_load(void) {
    if (atomic_load_explicit(&g_sparks_mouse_bound, memory_order_acquire) ||
        !nt_sparks_mouse_allowed(DM_GAME_ID, dm_main_build(), getenv("DM_MARIO_MOUSE"))) return;
    for (int i = 0; i < g_nmod; ++i) {
        module_t *m = &g_mod[i];
        if (strcmp(m->name, "main")) continue;
        static const uint32_t prologue[] = {0xa9bd7bfd, 0xf9000bf5};
        if (!m->base || m->ro_off < NT_SPARKS_CHAN_ALLOC_OFF + sizeof prologue ||
            memcmp(m->base + NT_SPARKS_CHAN_ALLOC_OFF, prologue, sizeof prologue)) {
            LOG("[RED] sparks mouse: channel allocator prologue mismatch");
            return;
        }
        if (nt_mario_m5b_try_bind(m, NT_SPARKS_MOUSE_MAGIC, (void *)nt_sparks_mouse_tick, "NTSPMOUS")) {
            g_sparks_mouse_alloc = (void (*)(uint8_t *, int))(m->base + NT_SPARKS_CHAN_ALLOC_OFF);
            atomic_store_explicit(&g_sparks_mouse_bound, true, memory_order_release);
        }
        return;
    }
}
#else
void nt_mario_m5b_post_load(void) {}
#endif /* !NT_MARIO_M5B_TEST */

#endif /* NT_MARIO_M5B_OWNER */
