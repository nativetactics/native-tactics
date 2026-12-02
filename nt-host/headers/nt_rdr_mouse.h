/* Red Dead Redemption's camera callbacks. loader.c owns the input and TLS state. */
#pragma once

#include <math.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define NT_RDR_TITLE_ID "01007820196A6000"
#define NT_RDR_MAIN_BUILD "37531419da7654ec3f5b586693f7f331"

static inline int nt_rdr_mouse_allowed(const char *title, const char *build,
                                       const char *look_env, const char *direct_env) {
    return title && !strcmp(title, NT_RDR_TITLE_ID) &&
           build && !strcmp(build, NT_RDR_MAIN_BUILD) &&
           look_env && !strcmp(look_env, "1") &&
           (!direct_env || !strcmp(direct_env, "1"));
}

int nt_rdr_mouse_active(void);
void nt_rdr_mouse_add(float dx, float dy);
void nt_rdr_mouse_clear(void);

#ifdef NT_RDR_MOUSE_OWNER

typedef struct { float yaw, pitch; } RdrDelta;
enum { NT_RDR_COVER, NT_RDR_ROAM, NT_RDR_TARGET };

typedef struct {
    const void *node;
    const float *out_ptr;
    float dpitch;
} NtRdrTarget;

_Static_assert(sizeof(NtRdrTarget) == 24, "RDR outer stub stack layout");
static _Thread_local NtRdrTarget g_nt_rdr_target;
static _Atomic int g_nt_rdr_mouse_active;
/* Pack both raw pixel axes into one atomic so a camera takes a whole pair. */
static _Atomic uint64_t g_nt_rdr_pixels;
static float g_nt_rdr_scale, g_nt_rdr_ads_scale;
static int nt_rdr_target_held(void);
static bool (*g_nt_rdr_mouse_yield)(void);

static inline float nt_rdr_number(const char *text, float fallback) {
    if (!text || !*text) return fallback;
    char *end;
    float value = strtof(text, &end);
    return end != text && !*end && isfinite(value) ? value : fallback;
}

static inline void nt_rdr_mouse_start(const char *sens, const char *ads) {
    const float k = 0.000501f * powf(4.0f, nt_rdr_number(sens, 0.5f));
    const float a = nt_rdr_number(ads, 0.65f);
    g_nt_rdr_scale = k > 0.0f && isfinite(k) ? k : 0.001002f;
    g_nt_rdr_ads_scale = a >= 0.0f && isfinite(g_nt_rdr_scale * a) ? a : 0.65f;
    atomic_store_explicit(&g_nt_rdr_mouse_active, 1, memory_order_release);
}

int nt_rdr_mouse_active(void) {
    return atomic_load_explicit(&g_nt_rdr_mouse_active, memory_order_acquire);
}

void nt_rdr_mouse_add(float dx, float dy) {
    if ((!dx && !dy) || !isfinite(dx) || !isfinite(dy)) return;
    uint64_t old = atomic_load_explicit(&g_nt_rdr_pixels, memory_order_relaxed);
    uint64_t next;
    do {
        float axes[2];
        memcpy(axes, &old, sizeof axes);
        axes[0] += dx;
        axes[1] += dy;
        if (!isfinite(axes[0]) || !isfinite(axes[1])) return;
        memcpy(&next, axes, sizeof next);
    } while (!atomic_compare_exchange_weak_explicit(&g_nt_rdr_pixels, &old, next,
                                                     memory_order_relaxed, memory_order_relaxed));
}

void nt_rdr_mouse_clear(void) {
    atomic_store_explicit(&g_nt_rdr_pixels, 0, memory_order_relaxed);
}

static inline uint32_t nt_rdr_take_mouse(const void *camera, uint32_t path, float dt, RdrDelta *out) {
    (void)dt;  /* Pixels become angles here. Each camera applies its own timestep. */
    if (!camera || !out || path > NT_RDR_TARGET || !nt_rdr_mouse_active()) return 0;
    uint64_t pixels = atomic_exchange_explicit(&g_nt_rdr_pixels, 0, memory_order_relaxed);
    float axes[2];
    memcpy(axes, &pixels, sizeof axes);
    if ((!axes[0] && !axes[1]) || (g_nt_rdr_mouse_yield && g_nt_rdr_mouse_yield())) return 0;
    const float scale = g_nt_rdr_scale * (nt_rdr_target_held() ? g_nt_rdr_ads_scale : 1.0f);
    const RdrDelta delta = {-axes[0] * scale, (path == NT_RDR_COVER ? -axes[1] : axes[1]) * scale};
    if ((!delta.yaw && !delta.pitch) || !isfinite(delta.yaw) || !isfinite(delta.pitch)) return 0;
    *out = delta;
    return 1;
}

static inline float nt_rdr_read_float(const void *camera, size_t off) {
    float value;
    memcpy(&value, (const uint8_t *)camera + off, sizeof value);
    return value;
}

static inline void nt_rdr_write_float(void *camera, size_t off, float value) {
    memcpy((uint8_t *)camera + off, &value, sizeof value);
}

static inline uint32_t nt_rdr_cover(void *camera) {
    if (!camera) return 0;
    const float dt = nt_rdr_read_float(camera, 0x16c);
    if (!isfinite(dt) || dt <= 0.0f) return 0;
    RdrDelta delta;
    if (!nt_rdr_take_mouse(camera, NT_RDR_COVER, dt, &delta)) return 0;
    float pitch = nt_rdr_read_float(camera, 0x3d4) + delta.pitch;
    // The guest integrates the yaw rate with this same timestep.
    nt_rdr_write_float(camera, 0x3d0, fmaxf(-4.5f, fminf(4.5f, delta.yaw / dt)));
    nt_rdr_write_float(camera, 0x3d4, fmaxf(-1.2f, fminf(0.8f, pitch)));
    return 1;
}

/* The outer stub passes camera on entry and NULL after the guest BLR returns. */
static inline void nt_rdr_target_outer(void *camera, const void *node, const float *out_ptr,
                                       NtRdrTarget *previous) {
    if (!camera) {
        g_nt_rdr_target = *previous;
        return;
    }
    *previous = g_nt_rdr_target;
    g_nt_rdr_target = (NtRdrTarget){0};
    if (!node || !out_ptr) return;
    const float dt = nt_rdr_read_float(camera, 0x16c);
    RdrDelta delta;
    if (!nt_rdr_take_mouse(camera, NT_RDR_TARGET, dt, &delta)) return;
    if (dt > 0.0f && isfinite(dt)) {
        const float rate = nt_rdr_read_float(camera, 0x440) + delta.yaw / dt;
        if (isfinite(rate)) nt_rdr_write_float(camera, 0x440, rate);
    }
    g_nt_rdr_target = (NtRdrTarget){node, out_ptr, delta.pitch};
}

static inline uint32_t nt_rdr_target_inner(const void *node, const float *out_ptr, float *dpitch) {
    if (!node || !out_ptr || node != g_nt_rdr_target.node || out_ptr != g_nt_rdr_target.out_ptr ||
        !g_nt_rdr_target.dpitch) return 0;
    *dpitch = g_nt_rdr_target.dpitch;
    return 1;
}

#endif /* NT_RDR_MOUSE_OWNER */
