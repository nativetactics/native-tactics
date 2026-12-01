/* M4 QoL unit tests: stick circle, Home/PS state machine, fullscreen presentation options.
 * clang -Wall -Wextra -Werror -I../include -I../../derived-nxnative/dm/host -o test_m4_qol test_m4_qol.m
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "nt_qol.h"
#include "nt_home_sm.h"

static int checks, fails;
#define CHECK(c, msg) do { checks++; if (!(c)) { fails++; fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); } } while (0)

static void test_stick(void) {
    int32_t x = 23170, y = 23170;
    /* Independent rounding of a unit diagonal lands outside the circle; clamp must pull it back. */
    CHECK((int64_t)x * x + (int64_t)y * y > NT_STICK_MAX_SQ, "precondition: (23170,23170) outside circle");
    nt_clamp_stick_circle(&x, &y);
    CHECK((int64_t)x * x + (int64_t)y * y <= NT_STICK_MAX_SQ, "clamp (23170,23170) inside circle");
    CHECK(x > 20000 && y > 20000 && abs(x - y) <= 1, "clamp keeps near-diagonal direction");

    x = NT_STICK_MAX; y = 0;
    nt_clamp_stick_circle(&x, &y);
    CHECK(x == NT_STICK_MAX && y == 0, "+X extreme unchanged");
    x = -NT_STICK_MAX; y = 0;
    nt_clamp_stick_circle(&x, &y);
    CHECK(x == -NT_STICK_MAX && y == 0, "-X extreme unchanged");
    x = 0; y = NT_STICK_MAX;
    nt_clamp_stick_circle(&x, &y);
    CHECK(x == 0 && y == NT_STICK_MAX, "+Y extreme unchanged");
    x = 0; y = -NT_STICK_MAX;
    nt_clamp_stick_circle(&x, &y);
    CHECK(x == 0 && y == -NT_STICK_MAX, "-Y extreme unchanged");

    x = NT_STICK_MAX; y = NT_STICK_MAX;
    nt_clamp_stick_circle(&x, &y);
    CHECK((int64_t)x * x + (int64_t)y * y <= NT_STICK_MAX_SQ, "full square corner clamped");
}

static void test_home_sm(void) {
    nt_home_sm s;
    nt_home_sm_init(&s, 1);
    CHECK(nt_home_sm_step(&s, 0, 1, 0, 0) == HQ_HOLDING, "press starts hold");
    CHECK(nt_home_sm_step(&s, 1.0, 0, 0, 0) == HQ_IDLE && s.short_press, "short <2s fires short_press");

    nt_home_sm_init(&s, 1);
    nt_home_sm_step(&s, 0, 1, 0, 0);
    CHECK(nt_home_sm_step(&s, 2.0, 1, 0, 0) == HQ_PROMPT, "hold >=2s opens quit when enabled");
    CHECK(!s.short_press, "long hold is not a short press");

    /* R44: release lands first after the 2s threshold between 60 Hz ticks → still open quit. */
    nt_home_sm_init(&s, 1);
    nt_home_sm_step(&s, 0, 1, 0, 0);
    CHECK(nt_home_sm_step(&s, 2.0 + 1.0 / 60.0, 0, 0, 0) == HQ_PROMPT, "release after >=2s opens quit");
    CHECK(!s.short_press, "release-at-threshold is not a short press");

    /* R44: after cancel/focus loss, held Home must release before re-arm. */
    nt_home_sm_init(&s, 1);
    nt_home_sm_step(&s, 0, 1, 0, 0);
    nt_home_sm_cancel(&s);
    CHECK(nt_home_sm_step(&s, 0.1, 1, 0, 0) == HQ_IDLE, "Home held after cancel does not re-arm");
    CHECK(nt_home_sm_step(&s, 0.2, 0, 0, 0) == HQ_IDLE, "Home release clears need_release");
    CHECK(nt_home_sm_step(&s, 0.3, 1, 0, 0) == HQ_HOLDING, "new press after release re-arms");

    nt_home_sm_init(&s, 0); /* DM_HOME_QUIT=0 */
    nt_home_sm_step(&s, 0, 1, 0, 0);
    CHECK(nt_home_sm_step(&s, 0.5, 0, 0, 0) == HQ_IDLE && s.short_press, "quit off: short press still fires");
    nt_home_sm_init(&s, 0);
    nt_home_sm_step(&s, 0, 1, 0, 0);
    CHECK(nt_home_sm_step(&s, 2.5, 1, 0, 0) == HQ_HOLDING, "quit off: hold does not open prompt");
    CHECK(nt_home_sm_step(&s, 2.6, 0, 0, 0) == HQ_IDLE && !s.short_press, "quit off: long release is not short");

    nt_home_sm_init(&s, 1);
    nt_home_sm_step(&s, 0, 1, 0, 0);
    nt_home_sm_step(&s, 2.0, 1, 0, 0);
    nt_home_sm_cancel(&s);
    CHECK(s.hq.phase == HQ_IDLE && !s.short_press, "focus loss resets state");

    /* R46: need_release from HQ_IDLE (Home pressed in background). */
    nt_home_sm_init(&s, 1);
    CHECK(s.hq.phase == HQ_IDLE && !s.need_release, "idle start");
    nt_home_sm_require_release(&s);
    CHECK(s.need_release, "require_release from HQ_IDLE");
    CHECK(nt_home_sm_step(&s, 0.0, 1, 0, 0) == HQ_IDLE, "held Home after idle require does not arm");
    CHECK(nt_home_sm_step(&s, 0.1, 0, 0, 0) == HQ_IDLE, "release clears need_release");
    CHECK(nt_home_sm_step(&s, 0.2, 1, 0, 0) == HQ_HOLDING, "fresh press after release arms");
}

static void test_fullscreen(void) {
    unsigned proposed = NT_PRES_HIDE_MENU | NT_PRES_HIDE_DOCK | 0x100u;
    unsigned got = nt_fullscreen_presentation_options(proposed);
    CHECK(!(got & NT_PRES_HIDE_MENU), "exclusive HideMenuBar cleared");
    CHECK(!(got & NT_PRES_HIDE_DOCK), "exclusive HideDock cleared");
    CHECK(got & NT_PRES_AUTO_HIDE_MENU, "AutoHideMenuBar set");
    CHECK(got & NT_PRES_AUTO_HIDE_DOCK, "AutoHideDock set");
    CHECK(got & NT_PRES_FULLSCREEN, "FullScreen set");
    CHECK(got & 0x100u, "unrelated proposed bits kept");
}

/* R48: P1 repeating non-zero interleaved with P2 zero must not keep touching. */
static void test_display_sleep_per_source(void) {
    nt_ds_snap snaps[NT_DS_SRC_N];
    nt_ds_reset_all(snaps);
    CHECK(nt_ds_touch_changed(&snaps[NT_DS_SRC_PAD0 + 0], 1, 100, 0, 0, 0), "P1 first non-zero touches");
    CHECK(!nt_ds_touch_changed(&snaps[NT_DS_SRC_PAD0 + 1], 0, 0, 0, 0, 0), "P2 zero does not touch");
    CHECK(!nt_ds_touch_changed(&snaps[NT_DS_SRC_PAD0 + 0], 1, 100, 0, 0, 0),
          "P1 same non-zero after P2 zero does NOT re-touch (R48)");
    CHECK(nt_ds_touch_changed(&snaps[NT_DS_SRC_PAD0 + 0], 1, 200, 0, 0, 0), "P1 real delta touches");
    CHECK(nt_ds_touch_changed(&snaps[NT_DS_SRC_KB], 2, 0, 0, 0, 0), "keyboard separate source");
    CHECK(!nt_ds_touch_changed(&snaps[NT_DS_SRC_KB], 2, 0, 0, 0, 0), "keyboard repeat ignored");
    nt_ds_reset_all(snaps);
    CHECK(nt_ds_touch_changed(&snaps[NT_DS_SRC_PAD0 + 0], 1, 100, 0, 0, 0), "after reset P1 touches again");
}

/* R50: DM_PAD_MERGE — both pads map to game slot 0, but sleep history is per physical owner.
 * Sequence A≠0, B=0, A≠0, B=0 → touches 1,0,0,0; then real B change touches. */
static void test_display_sleep_merge_physical(void) {
    nt_ds_snap snaps[NT_DS_SRC_N];
    nt_phys_map phys;
    nt_phys_reset(&phys);
    nt_ds_reset_all(snaps);
    const void *dev_a = (const void *)(uintptr_t)0xA11;
    const void *dev_b = (const void *)(uintptr_t)0xB22;
    int pa = nt_phys_take(&phys, dev_a), pb = nt_phys_take(&phys, dev_b);
    CHECK(pa == 0 && pb == 1, "two physical devices get distinct indices");
    CHECK(nt_ds_touch_changed(&snaps[nt_ds_src_phys(pa)], 1, 100, 0, 0, 0), "A first non-zero");
    CHECK(!nt_ds_touch_changed(&snaps[nt_ds_src_phys(pb)], 0, 0, 0, 0, 0), "B neutral no touch");
    CHECK(!nt_ds_touch_changed(&snaps[nt_ds_src_phys(pa)], 1, 100, 0, 0, 0),
          "A same after B neutral does NOT re-touch (R50 merge)");
    CHECK(!nt_ds_touch_changed(&snaps[nt_ds_src_phys(pb)], 0, 0, 0, 0, 0), "B still neutral");
    CHECK(nt_ds_touch_changed(&snaps[nt_ds_src_phys(pb)], 2, 0, 0, 0, 0), "B real state change touches");
    int freed = nt_phys_free(&phys, dev_b);
    CHECK(freed == 1, "disconnect frees physical B");
    nt_ds_reset_one(snaps, nt_ds_src_phys(freed));
    CHECK(nt_phys_of(&phys, dev_b) < 0, "B gone from map");
    CHECK(nt_ds_touch_changed(&snaps[nt_ds_src_phys(pa)], 1, 100, 0, 0, 0) == 0,
          "A snapshot intact after B disconnect");
}

static void test_keyboard_aliases(void) {
    nt_key_buttons keys = {0};
    nt_key_set(&keys, 38, 1);  /* J and Space confirm */
    nt_key_set(&keys, 49, 1);
    nt_key_set(&keys, 49, 0);
    CHECK(nt_key_mask(&keys) == 1, "releasing Space preserves held J");
    nt_key_set(&keys, 15, 4);  /* R and O share X */
    nt_key_set(&keys, 31, 4);
    nt_key_set(&keys, 15, 0);
    CHECK(nt_key_mask(&keys) == 5, "releasing R preserves held O and J");
    nt_key_set(&keys, 31, 0);
    CHECK(nt_key_mask(&keys) == 1, "releasing final X alias clears only X");
    nt_key_set(&keys, 38, 0);
    CHECK(nt_key_mask(&keys) == 0, "releasing final A alias clears A");
    nt_key_set(&keys, 49, 1);
    nt_key_set(&keys, 65535, 4);
    CHECK(nt_key_mask(&keys) == 1, "unknown key code leaves state intact");
    keys = (nt_key_buttons){0};
    CHECK(nt_key_mask(&keys) == 0, "focus reset clears every held key");
}

int main(void) {
    test_stick();
    test_home_sm();
    test_fullscreen();
    test_display_sleep_per_source();
    test_display_sleep_merge_physical();
    test_keyboard_aliases();
    printf("test_m4_qol: %d checks, %d failed\n", checks, fails);
    return fails != 0;
}
