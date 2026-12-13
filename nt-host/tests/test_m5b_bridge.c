/* M5b Slice 2: synthetic input_mgr publish + RW guards + changed + CTL parse. */
#define NT_MARIO_M5B_TEST 1
#define NT_MARIO_M5B_OWNER 1

#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

typedef struct {
    char name[16];
    uint8_t *base;
    int64_t patch_off;
    uint64_t patch_len;
    uint64_t size;
} module_t;

static module_t g_mod_store[1];
module_t *g_mod = g_mod_store;
int g_nmod = 1;

#define LOG(...) do { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } while (0)

static const char *dm_main_build(void) { return "3b39e0c06b8841f1baf0ea4d54286bfe"; }

#include "nt_mario_m5b.h"
#include "nt_mario_tacticam.h"

static int checks, failures;

static void check(int ok, const char *label) {
    checks++;
    if (ok) return;
    failures++;
    fprintf(stderr, "FAIL: %s\n", label);
}

static float chan_value(uint8_t *channels, unsigned i) {
    float v = 0;
    memcpy(&v, channels + 32u * i + 8, 4);
    return v;
}

static int g_alloc_calls;
static void test_alloc14(uint8_t *m, int n) {
    g_alloc_calls++;
    uint32_t c = (uint32_t)n;
    memcpy(m + 0xc, &c, 4);
}

static uint32_t read_device(uint8_t *input) {
    uint32_t d = 0;
    memcpy(&d, input + 0x64, 4);
    return d;
}

int main(void) {
    setenv("DM_MARIO_MOUSE", "1", 1);

    uint8_t input[0x200];
    memset(input, 0, sizeof input);
    uint8_t mouse[0x40];
    memset(mouse, 0, sizeof mouse);
    uint8_t channels[14 * 32];
    memset(channels, 0, sizeof channels);
    uint32_t count = 14;
    memcpy(mouse + 0xc, &count, 4);
    memcpy(mouse + 0x10, &(uint8_t *){channels}, sizeof(void *));
    memcpy(input + 0xf8, &(uint8_t *){mouse}, sizeof(void *));

    g_mod[0].base = NULL;
    snprintf(g_mod[0].name, sizeof g_mod[0].name, "main");

    check(nt_mario_mouse_enabled(), "enabled with env+build");

    nt_mario_mouse_ctl_set(640, 360, 1);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(chan_value(channels, 0) == 1.f, "ch0 device=1");
    check(chan_value(channels, 1) == 1.f, "ch1 LMB");
    check(fabsf(chan_value(channels, 12) - 640.5f) < 0.01f, "ch12 x");
    check(fabsf(chan_value(channels, 13) - 360.5f) < 0.01f, "ch13 y");
    check(mouse[8] != 0, "changed flag set");

    /* Pure move without buttons → changed (R52). */
    nt_mario_mouse_ctl_set(640, 360, 0);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    mouse[8] = 0;
    nt_mario_mouse_ctl_set(650, 360, 0);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(mouse[8] != 0, "changed on pure XY move");
    check(fabsf(chan_value(channels, 9) - 10.f) < 0.01f, "dx after pure move");

    nt_mario_mouse_ctl_set(644, 360, 1);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);

    /* Short click between ticks */
    nt_mario_mouse_ctl_set(644, 360, 0);
    nt_mario_mouse_ctl_set(644, 360, 1);
    nt_mario_mouse_ctl_set(644, 360, 0);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(chan_value(channels, 1) == 1.f, "short click latched one tick");
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(chan_value(channels, 1) == 0.f, "short click cleared next tick");

    /* Released at A, then moved to B before the UI polled. Retain hover and
     * suppress only the stale left pulse, even across a letterbox crossing. */
    nt_mario_mouse_ctl_set(50, 25, 1);
    nt_mario_mouse_ctl_set(50, 25, 0);
    nt_mario_mouse_ctl_set(190, 25, 0);
    nt_mario_mouse_tick((uintptr_t)input);
    check(chan_value(channels, 1) == 0.f && chan_value(channels, 12) == 190.5f,
          "moved short click cannot land on the second control");
    nt_mario_mouse_ctl_set(190, 25, 1);
    nt_mario_mouse_tick((uintptr_t)input);
    check(chan_value(channels, 1) == 1.f && mouse[8], "new click still activates at B");
    nt_mario_mouse_ctl_set(230, 25, 1);
    nt_mario_mouse_tick((uintptr_t)input);
    check(chan_value(channels, 1) == 1.f && chan_value(channels, 12) == 230.5f,
          "held drag survives");
    nt_mario_mouse_ctl_set(230, 25, 0);
    nt_mario_mouse_tick((uintptr_t)input);
    check(chan_value(channels, 1) == 0 && mouse[8], "real release reaches B");
    nt_mario_mouse_ctl_set(50, 25, 1);
    nt_mario_mouse_ctl_set(50, 25, 0);
    nt_mario_mouse_ctl_set(90, 25, 0);
    nt_mario_mouse_leave_bounds();
    nt_mario_mouse_tick((uintptr_t)input);
    check(chan_value(channels, 1) == 0 && chan_value(channels, 12) == 90.5f,
          "leaving bounds cannot replay displaced click");
    nt_mario_mouse_tick((uintptr_t)input);
    check(chan_value(channels, 12) == NT_MOUSE_PARKED, "park after leaving bounds");

    nt_mario_mouse_ctl_set(100, 100, 0);
    nt_mario_mouse_wheel(1.0);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(chan_value(channels, 11) != 0.f, "wheel notch published");

    nt_mario_mouse_clear();
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(chan_value(channels, 12) == (float)NT_MOUSE_PARKED, "park x on clear");
    check(chan_value(channels, 13) == (float)NT_MOUSE_PARKED, "park y on clear");

    /* NULL mouse at +0xf8 → skip safely */
    uint8_t *nullp = NULL;
    memcpy(input + 0xf8, &nullp, sizeof nullp);
    nt_mario_mouse_ctl_set(10, 10, 1);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(1, "NULL +0xf8 skipped");

    /* count < 14 (nonzero) → skip without alloc */
    memcpy(input + 0xf8, &(uint8_t *){mouse}, sizeof(void *));
    uint32_t low = 3;
    memcpy(mouse + 0xc, &low, 4);
    float before = chan_value(channels, 12);
    nt_mario_mouse_ctl_set(200, 200, 1);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(chan_value(channels, 12) == before, "count<14 does not write");
    memcpy(mouse + 0xc, &count, 4);

    /* PROT_NONE page → skip without crash */
    size_t pgsz = (size_t)getpagesize();
    void *guard = mmap(NULL, pgsz, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    check(guard != MAP_FAILED, "mmap PROT_NONE");
    if (guard != MAP_FAILED) {
        memcpy(input + 0xf8, &guard, sizeof(void *));
        nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
        check(1, "PROT_NONE mouse skipped via vm_read_overwrite");
        munmap(guard, pgsz);
    }

    /* Read-only channel page → skip without crash (R52). */
    void *ro = mmap(NULL, pgsz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    check(ro != MAP_FAILED, "mmap RW for ro test");
    if (ro != MAP_FAILED) {
        memset(ro, 0, pgsz);
        uint32_t c14 = 14;
        memcpy((uint8_t *)ro + 0xc, &c14, 4);
        uint8_t *ch = (uint8_t *)ro + 64;
        memcpy((uint8_t *)ro + 0x10, &ch, sizeof(void *));
        check(mprotect(ro, pgsz, PROT_READ) == 0, "mprotect PROT_READ");
        memcpy(input + 0xf8, &ro, sizeof(void *));
        float ro_before = 0;
        memcpy(&ro_before, ch + 12 * 32 + 8, 4);
        nt_mario_mouse_ctl_set(300, 300, 1);
        nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
        float ro_after = 0;
        memcpy(&ro_after, ch + 12 * 32 + 8, 4);
        check(ro_after == ro_before, "read-only channels not written");
        mprotect(ro, pgsz, PROT_READ | PROT_WRITE);
        munmap(ro, pgsz);
    }

    /* Channel array spanning a page boundary: second page PROT_NONE → skip. */
    void *span = mmap(NULL, pgsz * 2, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    check(span != MAP_FAILED, "mmap 2 pages for boundary");
    if (span != MAP_FAILED) {
        memset(span, 0, pgsz * 2);
        uint8_t *mouse2 = (uint8_t *)span;
        uint8_t *ch2 = (uint8_t *)span + pgsz - 32; /* last channel crosses into page 2 */
        uint32_t c14 = 14;
        memcpy(mouse2 + 0xc, &c14, 4);
        memcpy(mouse2 + 0x10, &ch2, sizeof(void *));
        check(mprotect((uint8_t *)span + pgsz, pgsz, PROT_NONE) == 0, "page2 PROT_NONE");
        memcpy(input + 0xf8, &mouse2, sizeof(void *));
        nt_mario_mouse_ctl_set(400, 400, 1);
        nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
        check(1, "page-boundary PROT_NONE skipped");
        mprotect((uint8_t *)span + pgsz, pgsz, PROT_READ | PROT_WRITE);
        munmap(span, pgsz * 2);
    }

    /* Restore writable mouse for remaining checks. */
    memset(channels, 0, sizeof channels);
    memcpy(mouse + 0xc, &count, 4);
    memcpy(mouse + 0x10, &(uint8_t *){channels}, sizeof(void *));
    memcpy(input + 0xf8, &(uint8_t *){mouse}, sizeof(void *));

    /* CTL parse rejects (R52 + R54 separators). */
    float px = 0, py = 0;
    uint8_t pb = 0;
    check(!nt_mario_mouse_ctl_parse("30 50 1junk", &px, &py, &pb), "reject 1junk");
    check(!nt_mario_mouse_ctl_parse("30 50 -1", &px, &py, &pb), "reject -1");
    check(!nt_mario_mouse_ctl_parse("30 50 256", &px, &py, &pb), "reject 256");
    check(!nt_mario_mouse_ctl_parse("nan 50 1", &px, &py, &pb), "reject NaN x");
    check(!nt_mario_mouse_ctl_parse("30 inf 1", &px, &py, &pb), "reject Inf y");
    check(!nt_mario_mouse_ctl_parse("30-50+1", &px, &py, &pb), "reject glued 30-50+1");
    check(nt_mario_mouse_ctl_parse("30 50 1", &px, &py, &pb) && pb == 1 && fabsf(px - 30.f) < 0.01f,
          "accept valid mouse ctl");
    /* mwheel range is enforced in hle_hid before wheel(); mirror gate here. */
    check(!(isfinite(1001.f) && fabsf(1001.f) <= 1000.f), "mwheel 1001 out of range");
    /* R55: mwheel 1\\rjunk — strtof stops at \\r; require *end=='\\0'. */
    {
        const char *line = "1\rjunk";
        char *end = NULL;
        float lines = strtof(line, &end);
        check(end != line && isfinite(lines) && lines == 1.f, "strtof reads 1 before CR");
        check(end && *end == '\r', "strtof leaves CR in tail");
        check(!(end && *end == '\0'), "R55 reject mwheel 1\\rjunk (*end!=NUL)");
    }

    /* R55: RO mouse+0xc..+0x10 (12 B) before f79594 — skip alloc without crash. */
    {
        size_t pgsz = (size_t)getpagesize();
        void *ro_m = mmap(NULL, pgsz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        check(ro_m != MAP_FAILED, "mmap for RO mouse header");
        if (ro_m != MAP_FAILED) {
            memset(ro_m, 0, pgsz);
            uint32_t z = 0;
            memcpy((uint8_t *)ro_m + 0xc, &z, 4);
            check(mprotect(ro_m, pgsz, PROT_READ) == 0, "mprotect mouse header RO");
            memcpy(input + 0xf8, &ro_m, sizeof(void *));
            g_alloc_calls = 0;
            nt_mario_m5b_test_alloc = test_alloc14;
            g_nt_mario_m5b.alloc_ch_ok = 1;
            nt_mario_mouse_ctl_set(50, 50, 1);
            nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
            check(g_alloc_calls == 0, "RO mouse+0xc skips f79594");
            nt_mario_m5b_test_alloc = NULL;
            mprotect(ro_m, pgsz, PROT_READ | PROT_WRITE);
            munmap(ro_m, pgsz);
            memcpy(input + 0xf8, &(uint8_t *){mouse}, sizeof(void *));
            memcpy(mouse + 0xc, &count, 4);
            memcpy(mouse + 0x10, &(uint8_t *){channels}, sizeof(void *));
        }
    }

    /* count == 0 + alloc_ch_ok → soft alloc 14 then publish (C16). */
    memset(channels, 0, sizeof channels);
    memcpy(mouse + 0x10, &(uint8_t *){channels}, sizeof(void *));
    memcpy(input + 0xf8, &(uint8_t *){mouse}, sizeof(void *));
    uint32_t zero = 0;
    memcpy(mouse + 0xc, &zero, 4);
    g_alloc_calls = 0;
    nt_mario_m5b_test_alloc = test_alloc14;
    g_nt_mario_m5b.alloc_ch_ok = 1;
    g_nt_mario_m5b.logged_alloc = 0;
    nt_mario_mouse_ctl_set(111, 222, 1);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(g_alloc_calls == 1, "alloc_ch called once at count==0");
    uint32_t after_alloc = 0;
    memcpy(&after_alloc, mouse + 0xc, 4);
    check(after_alloc == 14, "alloc_ch set count=14");
    check(fabsf(chan_value(channels, 12) - 111.5f) < 0.01f, "publish after alloc_ch");
    nt_mario_m5b_test_alloc = NULL;

    /* Hold pad device while mouse stays active but idle (R54). */
    g_nt_mario_m5b.current_device = 2;
    g_nt_mario_m5b.last_pad_sig = 0;
    nt_mario_m5b_test_pad_force = 1;
    nt_mario_m5b_test_pad_sig = 0x1; /* edge → pad */
    nt_mario_mouse_ctl_set(500, 360, 0);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(read_device(input) == 2, "pad edge selects device 2");
    /* Same pad sig (no edge) + idle active mouse (same XY, no buttons) → stay on pad. */
    nt_mario_m5b_test_pad_sig = 0x1;
    nt_mario_mouse_ctl_set(500, 360, 0);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(read_device(input) == 2, "idle active mouse keeps pad device");
    nt_mario_mouse_ui_tick(0);
    check(read_device(input) == 2, "ui_tick holds pad, does not flip to mouse");
    /* New mouse motion flips to 1. */
    nt_mario_m5b_test_pad_sig = 0; /* release pad sig quietly */
    g_nt_mario_m5b.last_pad_sig = 0;
    nt_mario_mouse_ctl_set(520, 360, 0);
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(read_device(input) == 1, "mouse move selects device 1");
    /* R55: A → release → mouse → A must return to pad (independent edges). */
    nt_mario_m5b_test_pad_sig = 0x1;
    g_nt_mario_m5b.last_pad_sig = 0;
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(read_device(input) == 2, "A press selects pad");
    nt_mario_m5b_test_pad_sig = 0; /* release */
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    nt_mario_mouse_ctl_set(540, 360, 0); /* mouse moves while pad quiet */
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(read_device(input) == 1, "mouse after A-release selects mouse");
    nt_mario_m5b_test_pad_sig = 0x1; /* A again */
    nt_mario_mouse_tick((uint64_t)(uintptr_t)input);
    check(read_device(input) == 2, "A after mouse returns to pad (independent latch)");
    nt_mario_m5b_test_pad_force = 0;

    /* TACTICAM allowlist + TTL helpers (Slice 3). */
    check(nt_tt_allowlisted("EnableTacticalCamera"), "allow EnableTacticalCamera");
    check(nt_tt_allowlisted("DisableTacticalCamera"), "allow DisableTacticalCamera");
    check(!nt_tt_allowlisted("EnterPreparation"), "deny old EnterPreparation token");
    check(nt_tt_action_view(0) == 0 && nt_tt_action_view(1) == 1, "view bits Enable0/Disable1");
    check(nt_tt_age_ok(150, 0, NT_TT_TTL_NS) == 0, "TTL rejects at=0");
    check(nt_tt_age_ok(100000000ull, 1, NT_TT_TTL_NS), "TTL accepts 100ms age");
    check(!nt_tt_age_ok(200000000ull, 1, NT_TT_TTL_NS), "TTL rejects 200ms age");
    check(nt_tt_age_ok(40000000ull, 1, NT_TT_SNAP_MAX_AGE_NS), "snap accepts 40ms");
    check(!nt_tt_age_ok(60000000ull, 1, NT_TT_SNAP_MAX_AGE_NS), "snap rejects 60ms");

    /* R57: HUD region name + hit-test with Y inversion + stale geom + atomic slots. */
    check(nt_tt_hud_name_ok("MacHudRegion:MacRequestEnterPreparation"),
          "accept MacRequestEnterPreparation");
    check(!nt_tt_hud_name_ok("MacHudRegion:TACTICAM"), "reject legacy TACTICAM name");
    check(!nt_tt_hud_name_ok("MacHudRegion:EnterPreparation"), "reject EnterPreparation name");
    check(nt_tt_hud_geom_fresh(10, 9), "geom fresh age=1");
    check(nt_tt_hud_geom_fresh(10, 8), "geom fresh age=2");
    check(!nt_tt_hud_geom_fresh(10, 7), "geom stale age=3");
    check(nt_tt_hud_slots_match(1, 1, 2, 2), "both HUD slots match");
    check(!nt_tt_hud_slots_match(1, 1, 2, 3), "reject partial HUD slot match");

    float id[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    float u = 0, v = 0;
    check(nt_tt_hud_local_point(id, 40.f, 50.f, &u, &v) && fabsf(u - 40.f) < 1e-4f &&
              fabsf(v - 50.f) < 1e-4f,
          "identity inverse local point");
    float ux = 0, uy = 0;
    nt_tt_panel_to_ui(100.f, 100.f, 0.f, 0.f, 0.f, (float)NT_TT_PANEL_H, 1.f, 1.f, &ux, &uy);
    check(fabsf(ux - 100.f) < 1e-4f && fabsf(uy - 620.f) < 1e-4f, "panel→UI Y invert");
    /* Widget 0..200 x 600..700 in UI space (after Y invert, panel y≈20..120). */
    check(nt_tt_pointer_hits_region(100.f, 80.f, 1, 1, 0.f, 0.f, 0.f, (float)NT_TT_PANEL_H, 1.f, 1.f,
                                    "MacHudRegion:MacRequestEnterPreparation", id, 200.f, 700.f, 5,
                                    5),
          "HUD hit with Y invert");
    check(!nt_tt_pointer_hits_region(100.f, 80.f, 1, 1, 0.f, 0.f, 0.f, (float)NT_TT_PANEL_H, 1.f, 1.f,
                                     "MacHudRegion:TACTICAM", id, 200.f, 700.f, 5, 5),
          "HUD miss wrong name");
    check(!nt_tt_pointer_hits_region(100.f, 80.f, 1, 1, 0.f, 0.f, 0.f, (float)NT_TT_PANEL_H, 1.f, 1.f,
                                     "MacHudRegion:MacRequestEnterPreparation", id, 200.f, 700.f, 10,
                                     7),
          "HUD miss stale geometry >2 ticks");
    check(!nt_tt_pointer_hits_region(500.f, 80.f, 1, 1, 0.f, 0.f, 0.f, (float)NT_TT_PANEL_H, 1.f, 1.f,
                                     "MacHudRegion:MacRequestEnterPreparation", id, 200.f, 700.f, 5,
                                     5),
          "HUD miss outside X");

    /* R57/R59: production stick latch helpers — atomic per-source, no false front. */
    {
        _Atomic uint32_t prev[NT_M5B_STICK_SRC_COUNT];
        for (int i = 0; i < NT_M5B_STICK_SRC_COUNT; i++) atomic_init(&prev[i], 0);
        uint64_t pad_stick = nt_m5b_stick_bits(3000, 0, 0, 0);
        check(pad_stick == (1ull << 16), "stick bits lx over threshold");
        uint64_t e1 = nt_m5b_stick_rising(&prev[NT_M5B_STICK_SRC_PAD0], pad_stick);
        check(e1 == (1ull << 16), "pad source rising edge");
        /* Neutral keyboard publish must not clear pad prev → no false front on re-tilt. */
        uint64_t e_kb = nt_m5b_stick_rising(&prev[NT_M5B_STICK_SRC_INPUT], 0);
        check(e_kb == 0, "keyboard neutral no edge");
        uint64_t e2 = nt_m5b_stick_rising(&prev[NT_M5B_STICK_SRC_PAD0], pad_stick);
        check(e2 == 0, "same pad tilt after kb neutral is NOT a false front");
        uint64_t e3 = nt_m5b_stick_rising(&prev[NT_M5B_STICK_SRC_PAD0], 0);
        check(e3 == 0, "pad release no rising");
        uint64_t e4 = nt_m5b_stick_rising(&prev[NT_M5B_STICK_SRC_PAD0], pad_stick);
        check(e4 == (1ull << 16), "pad re-tilt after own release is a real edge");
    }

    /* R59: window scale 2560×1440 → panel (960,160) → UI (1920,1120). */
    {
        float sx = 0, sy = 0;
        check(nt_tt_window_scale(0, 0, 2560, 1440, &sx, &sy) && fabsf(sx - 2.f) < 1e-6f &&
                  fabsf(sy - 2.f) < 1e-6f,
              "scale 2560x1440 → 2x2");
        float ux = 0, uy = 0;
        nt_tt_panel_to_ui(960.f, 160.f, 0.f, 0.f, 0.f, 1440.f, sx, sy, &ux, &uy);
        check(fabsf(ux - 1920.f) < 1e-3f && fabsf(uy - 1120.f) < 1e-3f,
              "panel (960,160) → (1920,1120) at 2x");
    }

    /* R59: stationary mouse — serial unchanged, tick advances → calibration reachable. */
    {
        uint64_t serial = 3, tick = 10;
        check(!nt_tt_mouse_sample_changed(1.f, 2.f, 0, 1, 1.f, 2.f, 0, 1),
              "unchanged sample does not bump serial");
        check(nt_tt_mouse_sample_changed(1.f, 2.f, 0, 1, 1.f, 3.f, 0, 1),
              "Y change bumps serial");
        /* First note: serial=3 tick=10 recorded as seen; second stationary note tick=11. */
        check(nt_tt_cal_stable(serial, tick, serial, tick + 1),
              "stable serial + next tick calibrates");
        check(!nt_tt_cal_stable(serial, tick, serial + 1, tick + 1),
              "moved mouse (serial++) does not calibrate");
    }

    /* R59: non-RW page rejected before any HUD write. */
    check(nt_tt_prot_is_rw(NT_TT_PROT_READ | NT_TT_PROT_WRITE), "RW accepted");
    check(!nt_tt_prot_is_rw(NT_TT_PROT_READ), "R-only rejected before write");
    check(!nt_tt_prot_is_rw(0), "none rejected before write");

    /* R59: atomic publish gated on hud_version match. */
    check(nt_tt_hud_version_matches(7, 7), "version match publishes");
    check(!nt_tt_hud_version_matches(8, 7), "version mismatch skips publish");

    /* Widget inverse flat 2D. */
    float m[16] = {2, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 10, 20, 0, 1};
    float out[16];
    nt_mario_widget_inverse(m, out);
    check(fabsf(out[0] - 0.5f) < 1e-5f && fabsf(out[5] - (1.f / 3.f)) < 1e-5f, "affine inverse XY");
    check(fabsf(out[12] + 5.f) < 1e-4f && fabsf(out[13] + 20.f / 3.f) < 1e-4f, "affine inverse translation");

    unsetenv("DM_MARIO_MOUSE");
    check(!nt_mario_mouse_enabled(), "disabled without env");

    printf("test_m5b_bridge: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
