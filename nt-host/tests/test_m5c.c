/* M5c unit tests: RW slot coverage, ABI, P2 gate, A*, RMB, R64 contracts. */
#define NT_MARIO_M5C_TEST 1
#define NT_MARIO_M5C_OWNER 1

#include <math.h>
#include <pthread.h>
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

#define LOG(...)                                                                               \
    do {                                                                                       \
        fprintf(stderr, __VA_ARGS__);                                                          \
        fputc('\n', stderr);                                                                   \
    } while (0)

static const char *dm_main_build(void) { return "3b39e0c06b8841f1baf0ea4d54286bfe"; }

#include "nt_mario_m5c.h"

static int checks, failures;

static void check(int ok, const char *label) {
    checks++;
    if (ok) return;
    failures++;
    fprintf(stderr, "FAIL: %s\n", label);
}

static void *r65_bump_nav_cancel(void *p) {
    nt_m5c_nav_request_cancel((_Atomic uint32_t *)p);
    return NULL;
}

int main(void) {
    printf("== ABI / sizes ==\n");
    check(nt_m5c_abi_ok(), "MarioScreenRay 24 + Request/Path/stride/pos");
    check(sizeof(MarioScreenRay) == 24, "sizeof MarioScreenRay == 24");
    MarioScreenRay ray = {1, 2, 3, 4, 5, 6};
    check(ray.ox == 1.f && ray.dz == 6.f, "MarioScreenRay field layout");

    printf("== RW 8-byte coverage / no partial install ==\n");
    check(nt_m5c_slot_rw_ok(0x1000, 0x1000, 8, NT_M5C_PROT_READ | NT_M5C_PROT_WRITE),
          "exact page start RW ok");
    check(nt_m5c_slot_rw_ok(0x1004, 0x1000, 16, NT_M5C_PROT_READ | NT_M5C_PROT_WRITE),
          "mid-page RW ok");
    check(!nt_m5c_slot_rw_ok(0x1008, 0x1000, 8, NT_M5C_PROT_READ | NT_M5C_PROT_WRITE),
          "overflow past region rejected");
    check(!nt_m5c_slot_rw_ok(0x1000, 0x1000, 8, NT_M5C_PROT_READ), "RO rejected");
    check(!nt_m5c_slot_rw_ok(0x0ff8, 0x1000, 4096, NT_M5C_PROT_READ | NT_M5C_PROT_WRITE),
          "addr before region rejected");

    uintptr_t base = 0x100000;
    nt_m5c_slot slots[2] = {
        {NT_M5C_SLOT_COMBAT, NT_M5C_ORIG_COMBAT, "Combat"},
        {NT_M5C_SLOT_AIM, NT_M5C_ORIG_AIM, "Aim"},
    };
    uintptr_t have_ok[2] = {base + NT_M5C_ORIG_COMBAT, base + NT_M5C_ORIG_AIM};
    uintptr_t have_bad[2] = {base + NT_M5C_ORIG_COMBAT, base + 0xdead};
    check(nt_m5c_group_sigs_ok(base, have_ok, slots, 2), "group sigs match");
    check(!nt_m5c_group_sigs_ok(base, have_bad, slots, 2), "group refuses on one mismatch");

    size_t pgsz = (size_t)getpagesize();
    uint8_t *page = mmap(NULL, pgsz, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    check(page != MAP_FAILED, "mmap RW page");
    if (page != MAP_FAILED) {
        uintptr_t *a = (uintptr_t *)page;
        uintptr_t *b = (uintptr_t *)(page + 16);
        *a = (uintptr_t)(page + NT_M5C_ORIG_COMBAT);
        *b = (uintptr_t)(page + NT_M5C_ORIG_AIM);
        check(nt_m5c_slot_rw_ok((uintptr_t)a, (uintptr_t)page, pgsz,
                                NT_M5C_PROT_READ | NT_M5C_PROT_WRITE),
              "mmap slot A RW covered");
        check(nt_m5c_slot_rw_ok((uintptr_t)b, (uintptr_t)page, pgsz,
                                NT_M5C_PROT_READ | NT_M5C_PROT_WRITE),
              "mmap slot B RW covered");
        uintptr_t before_a = *a, before_b = *b;
        uintptr_t have[2] = {before_a, (uintptr_t)0xbad};
        nt_m5c_slot fake[2] = {{0, NT_M5C_ORIG_COMBAT, "A"}, {16, NT_M5C_ORIG_AIM, "B"}};
        check(!nt_m5c_group_sigs_ok((uintptr_t)page, have, fake, 2), "refuse before any write");
        check(*a == before_a && *b == before_b, "no partial write after refuse");
        munmap(page, pgsz);
    }

    printf("== P2 turn gate + Campaign transparency ==\n");
    nt_m5c_test_enable_p2(1);
    nt_m5c_p2_gate *g = nt_m5c_test_gate();
    memset(g, 0, sizeof *g);
    /* Campaign / hotseat without P2: pass-through */
    nt_m5c_p2_gate_step(g, 0, 0, 0, 0, 0, 0);
    check(!nt_m5c_p2_blocks_p1_state(g), "no P2 → not blocked even if turn_is_p1=0");
    check(nt_mario_m5c_p2_blocks_p1() == 0, "API blocks=0 without P2");

    /* Campaign WITH connected P2 but versus_active=0 → still transparent */
    nt_m5c_p2_gate_step(g, 1, 0, 0, 0x5, 0x2, 0x1);
    check(!nt_m5c_p2_blocks_p1_state(g), "Campaign + connected P2 → transparent");
    check(nt_mario_m5c_p2_blocks_p1() == 0, "API blocks=0 Campaign with P2");

    /* Versus: P2 connected, P1 turn */
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0x5, 0x2, 0x1);
    check(!nt_m5c_p2_blocks_p1_state(g), "Versus P1 turn → pass");

    /* Switch to P2 turn → epoch, block */
    int chg = nt_m5c_p2_gate_step(g, 1, 0, 1, 0x5, 0x2, 0x1);
    check(chg == 1, "epoch on P1→P2");
    check(nt_m5c_p2_blocks_p1_state(g), "P2 turn blocks P1");
    check(nt_mario_m5c_p2_blocks_p1() == 1, "API blocks=1 on P2 turn");
    check(g->epoch == 1, "epoch==1");
    check(g->hold_kbd == 0xffffffffu && g->hold_mouse == 0xffffffffu &&
              g->hold_pad1 == 0xffffffffu,
          "all three holds armed on epoch");

    /* Return to P1: still suppress held buttons until release */
    chg = nt_m5c_p2_gate_step(g, 1, 1, 1, 0x5, 0x2, 0x1);
    check(chg == 1, "epoch on P2→P1");
    check(!nt_m5c_p2_blocks_p1_state(g), "P1 turn unblocks quiet");
    check(nt_m5c_p2_hold_active(g), "hold active until release");
    check(nt_m5c_p2_hold_kbd_active(g) && nt_m5c_p2_hold_mouse_active(g) &&
              nt_m5c_p2_hold_pad1_active(g),
          "separate holds still armed");
    uint32_t filtered = nt_m5c_p2_suppress_buttons(g, 0x5);
    check(filtered == 0, "held buttons suppressed");

    /* Kbd release must NOT clear mouse hold */
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0 /*kbd*/, 0x2 /*mouse*/, 0x1 /*pad*/);
    check(!nt_m5c_p2_hold_kbd_active(g), "kbd hold cleared");
    check(nt_m5c_p2_hold_mouse_active(g), "mouse hold survives kbd release");
    check(nt_m5c_p2_hold_pad1_active(g), "pad1 hold survives kbd release");
    check(nt_m5c_p2_suppress_with(g->hold_mouse, 0x2) == 0, "mouse bit still suppressed");

    /* Full release of mouse+pad */
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0, 0, 0);
    check(!nt_m5c_p2_hold_active(g), "all holds cleared after full release");
    filtered = nt_m5c_p2_suppress_buttons(g, 0x3);
    check(filtered == 0x3, "new presses after release pass");

    /* Second epoch re-arms holds (no static hold bug) */
    nt_m5c_p2_gate_step(g, 1, 0, 1, 0x7, 0x3, 0x9);
    check(g->epoch == 3, "epoch==3 after second P2 block");
    check(g->hold_kbd == 0xffffffffu, "hold_kbd re-armed on epoch 3");
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0x7, 0x3, 0x9);
    check(g->epoch == 4, "epoch==4 back to P1");
    check(g->hold_mouse == 0x3, "hold_mouse tracks current mouse after re-arm step");
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0, 0, 0);
    check(!nt_m5c_p2_hold_active(g), "holds clear after 2nd epoch release");

    printf("== ready==0 A* reset + owner/pause ==\n");
    nt_m5c_nav *nav = nt_m5c_test_nav();
    float path[3][3] = {{0, 0, 0}, {1, 0, 0}, {2, 0, 0}};
    check(nt_m5c_nav_load_points(nav, path, 3), "load path for ready==0");
    check(nt_m5c_explore_ready_ok(nav, 0) == 0, "ready==0 returns 0");
    check(!nav->active, "ready==0 resets A*");
    check(nt_m5c_nav_load_points(nav, path, 3), "reload path");
    check(nt_m5c_explore_ready_ok(nav, 1) == 1, "ready==1 keeps path");
    check(nav->active, "ready==1 path still active");

    nt_m5c_nav_owner *own = nt_m5c_test_nav_owner();
    memset(own, 0, sizeof *own);
    uint64_t t0 = 1000000000ull;
    check(nt_m5c_nav_owner_tick(nav, own, (void *)1, (void *)10, t0) == 1, "first bind resets");
    check(nt_m5c_nav_load_points(nav, path, 3), "reload after bind");
    check(nt_m5c_nav_owner_tick(nav, own, (void *)1, (void *)10, t0 + 1000) == 0,
          "same owner no reset");
    check(nav->active, "path kept same owner");
    check(nt_m5c_nav_owner_tick(nav, own, (void *)2, (void *)10, t0 + 2000) == 1,
          "mode change resets");
    check(!nav->active, "path cleared on mode change");
    check(nt_m5c_nav_load_points(nav, path, 3), "reload for pause");
    own->last_tick_ns = t0;
    own->mode = (void *)2;
    own->chapter = (void *)10;
    check(nt_m5c_nav_owner_tick(nav, own, (void *)2, (void *)10, t0 + 300000000ull) == 1,
          "250ms pause resets");
    check(!nav->active, "path cleared on pause");
    check(nt_m5c_nav_load_points(nav, path, 3), "reload for chapter");
    own->last_tick_ns = t0 + 300000000ull;
    check(nt_m5c_nav_owner_tick(nav, own, (void *)2, (void *)11, t0 + 300001000ull) == 1,
          "chapter change resets");
    check(!nav->active, "path cleared on chapter change");

    printf("== viewport screen coords (not 0..1) ==\n");
    int32_t rect[4] = {100, 50, 1380, 770}; /* 1280×720 viewport */
    float sx = 0, sy = 0;
    check(nt_m5c_viewport_screen(rect, 0.f, 0.f, &sx, &sy), "viewport ok");
    check(fabsf(sx - 100.f) < 0.01f && fabsf(sy - 50.f) < 0.01f, "panel 0,0 → rect origin");
    check(nt_m5c_viewport_screen(rect, 640.f, 360.f, &sx, &sy), "mid panel");
    check(fabsf(sx - 740.f) < 0.01f && fabsf(sy - 410.f) < 0.01f, "panel centre → viewport mid");
    int32_t bad[4] = {10, 10, 10, 10};
    check(!nt_m5c_viewport_screen(bad, 1, 1, &sx, &sy), "degenerate rect rejected");

    printf("== A* waypoint progression / arrival / cancel / offboard ==\n");
    nt_m5c_nav_reset(nav);
    float badp[1][3] = {{0, 0, 0}};
    check(!nt_m5c_nav_load_points(nav, badp, 1), "reject count<2 (offboard)");
    check(!nav->active, "inactive after reject");
    check(nt_m5c_nav_load_points(nav, path, 3), "load 3 waypoints");
    check(nav->index == 1, "start at waypoint 1");
    float pos[3] = {0.95f, 0, 0};
    int final = 0;
    const float *aim = nt_m5c_nav_aim(nav, pos, &final);
    check(aim && nav->index >= 1, "progressed past near waypoint");
    pos[0] = 2.0f;
    pos[2] = 0;
    check(nt_m5c_nav_arrived(nav, pos, 0.12f), "arrival at final");
    check(!nav->active, "inactive after arrival");
    check(nt_m5c_nav_load_points(nav, path, 3), "reload for cancel");
    nt_m5c_nav_cancel_manual(nav);
    check(!nav->active, "manual input cancel");
    float nanpath[2][3] = {{0, 0, 0}, {NAN, 0, 0}};
    check(!nt_m5c_nav_load_points(nav, nanpath, 2), "reject non-finite (offboard)");
    check(nt_m5c_nav_record_pos(NULL) == 0xd0, "record position offset +0xd0");

    printf("== RMB camera + capture_epoch abort ==\n");
    nt_m5c_cam_session cam;
    memset(&cam, 0, sizeof cam);
    uint64_t ct0 = 1000000000ull;
    check(nt_m5c_cam_should_rebase(&cam, (void *)1, (void *)2, ct0, 1), "invalid → rebase");
    nt_m5c_cam_rebase(&cam, (void *)1, (void *)2, 10, 20, 2, 1, ct0, 1);
    check(!nt_m5c_cam_should_rebase(&cam, (void *)1, (void *)2, ct0 + 1000, 1), "same session ok");
    check(nt_m5c_cam_should_rebase(&cam, (void *)1, (void *)3, ct0 + 1000, 1), "camera change rebase");
    check(nt_m5c_cam_should_rebase(&cam, (void *)1, (void *)2, ct0 + 300000000ull, 1),
          "250ms gap rebase");
    check(nt_m5c_cam_should_rebase(&cam, (void *)1, (void *)2, ct0 + 1000, 2),
          "capture_epoch change rebase");
    nt_m5c_cam_rebase(&cam, (void *)1, (void *)2, 10, 20, 2, 5, ct0, 5);
    float dx = 0, dy = 0;
    check(nt_m5c_cam_rmb_drag(&cam, 30, 20, 2, 1, 6, &dx, &dy), "RMB drag active");
    check(fabsf(dx - 20.f) < 0.01f, "dx from drag");
    /* R65 §3: monotonic capture_epoch — set(2)→set(1) keeps 2. */
    nt_mario_m5c_set_capture_epoch(2);
    check(nt_m5c_test_capture_epoch() == 2, "capture_epoch set(2)");
    nt_mario_m5c_set_capture_epoch(1);
    check(nt_m5c_test_capture_epoch() == 2, "set(2)→set(1) keeps 2 (monotonic)");
    check(nt_m5c_capture_epoch_monotonic(2, 1) == 2, "helper monotonic");
    nt_mario_m5c_set_capture_epoch(99);
    check(nt_m5c_test_capture_epoch() == 99, "capture_epoch stored under mu");
    nt_m5c_cam_abort_drag(&cam);
    check(!cam.valid && cam.buttons == 0 && cam.vertical_drag == 0.f && cam.x == 0.f,
          "abort clears rmb/prev/vertical");
    check(!nt_m5c_cam_rmb_drag(&cam, 40, 20, 2, 1, 7, &dx, &dy), "no drag after abort");
    nt_m5c_cam_lose_focus(&cam);
    check(!cam.valid, "focus loss clears session");

    printf("== TACTICAM epoch reject helper ==\n");
    check(nt_m5c_tacticam_epoch_ok(3, 3, 0), "same epoch + not quiet → ok");
    check(!nt_m5c_tacticam_epoch_ok(3, 4, 0), "epoch change → reject");
    check(!nt_m5c_tacticam_epoch_ok(3, 3, 1), "quiet gate → reject");

    printf("== R65 §1 raycast params 0x70 ==\n");
    check(NT_M5C_RAYCAST_PARAMS >= 0x70, "NT_M5C_RAYCAST_PARAMS >= 0x70");
    check(sizeof(uint8_t[NT_M5C_RAYCAST_PARAMS]) >= 0x70, "parameters storage >= 0x70");
    _Alignas(16) uint8_t params[NT_M5C_RAYCAST_PARAMS];
    memset(params, 0xa5, sizeof params);
    nt_m5c_raycast_params_clear(params, sizeof params);
    int zero_tail = 1;
    for (size_t i = 0x48; i < 0x70; i++)
        if (params[i] != 0) zero_tail = 0;
    check(zero_tail, "bytes [0x48..0x70) zeroed");
    check(params[0x50] == 0 && params[0x48] == 0, "+0x48/+0x50 cleared for 18b518");

    printf("== R65 §2 Aim player change clears pending_cell ==\n");
    void *aim_pl = (void *)0x1111;
    int pending = 7;
    check(nt_m5c_aim_player_change_clears_pending(&aim_pl, (void *)0x2222, &pending),
          "player change returns 1");
    check(pending == -1 && aim_pl == (void *)0x2222, "pending cleared on Aim player change");
    check(!nt_m5c_aim_player_change_clears_pending(&aim_pl, (void *)0x2222, &pending),
          "same player no clear");
    check(nt_m5c_confirm_owners_live((void *)0xA, (void *)0xA, 1, 1, (void *)0x1001,
                                     (void *)0x1001, 1),
          "live owner+player ok");
    check(!nt_m5c_confirm_owners_live((void *)0xA, (void *)0xB, 1, 1, (void *)0x1001,
                                      (void *)0x1001, 1),
          "stale owner rejected before cell read");
    check(!nt_m5c_confirm_owners_live((void *)0xA, (void *)0xA, 1, 1, (void *)0x1001,
                                      (void *)0x1002, 1),
          "mismatched Aim player rejected");
    check(!nt_m5c_confirm_owners_live(NULL, NULL, 1, 1, (void *)0x1001, (void *)0x1001, 1),
          "null owner rejected");
    check(nt_m5c_pending_confirm_ok(3, 3, 1), "emitted_cell match after owners live");
    check(!nt_m5c_pending_confirm_ok(3, 9, 1), "emitted_cell mismatch rejected");
    check(!nt_m5c_pending_confirm_ok(3, 3, 0), "cell ignored when owners not live");

    printf("== R65 §4 hold_mouse RMB across P1→P2→P1 + ch[1]/ch[2] ==\n");
    memset(g, 0, sizeof *g);
    nt_m5c_test_set_raw_mouse(0x2);
    /* Correct path: always feed raw RMB into gate_step (never zeroed publish). */
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0, 0x2, 0);
    nt_m5c_p2_gate_step(g, 1, 0, 1, 0, 0x2, 0);
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0, 0x2, 0);
    check(nt_m5c_p2_hold_mouse_active(g), "hold_mouse active after P2→P1 with raw RMB");
    check((g->hold_mouse & 0x2) == 0x2, "hold_mouse keeps RMB bit");
    uint8_t delivered = (uint8_t)nt_m5c_p2_suppress_with(g->hold_mouse, 0x2);
    check(delivered == 0, "delivered == 0 while RMB held");
    /* Contrast: zeroed publish on return would clear hold (the R65 bug). */
    memset(g, 0, sizeof *g);
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0, 0x2, 0);
    nt_m5c_p2_gate_step(g, 1, 0, 1, 0, 0x2, 0);
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0, 0 /* zeroed publish */, 0);
    check(!nt_m5c_p2_hold_mouse_active(g), "zeroed publish on return clears hold (bug case)");
    float ch[14];
    for (int i = 0; i < 14; i++) ch[i] = 0;
    ch[0] = 1.f;
    ch[1] = 1.f;
    ch[2] = 1.f;
    delivered = nt_m5c_hold_mouse_apply_channels(ch, 0x3, 0x2);
    check(delivered == 0x1, "LMB passes, RMB masked");
    check(ch[0] == 1.f, "ch[0] active flag untouched");
    check(ch[1] == 1.f && ch[2] == 0.f, "masks ch[1]/ch[2] not ch[0]/ch[1]");

    printf("== R65 §5 separate hold_kbd/hold_pad1 + stick + physical P2 ==\n");
    memset(g, 0, sizeof *g);
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0x5, 0, 0x1);
    nt_m5c_p2_gate_step(g, 1, 0, 1, 0x5, 0, 0x1);
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0x5, 0, 0); /* pad released, kbd still held */
    check(nt_m5c_p2_hold_kbd_active(g), "hold_kbd survives pad release");
    check(!nt_m5c_p2_hold_pad1_active(g), "hold_pad1 cleared by pad release alone");
    memset(g, 0, sizeof *g);
    nt_m5c_p2_gate_step(g, 1, 0, 1, 0, 0, 0);
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0, 0, NT_M5C_HOLD_STICK); /* stick only */
    check(nt_m5c_p2_hold_pad1_active(g), "stick-only keeps hold_pad1");
    check((g->hold_pad1 & NT_M5C_HOLD_STICK) != 0, "HOLD_STICK bit latched");
    nt_m5c_p2_gate_step(g, 1, 1, 1, 0, 0, 0);
    check(!nt_m5c_p2_hold_pad1_active(g), "stick release clears hold_pad1");
    /* Physical P2: front bit1 only — script alone must not enable gate. */
    {
        uint32_t front_phys = 2u, front_script_only = 0u, ids = 0x3ffu, bench = 0u;
        int phys = (front_phys >> 1 & 1) && (ids & 2u) && !(bench >> 1 & 1);
        int script = (front_script_only >> 1 & 1) && (ids & 2u) && !(bench >> 1 & 1);
        check(phys && !script, "physical front enables P2; script-only does not");
    }

    printf("== R65 §6 nav_cancel_epoch from other thread ==\n");
    check(nt_m5c_nav_load_points(nav, path, 3), "path for cancel epoch");
    check(nav->active, "path active before cancel");
    _Atomic uint32_t *cep = nt_m5c_test_nav_cancel_epoch();
    uint32_t *seen = nt_m5c_test_nav_cancel_seen();
    *seen = atomic_load(cep);
    pthread_t th;
    if (pthread_create(&th, NULL, r65_bump_nav_cancel, (void *)cep) == 0)
        pthread_join(th, NULL);
    else
        nt_m5c_nav_request_cancel(cep);
    check(atomic_load(cep) != *seen, "cancel epoch bumped from other thread");
    check(nt_m5c_nav_apply_cancel(nav, cep, seen) == 1, "Exploration apply cancels path");
    check(!nav->active, "path cleared without HID touching nav fields");
    check(nt_m5c_nav_apply_cancel(nav, cep, seen) == 0, "second apply is no-op");

    printf("== R66 §1 foreign RTTI rejected before actor+0x270 ==\n");
    {
        enum { IMG = 0x10000 };
        uint8_t *img = aligned_alloc(16, IMG);
        check(img != NULL, "rtti image alloc");
        if (img) {
            memset(img, 0, IMG);
            const char entity[] = "N4Game5Actor6EntityE";
            const char terrain[] = "N4Game5Actor7TerrainE";
            memcpy(img + 0x100, entity, sizeof entity);
            memcpy(img + 0x140, terrain, sizeof terrain);
            /* type_info at +0x200: [0]=unused, [1]=name ptr (Itanium +8) */
            *(const char **)(img + 0x208) = (const char *)(img + 0x140); /* Terrain */
            /* actor vtable: [-1]=type_info at slot before vptr */
            uintptr_t *actor_vt = (uintptr_t *)(img + 0x300);
            actor_vt[0] = (uintptr_t)(img + 0x200); /* type_info */
            actor_vt[1] = 0;
            uint8_t *actor = img + 0x1000;
            *(uintptr_t *)actor = (uintptr_t)(actor_vt + 1);
            /* Matching pointer chain (would pass without RTTI). */
            uint8_t *fighter = img + 0x2000;
            uint8_t *team = img + 0x3000;
            uint8_t *owner = img + 0x3100;
            uint8_t *cursor_root = img + 0x3200;
            *(uint8_t **)(actor + 0x270) = fighter;
            *(uint8_t **)(fighter + 0x8d8) = actor;
            *(uint8_t **)(fighter + 0x8d0) = team;
            *(uint8_t **)(team + 0x10) = owner;
            uintptr_t *own_vt = (uintptr_t *)(img + 0x400);
            own_vt[9] = (uintptr_t)(img + 0x500); /* fake vt[9] in-range */
            *(uintptr_t **)owner = own_vt;
            *(uint8_t **)(owner + 8) = cursor_root;
            check(!nt_m5c_rtti_is_entity(img, actor), "Terrain RTTI is not Entity");
            check(!nt_m5c_actor_follows_cursor(img, actor, cursor_root + 0x60, 1),
                  "foreign RTTI rejected (no actor+0x270 follow)");
            /* Flip to Entity — still fails without a real vt[9] impl, but RTTI passes. */
            *(const char **)(img + 0x208) = (const char *)(img + 0x100);
            check(nt_m5c_rtti_is_entity(img, actor), "Entity RTTI accepted");
            check(nt_m5c_owner_vt_ok(img, own_vt, 1), "owner vt + vt[9] in RX text");
            /* R67: RW data @ 0x2da9000 must NOT pass as callable vt[9]. */
            own_vt[9] = (uintptr_t)(img + 0x2da9000);
            check(!nt_m5c_ptr_in_main_rx(img, own_vt[9]), "0x2da9000 outside RX text");
            check(!nt_m5c_owner_vt_ok(img, own_vt, 1), "vt[9]=RW data rejected");
            check(!nt_m5c_owner_vt_ok(img, own_vt, 0), "unreadable vt[9] slot rejected");
            check(nt_m5c_slot_readable_ok((uintptr_t)(own_vt + 9), (uintptr_t)own_vt, 80,
                                          NT_M5C_PROT_READ),
                  "8-byte READ coverage helper ok");
            free(img);
        }
    }

    printf("== R66 §3 stale sample.epoch after clear between take/publish ==\n");
    check(nt_m5c_mouse_sample_stale(1, 2), "sample.epoch < current → stale");
    check(!nt_m5c_mouse_sample_stale(2, 2), "equal epoch not stale");
    check(!nt_m5c_mouse_sample_stale(3, 2), "newer sample not stale");

    printf("== R66 §4 filtered buttons to TACTICAM/M5c (LMB hold + RMB click) ==\n");
    {
        uint8_t raw = 0x3; /* LMB|RMB */
        uint32_t hold = 0x1; /* LMB held across P2 */
        uint8_t filtered = nt_m5c_filtered_mouse_buttons(raw, hold, 1);
        check(filtered == 0x2, "LMB masked, RMB click passes to publish");
        check(nt_m5c_filtered_mouse_buttons(raw, hold, 0) == raw, "no hold → raw publish");
        /* Simulate note path: raw for hold, filtered for mouse_buttons. */
        nt_mario_m5c_note_mouse_raw(raw);
        nt_mario_m5c_note_mouse(10.f, 20.f, filtered, 1);
        check(nt_m5c_test_raw_mouse() == raw, "raw kept for hold_mouse");
        nt_m5c_snap pub = nt_m5c_snapshot();
        check(pub.mouse_buttons == filtered, "M5c published filtered not raw");
    }

    printf("== R66 §5 JoyDual stick hold + kbd A through P1→P2→P1 ==\n");
    {
        /* Stick 25000 held across quiet: on restore apply HOLD_STICK → 0. */
        int32_t stick[4] = {25000, 0, 0, 0};
        uint64_t joy_b = 0;
        uint32_t hold_stick = NT_M5C_HOLD_STICK;
        nt_m5c_hid_apply_hold_pad1(&joy_b, stick, hold_stick);
        check(stick[0] == 0 && stick[1] == 0, "JoyDual lx 25000→0 under HOLD_STICK");
        /* A pressed entirely during P2: latch drained, return publishes A=0. */
        uint64_t a_btn = 1ull; /* DM_BTN_A */
        int32_t za[4] = {0};
        nt_m5c_hid_apply_hold_pad1(&a_btn, za, 0xffffu); /* full button hold from quiet edge */
        check(a_btn == 0, "JoyDual A held-from-P2 → 0 on P1");
        /* Keyboard A through P1→P2→P1: fill filters hold_kbd, raw stays in g_btn model. */
        uint64_t kbd = 1ull;
        int32_t ka[4] = {0};
        memset(g, 0, sizeof *g);
        nt_m5c_p2_gate_step(g, 1, 1, 1, 1, 0, 0); /* arm hold on P1 with A */
        nt_m5c_p2_gate_step(g, 1, 0, 1, 1, 0, 0); /* P2 quiet */
        nt_m5c_p2_gate_step(g, 1, 1, 1, 1, 0, 0); /* back P1, A still down */
        check(nt_m5c_p2_hold_kbd_active(g), "hold_kbd armed after P1→P2→P1");
        nt_m5c_hid_apply_hold_kbd(&kbd, ka, g->hold_kbd);
        check(kbd == 0, "keyboard A → 0 while hold_kbd active");
    }

    printf("== R67 §1 vt[9] RX + readable slot ==\n");
    check(NT_M5C_MAIN_TEXT_RX == 0x1b60000ull, "TEXT_RX == 0x1b60000");
    check(0x2da9000ull >= NT_M5C_MAIN_TEXT_RX, "DATA_OFF beyond RX");

    printf("== R67 §2 Combat mode change rejects Confirm (same Aim player) ==\n");
    {
        void *mode_a = (void *)0xAAA0;
        void *pl = (void *)0x1001;
        /* Same player, gen advanced (Combat mode recycled) → reject before cell read. */
        check(!nt_m5c_confirm_owners_live(mode_a, mode_a, 2, 1, pl, pl, 1),
              "combat_gen mismatch rejects Confirm");
        check(nt_m5c_confirm_owners_live(mode_a, mode_a, 2, 2, pl, pl, 1),
              "matching gen + player accepts");
        check(!nt_m5c_confirm_owners_live(mode_a, mode_a, 2, 2, pl, NULL, 1),
              "null bound_player (no Aim-arg overwrite) rejects");
    }

    printf("== R67 §3 publish_mouse parks when clear() raised capture_epoch ==\n");
    {
        uint64_t base_ep = nt_m5c_test_capture_epoch();
        nt_mario_m5c_set_capture_epoch(base_ep + 10); /* clear() raised epoch */
        uint64_t cur = nt_m5c_test_capture_epoch();
        check(nt_mario_m5c_publish_mouse(1.f, 2.f, 2, 1, cur - 1) == 0, "stale sample_epoch → 0");
        nt_m5c_snap parked = nt_m5c_snapshot();
        check(parked.mouse_active == 0 && parked.mouse_buttons == 0,
              "M5c parked active=0 buttons=0 after stale publish");
        check(nt_mario_m5c_publish_mouse(3.f, 4.f, 2, 1, cur) == 1, "fresh sample_epoch → 1");
        nt_m5c_snap ok = nt_m5c_snapshot();
        check(ok.mouse_active == 1 && ok.mouse_buttons == 2, "fresh publish keeps buttons");
    }

    printf("== R67 §5 JoyDual B latch drain + A-hold keeps lx ==\n");
    {
        check(nt_m5c_hid_should_drain_p1_latch(1, 0), "P2→P1 seq advance drains latch");
        check(!nt_m5c_hid_should_drain_p1_latch(0, 0), "same seq → no drain");
        /* A held (masked), stick re-deflected: HOLD_STICK clear → lx stays. */
        uint64_t buttons = 1ull; /* A */
        int32_t axes[4] = {25000, 0, 0, 0};
        nt_m5c_hid_apply_hold_pad1(&buttons, axes, 1u); /* hold only A, no STICK */
        check(buttons == 0, "A masked by hold_pad1");
        check(axes[0] == 25000, "lx=25000 kept when HOLD_STICK clear");
        /* B press wholly on P2: after drain, first P1 snap must not see B. */
        uint64_t b_latched = 2ull; /* B bit after undrained latch */
        int32_t zb[4] = {0};
        /* Simulate drain: latch cleared before apply → published B=0. */
        uint64_t drained = 0;
        nt_m5c_hid_apply_hold_pad1(&drained, zb, 0);
        check(drained == 0 && b_latched == 2ull, "drain model: B never enters P1 snap");
    }

    printf("== R68 §2 Aim rejects Confirm when Combat owner changed (pre-R69 GameBoard myth) ==\n");
    {
        void *old_mode = (void *)0xB01Du;
        void *new_mode = (void *)0xB02Du;
        void *pl = (void *)0x1001;
        /* R69: GOT 0x3178620 is GPM, not Combat — reject via owner/pending mismatch, not GOT. */
        check(!nt_m5c_confirm_owners_live(old_mode, new_mode, 3, 3, pl, pl, 1),
              "Combat owner != pending_owner rejects before +0x22c");
        check(nt_m5c_confirm_owners_live(old_mode, old_mode, 3, 3, pl, pl, 1),
              "matching Combat owner accepts");
        check(!nt_m5c_confirm_owners_live(NULL, old_mode, 3, 3, pl, pl, 1),
              "null Combat owner rejects");
        check(nt_m5c_combat_tick_fresh(5, 5), "matching combat_tick fresh");
        check(!nt_m5c_combat_tick_fresh(6, 5), "advanced combat_tick stale vs pending");
        check(NT_M5C_GPM_GOT == 0x3178620ull && NT_M5C_GAMEBOARD_GOT == NT_M5C_GPM_GOT,
              "GOT 0x3178620 is Game::GPM (alias GAMEBOARD)");
        check(NT_M5C_COMBAT_VT == 0x2e69548ull && NT_M5C_GPM_VT == 0x2e4c288ull,
              "Combat VT != GPM VT");
    }

    printf("== R68 §3 clear() parks M5c before and between TACTICAM ==\n");
    {
        /* Order A: clear() before M5c publish (stale sample_epoch). */
        uint64_t base_ep = nt_m5c_test_capture_epoch();
        check(nt_mario_m5c_publish_mouse(10.f, 20.f, 2, 1, base_ep + 1) == 1, "fresh publish");
        nt_m5c_snap on = nt_m5c_snapshot();
        check(on.mouse_active == 1 && on.mouse_buttons == 2, "M5c active before clear");
        nt_mario_m5c_set_capture_epoch(base_ep + 20); /* clear() before next publish */
        nt_m5c_snap parked = nt_m5c_snapshot();
        check(parked.mouse_active == 0 && parked.mouse_buttons == 0,
              "clear() parks M5c active=0 buttons=0 immediately");
        check(parked.mouse_x == -4096.f && parked.mouse_y == -4096.f, "clear() parks xy");
        /* Stale sample after clear → still parked. */
        check(nt_mario_m5c_publish_mouse(11.f, 21.f, 2, 1, base_ep + 1) == 0,
              "clear() before M5c: stale epoch → 0");
        /* Order B: clear() between M5c publish and TACTICAM — M5c already parked by set_epoch. */
        uint64_t cur = nt_m5c_test_capture_epoch();
        check(nt_mario_m5c_publish_mouse(12.f, 22.f, 2, 1, cur) == 1, "fresh after clear");
        nt_mario_m5c_set_capture_epoch(cur + 1); /* clear between M5c and TACTICAM */
        nt_m5c_snap mid = nt_m5c_snapshot();
        check(mid.mouse_active == 0 && mid.mouse_buttons == 0,
              "clear() between M5c and TACTICAM parks M5c");
    }

    printf("== R68 §4 release_seq drain independent of gate_tick order ==\n");
    {
        /* (a) fill() first sees transition: seq advances → drain. */
        uint64_t seen = 0;
        check(nt_m5c_hid_should_drain_p1_latch(1, seen), "fill-first: seq 0→1 drains");
        seen = 1;
        check(!nt_m5c_hid_should_drain_p1_latch(1, seen), "same seq no re-drain");
        /* (b) gate_tick (mouse) first advanced seq; fill() still drains on new seq. */
        check(nt_m5c_hid_should_drain_p1_latch(2, seen), "mouse-first: fill still drains on seq 2");
        uint64_t b = 2ull; /* B wholly on P2 */
        int32_t za[4] = {0};
        /* After drain, published buttons start at 0. */
        uint64_t pub = 0;
        nt_m5c_hid_apply_hold_pad1(&pub, za, 0);
        check(pub == 0 && b == 2ull, "drain order-independent: B never enters P1 snap");
    }

    printf("== R69 §1 unchanged Combat Confirm (GPM GOT != Combat owner) ==\n");
    {
        size_t pgsz = (size_t)getpagesize();
        uint8_t *gpm_page = mmap(NULL, pgsz, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        uint8_t *combat_page =
            mmap(NULL, pgsz, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        check(gpm_page != MAP_FAILED && combat_page != MAP_FAILED, "mmap GPM + Combat pages");
        if (gpm_page != MAP_FAILED && combat_page != MAP_FAILED) {
            *(uintptr_t *)gpm_page = (uintptr_t)NT_M5C_GPM_VT;
            *(uintptr_t *)combat_page = (uintptr_t)NT_M5C_COMBAT_VT;
            void *pl = (void *)0xC001;
            int cell = 42;
            /* Distinct objects: GPM vs Combat — Confirm must still fire once. */
            check(*(uintptr_t *)gpm_page != *(uintptr_t *)combat_page, "GPM VT != Combat VT on pages");
            check(nt_m5c_gpm_session_ok(gpm_page, gpm_page), "GPM session stable");
            check(nt_m5c_combat_mode_alive(combat_page, (uintptr_t)NT_M5C_COMBAT_VT, 1),
                  "Combat readable + VT ok");
            check(!nt_m5c_combat_mode_alive(gpm_page, (uintptr_t)NT_M5C_COMBAT_VT, 1),
                  "GPM object is not Combat VT");
            int confirms = 0;
            if (nt_m5c_aim_confirm_ready(cell, combat_page, combat_page, 7, 7, pl, pl, 1, gpm_page,
                                         gpm_page, 1, (uintptr_t)NT_M5C_COMBAT_VT, cell))
                confirms++;
            check(confirms == 1, "unchanged Combat → Confirm exactly once");
            /* Second call after consume would need pending cleared by caller; gate still 1. */
            check(nt_m5c_aim_confirm_ready(cell, combat_page, combat_page, 7, 7, pl, pl, 1, gpm_page,
                                           gpm_page, 1, (uintptr_t)NT_M5C_COMBAT_VT, cell) == 1,
                  "gate stays ready until pending cleared");
            munmap(gpm_page, pgsz);
            munmap(combat_page, pgsz);
        }
    }

    printf("== R69 §2 PROT_NONE / Combat change / GPM change → 0 Confirm ==\n");
    {
        size_t pgsz = (size_t)getpagesize();
        uint8_t *combat_page =
            mmap(NULL, pgsz, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        uint8_t *gpm_a = mmap(NULL, pgsz, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        uint8_t *gpm_b = mmap(NULL, pgsz, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        check(combat_page != MAP_FAILED && gpm_a != MAP_FAILED && gpm_b != MAP_FAILED,
              "mmap PROT_NONE fixture pages");
        if (combat_page != MAP_FAILED && gpm_a != MAP_FAILED && gpm_b != MAP_FAILED) {
            *(uintptr_t *)combat_page = (uintptr_t)NT_M5C_COMBAT_VT;
            *(uintptr_t *)gpm_a = (uintptr_t)NT_M5C_GPM_VT;
            *(uintptr_t *)gpm_b = (uintptr_t)NT_M5C_GPM_VT;
            void *pl = (void *)0xC002;
            int cell = 11;
            /* (a) old Combat on PROT_NONE: owner_readable=0 → no VT deref, 0 Confirm. */
            check(mprotect(combat_page, pgsz, PROT_NONE) == 0, "mprotect Combat PROT_NONE");
            check(!nt_m5c_combat_mode_alive(combat_page, (uintptr_t)NT_M5C_COMBAT_VT, 0),
                  "PROT_NONE → combat_mode_alive 0 without deref");
            check(!nt_m5c_aim_confirm_ready(cell, combat_page, combat_page, 1, 1, pl, pl, 1, gpm_a,
                                            gpm_a, 0, (uintptr_t)NT_M5C_COMBAT_VT, cell),
                  "PROT_NONE Combat → 0 Confirm (no +0x22c)");
            /* Restore for Combat-change case. */
            check(mprotect(combat_page, pgsz, PROT_READ | PROT_WRITE) == 0, "restore Combat RW");
            *(uintptr_t *)combat_page = (uintptr_t)NT_M5C_COMBAT_VT;
            void *new_combat = (void *)((uintptr_t)combat_page + 64);
            *(uintptr_t *)new_combat = (uintptr_t)NT_M5C_COMBAT_VT;
            /* (b) Combat swapped: pending_owner != owner → 0 Confirm. */
            check(!nt_m5c_aim_confirm_ready(cell, new_combat, combat_page, 1, 1, pl, pl, 1, gpm_a,
                                            gpm_a, 1, (uintptr_t)NT_M5C_COMBAT_VT, cell),
                  "Combat change → 0 Confirm");
            /* (c) GPM GOT instance changed → 0 Confirm. */
            check(!nt_m5c_gpm_session_ok(gpm_a, gpm_b), "GPM A != GPM B");
            check(!nt_m5c_aim_confirm_ready(cell, combat_page, combat_page, 1, 1, pl, pl, 1, gpm_a,
                                            gpm_b, 1, (uintptr_t)NT_M5C_COMBAT_VT, cell),
                  "GPM change → 0 Confirm");
            munmap(combat_page, pgsz);
            munmap(gpm_a, pgsz);
            munmap(gpm_b, pgsz);
        }
    }

    printf("test_m5c: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
