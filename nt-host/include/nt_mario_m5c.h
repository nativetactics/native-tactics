/* Mario M5c: Exploration A* click-to-walk + Combat Cell/Aim + Camera Free/Step/Limited
 * + P2 DualSense turn gate. Owner TU = loader.c with NT_MARIO_M5C_OWNER (after tacticam).
 * Pure RW data-slot vtable hooks after relocate(); no STUB/CUT, no mprotect on data pages.
 * Env (each =1; DM_MARIO_M5C=1 enables all four):
 *   DM_MARIO_EXPLORE DM_MARIO_COMBAT DM_MARIO_CAMERA DM_MARIO_P2_GATE
 */
#pragma once

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>

#ifndef UINT64_MAX
#define UINT64_MAX ((uint64_t)-1)
#endif

/* Core raycast query parameters: 18b518 reads ignored-body count at +0x50. */
enum { NT_M5C_RAYCAST_PARAMS = 0x70 };
/* Synthetic hold bit: stick past threshold stays held until release (not a Npad button). */
enum { NT_M5C_HOLD_STICK = 0x80000000u };

/* ARM64 AAPCS64: >16 B aggregate returned via x8 (sret). Keep as plain C struct. */
typedef struct {
    float ox, oy, oz, dx, dy, dz;
} MarioScreenRay;
_Static_assert(sizeof(MarioScreenRay) == 24, "MarioScreenRay must be 24 B (sret via x8)");

enum { NT_M5C_BUILD_ID = 0 }; /* compared as string below */
#define NT_M5C_BUILD_ID_STR "3b39e0c06b8841f1baf0ea4d54286bfe"

enum { NT_M5C_NAV_REQUEST = 0x260 };
enum { NT_M5C_NAV_PATH = 0x17c0 };
enum { NT_M5C_NAV_ALIGN = 16 };
enum { NT_M5C_NAV_STRIDE = 0xf0 };
enum { NT_M5C_NAV_POS = 0xd0 };
enum { NT_M5C_NAV_MAX = 128 };

enum { NT_M5C_SLOT_EXPLORE = 0x2e69700ull };
enum { NT_M5C_ORIG_EXPLORE = 0x4a7a4cull };
enum { NT_M5C_SLOT_COMBAT = 0x2e69570ull };
enum { NT_M5C_ORIG_COMBAT = 0x4a34f0ull };
enum { NT_M5C_SLOT_AIM = 0x2e560a8ull };
enum { NT_M5C_ORIG_AIM = 0x39c350ull };
enum { NT_M5C_SLOT_CAM_FREE = 0x2ed9ed8ull };
enum { NT_M5C_ORIG_CAM_FREE = 0x75c7fcull };
enum { NT_M5C_SLOT_CAM_STEP = 0x2eda030ull };
enum { NT_M5C_ORIG_CAM_STEP = 0x75ddf4ull };
enum { NT_M5C_SLOT_CAM_LIM = 0x2eb4348ull };
enum { NT_M5C_ORIG_CAM_LIM = 0x75c7fcull };
enum { NT_M5C_VT_LIMITED = 0x2eb4308ull };

enum { NT_M5C_NAVMESH_GET = 0x5cc0e8ull };
enum { NT_M5C_NAV_PROJECT = 0x13d3b70ull };
enum { NT_M5C_NAV_QUERY = 0x13d4484ull };
enum { NT_M5C_NAV_CTOR = 0x13d86d4ull };
enum { NT_M5C_NAV_DTOR = 0x13d9ae8ull };
enum { NT_M5C_TURN_OWNER = 0x8afc88ull };
enum { NT_M5C_CTX_GOT = 0x316ade0ull };
/* GOT 0x3178620 = Game::GPM (vtable 0x2e4c288). NOT Cursor::Mode::Combat (0x2e69548).
 * Aim Confirm must never compare combat->owner to this GOT; only track GPM session stability. */
enum { NT_M5C_GPM_GOT = 0x3178620ull };
enum { NT_M5C_GAMEBOARD_GOT = NT_M5C_GPM_GOT }; /* alias: historical name; value is GPM */
enum { NT_M5C_COMBAT_VT = 0x2e69548ull }; /* Game::Cursor::Mode::Combat */
enum { NT_M5C_GPM_VT = 0x2e4c288ull };    /* Game::GPM */

enum { NT_M5C_PROT_READ = 1, NT_M5C_PROT_WRITE = 2 };
/* Page-aligned TEXT_END (0x1b5c924 → 0x1b60000), matching loader.c mprotect RX. */
enum { NT_M5C_MAIN_TEXT_RX = 0x1b60000ull };
/* Broad main span for RTTI / vtable / RO+data pointers (NOT for callable RX). */
enum { NT_M5C_MAIN_SPAN = 0x3400000ull };

typedef struct {
    uint64_t slot_rva;
    uint64_t orig_rva;
    const char *tag;
} nt_m5c_slot;

typedef struct {
    int p2_connected;   /* DualSense / pad slot 2 reported() — not scripted */
    int turn_is_p1;     /* current manager == context+0x140 */
    int versus_active;  /* distinct managers at context+0x140/+0x148 */
    int quiet;          /* P1 blocked (P2 turn in Versus) */
    unsigned epoch;
    /* Independent hold-until-release masks (kbd update must not clear mouse hold). */
    uint32_t hold_kbd;
    uint32_t hold_mouse;
    uint32_t hold_pad1;
} nt_m5c_p2_gate;

typedef struct {
    int active, count, index;
    float points[NT_M5C_NAV_MAX][3];
} nt_m5c_nav;

/* A* path ownership: reset on mode/chapter change or >250 ms tick gap. */
typedef struct {
    void *mode;
    void *chapter;
    uint64_t last_tick_ns;
} nt_m5c_nav_owner;

typedef struct {
    void *input;
    void *camera;
    uint64_t serial;
    uint64_t seen_ns;
    uint64_t capture_epoch; /* AppKit clear / focus-loss epoch from M5b */
    float x, y, vertical_drag;
    uint32_t buttons; /* bit1 = rmb_held */
    int valid;
} nt_m5c_cam_session;

/* --- pure helpers (unit-tested) --- */

static inline int nt_m5c_prot_is_rw(int prot) {
    return (prot & NT_M5C_PROT_READ) && (prot & NT_M5C_PROT_WRITE);
}

/* Full 8-byte RW coverage: ra <= addr && rs >= 8 && (addr-ra) <= rs-8 && prot RW. */
static inline int nt_m5c_slot_rw_ok(uintptr_t addr, uintptr_t ra, size_t rs, int prot) {
    if (addr > UINTPTR_MAX - 8) return 0;
    if (ra > addr) return 0;
    if (rs < 8) return 0;
    if ((addr - ra) > rs - 8) return 0;
    return nt_m5c_prot_is_rw(prot);
}

/* Full 8-byte READ coverage (mach_vm_region VM_PROT_READ) before deref. */
static inline int nt_m5c_slot_readable_ok(uintptr_t addr, uintptr_t ra, size_t rs, int prot) {
    if (addr > UINTPTR_MAX - 8) return 0;
    if (ra > addr) return 0;
    if (rs < 8) return 0;
    if ((addr - ra) > rs - 8) return 0;
    return (prot & NT_M5C_PROT_READ) != 0;
}

static inline int nt_m5c_slot_sig_ok(uintptr_t have, uintptr_t base, uint64_t orig_rva) {
    return have == base + orig_rva;
}

/* Refuse any write when one signature in the group mismatches (no partial install). */
static inline int nt_m5c_group_sigs_ok(uintptr_t base, const uintptr_t *have, const nt_m5c_slot *slots,
                                      int n) {
    for (int i = 0; i < n; i++) {
        if (!nt_m5c_slot_sig_ok(have[i], base, slots[i].orig_rva)) return 0;
    }
    return 1;
}

static inline int nt_m5c_env_flag(const char *name) {
    const char *e = getenv(name);
    return e && e[0] == '1' && !e[1];
}

static inline int nt_m5c_master_on(void) { return nt_m5c_env_flag("DM_MARIO_M5C"); }

static inline int nt_m5c_want_explore(void) {
    return nt_m5c_master_on() || nt_m5c_env_flag("DM_MARIO_EXPLORE");
}
static inline int nt_m5c_want_combat(void) {
    return nt_m5c_master_on() || nt_m5c_env_flag("DM_MARIO_COMBAT");
}
static inline int nt_m5c_want_camera(void) {
    return nt_m5c_master_on() || nt_m5c_env_flag("DM_MARIO_CAMERA");
}
static inline int nt_m5c_want_p2_gate(void) {
    return nt_m5c_master_on() || nt_m5c_env_flag("DM_MARIO_P2_GATE");
}

/* P2 turn gate: Campaign transparent even with a connected DualSense P2.
 * Only Versus (distinct +0x140/+0x148) + reported P2 blocks P1. */
static inline int nt_m5c_p2_ok(const nt_m5c_p2_gate *g) {
    if (!g->p2_connected) return 1;
    if (!g->versus_active) return 1; /* Campaign / hotseat without distinct P2 mgr */
    return g->turn_is_p1;
}

static inline int nt_m5c_p2_gate_step(nt_m5c_p2_gate *g, int p2_connected, int turn_is_p1,
                                     int versus_active, uint32_t kbd, uint32_t mouse,
                                     uint32_t pad1) {
    int prev_ok = !g->quiet;
    g->p2_connected = p2_connected ? 1 : 0;
    g->turn_is_p1 = turn_is_p1 ? 1 : 0;
    g->versus_active = versus_active ? 1 : 0;
    int ok = nt_m5c_p2_ok(g);
    int epoch_changed = 0;
    if (ok != prev_ok) {
        g->epoch++;
        /* Re-arm independent holds on every epoch (no sticky static hold). */
        g->hold_kbd = 0xffffffffu;
        g->hold_mouse = 0xffffffffu;
        g->hold_pad1 = 0xffffffffu;
        epoch_changed = 1;
    }
    g->quiet = !ok;
    if (!ok) return epoch_changed; /* blocked: park P1 */
    if (g->hold_kbd) g->hold_kbd &= kbd;
    if (g->hold_mouse) g->hold_mouse &= mouse;
    if (g->hold_pad1) g->hold_pad1 &= pad1;
    return epoch_changed;
}

static inline uint32_t nt_m5c_p2_suppress_with(uint32_t hold, uint32_t buttons) {
    if (!hold) return buttons;
    return buttons & ~hold;
}

static inline uint32_t nt_m5c_p2_suppress_buttons(const nt_m5c_p2_gate *g, uint32_t buttons) {
    if (g->quiet) return 0;
    return nt_m5c_p2_suppress_with(g->hold_kbd | g->hold_mouse | g->hold_pad1, buttons);
}

static inline int nt_m5c_p2_blocks_p1_state(const nt_m5c_p2_gate *g) { return g->quiet != 0; }

static inline int nt_m5c_p2_hold_active(const nt_m5c_p2_gate *g) {
    return !g->quiet && (g->hold_kbd | g->hold_mouse | g->hold_pad1) != 0;
}

static inline int nt_m5c_p2_hold_kbd_active(const nt_m5c_p2_gate *g) {
    return !g->quiet && g->hold_kbd != 0;
}
static inline int nt_m5c_p2_hold_mouse_active(const nt_m5c_p2_gate *g) {
    return !g->quiet && g->hold_mouse != 0;
}
static inline int nt_m5c_p2_hold_pad1_active(const nt_m5c_p2_gate *g) {
    return !g->quiet && g->hold_pad1 != 0;
}

/* TACTICAM: reject press/request when turn_epoch moved or gate is quiet. */
static inline int nt_m5c_tacticam_epoch_ok(unsigned press_epoch, unsigned now_epoch, int quiet) {
    if (quiet) return 0;
    return press_epoch == now_epoch;
}

/* A* waypoint progression / arrival / cancel / offboard. */
static inline void nt_m5c_nav_reset(nt_m5c_nav *n) {
    n->active = 0;
    n->count = 0;
    n->index = 0;
}

static inline int nt_m5c_nav_load_points(nt_m5c_nav *n, const float (*pts)[3], int count) {
    if (!n || count < 2 || count > NT_M5C_NAV_MAX) {
        if (n) nt_m5c_nav_reset(n);
        return 0; /* offboard / reject */
    }
    for (int i = 0; i < count; i++) {
        if (!isfinite(pts[i][0]) || !isfinite(pts[i][1]) || !isfinite(pts[i][2])) {
            nt_m5c_nav_reset(n);
            return 0;
        }
        memcpy(n->points[i], pts[i], 12);
    }
    n->count = count;
    n->index = 1;
    n->active = 1;
    return 1;
}

static inline const float *nt_m5c_nav_aim(nt_m5c_nav *n, const float *position, int *final_out) {
    if (!n || !n->active || n->count < 2 || !position) {
        if (final_out) *final_out = 1;
        return NULL;
    }
    while (n->index < n->count - 1) {
        const float *w = n->points[n->index];
        const float *next = n->points[n->index + 1];
        float dx = w[0] - position[0], dz = w[2] - position[2], d = hypotf(dx, dz);
        float ahead =
            (position[0] - w[0]) * (next[0] - w[0]) + (position[2] - w[2]) * (next[2] - w[2]);
        if (d >= 0.35f && !(ahead > 0.f && d < 1.f)) break;
        n->index++;
    }
    if (final_out) *final_out = n->index >= n->count - 1;
    return n->points[n->index];
}

static inline int nt_m5c_nav_arrived(nt_m5c_nav *n, const float *position, float thresh) {
    int final = 0;
    const float *aim = nt_m5c_nav_aim(n, position, &final);
    if (!aim || !final) return 0;
    float d = hypotf(aim[0] - position[0], aim[2] - position[2]);
    if (!isfinite(d) || d < thresh) {
        nt_m5c_nav_reset(n);
        return 1;
    }
    return 0;
}

static inline void nt_m5c_nav_cancel_manual(nt_m5c_nav *n) { nt_m5c_nav_reset(n); }

/* HID/gate thread must not touch nav fields: bump cancel epoch; Exploration applies it. */
static inline void nt_m5c_nav_request_cancel(_Atomic uint32_t *epoch) {
    if (epoch) atomic_fetch_add_explicit(epoch, 1u, memory_order_release);
}

static inline int nt_m5c_nav_apply_cancel(nt_m5c_nav *n, _Atomic uint32_t *epoch, uint32_t *seen) {
    if (!n || !epoch || !seen) return 0;
    uint32_t cur = atomic_load_explicit(epoch, memory_order_acquire);
    if (cur == *seen) return 0;
    *seen = cur;
    nt_m5c_nav_reset(n);
    return 1;
}

static inline int nt_m5c_nav_record_pos(const uint8_t *record) {
    /* position at +0xd0 within 0xf0 stride */
    (void)record;
    return NT_M5C_NAV_POS;
}

/* Zero full 0x70-byte raycast parameters (covers +0x48/+0x50 ignored-body fields). */
static inline void nt_m5c_raycast_params_clear(uint8_t *parameters, size_t n) {
    if (!parameters || n < (size_t)NT_M5C_RAYCAST_PARAMS) return;
    memset(parameters, 0, (size_t)NT_M5C_RAYCAST_PARAMS);
}

/* Aim player change clears Combat pending_cell (ownership). */
static inline int nt_m5c_aim_player_change_clears_pending(void **aim_player, void *new_player,
                                                         int *pending_cell) {
    if (!aim_player || !pending_cell) return 0;
    if (*aim_player == new_player) return 0;
    *aim_player = new_player;
    *pending_cell = -1;
    return 1;
}

/* Live Game::GPM from GOT 0x3178620 (session/match identity — not Combat). */
static inline void *nt_m5c_live_gpm(uint8_t *base) {
    if (!base) return NULL;
    return *(void **)(base + NT_M5C_GPM_GOT);
}

/* R69: GPM session unchanged (match/session swap clears pending). */
static inline int nt_m5c_gpm_session_ok(void *recorded_gpm, void *live_gpm) {
    return recorded_gpm != NULL && live_gpm != NULL && recorded_gpm == live_gpm;
}

/* R66/R67/R69: recorded Combat + combat_gen + Aim player. Do NOT compare owner to GPM GOT.
 * Do NOT bind bound_player from the Aim argument immediately before this check.
 * Stale/freed Combat is rejected separately via nt_m5c_combat_mode_alive (readable + VT). */
static inline int nt_m5c_confirm_owners_live(void *recorded_combat_mode, void *pending_mode,
                                            unsigned live_gen, unsigned pending_gen,
                                            void *active_player, void *bound_player, int can_act) {
    if (!recorded_combat_mode || recorded_combat_mode != pending_mode) return 0;
    if (live_gen != pending_gen) return 0;
    if (!active_player || !bound_player || active_player != bound_player) return 0;
    if (!can_act) return 0;
    return 1;
}

/* Combat object still alive: full 8-byte READ on owner + vtable == Combat (0x2e69548).
 * owner_readable comes from mach_vm_region (OWNER) or host mmap (tests). Never deref if 0. */
static inline int nt_m5c_combat_mode_alive(void *owner, uintptr_t combat_vt, int owner_readable) {
    if (!owner || !combat_vt || !owner_readable) return 0;
    return *(uintptr_t *)owner == combat_vt;
}

/* combat_tick freshness: pending must still belong to the same combat_update generation. */
static inline int nt_m5c_combat_tick_fresh(unsigned combat_tick, unsigned pending_tick) {
    return combat_tick != 0 && combat_tick == pending_tick;
}

/* Deferred Confirm cell match via emitted_cell cached on live combat_update (not owner+0x22c). */
static inline int nt_m5c_pending_confirm_ok(int pending_cell, int emitted_cell, int owners_live) {
    if (pending_cell < 0 || !owners_live) return 0;
    return emitted_cell == pending_cell;
}

/* R69 Aim Confirm gate (pure): GPM session + owners + Combat VT readable + emitted_cell.
 * Returns 1 only when Confirm may fire; 0 means clear pending with 0 reads of owner+0x22c. */
static inline int nt_m5c_aim_confirm_ready(int pending_cell, void *owner, void *pending_owner,
                                          unsigned combat_gen, unsigned pending_gen,
                                          void *player, void *bound_player, int can_act,
                                          void *recorded_gpm, void *live_gpm, int owner_readable,
                                          uintptr_t combat_vt, int emitted_cell) {
    if (pending_cell < 0) return 0;
    if (!nt_m5c_gpm_session_ok(recorded_gpm, live_gpm)) return 0;
    if (!nt_m5c_confirm_owners_live(owner, pending_owner, combat_gen, pending_gen, player,
                                    bound_player, can_act))
        return 0;
    if (!nt_m5c_combat_mode_alive(owner, combat_vt, owner_readable)) return 0;
    return nt_m5c_pending_confirm_ok(pending_cell, emitted_cell, 1);
}

/* Stale mouse sample: AppKit raised capture_epoch between take() and publish. */
static inline int nt_m5c_mouse_sample_stale(uint64_t sample_epoch, uint64_t current_epoch) {
    return sample_epoch < current_epoch;
}

/* Filtered buttons for TACTICAM / M5c publish (raw is hold-tracking only). */
static inline uint8_t nt_m5c_filtered_mouse_buttons(uint8_t raw_buttons, uint32_t hold_mask,
                                                    int hold_active) {
    if (!hold_active) return raw_buttons;
    return (uint8_t)(raw_buttons & ~(uint8_t)hold_mask);
}

/* HID Joy-Con / pad1 hold: mask buttons; zero sticks ONLY when HOLD_STICK latched. */
static inline void nt_m5c_hid_apply_hold_pad1(uint64_t *buttons, int32_t a[4], uint32_t hold_pad1) {
    if (!buttons || !hold_pad1) return;
    *buttons &= ~((uint64_t)(hold_pad1 & 0xffffu));
    if (a && (hold_pad1 & NT_M5C_HOLD_STICK)) a[0] = a[1] = a[2] = a[3] = 0;
}

/* HID keyboard hold (fill path): mask kbd bits; zero axes ONLY when HOLD_STICK. */
static inline void nt_m5c_hid_apply_hold_kbd(uint64_t *buttons, int32_t a[4], uint32_t hold_kbd) {
    if (!buttons || !hold_kbd) return;
    *buttons &= ~((uint64_t)(hold_kbd & 0xffffu));
    if (a && (hold_kbd & NT_M5C_HOLD_STICK)) a[0] = a[1] = a[2] = a[3] = 0;
}

/* R67/R68: drain P1 latches when release_seq advances (P2→P1), independent of who saw gate_tick first. */
static inline int nt_m5c_hid_should_drain_p1_latch(uint64_t release_seq, uint64_t seen_seq) {
    return release_seq != seen_seq;
}

/* main-module pointer range for RTTI / vtable / data (NOT callable code). */
static inline int nt_m5c_ptr_in_main(uint8_t *base, uintptr_t addr) {
    if (!base || !addr) return 0;
    return addr >= (uintptr_t)base && addr <= (uintptr_t)base + NT_M5C_MAIN_SPAN;
}

/* Callable RX range: [base, base+NT_M5C_MAIN_TEXT_RX). Excludes RW data @ 0x2da9000. */
static inline int nt_m5c_ptr_in_main_rx(uint8_t *base, uintptr_t addr) {
    if (!base || !addr) return 0;
    return addr >= (uintptr_t)base && addr < (uintptr_t)base + NT_M5C_MAIN_TEXT_RX;
}

/* Itanium RTTI name behind object vptr[-1] → type_info+8 (src25 mario_rtti_name). */
static inline const char *nt_m5c_rtti_name(uint8_t *base, uint8_t *object) {
    if (!base || !object) return "?";
    uintptr_t vptr = *(uintptr_t *)object;
    if (vptr < 8 || !nt_m5c_ptr_in_main(base, vptr - 8) || !nt_m5c_ptr_in_main(base, vptr)) return "?";
    uint8_t *ti = *(uint8_t **)(vptr - 8);
    uintptr_t ti_addr = (uintptr_t)ti;
    if (!ti || ti_addr > UINTPTR_MAX - 16 || !nt_m5c_ptr_in_main(base, ti_addr) ||
        !nt_m5c_ptr_in_main(base, ti_addr + 15)) return "?";
    const char *n = *(const char **)(ti + 8);
    return nt_m5c_ptr_in_main(base, (uintptr_t)n) ? n : "?";
}

static inline int nt_m5c_rtti_is_entity(uint8_t *base, uint8_t *actor) {
    static const char k_entity[] = "N4Game5Actor6EntityE";
    const char *n = nt_m5c_rtti_name(base, actor);
    uintptr_t na = (uintptr_t)n;
    if (!nt_m5c_ptr_in_main(base, na) || na > UINTPTR_MAX - sizeof(k_entity) ||
        !nt_m5c_ptr_in_main(base, na + sizeof(k_entity) - 1)) return 0;
    return memcmp(n, k_entity, sizeof(k_entity)) == 0;
}

/* Owner vt in main + slot9 readable + fn=vt[9] in RX text (not RW data).
 * Call only after verifying &vt[9] is readable (mach_vm_region in OWNER). */
static inline int nt_m5c_owner_vt_ok(uint8_t *base, uintptr_t *vt, int slot9_readable) {
    if (!base || !vt || !slot9_readable) return 0;
    if (!nt_m5c_ptr_in_main(base, (uintptr_t)vt)) return 0;
    if (!nt_m5c_ptr_in_main(base, (uintptr_t)(vt + 9))) return 0;
    return nt_m5c_ptr_in_main_rx(base, vt[9]);
}

/* src25 mario_actor_follows_cursor: RTTI Entity + owner vt/vt[9] RX before call.
 * slot9_readable: 1 in unit tests (host alloc); OWNER passes mach_vm_region result. */
static inline int nt_m5c_actor_follows_cursor(uint8_t *base, uint8_t *actor, uint8_t *cursor,
                                             int slot9_readable) {
    if (!base || !actor || !cursor) return 0;
    if (!nt_m5c_rtti_is_entity(base, actor)) return 0;
    uint8_t *fighter = *(uint8_t **)(actor + 0x270);
    if (!fighter || *(uint8_t **)(fighter + 0x8d8) != actor) return 0;
    uint8_t *team = *(uint8_t **)(fighter + 0x8d0);
    uint8_t *owner = team ? *(uint8_t **)(team + 0x10) : NULL;
    if (!owner) return 0;
    uintptr_t *vt = *(uintptr_t **)owner;
    if (!nt_m5c_owner_vt_ok(base, vt, slot9_readable)) return 0;
    uint8_t *root = ((uint8_t * (*)(uint8_t *))vt[9])(owner);
    return root && root + 0x60 == cursor;
}

/* Hold-mouse channel mask: keep ch[0]=active; mask LMB ch[1] / RMB ch[2] only. */
static inline uint8_t nt_m5c_hold_mouse_apply_channels(float *ch, uint8_t raw_buttons,
                                                      uint32_t hold_mask) {
    uint8_t delivered = (uint8_t)(raw_buttons & ~(uint8_t)hold_mask);
    if (ch) {
        /* ch[0] is the active flag (1.0) — do not overwrite with button bits. */
        ch[1] = (delivered & 1) ? 1.f : 0.f;
        ch[2] = (delivered & 2) ? 1.f : 0.f;
    }
    return delivered;
}

/* Monotonic capture_epoch: never roll back (set(2)→set(1) keeps 2). */
static inline uint64_t nt_m5c_capture_epoch_monotonic(uint64_t cur, uint64_t incoming) {
    return incoming > cur ? incoming : cur;
}

/* Staff 4a7a4c: ready==0 → drop A* path and return 0 (skip 67fabc/67fcc4/4a7aac). */
static inline int nt_m5c_explore_ready_ok(nt_m5c_nav *n, int ready) {
    if (ready) return 1;
    if (n) nt_m5c_nav_reset(n);
    return 0;
}

/* Bind active A* to mode/chapter; reset on owner change or >250 ms pause between ticks. */
static inline int nt_m5c_nav_owner_tick(nt_m5c_nav *n, nt_m5c_nav_owner *o, void *mode,
                                       void *chapter, uint64_t now_ns) {
    int reset = 0;
    if (!o) {
        if (n) nt_m5c_nav_reset(n);
        return 1;
    }
    if (o->mode != mode || o->chapter != chapter) reset = 1;
    if (o->last_tick_ns && now_ns > o->last_tick_ns &&
        now_ns - o->last_tick_ns > 250000000ull)
        reset = 1;
    o->mode = mode;
    o->chapter = chapter;
    o->last_tick_ns = now_ns;
    if (reset && n) nt_m5c_nav_reset(n);
    return reset;
}

/* camera+0x280/+0x284/+0x288/+0x28c viewport → screen coords for 10e7a88 (not 0..1). */
static inline int nt_m5c_viewport_screen(const int32_t *rect, float panel_x, float panel_y,
                                        float *sx_out, float *sy_out) {
    if (!rect || !sx_out || !sy_out) return 0;
    if (rect[2] <= rect[0] || rect[3] <= rect[1]) return 0;
    *sx_out = (float)rect[0] + panel_x * (float)((int64_t)rect[2] - (int64_t)rect[0]) / 1280.f;
    *sy_out = (float)rect[1] + panel_y * (float)((int64_t)rect[3] - (int64_t)rect[1]) / 720.f;
    return isfinite(*sx_out) && isfinite(*sy_out);
}

/* RMB camera drag session: rebase on input/camera change, focus loss, capture_epoch, or 250 ms gap. */
static inline int nt_m5c_cam_should_rebase(const nt_m5c_cam_session *s, void *input, void *camera,
                                          uint64_t now_ns, uint64_t capture_epoch) {
    if (!s || !s->valid) return 1;
    if (s->input != input || s->camera != camera) return 1;
    if (s->capture_epoch != capture_epoch) return 1;
    if (now_ns > s->seen_ns && now_ns - s->seen_ns > 250000000ull) return 1;
    return 0;
}

static inline void nt_m5c_cam_rebase(nt_m5c_cam_session *s, void *input, void *camera, float x,
                                    float y, uint32_t buttons, uint64_t serial, uint64_t now_ns,
                                    uint64_t capture_epoch) {
    s->input = input;
    s->camera = camera;
    s->x = x;
    s->y = y;
    s->buttons = buttons;
    s->serial = serial;
    s->seen_ns = now_ns;
    s->capture_epoch = capture_epoch;
    s->vertical_drag = 0.f;
    s->valid = 1;
}

/* Immediate drag abort: clear rmb_held / prev_x/y / vertical_drag before early return. */
static inline void nt_m5c_cam_abort_drag(nt_m5c_cam_session *s) {
    if (!s) return;
    s->buttons = 0;
    s->x = 0.f;
    s->y = 0.f;
    s->vertical_drag = 0.f;
    s->valid = 0;
}

static inline int nt_m5c_cam_rmb_drag(nt_m5c_cam_session *s, float x, float y, uint32_t buttons,
                                     int active, uint64_t serial, float *dx_out, float *dy_out) {
    if (!s || !s->valid || !active) {
        if (s) nt_m5c_cam_abort_drag(s);
        return 0;
    }
    if (s->serial == serial) return 0;
    float dx = x - s->x, dy = y - s->y;
    int drag = (s->buttons & 2) && (buttons & 2);
    s->serial = serial;
    s->x = x;
    s->y = y;
    s->buttons = buttons;
    if (!drag) {
        s->vertical_drag = 0.f;
        return 0;
    }
    if (dx_out) *dx_out = dx;
    if (dy_out) *dy_out = dy;
    return 1;
}

static inline int nt_m5c_cam_yaw_requested(float dx) {
    return isfinite(dx) && fabsf(dx) >= 0.01f;
}

/* The guest takes one discrete preset request per mouse sample. Keep the
 * sub-step remainder, without queueing additional transitions after a spike. */
static inline int nt_m5c_cam_vertical_step(nt_m5c_cam_session *s, float dy, int inverted) {
    if (!isfinite(dy)) return 0;
    float total = s->vertical_drag + (inverted ? -dy : dy);
    if (!isfinite(total)) {
        s->vertical_drag = 0.f;
        return 0;
    }
    if (fabsf(total) < 40.f) {
        s->vertical_drag = total;
        return 0;
    }
    s->vertical_drag = fmodf(total, 40.f);
    return total < 0.f ? 1 : -1;
}

/* The single-preset exploration view has no zoom step. Track pitch per active
 * view, separately from the input delta and the game's own cinematic state. */
typedef struct {
    const void *mode, *chapter, *camera, *input, *rows;
    uint64_t walk_ns, input_ns, epoch;
    float degrees;
} nt_m5c_look;

enum { NT_M5C_FIT_VT = 0x2eb4598, NT_M5C_FIT_END = 0x48baf8,
       NT_M5C_FIT_SOLVE = 0x48b5c8, NT_M5C_FIT_RECORD = 0x140 };

static inline int nt_m5c_recent(uint64_t now, uint64_t t) {
    return t && now >= t && now - t <= 150000000ull;
}
static inline void nt_m5c_walk_view(nt_m5c_look *v, const void *mode, const void *chapter,
                                     uint64_t now, int ready) {
    if (!ready || !chapter || !mode || mode != v->mode || chapter != v->chapter ||
        !nt_m5c_recent(now, v->walk_ns))
        *v = (nt_m5c_look){0};
    if (ready && chapter && mode) {
        v->mode = mode;
        v->chapter = chapter;
        v->walk_ns = now;
    }
}
static inline int nt_m5c_look_input(nt_m5c_look *v, const void *camera, const void *input,
                                    const void *rows, uint64_t epoch, uint64_t now) {
    if (!rows || !nt_m5c_recent(now, v->walk_ns)) {
        v->degrees = 0;
        v->camera = NULL;
        return 0;
    }
    if (v->camera != camera || v->input != input || v->epoch != epoch ||
        v->rows != rows || !nt_m5c_recent(now, v->input_ns))
        v->degrees = 0;
    v->camera = camera;
    v->input = input;
    v->rows = rows;
    v->epoch = epoch;
    v->input_ns = now;
    return 1;
}
static inline void nt_m5c_adjust_look(nt_m5c_look *v, float dy, int inverted) {
    if (!isfinite(dy) || fabsf(dy) < 0.01f) return;
    float delta = fminf(120.f, fmaxf(-120.f, dy)) * (inverted ? 0.1f : -0.1f);
    v->degrees = fminf(7.f, fmaxf(-7.f, v->degrees + delta));
    if (fabsf(v->degrees) < 0.001f) v->degrees = 0;
}

static inline float nt_m5c_view_value(const uint8_t *p, size_t i) {
    float x;
    memcpy(&x, p + i, sizeof x);
    return x;
}
static inline uintptr_t nt_m5c_view_ptr(const uint8_t *p, size_t i) {
    uintptr_t x;
    memcpy(&x, p + i, sizeof x);
    return x;
}
static inline int32_t nt_m5c_view_index(const uint8_t *p, size_t i) {
    int32_t x;
    memcpy(&x, p + i, sizeof x);
    return x;
}

/* Only the 1.9 FollowFit exploration view. Compare the table identity without reading its contents. */
static inline const void *nt_m5c_fit_source(const uint8_t *cam, uintptr_t base) {
    if (!cam || nt_m5c_view_ptr(cam, 0) != base + NT_M5C_FIT_VT ||
        nt_m5c_view_index(cam, 0x1b8) != 1 || nt_m5c_view_index(cam, 0x194) != 0 ||
        nt_m5c_view_ptr(cam, 0x1a0) != 0) return NULL;
    float pitch = nt_m5c_view_value(cam, 0x18);
    if (!isfinite(pitch) || fabsf(pitch - 0.471238898f) > 0.00001f) return NULL;
    return (const void *)nt_m5c_view_ptr(cam, 0x1b0);
}

/* No second time step. Have the game's pose solver construct two temporary
 * views and compare its untouched result with the actual frame, including
 * both copies of the camera position. Any blend or other discrepancy keeps
 * the complete original. The three vector columns do not include padding. */
typedef void (*nt_m5c_pose_fn)(uint8_t *);
static inline int nt_m5c_present_look(uint8_t *cam, float offset, nt_m5c_pose_fn solve) {
    if (!isfinite(offset) || offset == 0.f || fabsf(offset) > 7.f) return 0;
    _Alignas(16) uint8_t origin[NT_M5C_FIT_RECORD], moved[NT_M5C_FIT_RECORD];
    memcpy(origin, cam, sizeof origin);
    memcpy(moved, cam, sizeof moved);
    float pitch = nt_m5c_view_value(cam, 0x18) + offset * 0.01745329252f;
    if (!isfinite(pitch)) return 0;
    memcpy(moved + 0x18, &pitch, sizeof pitch);
    solve(origin);
    solve(moved);
    for (size_t j = 0; j < 4; ++j) {
        for (size_t i = 0; i < 3; ++i) {
            size_t idx = 0xe0 + 16*j + 4*i;
            float prior = nt_m5c_view_value(origin, idx);
            float live = nt_m5c_view_value(cam, idx);
            float next = nt_m5c_view_value(moved, idx);
            if (!isfinite(prior) || !isfinite(live) || !isfinite(next) ||
                fabsf(prior - live) > 0.0001f) return 0;
            if (j < 3 && fabsf(next) > 1.001f) return 0;
            if (j == 3 && (fabsf(prior - next) > 5.f ||
                memcmp(cam + idx, cam + 0x8c + 4*i, 4) != 0)) return 0;
        }
    }
    for (size_t j = 0; j < 4; ++j)
        memcpy(cam + 0xe0 + 16*j, moved + 0xe0 + 16*j, 3 * sizeof(float));
    memcpy(cam + 0x8c, moved + 0x110, 3 * sizeof(float));
    return 1;
}

/* Save only values actually supplied to the renderer. The camera can take
 * an early exit on the next tick, so undo our previous view before it runs.
 * Restore only through a live instance that still has our exact output. */
typedef struct {
    float xyz[5][3];
} nt_m5c_pose;
typedef struct {
    const void *camera;
    nt_m5c_pose native, displayed;
} nt_m5c_previous_view;

static inline void nt_m5c_load_pose(nt_m5c_pose *out, const uint8_t *camera) {
    for (unsigned j = 0; j < 4; ++j)
        memcpy(out->xyz[j], camera + 0xe0 + 16*j, sizeof out->xyz[j]);
    memcpy(out->xyz[4], camera + 0x8c, sizeof out->xyz[4]);
}

static inline void nt_m5c_store_pose(uint8_t *camera, const nt_m5c_pose *p) {
    for (unsigned j = 0; j < 4; ++j)
        memcpy(camera + 0xe0 + 16*j, p->xyz[j], sizeof p->xyz[j]);
    memcpy(camera + 0x8c, p->xyz[4], sizeof p->xyz[4]);
}

static inline int nt_m5c_resume_view(nt_m5c_previous_view *p, uint8_t *camera) {
    if (!camera || p->camera != camera) return 0;
    p->camera = NULL;
    nt_m5c_pose current;
    nt_m5c_load_pose(&current, camera);
    if (memcmp(&current, &p->displayed, sizeof current) != 0) return 0;
    nt_m5c_store_pose(camera, &p->native);
    return 1;
}


static inline void nt_m5c_cam_lose_focus(nt_m5c_cam_session *s) { nt_m5c_cam_abort_drag(s); }

/* ABI size checks for tests. */
static inline int nt_m5c_abi_ok(void) {
    return sizeof(MarioScreenRay) == 24 && NT_M5C_NAV_REQUEST == 0x260 &&
           NT_M5C_NAV_PATH == 0x17c0 && NT_M5C_NAV_STRIDE == 0xf0 && NT_M5C_NAV_POS == 0xd0 &&
           (NT_M5C_NAV_REQUEST % NT_M5C_NAV_ALIGN) == 0 &&
           (NT_M5C_NAV_PATH % NT_M5C_NAV_ALIGN) == 0;
}

int nt_mario_m5c_p2_blocks_p1(void);
int nt_mario_m5c_p1_hold_suppress(void);
int nt_mario_m5c_p1_hold_kbd(void);
int nt_mario_m5c_p1_hold_mouse(void);
int nt_mario_m5c_p1_hold_pad1(void);
unsigned nt_mario_m5c_turn_epoch(void);
uint32_t nt_mario_m5c_hold_kbd_mask(void);
uint32_t nt_mario_m5c_hold_pad1_mask(void);
uint32_t nt_mario_m5c_hold_mouse_mask(void);
void nt_mario_m5c_note_mouse(float x, float y, uint8_t filtered_buttons, int active);
void nt_mario_m5c_note_mouse_raw(uint8_t raw_buttons); /* hold-until-release only */
/* R67: publish under mu with sample.epoch; returns 0 if stale vs capture_epoch (parked). */
int nt_mario_m5c_publish_mouse(float x, float y, uint8_t filtered_buttons, int active,
                               uint64_t sample_epoch);
void nt_mario_m5c_note_p1_buttons(uint64_t buttons);
void nt_mario_m5c_note_pad1_buttons(uint64_t buttons);
void nt_mario_m5c_set_capture_epoch(uint64_t epoch);
/* guest input tick / HID: update gate under mu. P2→P1 signaled via p2_release_seq (not one-shot return). */
int nt_mario_m5c_gate_tick(void);
/* Monotonic seq: increments on each quiet→ok; fill() drains when seq != seen. */
uint64_t nt_mario_m5c_p2_release_seq(void);
void nt_mario_m5c_post_load(void);

#ifdef NT_MARIO_M5C_OWNER

#include <pthread.h>
#include <stdio.h>

#ifndef NT_MARIO_M5C_TEST
#include "dm.h"
#include "dm_input.h"
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <time.h>
#endif

#ifdef NT_MARIO_M5C_TEST
/* Soft stubs for unit tests that compile OWNER helpers without dm. */
#ifndef LOG
#define LOG(...)                                                                               \
    do {                                                                                       \
        fprintf(stderr, __VA_ARGS__);                                                          \
        fputc('\n', stderr);                                                                   \
    } while (0)
#endif
static const char *dm_main_build(void);
#endif

static struct {
    int installed;
    int explore_on, combat_on, camera_on, p2_on;
    int fit_on;
    uint8_t *main_base;
    nt_m5c_p2_gate gate;
    nt_m5c_nav nav;
    nt_m5c_nav_owner nav_owner;
    _Atomic uint32_t nav_cancel_epoch; /* HID bumps; Exploration applies */
    uint32_t nav_cancel_seen;
    nt_m5c_cam_session cams[16];
    float mouse_x, mouse_y;
    uint8_t mouse_buttons;     /* published (may be zeroed while quiet) */
    uint8_t raw_mouse_buttons; /* pre-filter buttons for hold-until-release */
    int mouse_active;
    uint64_t mouse_serial;
    uint64_t capture_epoch; /* mirrored from M5b mouse clear/focus epoch */
    uint32_t p1_buttons;    /* keyboard / dm_input_set */
    uint32_t pad1_buttons;  /* physical P1 Npad */
    float nav_radius;
    int nav_level;
    pthread_mutex_t mu;
} g_nt_m5c = {
    .mu = PTHREAD_MUTEX_INITIALIZER,
    .nav_radius = 0.32f,
};

static inline int nt_m5c_build_ok(void) {
    const char *b = dm_main_build();
    return b && !strcmp(b, NT_M5C_BUILD_ID_STR);
}

/* All gate / mouse snapshot reads go through mu (no bare field races). */
typedef struct {
    int quiet;
    unsigned epoch;
    uint32_t hold_kbd, hold_mouse, hold_pad1;
    float mouse_x, mouse_y;
    uint8_t mouse_buttons;
    int mouse_active;
    uint64_t mouse_serial;
    uint64_t capture_epoch;
} nt_m5c_snap;

static inline nt_m5c_snap nt_m5c_snapshot(void) {
    nt_m5c_snap s;
    pthread_mutex_lock(&g_nt_m5c.mu);
    s.quiet = g_nt_m5c.gate.quiet;
    s.epoch = g_nt_m5c.gate.epoch;
    s.hold_kbd = g_nt_m5c.gate.hold_kbd;
    s.hold_mouse = g_nt_m5c.gate.hold_mouse;
    s.hold_pad1 = g_nt_m5c.gate.hold_pad1;
    s.mouse_x = g_nt_m5c.mouse_x;
    s.mouse_y = g_nt_m5c.mouse_y;
    s.mouse_buttons = g_nt_m5c.mouse_buttons;
    s.mouse_active = g_nt_m5c.mouse_active;
    s.mouse_serial = g_nt_m5c.mouse_serial;
    s.capture_epoch = g_nt_m5c.capture_epoch;
    pthread_mutex_unlock(&g_nt_m5c.mu);
    return s;
}

int nt_mario_m5c_p2_blocks_p1(void) {
    if (!g_nt_m5c.p2_on) return 0;
    nt_m5c_snap s = nt_m5c_snapshot();
    return s.quiet != 0;
}

int nt_mario_m5c_p1_hold_suppress(void) {
    if (!g_nt_m5c.p2_on) return 0;
    nt_m5c_snap s = nt_m5c_snapshot();
    return !s.quiet && (s.hold_kbd | s.hold_mouse | s.hold_pad1) != 0;
}

int nt_mario_m5c_p1_hold_kbd(void) {
    if (!g_nt_m5c.p2_on) return 0;
    nt_m5c_snap s = nt_m5c_snapshot();
    return !s.quiet && s.hold_kbd != 0;
}
int nt_mario_m5c_p1_hold_mouse(void) {
    if (!g_nt_m5c.p2_on) return 0;
    nt_m5c_snap s = nt_m5c_snapshot();
    return !s.quiet && s.hold_mouse != 0;
}
int nt_mario_m5c_p1_hold_pad1(void) {
    if (!g_nt_m5c.p2_on) return 0;
    nt_m5c_snap s = nt_m5c_snapshot();
    return !s.quiet && s.hold_pad1 != 0;
}

unsigned nt_mario_m5c_turn_epoch(void) {
    if (!g_nt_m5c.p2_on) return 0;
    return nt_m5c_snapshot().epoch;
}

uint32_t nt_mario_m5c_hold_kbd_mask(void) {
    if (!g_nt_m5c.p2_on) return 0;
    nt_m5c_snap s = nt_m5c_snapshot();
    return s.quiet ? 0xffffffffu : s.hold_kbd;
}
uint32_t nt_mario_m5c_hold_pad1_mask(void) {
    if (!g_nt_m5c.p2_on) return 0;
    nt_m5c_snap s = nt_m5c_snapshot();
    return s.quiet ? 0xffffffffu : s.hold_pad1;
}
uint32_t nt_mario_m5c_hold_mouse_mask(void) {
    if (!g_nt_m5c.p2_on) return 0;
    nt_m5c_snap s = nt_m5c_snapshot();
    return s.quiet ? 0xffffffffu : s.hold_mouse;
}

void nt_mario_m5c_note_mouse_raw(uint8_t raw_buttons) {
    pthread_mutex_lock(&g_nt_m5c.mu);
    g_nt_m5c.raw_mouse_buttons = raw_buttons;
    /* Hold-mouse tracks independently of kbd (kbd update cannot clear mouse bits). */
    if (g_nt_m5c.p2_on && !g_nt_m5c.gate.quiet && g_nt_m5c.gate.hold_mouse)
        g_nt_m5c.gate.hold_mouse &= (uint32_t)g_nt_m5c.raw_mouse_buttons;
    pthread_mutex_unlock(&g_nt_m5c.mu);
}

void nt_mario_m5c_note_mouse(float x, float y, uint8_t filtered_buttons, int active) {
    pthread_mutex_lock(&g_nt_m5c.mu);
    /* Publish filtered only — raw_mouse_buttons updated via note_mouse_raw. */
    if (x != g_nt_m5c.mouse_x || y != g_nt_m5c.mouse_y ||
        filtered_buttons != g_nt_m5c.mouse_buttons || active != g_nt_m5c.mouse_active)
        g_nt_m5c.mouse_serial++;
    g_nt_m5c.mouse_x = x;
    g_nt_m5c.mouse_y = y;
    if (!g_nt_m5c.gate.quiet) g_nt_m5c.mouse_buttons = filtered_buttons;
    g_nt_m5c.mouse_active = active ? 1 : 0;
    pthread_mutex_unlock(&g_nt_m5c.mu);
}

/* R67: atomic vs clear() — sample_epoch checked under same mu as capture_epoch. */
int nt_mario_m5c_publish_mouse(float x, float y, uint8_t filtered_buttons, int active,
                               uint64_t sample_epoch) {
    pthread_mutex_lock(&g_nt_m5c.mu);
    if (sample_epoch < g_nt_m5c.capture_epoch) {
        if (g_nt_m5c.mouse_active || g_nt_m5c.mouse_buttons) g_nt_m5c.mouse_serial++;
        g_nt_m5c.mouse_x = x;
        g_nt_m5c.mouse_y = y;
        g_nt_m5c.mouse_active = 0;
        g_nt_m5c.mouse_buttons = 0;
        pthread_mutex_unlock(&g_nt_m5c.mu);
        return 0;
    }
    if (g_nt_m5c.gate.quiet) {
        if (g_nt_m5c.mouse_active || g_nt_m5c.mouse_buttons) g_nt_m5c.mouse_serial++;
        g_nt_m5c.mouse_x = x;
        g_nt_m5c.mouse_y = y;
        g_nt_m5c.mouse_active = 0;
        g_nt_m5c.mouse_buttons = 0;
        g_nt_m5c.capture_epoch =
            nt_m5c_capture_epoch_monotonic(g_nt_m5c.capture_epoch, sample_epoch);
        pthread_mutex_unlock(&g_nt_m5c.mu);
        return 0;
    }
    if (x != g_nt_m5c.mouse_x || y != g_nt_m5c.mouse_y ||
        filtered_buttons != g_nt_m5c.mouse_buttons || (active ? 1 : 0) != g_nt_m5c.mouse_active)
        g_nt_m5c.mouse_serial++;
    g_nt_m5c.mouse_x = x;
    g_nt_m5c.mouse_y = y;
    g_nt_m5c.mouse_buttons = filtered_buttons;
    g_nt_m5c.mouse_active = active ? 1 : 0;
    g_nt_m5c.capture_epoch =
        nt_m5c_capture_epoch_monotonic(g_nt_m5c.capture_epoch, sample_epoch);
    pthread_mutex_unlock(&g_nt_m5c.mu);
    return 1;
}

void nt_mario_m5c_note_p1_buttons(uint64_t buttons) {
    pthread_mutex_lock(&g_nt_m5c.mu);
    g_nt_m5c.p1_buttons = (uint32_t)(buttons & 0xffffffffu);
    if (g_nt_m5c.p2_on && !g_nt_m5c.gate.quiet && g_nt_m5c.gate.hold_kbd)
        g_nt_m5c.gate.hold_kbd &= g_nt_m5c.p1_buttons;
    pthread_mutex_unlock(&g_nt_m5c.mu);
}

void nt_mario_m5c_note_pad1_buttons(uint64_t buttons) {
    pthread_mutex_lock(&g_nt_m5c.mu);
    g_nt_m5c.pad1_buttons = (uint32_t)(buttons & 0xffffffffu);
    if (g_nt_m5c.p2_on && !g_nt_m5c.gate.quiet && g_nt_m5c.gate.hold_pad1)
        g_nt_m5c.gate.hold_pad1 &= g_nt_m5c.pad1_buttons;
    pthread_mutex_unlock(&g_nt_m5c.mu);
}

void nt_mario_m5c_set_capture_epoch(uint64_t epoch) {
    int advanced = 0;
    pthread_mutex_lock(&g_nt_m5c.mu);
    uint64_t prev = g_nt_m5c.capture_epoch;
    g_nt_m5c.capture_epoch = nt_m5c_capture_epoch_monotonic(prev, epoch);
    if (g_nt_m5c.capture_epoch > prev) {
        /* R68: park published mouse under same mu so clear() between M5c and TACTICAM is safe. */
        if (g_nt_m5c.mouse_active || g_nt_m5c.mouse_buttons) g_nt_m5c.mouse_serial++;
        g_nt_m5c.mouse_active = 0;
        g_nt_m5c.mouse_buttons = 0;
        g_nt_m5c.mouse_x = -4096.f;
        g_nt_m5c.mouse_y = -4096.f;
        advanced = 1;
    }
    pthread_mutex_unlock(&g_nt_m5c.mu);
#ifndef NT_MARIO_M5C_TEST
    if (advanced) {
        extern void nt_mario_tacticam_set_capture_epoch(uint64_t e);
        nt_mario_tacticam_set_capture_epoch(epoch);
    }
#else
    (void)advanced;
#endif
}

#ifndef NT_MARIO_M5C_TEST

static inline uint64_t nt_m5c_now_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000000ull + (uint64_t)t.tv_nsec;
}

/* Prefer live helpers when hle_hid patch provides them (reported P2 only). */
__attribute__((weak)) uint32_t dm_pad_players_mask(void);
__attribute__((weak)) int dm_pad_p2_reported(void);

static inline int nt_m5c_p2_pad_live(void) {
    if (dm_pad_p2_reported) return dm_pad_p2_reported() ? 1 : 0;
    const char *e = getenv("DM_MARIO_P2_CONNECTED");
    if (e && e[0] == '1' && !e[1]) return 1;
    if (dm_pad_players_mask) {
        /* Fallback: mask bit1 — prefer reported() helper when patched. */
        return (dm_pad_players_mask() & 2u) ? 1 : 0;
    }
    return 0;
}

static inline void nt_m5c_versus_owners(uint8_t *base, int *versus_out, int *turn_p1_out) {
    if (versus_out) *versus_out = 0;
    if (turn_p1_out) *turn_p1_out = 1;
    if (!base) return;
    uint8_t **ctx_slot = *(uint8_t ***)(base + NT_M5C_CTX_GOT);
    uint8_t *ctx = ctx_slot ? *ctx_slot : NULL;
    if (!ctx) return;
    int player = 0;
    uint8_t *current =
        ((uint8_t * (*)(uint8_t *, int *, int))(base + NT_M5C_TURN_OWNER))(ctx, &player, 0);
    uint8_t *p1 = *(uint8_t **)(ctx + 0x140);
    uint8_t *p2 = *(uint8_t **)(ctx + 0x148);
    int versus = p1 && p2 && p1 != p2;
    if (versus_out) *versus_out = versus;
    if (turn_p1_out)
        *turn_p1_out = !versus || !current || current == p1;
}

/* R68: monotonic P2→P1 release seq — fill() drains when seq advances, even if mouse tick
 * called gate_tick() first and consumed a one-shot return. */
static _Atomic uint64_t g_nt_m5c_p2_release_seq;

/* Returns 1 when quiet → ok (compat); authoritative signal is p2_release_seq. */
static int nt_m5c_gate_frame(uint8_t *base) {
    if (!g_nt_m5c.p2_on) return 0;
    if (!base) base = g_nt_m5c.main_base;
    if (!base) return 0;
    int p2 = nt_m5c_p2_pad_live();
    int versus = 0, p1 = 1;
    nt_m5c_versus_owners(base, &versus, &p1);
    pthread_mutex_lock(&g_nt_m5c.mu);
    int prev_quiet = g_nt_m5c.gate.quiet;
    /* Hold intersection uses raw pre-filter mouse — never the zeroed quiet publish. */
    int changed = nt_m5c_p2_gate_step(&g_nt_m5c.gate, p2, p1, versus, g_nt_m5c.p1_buttons,
                                      g_nt_m5c.raw_mouse_buttons, g_nt_m5c.pad1_buttons);
    int restored = prev_quiet && !g_nt_m5c.gate.quiet;
    if (changed) {
        /* Do not touch nav under HID: Exploration applies nav_cancel_epoch. */
        nt_m5c_nav_request_cancel(&g_nt_m5c.nav_cancel_epoch);
        LOG("mario-m5c: P2 turn epoch %u — P1 %s (versus=%d)", g_nt_m5c.gate.epoch,
            g_nt_m5c.gate.quiet ? "blocked" : "restored (hold until release)", versus);
    }
    if (restored)
        atomic_fetch_add_explicit(&g_nt_m5c_p2_release_seq, 1, memory_order_release);
    if (g_nt_m5c.gate.quiet) {
        g_nt_m5c.mouse_active = 0;
        g_nt_m5c.mouse_buttons = 0; /* publish parked; raw_mouse_buttons kept for hold */
    } else if (g_nt_m5c.gate.hold_mouse) {
        g_nt_m5c.mouse_buttons = (uint8_t)nt_m5c_p2_suppress_with(
            g_nt_m5c.gate.hold_mouse, g_nt_m5c.raw_mouse_buttons);
    }
    pthread_mutex_unlock(&g_nt_m5c.mu);
    return restored;
}

int nt_mario_m5c_gate_tick(void) { return nt_m5c_gate_frame(g_nt_m5c.main_base); }

uint64_t nt_mario_m5c_p2_release_seq(void) {
    return atomic_load_explicit(&g_nt_m5c_p2_release_seq, memory_order_acquire);
}

static inline int nt_m5c_can_act(uint8_t *base, uint64_t enum_got) {
    if (nt_mario_m5c_p2_blocks_p1()) return 0;
    if (!base) return 0;
    uint8_t **ctx_slot = *(uint8_t ***)(base + NT_M5C_CTX_GOT);
    uint8_t *ctx = ctx_slot ? *ctx_slot : NULL;
    if (!ctx) return 0;
    int player = 0;
    uint8_t *actions =
        ((uint8_t * (*)(uint8_t *, int *, int))(base + NT_M5C_TURN_OWNER))(ctx, &player, 0);
    void *shared = NULL;
    return actions &&
           (((int (*)(uint8_t *, void **, void *))(base + 0x8a854cull))(
                actions, &shared, *(void **)(base + enum_got)) &
            1);
}

/* TACTICAM HUD region hit — weak only when tacticam owner is not already linked. */
#if !defined(NT_MARIO_TACTICAM_OWNER)
__attribute__((weak)) int nt_mario_tacticam_pointer_over_hud(float x, float y, int active);
#endif

static inline int nt_m5c_page_prot(uintptr_t addr, vm_prot_t *prot_out, mach_vm_address_t *ra_out,
                                  mach_vm_size_t *rs_out) {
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
    if (!nt_m5c_slot_rw_ok(addr, (uintptr_t)ra, (size_t)rs, (int)bi.protection)) return 0;
    *prot_out = bi.protection;
    if (ra_out) *ra_out = ra;
    if (rs_out) *rs_out = rs;
    return 1;
}

/* R67: VM_PROT_READ + full 8-byte coverage before deref of vt[9]. */
static inline int nt_m5c_page_readable(uintptr_t addr, vm_prot_t *prot_out,
                                      mach_vm_address_t *ra_out, mach_vm_size_t *rs_out) {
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
    if (!nt_m5c_slot_readable_ok(addr, (uintptr_t)ra, (size_t)rs, (int)bi.protection)) return 0;
    *prot_out = bi.protection;
    if (ra_out) *ra_out = ra;
    if (rs_out) *rs_out = rs;
    return 1;
}

static inline int nt_m5c_vt_slot9_readable(uintptr_t *vt) {
    if (!vt) return 0;
    vm_prot_t prot = 0;
    mach_vm_address_t ra = 0;
    mach_vm_size_t rs = 0;
    return nt_m5c_page_readable((uintptr_t)(vt + 9), &prot, &ra, &rs);
}

static inline int nt_m5c_write_slot_rw(uint8_t *base, uint64_t slot_rva, void *fn, const char *tag) {
    uintptr_t *slot = (uintptr_t *)(base + slot_rva);
    *slot = (uintptr_t)fn;
    sys_icache_invalidate(slot, 8);
    LOG("mario-m5c: %s vtable hooked (RW data, no mprotect)", tag);
    return 1;
}

/* --- NavMesh A* (guest calls; copy path before dtor) --- */

static uint8_t *nt_m5c_nav_mesh(uint8_t *base) {
    uint8_t **slot = *(uint8_t ***)(base + 0x316ae58ull);
    uint8_t *game = slot ? *slot : NULL;
    uint8_t *manager = game ? *(uint8_t **)(game + 0x88) : NULL;
    if (!manager || *(uintptr_t *)manager != (uintptr_t)(base + 0x2e8f968ull)) return NULL;
    return ((uint8_t * (*)(uint8_t *))(base + NT_M5C_NAVMESH_GET))(manager);
}

typedef struct {
    float position[3];
    uint32_t key_low, face, section;
} nt_m5c_nav_point;
_Static_assert(sizeof(nt_m5c_nav_point) == 0x18, "AI navmesh point");

static int nt_m5c_nav_project(uint8_t *base, uint8_t *nav, const float *p, int end,
                              nt_m5c_nav_point *out) {
    memset(out, 0, sizeof *out);
    out->key_low = out->face = out->section = 0xffffffffu;
    if (!isfinite(p[0]) || !isfinite(p[1]) || !isfinite(p[2])) return 0;
    int ok = ((int (*)(uint8_t *, const float *, int, int, nt_m5c_nav_point *, void *, void *))(
                  base + NT_M5C_NAV_PROJECT))(nav, p, end, 2, out, NULL, NULL) &
             1;
    return ok && out->face != 0xffffffffu && isfinite(out->position[0]);
}

static _Alignas(16) uint8_t g_nt_m5c_path[NT_M5C_NAV_PATH];

static int nt_m5c_nav_query(uint8_t *base, uint8_t *nav, const nt_m5c_nav_point *start,
                            const nt_m5c_nav_point *ends, int n) {
    _Alignas(16) uint8_t request[NT_M5C_NAV_REQUEST];
    memset(request, 0, sizeof request);
    memcpy(request, start, 0x18);
    *(uint8_t **)(request + 0x18) = request + 0x2c;
    *(int32_t *)(request + 0x20) = n;
    *(uint32_t *)(request + 0x24) = 0x80000010u;
    *(int32_t *)(request + 0x28) = 16;
    memcpy(request + 0x2c, ends, (size_t)n * 0x18);
    float limit = **(float **)(base + 0x317d488ull);
    *(float *)(request + 0x1b0) = g_nt_m5c.nav_radius;
    *(float *)(request + 0x1b4) = limit;
    *(float *)(request + 0x1b8) = limit;
    *(int32_t *)(request + 0x1c4) = 8;
    for (unsigned i = 0; i < 12; i++) *(float *)(request + 0x1c8 + 4 * i) = 1.f;
    *(int32_t *)(request + 0x220) = -1;
    uint8_t *path = g_nt_m5c_path;
    memset(path, 0, sizeof g_nt_m5c_path);
    ((void (*)(uint8_t *))(base + NT_M5C_NAV_CTOR))(path);
    if (*(uintptr_t *)path != *(uintptr_t *)(base + 0x317d478ull) + 0x10) {
        ((void (*)(uint8_t *))(base + NT_M5C_NAV_DTOR))(path);
        return -4;
    }
    int status =
        ((int (*)(uint8_t *, uint8_t *, uint8_t *, void *))(base + NT_M5C_NAV_QUERY))(nav, request,
                                                                                       path, NULL);
    int count = *(int32_t *)(path + 0x118);
    uint8_t *records = *(uint8_t **)(path + 0x110);
    float pts[NT_M5C_NAV_MAX][3];
    int npts = 0;
    if ((status == 0 || status == 8) && records && count >= 2) {
        if (count > NT_M5C_NAV_MAX) status = -3;
        else {
            for (int i = 0; i < count; i++) {
                const float *at = (const float *)(records + i * NT_M5C_NAV_STRIDE + NT_M5C_NAV_POS);
                if (!isfinite(at[0]) || !isfinite(at[1]) || !isfinite(at[2])) {
                    status = 5;
                    npts = 0;
                    break;
                }
                memcpy(pts[i], at, 12);
                npts = i + 1;
            }
        }
    } else if (status == 0)
        status = 5;
    /* Copy waypoints BEFORE dtor. */
    if ((status == 0 || status == 8) && npts >= 2) nt_m5c_nav_load_points(&g_nt_m5c.nav, pts, npts);
    else nt_m5c_nav_reset(&g_nt_m5c.nav);
    ((void (*)(uint8_t *))(base + NT_M5C_NAV_DTOR))(path);
    return status;
}

static int nt_m5c_nav_plan(uint8_t *base, const float *from, const float *goal) {
    nt_m5c_nav_reset(&g_nt_m5c.nav);
    uint8_t *nav = nt_m5c_nav_mesh(base);
    if (!nav) return -1;
    nt_m5c_nav_point start, ends[16], candidate;
    int n = 0;
    if (!nt_m5c_nav_project(base, nav, from, 0, &start) &&
        !nt_m5c_nav_project(base, nav, from, 1, &start))
        return 1;
    if (nt_m5c_nav_project(base, nav, goal, 1, &candidate)) ends[n++] = candidate;
    if (!n) {
        for (int k = 0; k < 8 && n < 16; k++) {
            float angle = (k + 0.5f) * 6.2831853f / 8.f;
            float p[3] = {goal[0] + 0.75f * cosf(angle), goal[1], goal[2] + 0.75f * sinf(angle)};
            if (nt_m5c_nav_project(base, nav, p, 1, &candidate)) ends[n++] = candidate;
        }
    }
    if (!n) return -2;
    return nt_m5c_nav_query(base, nav, &start, ends, n);
}

/* Screen ray via guest (sret MarioScreenRay) — viewport coords, not 0..1 fractions. */
static int nt_m5c_screen_ray_panel(uint8_t *base, float panel_x, float panel_y, MarioScreenRay *ray) {
    uint8_t *camera = *(uint8_t **)(base + 0x317a890ull);
    if (!camera || !ray) return 0;
    int32_t *rect = (int32_t *)(camera + 0x280);
    float screen[2];
    if (!nt_m5c_viewport_screen(rect, panel_x, panel_y, &screen[0], &screen[1])) return 0;
    *ray = ((MarioScreenRay(*)(float *, uint8_t *))(base + 0x10e7a88ull))(screen, camera);
    return isfinite(ray->ox) && isfinite(ray->oy) && isfinite(ray->oz) && isfinite(ray->dx) &&
           isfinite(ray->dy) && isfinite(ray->dz);
}

/* Staff raycast 42be18 + hit 14b390 + cleanup 11d438; ground_only via normal.y.
 * parameters is 0x70 (18b518 reads +0x50). Exploration passes cursor to ignore own actor. */
static int nt_m5c_world_pick_at(uint8_t *base, float panel_x, float panel_y, float out[3],
                                int ground_only, uint8_t **entity_out, uint8_t *targets,
                                int *target_index, uint8_t *exploration_cursor) {
    if (entity_out) *entity_out = NULL;
    if (target_index) *target_index = -1;
    uint8_t *world_slot = *(uint8_t **)(base + 0x3178898ull);
    uint8_t *world = world_slot ? *(uint8_t **)world_slot : NULL;
    uint8_t *physics = world ? *(uint8_t **)(world + 0x20b0) : NULL;
    uint8_t *camera = *(uint8_t **)(base + 0x317a890ull);
    if (!physics || !camera) return 0;
    MarioScreenRay ray;
    if (!nt_m5c_screen_ray_panel(base, panel_x, panel_y, &ray)) return 0;
    float origin[3] = {ray.ox, ray.oy, ray.oz};
    float dir[3] = {ray.dx, ray.dy, ray.dz};
    float end[3];
    for (unsigned i = 0; i < 3; i++) end[i] = origin[i] + 1000.f * dir[i];
    _Alignas(16) uint8_t hits[0x300];
    memset(hits, 0, sizeof hits);
    *(void **)(hits + 8) = hits + 0x20;
    *(uint32_t *)(hits + 0x14) = 0x80000008u;
    *(uint32_t *)(hits + 0x18) = 8;
    *(uintptr_t *)(hits + 0x60) = *(uintptr_t *)(base + 0x31727f0ull) + 16;
    *(uintptr_t *)(hits + 0xc8) = *(uintptr_t *)(base + 0x316b8b8ull);
    *(uintptr_t *)(hits + 0xd0) = *(uintptr_t *)(base + 0x31727f8ull) + 16;
    *(void **)(hits + 0xe0) = hits + 0x100;
    *(uint32_t *)(hits + 0xec) = 0x80000004u;
    *(uint32_t *)(hits + 0xf0) = 4;
    _Alignas(16) uint8_t parameters[NT_M5C_RAYCAST_PARAMS];
    nt_m5c_raycast_params_clear(parameters, sizeof parameters);
    if (targets || exploration_cursor) {
        *(uint32_t *)parameters = 0x8fffffdeu;
        if (targets) {
            *(uint32_t *)(parameters + 8) = 0xffffffffu;
            *(uint32_t *)(parameters + 0xc) = 0xffffffffu;
        }
        *(void **)(parameters + 0x18) = parameters + 0x30;
        *(uint32_t *)(parameters + 0x24) = 0x80000001u;
        *(uint32_t *)(parameters + 0x28) = 1;
    }
    void *ignored[16] = {0};
    unsigned ignored_count = 0;
    int found = 0;
    for (;;) {
        found = ((int (*)(uint8_t *, float *, float *, uint8_t *, void *))(base + 0x42be18ull))(
                    physics, origin, end, hits,
                    (targets || exploration_cursor) ? parameters : NULL) &
                1;
        if (!found || targets || !exploration_cursor) break;
        {
            /* R67: mach_vm_region READ on &vt[9] before deref; fn must be in RX text. */
            uint8_t *hit_actor = *(uint8_t **)hits;
            int slot9_ok = 0;
            if (hit_actor && nt_m5c_rtti_is_entity(base, hit_actor)) {
                uint8_t *fighter = *(uint8_t **)(hit_actor + 0x270);
                uint8_t *team = fighter ? *(uint8_t **)(fighter + 0x8d0) : NULL;
                uint8_t *owner = team ? *(uint8_t **)(team + 0x10) : NULL;
                uintptr_t *vt = owner ? *(uintptr_t **)owner : NULL;
                slot9_ok = nt_m5c_vt_slot9_readable(vt);
            }
            if (!nt_m5c_actor_follows_cursor(base, hit_actor, exploration_cursor, slot9_ok))
                break;
        }
        float *record = ((float *(*)(uint8_t *))(base + 0x14b390ull))(hits + 0x60);
        void *body = *(void **)((uint8_t *)record + 0x18);
        int repeated = 0;
        for (unsigned i = 0; i < ignored_count; i++)
            if (ignored[i] == body) repeated = 1;
        if (!body || repeated || ignored_count == 16) {
            found = 0;
            break;
        }
        ignored[ignored_count++] = body;
        *(void **)(parameters + 0x48) = ignored;
        *(uint32_t *)(parameters + 0x50) = ignored_count;
    }
    if (targets) {
        int count = *(int *)(targets + 0x18), n = *(int *)(hits + 0x10),
            records = *(int *)(hits + 0xe8), picked = -1;
        uint8_t **list = *(uint8_t ***)(targets + 0x10), **actors = *(uint8_t ***)(hits + 8);
        uint8_t *details = *(uint8_t **)(hits + 0xe0);
        float nearest = 1e30f;
        found = 0;
        if (count > 0 && count <= 1024 && list && actors && details && n >= 0 && n == records &&
            n <= 65536) {
            for (int h = 0; h < n; h++) {
                float distance = *(float *)(details + h * 0x60 + 0x20);
                if (!isfinite(distance) || distance < 0) continue;
                int target = -1;
                for (int i = 0; actors[h] && i < count; i++) {
                    uint8_t *fighter =
                        list[i] ? ((uint8_t * (*)(uint8_t *))(base + 0x26c3c8ull))(list[i])
                                : NULL;
                    if (fighter && *(uint8_t **)(fighter + 0x8d8) == actors[h]) {
                        target = i;
                        break;
                    }
                }
                if (target < 0) continue;
                if (distance >= nearest) continue;
                nearest = distance;
                picked = target;
                found = 1;
                if (entity_out) *entity_out = actors[h];
                memcpy(out, details + h * 0x60, 12);
            }
        }
        if (target_index) *target_index = picked;
    } else if (found) {
        if (entity_out) *entity_out = *(uint8_t **)hits;
        float *hit = ((float *(*)(uint8_t *))(base + 0x14b390ull))(hits + 0x60);
        for (unsigned i = 0; i < 3; i++) out[i] = hit[i];
        if (!isfinite(out[0]) || !isfinite(out[1]) || !isfinite(out[2]) ||
            (ground_only && hit[4] < 0.45f))
            found = 0;
    }
    ((void (*)(uint8_t *))(base + 0x11d438ull))(hits + 0xe0);
    uintptr_t *allocator = *(uintptr_t **)(hits + 0xc8);
    if (allocator) ((void (*)(uint8_t *))*allocator)(hits + 0xb0);
    void *array = *(void **)(hits + 8);
    if (array && (array != hits + 0x20 || !(*(uint32_t *)(hits + 0x14) & 0x80000000u)))
        ((void (*)(void *))(base + 0x20cull))(array);
    return found;
}

static int nt_m5c_world_pick(uint8_t *base, float out[3], int ground_only,
                             uint8_t *exploration_cursor) {
    nt_m5c_snap s = nt_m5c_snapshot();
    if (!s.mouse_active) return 0;
    return nt_m5c_world_pick_at(base, s.mouse_x, s.mouse_y, out, ground_only, NULL, NULL, NULL,
                                exploration_cursor);
}

/* The exploration and input callbacks migrate between worker threads. Keep
 * the angle under the input mutex. Only the synchronous final pass is local. */
static nt_m5c_look nt_m5c_look_state;
static nt_m5c_previous_view nt_m5c_previous;
static _Thread_local uint8_t *nt_m5c_rendering;

static void nt_m5c_fit_frame(uint8_t *camera, float dt) {
    uint8_t *outer = nt_m5c_rendering;
    nt_m5c_rendering = camera;
    pthread_mutex_lock(&g_nt_m5c.mu);
    (void)nt_m5c_resume_view(&nt_m5c_previous, camera);
    pthread_mutex_unlock(&g_nt_m5c.mu);
    ((void (*)(uint8_t *, float))(g_nt_m5c.main_base + 0x67a22c))(camera, dt);
    nt_m5c_rendering = outer;
}

static void nt_m5c_finish_fit(uint8_t *camera, uint8_t *scene, uint8_t *view) {
    uint8_t *base = g_nt_m5c.main_base;
    if (camera && camera == nt_m5c_rendering && scene && view == scene + 0x40 &&
        nt_m5c_view_ptr(camera, 0xb0) == (uintptr_t)scene &&
        nt_m5c_view_index(camera, 0xc8) == 0 && !scene[0x88]) {
        uint64_t now = nt_m5c_now_ns();
        pthread_mutex_lock(&g_nt_m5c.mu);
        nt_m5c_look v = nt_m5c_look_state;
        pthread_mutex_unlock(&g_nt_m5c.mu);
        if (v.camera == camera && v.degrees && v.rows &&
            nt_m5c_recent(now, v.walk_ns) && nt_m5c_recent(now, v.input_ns) &&
            nt_m5c_fit_source(camera, (uintptr_t)base) == v.rows) {
            _Alignas(16) uint8_t candidate[NT_M5C_FIT_RECORD];
            memcpy(candidate, camera, sizeof candidate);
            if (nt_m5c_present_look(candidate, v.degrees, (nt_m5c_pose_fn)(base + NT_M5C_FIT_SOLVE))) {
                pthread_mutex_lock(&g_nt_m5c.mu);
                if (!nt_m5c_previous.camera && !g_nt_m5c.gate.quiet && g_nt_m5c.mouse_active &&
                    g_nt_m5c.capture_epoch == v.epoch &&
                    nt_m5c_look_state.camera == camera && nt_m5c_look_state.input == v.input &&
                    nt_m5c_look_state.degrees == v.degrees && nt_m5c_look_state.rows == v.rows) {
                    nt_m5c_load_pose(&nt_m5c_previous.native, camera);
                    nt_m5c_load_pose(&nt_m5c_previous.displayed, candidate);
                    nt_m5c_previous.camera = camera;
                    nt_m5c_store_pose(camera, &nt_m5c_previous.displayed);
                }
                pthread_mutex_unlock(&g_nt_m5c.mu);
            }
        }
    }
    ((void (*)(uint8_t *, uint8_t *, uint8_t *))(base + NT_M5C_FIT_END))(camera, scene, view);
}

/* Exploration cursor wrapper — staff 4a7a4c ready contract. */
static int nt_m5c_explore_update(uint8_t *mode, void *frame) {
    uint8_t *base = g_nt_m5c.main_base;
    if (!base) return 0;
    nt_m5c_gate_frame(base);
    uint64_t now = nt_m5c_now_ns();
    void *chapter = *(void **)(mode + 8);
    pthread_mutex_lock(&g_nt_m5c.mu);
    /* Apply HID-requested nav cancel on the guest Exploration thread (no race). */
    (void)nt_m5c_nav_apply_cancel(&g_nt_m5c.nav, &g_nt_m5c.nav_cancel_epoch,
                                  &g_nt_m5c.nav_cancel_seen);
    nt_m5c_nav_owner_tick(&g_nt_m5c.nav, &g_nt_m5c.nav_owner, mode, chapter, now);
    pthread_mutex_unlock(&g_nt_m5c.mu);

    nt_m5c_snap snap = nt_m5c_snapshot();
    if (snap.quiet) {
        pthread_mutex_lock(&g_nt_m5c.mu);
        nt_m5c_look_state = (nt_m5c_look){0};
        nt_m5c_nav_cancel_manual(&g_nt_m5c.nav);
        pthread_mutex_unlock(&g_nt_m5c.mu);
        return ((int (*)(uint8_t *, void *))(base + NT_M5C_ORIG_EXPLORE))(mode, frame);
    }

    /* 67ebc4 updates mode+0x10/+0x14 — call BEFORE manual-input check (R64). */
    int ready = ((int (*)(uint8_t *))(base + 0x67ebc4ull))(mode);
    pthread_mutex_lock(&g_nt_m5c.mu);
    int ready_ok = nt_m5c_explore_ready_ok(&g_nt_m5c.nav, ready);
    if (g_nt_m5c.fit_on)
        nt_m5c_walk_view(&nt_m5c_look_state, mode, chapter, now, ready_ok);
    pthread_mutex_unlock(&g_nt_m5c.mu);
    if (!ready_ok) return 0; /* staff: no 67fabc/67fcc4/4a7aac */

    float *raw = (float *)(mode + 0x10);
    /* Manual stick cancels A* AFTER 67ebc4 refreshed sticks. */
    if (raw[0] * raw[0] + raw[1] * raw[1] > 0.01f) {
        pthread_mutex_lock(&g_nt_m5c.mu);
        nt_m5c_nav_cancel_manual(&g_nt_m5c.nav);
        pthread_mutex_unlock(&g_nt_m5c.mu);
    }

    static uint32_t prev_btns;
    uint32_t buttons = snap.mouse_active ? snap.mouse_buttons : 0;
    int click = (buttons & 1) && !(prev_btns & 1);
    prev_btns = buttons;

    if (click && snap.mouse_active && g_nt_m5c.nav_level > 0 &&
        nt_m5c_can_act(base, 0x3186ba0ull)) {
        float goal[3];
        uint8_t *cursor = *(uint8_t **)(mode + 8);
        float *position = (float *)(cursor + 0x30);
        if (nt_m5c_world_pick(base, goal, 1, cursor)) {
            int st = nt_m5c_nav_plan(base, position, goal);
            if ((st == 0 || st == 8) && g_nt_m5c.nav.active)
                LOG("mario-m5c: A* path %d pts status %d", g_nt_m5c.nav.count, st);
            else
                LOG("mario-m5c: A* rejected/offboard status %d", st);
        }
    }
    if (g_nt_m5c.nav.active) {
        float *position = (float *)(*(uint8_t **)(mode + 8) + 0x30);
        if (nt_m5c_nav_arrived(&g_nt_m5c.nav, position, 0.12f)) {
            LOG("mario-m5c: A* arrived");
        } else {
            int final = 0;
            const float *aim = nt_m5c_nav_aim(&g_nt_m5c.nav, position, &final);
            if (aim) {
                float dx = aim[0] - position[0], dz = aim[2] - position[2];
                float d = hypotf(dx, dz);
                if (d > 1e-4f && isfinite(d)) {
                    raw[0] = dx / d;
                    raw[1] = dz / d;
                    memcpy(mode + 0x18, raw, 8);
                    memcpy(mode + 0x20, raw, 8);
                    mode[0x2c] = 1;
                }
            }
        }
    }
    uint8_t *parameters = *(uint8_t **)(mode + 0x158);
    ((void (*)(uint8_t *, uint8_t *))(base + 0x67fabcull))(mode, parameters + 8);
    ((void (*)(uint8_t *, uint8_t *))(base + 0x67fcc4ull))(mode, parameters + 0x1a8);
    ((void (*)(uint8_t *, void *))(base + 0x4a7aacull))(mode, frame);
    return 1;
}

typedef struct {
    uint8_t *player;
    uint64_t serial;
    uint32_t buttons;
    int mode;
} nt_m5c_aim_ptr;

static nt_m5c_aim_ptr g_nt_m5c_aim;

typedef struct {
    uint8_t *owner;
    uint8_t *pending_owner; /* live owner that set pending_cell */
    uint8_t *bound_player;  /* Aim/Encounter player bound at click (not Aim arg at Confirm) */
    uint8_t *gpm_owner;     /* Game::GPM from GOT at click / last combat_update (session) */
    unsigned combat_gen;    /* monotonic; bumps on every new Combat mode */
    unsigned combat_tick;   /* bumps on every combat_update (freshness for Aim Confirm) */
    unsigned pending_gen;   /* combat_gen captured with pending_cell */
    unsigned pending_tick;  /* combat_tick captured with pending_cell */
    uint64_t serial;
    uint32_t buttons;
    float x, y;
    int pending_cell;
    int emitted_cell; /* mode+0x22c after orig 4a34f0 — Aim uses this, not owner+0x22c */
    unsigned pending_ticks;
    int hover_cell;
} nt_m5c_combat_ptr;

static nt_m5c_combat_ptr g_nt_m5c_combat = {.pending_cell = -1, .hover_cell = -1, .emitted_cell = -1};

static int nt_m5c_combat_update(uint8_t *mode, void *frame) {
    uint8_t *base = g_nt_m5c.main_base;
    nt_m5c_gate_frame(base);
    nt_m5c_combat_ptr *s = &g_nt_m5c_combat;
    s->combat_tick++; /* R68: freshness — Aim rejects Confirm if tick moved without matching live board */
    if (s->owner != mode) {
        s->combat_gen++; /* R67: every new Combat mode */
        s->owner = mode;
        nt_m5c_snap sn0 = nt_m5c_snapshot();
        s->serial = sn0.mouse_serial;
        s->buttons = sn0.mouse_buttons;
        s->x = sn0.mouse_x;
        s->y = sn0.mouse_y;
        s->pending_cell = -1;
        s->pending_owner = NULL;
        s->bound_player = NULL;
        s->pending_gen = 0;
        s->hover_cell = -1;
        s->emitted_cell = -1;
    }
    nt_m5c_snap snap = nt_m5c_snapshot();
#if defined(NT_MARIO_TACTICAM_OWNER)
    int over_hud =
        nt_mario_tacticam_pointer_over_hud(snap.mouse_x, snap.mouse_y, snap.mouse_active);
#else
    int over_hud = nt_mario_tacticam_pointer_over_hud
                       ? nt_mario_tacticam_pointer_over_hud(snap.mouse_x, snap.mouse_y,
                                                           snap.mouse_active)
                       : 0;
#endif
    if (snap.quiet || !snap.mouse_active) {
        s->pending_cell = s->hover_cell = -1;
        s->pending_owner = NULL;
        s->bound_player = NULL;
        int quiet_ready = ((int (*)(uint8_t *, void *))(base + NT_M5C_ORIG_COMBAT))(mode, frame);
        /* R69: cache emitted cell from live Combat after orig 4a34f0. */
        s->owner = mode;
        s->emitted_cell = *(int *)(mode + 0x22c);
        s->gpm_owner = (uint8_t *)nt_m5c_live_gpm(base);
        return quiet_ready;
    }
    if (s->serial != snap.mouse_serial) {
        uint32_t buttons = snap.mouse_buttons;
        int click = (buttons & 1) && !(s->buttons & 1);
        int moved = fabsf(s->x - snap.mouse_x) > 0.01f || fabsf(s->y - snap.mouse_y) > 0.01f;
        s->x = snap.mouse_x;
        s->y = snap.mouse_y;
        s->serial = snap.mouse_serial;
        s->buttons = buttons;
        if (over_hud) {
            s->pending_cell = -1;
            s->pending_owner = NULL;
            s->bound_player = NULL;
        }
        if (!(buttons & 2) && nt_m5c_can_act(base, 0x3186ba0ull) && !over_hud &&
            (moved || click)) {
            float point[3];
            if (nt_m5c_world_pick(base, point, 0, NULL)) {
                uint8_t *grid = *(uint8_t **)(mode + 0x200);
                int cell =
                    grid ? ((int (*)(uint8_t *, float *))(base + 0x454274ull))(grid, point) : -1;
                if (cell >= 0) {
                    _Alignas(16) float matrix[16];
                    memcpy(matrix, *(void **)(mode + 8), sizeof matrix);
                    memcpy(matrix + 12, point, 12);
                    ((void (*)(uint8_t *, float *))(base + 0x4a396cull))(mode, matrix);
                    s->hover_cell = *(int *)(mode + 0x1ec);
                    s->pending_cell = click ? s->hover_cell : -1;
                    s->pending_owner = click ? mode : NULL;
                    /* Bind to live Aim/Encounter player at click — never Aim arg at Confirm. */
                    s->bound_player = click ? g_nt_m5c_aim.player : NULL;
                    s->pending_gen = click ? s->combat_gen : 0;
                    s->pending_tick = click ? s->combat_tick : 0;
                    s->gpm_owner = click ? (uint8_t *)nt_m5c_live_gpm(base) : s->gpm_owner;
                    s->pending_ticks = 0;
                } else {
                    s->pending_cell = s->hover_cell = -1;
                    s->pending_owner = NULL;
                    s->bound_player = NULL;
                }
            } else {
                s->pending_cell = s->hover_cell = -1;
                s->pending_owner = NULL;
                s->bound_player = NULL;
            }
        }
    }
    int ready = ((int (*)(uint8_t *, void *))(base + NT_M5C_ORIG_COMBAT))(mode, frame);
    /* R69/R70: after orig Combat update, cache emitted cell + owner; keep click GPM pinned until
     * pending is consumed or reset, dropping pending immediately if GPM changed mid-update. */
    s->owner = mode;
    s->emitted_cell = *(int *)(mode + 0x22c);
    uint8_t *live_gpm = (uint8_t *)nt_m5c_live_gpm(base);
    if (s->pending_cell >= 0) {
        if (!nt_m5c_gpm_session_ok(s->gpm_owner, live_gpm)) {
            s->pending_cell = -1;
            s->pending_owner = NULL;
            s->bound_player = NULL;
            s->gpm_owner = live_gpm;
        }
    } else {
        s->gpm_owner = live_gpm;
    }
    if (s->pending_cell >= 0) {
        float *raw = (float *)(mode + 0x10);
        if (!ready || !nt_m5c_can_act(base, 0x3186ba0ull) || s->pending_owner != mode ||
            raw[0] * raw[0] + raw[1] * raw[1] > 0.01f || ++s->pending_ticks > 120) {
            s->pending_cell = -1;
            s->pending_owner = NULL;
            s->bound_player = NULL;
        }
    }
    return ready;
}

static void nt_m5c_aim_select(uint8_t *base, uint8_t *player, uint8_t *selector, int index,
                              int count, int focus) {
    int old = *(int *)(selector + 0x10);
    if (old == index) {
        if (focus) {
            ((void (*)(uint8_t *))(base + 0x39a860ull))(player);
            ((void (*)(uint8_t *, uint8_t *))(base + 0x39b174ull))(player + 0x6a0, player);
        }
        return;
    }
    _Alignas(16) uint8_t refs[0x120];
    memset(refs, 0, sizeof refs);
    *(void **)refs = refs + 0x18;
    *(uint32_t *)(refs + 0xc) = 0x80000020u;
    *(uint32_t *)(refs + 0x10) = 32;
    uint8_t *fighter = ((uint8_t * (*)(uint8_t *))(base + 0x39683cull))(player);
    if (old >= 0 && old < count)
        ((int (*)(uint8_t *, uint8_t *, void *))(base + 0x3a2374ull))(selector, fighter, refs);
    ((void (*)(uint8_t *, void *))(base + 0x39d7e0ull))(player, refs);
    *(int *)(selector + 0x10) = index;
    ((void (*)(uint8_t *, void *))(base + 0x39d8a0ull))(player, refs);
    if (focus) ((void (*)(uint8_t *))(base + 0x39a860ull))(player);
    ((void (*)(uint8_t *, uint8_t *))(base + 0x39b174ull))(player + 0x6a0, player);
    void *array = *(void **)refs;
    if (array && (array != refs + 0x18 || !(*(uint32_t *)(refs + 0xc) & 0x80000000u)))
        ((void (*)(void *))(base + 0x20cull))(array);
}

static void nt_m5c_aim_input(uint8_t *player) {
    uint8_t *base = g_nt_m5c.main_base;
    nt_m5c_gate_frame(base);
    nt_m5c_aim_ptr *s = &g_nt_m5c_aim;
    int mode = *(int *)(player + 0x694);
    nt_m5c_snap snap = nt_m5c_snapshot();
    nt_m5c_combat_ptr *combat = &g_nt_m5c_combat;
    if (s->player != player) {
        /* Aim player change drops Combat pending (stale owner must not Confirm). */
        void *cur = s->player;
        (void)nt_m5c_aim_player_change_clears_pending(&cur, player, &combat->pending_cell);
        s->player = (uint8_t *)cur;
        combat->pending_owner = NULL;
        combat->bound_player = NULL;
        s->serial = snap.mouse_serial;
        s->buttons = snap.mouse_buttons;
        s->mode = -1;
    }
    if (s->mode != mode) s->mode = mode;
    /* Combat pending Confirm (R69): GPM session + owners + Combat VT readable + emitted_cell.
     * Never compare combat->owner to GPM GOT. Never deref owner+0x22c (may be PROT_NONE).
     * Never overwrite bound_player with the Aim argument here (R67/R68). */
    if (combat->pending_cell >= 0) {
        int can = mode == 0 && snap.mouse_active && nt_m5c_can_act(base, 0x3186ba0ull);
        void *live_gpm = nt_m5c_live_gpm(base);
        int owner_rd = 0;
        if (combat->owner) {
            vm_prot_t prot = 0;
            mach_vm_address_t ra = 0;
            mach_vm_size_t rs = 0;
            owner_rd = nt_m5c_page_readable((uintptr_t)combat->owner, &prot, &ra, &rs);
        }
        uintptr_t combat_vt = (uintptr_t)(base + NT_M5C_COMBAT_VT);
        int ready_confirm = nt_m5c_aim_confirm_ready(
            combat->pending_cell, combat->owner, combat->pending_owner, combat->combat_gen,
            combat->pending_gen, player, combat->bound_player, can, combat->gpm_owner, live_gpm,
            owner_rd, combat_vt, combat->emitted_cell);
        if (!ready_confirm) {
            combat->pending_cell = -1;
            combat->pending_owner = NULL;
            combat->bound_player = NULL;
            combat->pending_gen = 0;
            combat->pending_tick = 0;
        } else {
            uint8_t **ctx_slot = *(uint8_t ***)(base + NT_M5C_CTX_GOT);
            uint8_t *ctx = ctx_slot ? *ctx_slot : NULL;
            int player_i = 0;
            uint8_t *actions =
                ctx ? ((uint8_t * (*)(uint8_t *, int *, int))(base + NT_M5C_TURN_OWNER))(
                          ctx, &player_i, 0)
                    : NULL;
            if (actions)
                ((void (*)(uint8_t *, void *))(base + 0x1abfd0ull))(
                    actions, *(void **)(base + 0x317ab18ull));
            combat->pending_cell = -1;
            combat->pending_owner = NULL;
            combat->bound_player = NULL;
            combat->pending_gen = 0;
            combat->pending_tick = 0;
        }
    }
    if (!snap.quiet && s->serial != snap.mouse_serial) {
        uint32_t buttons = snap.mouse_active ? snap.mouse_buttons : 0;
        int click = (buttons & 1) && !(s->buttons & 1);
        s->serial = snap.mouse_serial;
        s->buttons = buttons;
        if (mode == 1 && snap.mouse_active && !(buttons & 2) &&
            nt_m5c_can_act(base, 0x3186ba0ull)) {
            uint8_t *selector = ((uint8_t * (*)(uint8_t *))(base + 0x39d6fcull))(player);
            uint8_t *targets =
                selector ? ((uint8_t * (*)(uint8_t *))(base + 0x3a2298ull))(selector) : NULL;
            int picked = -1;
            float pos[3];
            uint8_t *entity = NULL;
            if (targets)
                nt_m5c_world_pick_at(base, snap.mouse_x, snap.mouse_y, pos, 0, &entity, targets,
                                     &picked, NULL);
            if (picked >= 0) {
                nt_m5c_aim_select(base, player, selector, picked, *(int *)(targets + 0x18),
                                  click);
                if (click) {
                    uint8_t **ctx_slot = *(uint8_t ***)(base + NT_M5C_CTX_GOT);
                    uint8_t *ctx = ctx_slot ? *ctx_slot : NULL;
                    int player_i = 0;
                    uint8_t *actions =
                        ctx ? ((uint8_t * (*)(uint8_t *, int *, int))(base + NT_M5C_TURN_OWNER))(
                                  ctx, &player_i, 0)
                            : NULL;
                    if (actions)
                        ((void (*)(uint8_t *, void *))(base + 0x1abfd0ull))(
                            actions, *(void **)(base + 0x317ab18ull));
                }
            }
        }
    }
    ((void (*)(uint8_t *))(base + NT_M5C_ORIG_AIM))(player);
}

static void nt_m5c_camera_update(uint8_t *input, void *frame, int x_inv, int y_inv,
                                 uint64_t original) {
    uint8_t *base = g_nt_m5c.main_base;
    ((void (*)(uint8_t *, void *, int, int))(base + original))(input, frame, x_inv, y_inv);
    nt_m5c_gate_frame(base);
    nt_m5c_snap snap = nt_m5c_snapshot();
    uint8_t *camera = *(uint8_t **)(input + 0x30);
    nt_m5c_cam_session *state = &g_nt_m5c.cams[0];
    for (unsigned i = 0; i < 16; i++) {
        if (g_nt_m5c.cams[i].input == input) {
            state = &g_nt_m5c.cams[i];
            break;
        }
        if (!g_nt_m5c.cams[i].valid) state = &g_nt_m5c.cams[i];
    }
    /* Check temporary action blocks even when the held mouse sends no new sample. */
    nt_m5c_look *look = &nt_m5c_look_state;
    pthread_mutex_lock(&g_nt_m5c.mu);
    int tilted = look->degrees != 0;
    pthread_mutex_unlock(&g_nt_m5c.mu);
    int camera_drag = ((state->buttons | snap.mouse_buttons) & 2) || tilted;
    if (snap.quiet || !snap.mouse_active || !camera ||
        (camera_drag && !nt_m5c_can_act(base, 0x3186bb0ull))) {
        pthread_mutex_lock(&g_nt_m5c.mu);
        look->degrees = 0;
        look->camera = NULL;
        pthread_mutex_unlock(&g_nt_m5c.mu);
        nt_m5c_cam_abort_drag(state);
        return;
    }
    uint64_t now = nt_m5c_now_ns();
    const void *single = g_nt_m5c.fit_on &&
        (uintptr_t)base + NT_M5C_VT_LIMITED == nt_m5c_view_ptr(input, 0)
        ? nt_m5c_fit_source(camera, (uintptr_t)base) : NULL;
    pthread_mutex_lock(&g_nt_m5c.mu);
    int single_view = nt_m5c_look_input(look, camera, input, single, snap.capture_epoch, now);
    pthread_mutex_unlock(&g_nt_m5c.mu);
    if (nt_m5c_cam_should_rebase(state, input, camera, now, snap.capture_epoch)) {
        nt_m5c_cam_rebase(state, input, camera, snap.mouse_x, snap.mouse_y, snap.mouse_buttons,
                          snap.mouse_serial, now, snap.capture_epoch);
        return;
    }
    state->seen_ns = now;
    float dx = 0, dy = 0;
    if (!nt_m5c_cam_rmb_drag(state, snap.mouse_x, snap.mouse_y, snap.mouse_buttons,
                             snap.mouse_active, snap.mouse_serial, &dx, &dy))
        return;
    if (nt_m5c_cam_yaw_requested(dx)) {
        float old = *(float *)(camera + 0x19c);
        if (isfinite(old)) {
            float delta = dx * 0.22f * (x_inv ? -1.f : 1.f);
            if (*(uintptr_t *)input == (uintptr_t)(base + NT_M5C_VT_LIMITED))
                delta = ((float (*)(uint8_t *, float))(base + 0x677df8ull))(input, delta);
            float angle = fmodf(old + delta + 360.f, 360.f);
            if (original == NT_M5C_ORIG_CAM_STEP)
                ((void (*)(uint8_t *, float))(base + 0x75e554ull))(input, angle);
            ((void (*)(uint8_t *, float))(base + 0x676d48ull))(camera, angle);
        }
    }
    if (single_view) {
        state->vertical_drag = 0;
        pthread_mutex_lock(&g_nt_m5c.mu);
        if (look->camera == camera && look->input == input && look->rows == single &&
            look->epoch == snap.capture_epoch && g_nt_m5c.capture_epoch == snap.capture_epoch &&
            !g_nt_m5c.gate.quiet && g_nt_m5c.mouse_active)
            nt_m5c_adjust_look(look, dy, y_inv);
        pthread_mutex_unlock(&g_nt_m5c.mu);
        return;
    }
    int step = nt_m5c_cam_vertical_step(state, dy, y_inv);
    if (step)
        ((void (*)(uint8_t *))(base + (step > 0 ? 0x6772c4ull : 0x6772d4ull)))(camera);
}

static void nt_m5c_cam_free(uint8_t *s, void *f, int x, int y) {
    nt_m5c_camera_update(s, f, x, y, NT_M5C_ORIG_CAM_FREE);
}
static void nt_m5c_cam_step(uint8_t *s, void *f, int x, int y) {
    nt_m5c_camera_update(s, f, x, y, NT_M5C_ORIG_CAM_STEP);
}

static int nt_m5c_install_group(uint8_t *base, const nt_m5c_slot *slots, void **fns, int n) {
    uintptr_t have[8];
    if (n > 8) return 0;
    for (int i = 0; i < n; i++) {
        uintptr_t addr = (uintptr_t)(base + slots[i].slot_rva);
        vm_prot_t prot = 0;
        if (!nt_m5c_page_prot(addr, &prot, NULL, NULL)) {
            LOG("[RED] mario-m5c: mach_vm_region failed for %s — group NOT installed",
                slots[i].tag);
            return 0;
        }
        if (!nt_m5c_prot_is_rw((int)prot)) {
            LOG("[RED] mario-m5c: %s not originally RW — group NOT installed", slots[i].tag);
            return 0;
        }
        have[i] = *(uintptr_t *)(base + slots[i].slot_rva);
    }
    if (!nt_m5c_group_sigs_ok((uintptr_t)base, have, slots, n)) {
        LOG("[RED] mario-m5c: signature mismatch — group NOT installed (no partial write)");
        return 0;
    }
    for (int i = 0; i < n; i++) nt_m5c_write_slot_rw(base, slots[i].slot_rva, fns[i], slots[i].tag);
    return 1;
}

void nt_mario_m5c_post_load(void) {
    if (g_nt_m5c.installed) return;
    g_nt_m5c.installed = 1;
    if (!nt_m5c_build_ok()) {
        LOG("mario-m5c: build id mismatch — slots untouched");
        return;
    }
    g_nt_m5c.explore_on = nt_m5c_want_explore();
    g_nt_m5c.combat_on = nt_m5c_want_combat();
    g_nt_m5c.camera_on = nt_m5c_want_camera();
    g_nt_m5c.p2_on = nt_m5c_want_p2_gate();
    if (!g_nt_m5c.explore_on && !g_nt_m5c.combat_on && !g_nt_m5c.camera_on && !g_nt_m5c.p2_on) {
        LOG("mario-m5c: all flags off — slots untouched");
        return;
    }
    for (int i = 0; i < g_nmod; i++) {
        if (strcmp(g_mod[i].name, "main")) continue;
        uint8_t *base = (uint8_t *)g_mod[i].base;
        g_nt_m5c.main_base = base;

        if (g_nt_m5c.explore_on) {
            /* Verify nav signatures before hooking explore. */
            static const struct {
                uint64_t at;
                uint32_t word;
            } code[] = {{0x5cc0e8, 0xf9400c00},
                        {0x5cc0ec, 0xd65f03c0},
                        {0x13d3b70, 0xb000ed88},
                        {0x13d4484, 0x6db63bef},
                        {0x13d86d4, 0xf81e0ff3},
                        {0x13d9ae8, 0xf81e0ff3}};
            int nav_ok = 1;
            for (unsigned k = 0; k < sizeof code / sizeof *code; k++) {
                uint32_t w;
                memcpy(&w, base + code[k].at, 4);
                if (w != code[k].word) {
                    LOG("[RED] mario-m5c: nav sig mismatch +%llx — explore NOT installed",
                        (unsigned long long)code[k].at);
                    nav_ok = 0;
                    break;
                }
            }
            if (nav_ok) {
                const nt_m5c_slot slots[] = {
                    {NT_M5C_SLOT_EXPLORE, NT_M5C_ORIG_EXPLORE, "Exploration"},
                };
                void *fns[] = {(void *)nt_m5c_explore_update};
                if (nt_m5c_install_group(base, slots, fns, 1)) g_nt_m5c.nav_level = 1;
            }
        }
        if (g_nt_m5c.combat_on) {
            const nt_m5c_slot slots[] = {
                {NT_M5C_SLOT_COMBAT, NT_M5C_ORIG_COMBAT, "Combat"},
                {NT_M5C_SLOT_AIM, NT_M5C_ORIG_AIM, "Aim"},
            };
            void *fns[] = {(void *)nt_m5c_combat_update, (void *)nt_m5c_aim_input};
            (void)nt_m5c_install_group(base, slots, fns, 2);
        }
        if (g_nt_m5c.camera_on) {
            const nt_m5c_slot slots[] = {
                {NT_M5C_SLOT_CAM_FREE, NT_M5C_ORIG_CAM_FREE, "CameraFree"},
                {NT_M5C_SLOT_CAM_STEP, NT_M5C_ORIG_CAM_STEP, "CameraStep"},
                {NT_M5C_SLOT_CAM_LIM, NT_M5C_ORIG_CAM_LIM, "CameraLimited"},
            };
            void *fns[] = {(void *)nt_m5c_cam_free, (void *)nt_m5c_cam_step,
                           (void *)nt_m5c_cam_free};
            if (nt_m5c_install_group(base, slots, fns, 3) && g_nt_m5c.nav_level) {
                const nt_m5c_slot fit[] = {
                    {0x2eb45b0ull, 0x67a22cull, "FollowFitFrame"},
                    {0x2eb46c0ull, NT_M5C_FIT_END, "FollowFitView"},
                };
                void *finish[] = {(void *)nt_m5c_fit_frame, (void *)nt_m5c_finish_fit};
                g_nt_m5c.fit_on = nt_m5c_install_group(base, fit, finish, 2);
            }
        }
        if (g_nt_m5c.p2_on)
            LOG("mario-m5c: P2 turn gate armed (blocks P1 mouse/keys/TACTICAM/A* on P2 turn)");
        LOG("mario-m5c: post_load explore=%d combat=%d camera=%d p2=%d", g_nt_m5c.explore_on,
            g_nt_m5c.combat_on, g_nt_m5c.camera_on, g_nt_m5c.p2_on);
        return;
    }
}

#else /* NT_MARIO_M5C_TEST */

void nt_mario_m5c_post_load(void) {}
int nt_mario_m5c_gate_tick(void) { return 0; }
uint64_t nt_mario_m5c_p2_release_seq(void) { return 0; }

/* Test-only: expose gate mutation for state-machine checks. */
static inline nt_m5c_p2_gate *nt_m5c_test_gate(void) { return &g_nt_m5c.gate; }
static inline void nt_m5c_test_enable_p2(int on) { g_nt_m5c.p2_on = on ? 1 : 0; }
static inline nt_m5c_nav *nt_m5c_test_nav(void) { return &g_nt_m5c.nav; }
static inline nt_m5c_nav_owner *nt_m5c_test_nav_owner(void) { return &g_nt_m5c.nav_owner; }
static inline uint64_t nt_m5c_test_capture_epoch(void) { return nt_m5c_snapshot().capture_epoch; }
static inline _Atomic uint32_t *nt_m5c_test_nav_cancel_epoch(void) {
    return &g_nt_m5c.nav_cancel_epoch;
}
static inline uint32_t *nt_m5c_test_nav_cancel_seen(void) { return &g_nt_m5c.nav_cancel_seen; }
static inline void nt_m5c_test_set_raw_mouse(uint8_t buttons) {
    g_nt_m5c.raw_mouse_buttons = buttons;
}
static inline uint8_t nt_m5c_test_raw_mouse(void) { return g_nt_m5c.raw_mouse_buttons; }
static inline nt_m5c_snap nt_m5c_test_mouse_snap(void) { return nt_m5c_snapshot(); }

#endif /* !NT_MARIO_M5C_TEST */

#endif /* NT_MARIO_M5C_OWNER */

/* When M5b/TACTICAM tests omit M5C_OWNER, provide a no-op linker stub via weak. */
#if !defined(NT_MARIO_M5C_OWNER) && !defined(NT_MARIO_M5C_STUB_DEFINED)
#define NT_MARIO_M5C_STUB_DEFINED 1
__attribute__((weak)) int nt_mario_m5c_p2_blocks_p1(void) { return 0; }
__attribute__((weak)) int nt_mario_m5c_p1_hold_suppress(void) { return 0; }
__attribute__((weak)) int nt_mario_m5c_p1_hold_kbd(void) { return 0; }
__attribute__((weak)) int nt_mario_m5c_p1_hold_mouse(void) { return 0; }
__attribute__((weak)) int nt_mario_m5c_p1_hold_pad1(void) { return 0; }
__attribute__((weak)) unsigned nt_mario_m5c_turn_epoch(void) { return 0; }
__attribute__((weak)) uint32_t nt_mario_m5c_hold_kbd_mask(void) { return 0; }
__attribute__((weak)) uint32_t nt_mario_m5c_hold_pad1_mask(void) { return 0; }
__attribute__((weak)) uint32_t nt_mario_m5c_hold_mouse_mask(void) { return 0; }
__attribute__((weak)) void nt_mario_m5c_note_mouse(float x, float y, uint8_t filtered_buttons,
                                                   int active) {
    (void)x;
    (void)y;
    (void)filtered_buttons;
    (void)active;
}
__attribute__((weak)) void nt_mario_m5c_note_mouse_raw(uint8_t raw_buttons) { (void)raw_buttons; }
__attribute__((weak)) int nt_mario_m5c_publish_mouse(float x, float y, uint8_t filtered_buttons,
                                                     int active, uint64_t sample_epoch) {
    (void)x;
    (void)y;
    (void)filtered_buttons;
    (void)active;
    (void)sample_epoch;
    return 1;
}
__attribute__((weak)) void nt_mario_m5c_note_p1_buttons(uint64_t buttons) { (void)buttons; }
__attribute__((weak)) void nt_mario_m5c_note_pad1_buttons(uint64_t buttons) { (void)buttons; }
__attribute__((weak)) void nt_mario_m5c_set_capture_epoch(uint64_t epoch) { (void)epoch; }
__attribute__((weak)) int nt_mario_m5c_gate_tick(void) { return 0; }
__attribute__((weak)) uint64_t nt_mario_m5c_p2_release_seq(void) { return 0; }
__attribute__((weak)) void nt_mario_m5c_post_load(void) {}
#endif
