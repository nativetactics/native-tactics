/* Mario M5a: pacing OBS + Wwise allocguard (single TU owner = loader.c).
 * Env: DM_MARIO_PACE_LOG=1 logs first 20 unique pacing samples (no guest re-entry).
 * R46: positive PATCH_OFF bind, safe zero slot, vm_read_overwrite, install after main.
 */
#pragma once
#include "dm.h"
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#ifndef OBS_MARIO_PACE_ENTRY
#define OBS_MARIO_PACE_ENTRY 27
#endif
#ifndef OBS_MARIO_PACE_INTERVAL
#define OBS_MARIO_PACE_INTERVAL 28
#endif

enum { NT_MARIO_PACE_LOG_MAX = 20 };
/* Marker in STUB patch area; next 8 bytes = hit callback slot (default 0); +16 = check slot. */
enum { NT_MARIO_ALLOCGUARD_MAGIC = 0x4E543541414C4C4Full }; /* 'NT5AALLO' */

typedef struct {
    _Atomic unsigned allocguard_hits;
    unsigned pace_n;
    uint64_t pace_seen[NT_MARIO_PACE_LOG_MAX];
    int pace_log;
    int installed;
    pthread_mutex_t pace_mu;
} nt_mario_m5a_state;

/* Include this header from loader.c only (single owner of static state). */
static nt_mario_m5a_state g_nt_mario_m5a = { .pace_mu = PTHREAD_MUTEX_INITIALIZER };

static inline int nt_mario_m5a_build_ok(void) {
    const char *b = dm_main_build();
    return b && !strcmp(b, "3b39e0c06b8841f1baf0ea4d54286bfe");
}

static inline void nt_mario_m5a_allocguard_hit(void) {
    unsigned n = atomic_fetch_add(&g_nt_mario_m5a.allocguard_hits, 1) + 1;
    if (n == 1 || n == 5 || n == 20 || (n < 20 && (n & (n - 1)) == 0))
        LOG("mario-m5a: allocguard skip #%u (Wwise free of empty page header)", n);
}

static inline void nt_mario_m5a_allocguard_atexit(void) {
    unsigned n = atomic_load(&g_nt_mario_m5a.allocguard_hits);
    if (n) LOG("mario-m5a: allocguard total skips %u", n);
}

/* Fault-safe: 1 = header non-empty (continue free), 0 = empty/unreadable (skip). */
static inline uint64_t nt_mario_wwise_check(uint64_t x1) {
    if (!x1 || x1 < 0x10000ull) return 0;
    uint64_t page = x1 & ~0xffffull;
    uint64_t addr = page + 0xffe8ull;
    uint64_t val = 0;
    vm_size_t got = 0;
    if (vm_read_overwrite(mach_task_self(), (vm_address_t)addr, sizeof val,
                          (vm_address_t)&val, &got) != KERN_SUCCESS || got != sizeof val)
        return 0;
    return val != 0;
}

static inline uint64_t nt_mario_allocguard_hit_cb(uint64_t block, uint64_t lr) {
    (void)block;
    (void)lr;
    nt_mario_m5a_allocguard_hit();
    return 0;
}

/* Resolve patch search window: negative patch_len area OR positive PATCH_OFF tail. */
static inline int nt_mario_m5a_patch_window(module_t *m, uint8_t **pat_out, uint64_t *len_out) {
    if (!m || !m->base) return 0;
    if (m->patch_len != 0) {
        *pat_out = (uint8_t *)m->base + m->patch_off;
        *len_out = m->patch_len;
        return 1;
    }
    /* R46: Mario fixups use PATCH_OFF=+0x3ce0000; patch_len stays 0 on that path. */
    if (m->patch_off >= 0) {
        uint64_t po = (uint64_t)m->patch_off;
        if (po >= m->size) return 0;
        *pat_out = (uint8_t *)m->base + po;
        *len_out = m->size - po;
        return 1;
    }
    return 0;
}

static inline void nt_mario_m5a_die_mprotect(const char *what) {
    LOG("[RED] mario-m5a: %s failed — refusing to start with unbound/unsafe STUB", what);
    exit(1);
}

static inline void nt_mario_m5a_bind_allocguard_fptr(void) {
    for (int i = 0; i < g_nmod; i++) {
        if (strcmp(g_mod[i].name, "main")) continue;
        module_t *m = &g_mod[i];
        uint8_t *pat = NULL;
        uint64_t plen = 0;
        if (!nt_mario_m5a_patch_window(m, &pat, &plen)) {
            LOG("[RED] mario-m5a: no patch window on main (patch_off=%lld patch_len=%llu)",
                (long long)m->patch_off, (unsigned long long)m->patch_len);
            exit(1);
        }
        size_t pgsz = (size_t)getpagesize();
        for (uint64_t off = 0; off + 24 <= plen; off += 8) {
            uint64_t v;
            memcpy(&v, pat + off, 8);
            if (v != NT_MARIO_ALLOCGUARD_MAGIC) continue;
            /* Layout: MAGIC | hit_slot(0) | check_slot */
            uint8_t *hit = pat + off + 8;
            uint8_t *chk = pat + off + 16;
            uintptr_t page = (uintptr_t)(pat + off) & ~(uintptr_t)(pgsz - 1);
            uintptr_t end = ((uintptr_t)(pat + off + 24) + pgsz - 1) & ~(uintptr_t)(pgsz - 1);
            size_t span = (size_t)(end - page);
            if (mprotect((void *)page, span, PROT_READ | PROT_WRITE))
                nt_mario_m5a_die_mprotect("mprotect RW for allocguard slots");
            uint64_t hit_fp = (uint64_t)(uintptr_t)nt_mario_allocguard_hit_cb;
            uint64_t chk_fp = (uint64_t)(uintptr_t)nt_mario_wwise_check;
            memcpy(hit, &hit_fp, 8);
            memcpy(chk, &chk_fp, 8);
            sys_icache_invalidate(hit, 16);
            __builtin___clear_cache((char *)hit, (char *)hit + 16);
            if (mprotect((void *)page, span, PROT_READ | PROT_EXEC))
                nt_mario_m5a_die_mprotect("mprotect RX restore after allocguard bind");
            LOG("mario-m5a: allocguard hit+check bound at patch+%#llx (patch_off=%lld)",
                (unsigned long long)off, (long long)m->patch_off);
            return;
        }
        LOG("[RED] mario-m5a: NT5AALLO marker not found in main patch window");
        exit(1);
    }
}

static inline int nt_mario_pace_read_rate(uint64_t thisp, float *rate_out) {
    if (!thisp) return 0;
    if (thisp + 0x18ull <= thisp) return 0; /* overflow */
    float rate = 0.f;
    vm_size_t got = 0;
    if (vm_read_overwrite(mach_task_self(), (vm_address_t)(thisp + 0x14), sizeof rate,
                          (vm_address_t)&rate, &got) != KERN_SUCCESS || got != sizeof rate)
        return 0;
    *rate_out = rate;
    return 1;
}

static inline void nt_mario_pace_entry_obs(uint64_t *regs, int param) {
    (void)param;
    if (!g_nt_mario_m5a.pace_log || !regs) return;
    uint64_t thisp = regs[0];
    float rate = 0.f;
    int have_rate = nt_mario_pace_read_rate(thisp, &rate);
    uint32_t bits = 0;
    if (have_rate) memcpy(&bits, &rate, 4);
    uint64_t key = ((uint64_t)bits << 32) ^ (thisp & 0xffffffffull);
    pthread_mutex_lock(&g_nt_mario_m5a.pace_mu);
    for (unsigned i = 0; i < g_nt_mario_m5a.pace_n; i++) {
        if (g_nt_mario_m5a.pace_seen[i] == key) {
            pthread_mutex_unlock(&g_nt_mario_m5a.pace_mu);
            return;
        }
    }
    if (g_nt_mario_m5a.pace_n >= NT_MARIO_PACE_LOG_MAX) {
        pthread_mutex_unlock(&g_nt_mario_m5a.pace_mu);
        return;
    }
    unsigned n = g_nt_mario_m5a.pace_n;
    g_nt_mario_m5a.pace_seen[n] = key;
    g_nt_mario_m5a.pace_n = n + 1;
    pthread_mutex_unlock(&g_nt_mario_m5a.pace_mu);
    if (have_rate)
        LOG("mario-m5a: pace entry this=%#llx [this+0x14]=%g (#%u)",
            (unsigned long long)thisp, (double)rate, n + 1);
    else
        LOG("mario-m5a: pace entry this=%#llx (#%u)", (unsigned long long)thisp, n + 1);
}

static inline void nt_mario_pace_interval_obs(uint64_t *regs, int param) {
    (void)param;
    if (!g_nt_mario_m5a.pace_log || !regs) return;
    uint32_t w21 = (uint32_t)regs[21];
    uint64_t key = 0x1111ull << 32 | w21;
    pthread_mutex_lock(&g_nt_mario_m5a.pace_mu);
    for (unsigned i = 0; i < g_nt_mario_m5a.pace_n; i++) {
        if (g_nt_mario_m5a.pace_seen[i] == key) {
            pthread_mutex_unlock(&g_nt_mario_m5a.pace_mu);
            return;
        }
    }
    if (g_nt_mario_m5a.pace_n >= NT_MARIO_PACE_LOG_MAX) {
        pthread_mutex_unlock(&g_nt_mario_m5a.pace_mu);
        return;
    }
    unsigned n = g_nt_mario_m5a.pace_n;
    g_nt_mario_m5a.pace_seen[n] = key;
    g_nt_mario_m5a.pace_n = n + 1;
    pthread_mutex_unlock(&g_nt_mario_m5a.pace_mu);
    LOG("mario-m5a: pace interval w21=%u (#%u)", w21, n + 1);
}

/* Call AFTER main is loaded so dm_main_build() is valid. */
static inline void nt_mario_m5a_install(void) {
    if (g_nt_mario_m5a.installed) return;
    g_nt_mario_m5a.installed = 1;
    if (!nt_mario_m5a_build_ok()) return; /* silent: other profiles / pre-load must not spam */
    const char *plog = getenv("DM_MARIO_PACE_LOG");
    g_nt_mario_m5a.pace_log = plog && plog[0] == '1' && !plog[1];
    gate_obs_set(OBS_MARIO_PACE_ENTRY, nt_mario_pace_entry_obs);
    gate_obs_set(OBS_MARIO_PACE_INTERVAL, nt_mario_pace_interval_obs);
    atexit(nt_mario_m5a_allocguard_atexit);
    if (g_nt_mario_m5a.pace_log)
        LOG("mario-m5a: DM_MARIO_PACE_LOG=1 (first %d unique pace samples)", NT_MARIO_PACE_LOG_MAX);
}

/* After relocate()/force_check(): bind STUB slots, then register OBS. */
static inline void nt_mario_m5a_post_load(void) {
    if (!nt_mario_m5a_build_ok()) return;
    nt_mario_m5a_bind_allocguard_fptr();
    nt_mario_m5a_install();
}
