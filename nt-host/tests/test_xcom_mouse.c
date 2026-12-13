/* Unit tests for nt_xcom_mouse.h (compiled with -Wall -Wextra -Werror -fsanitize=undefined,address). */
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#include "../headers/nt_xcom_mouse.h"

static void test_titles_and_specs(void) {
    assert(nt_xcom_is_title("0100D0B00FB74000"));
    assert(nt_xcom_is_title("0100D0B00FB74001"));
    assert(nt_xcom_is_title("0100D0B00FB74002"));
    assert(!nt_xcom_is_title("01005A20190A6000"));
    assert(!nt_xcom_is_title(NULL));

    const NtXcomProgramSpec *p1 = nt_xcom_program_spec(0x0100D0B00FB74001ULL, "d76a84b068f61c7000c38799759c5f36");
    const NtXcomProgramSpec *p2 = nt_xcom_program_spec(0x0100D0B00FB74002ULL, "2aa620f5acda97547bac99de9bfb8f03");
    assert(p1 != NULL && p2 != NULL);
    assert(p1->viewport_vtable == 0x2372710 && p2->viewport_vtable == 0x2938e80);
    assert(p1->key_rmb == p1->key_lmb + 8 && p2->key_rmb == p2->key_lmb + 8);
    assert(p1->key_mmb == p1->key_rmb + 8 && p2->key_mmb == p2->key_rmb + 8);
    assert(nt_xcom_program_spec(0x0100D0B00FB74001ULL, "2aa620f5acda97547bac99de9bfb8f03") == NULL);
    assert(nt_xcom_program_spec(0x0100D0B00FB74002ULL, NULL) == NULL);
}

static void test_extent_guard(void) {
    assert(nt_xcom_extent(1704.f, 960.f) == ((1704ULL << 32) | 960ULL));
    assert(nt_xcom_extent(1920.f, 1080.f) == ((1920ULL << 32) | 1080ULL));
    assert(nt_xcom_extent(63.f, 960.f) == 0);
    assert(nt_xcom_extent(1704.f, 63.f) == 0);
    assert(nt_xcom_extent(16385.f, 960.f) == 0);
    assert(nt_xcom_extent(1704.5f, 960.f) == 0);
    assert(nt_xcom_extent(NAN, 960.f) == 0);
    assert(nt_xcom_extent(INFINITY, 960.f) == 0);
    assert(nt_xcom_extent(100.f, 1000.f) == 0); /* aspect < 0.25 */
    assert(nt_xcom_extent(1000.f, 100.f) == 0); /* aspect > 8.0 */

    uint64_t s = nt_xcom_extent(1704.f, 960.f);
    uint64_t p = nt_xcom_extent(1920.f, 1080.f);
    assert(nt_xcom_choose_extent(s, p) == s);
    assert(nt_xcom_choose_extent(0, p) == p);
}

static void test_ray_camera_focus_guards(void) {
    /* Ray guard */
    assert(nt_xcom_ray_decide(true, true, true, 0x9fu, 1u) == 0u);
    assert(nt_xcom_ray_decide(false, true, true, 0x9fu, 1u) == 1u);
    assert(nt_xcom_ray_decide(true, false, true, 0x9fu, 1u) == 1u);
    assert(nt_xcom_ray_decide(true, true, false, 0x9fu, 1u) == 1u);
    assert(nt_xcom_ray_decide(true, true, true, 0x9eu, 1u) == 1u);
    assert(nt_xcom_ray_decide(true, true, true, 0x9fu, 0u) == 0u);

    /* Camera guard */
    assert(nt_xcom_camera_guard(true, true, true, true, NT_XCOM_CAMERA_JUMP, 1u, NT_XCOM_CAMERA_FIRST, 0xf0u));
    assert(!nt_xcom_camera_guard(true, false, true, true, NT_XCOM_CAMERA_JUMP, 1u, NT_XCOM_CAMERA_FIRST, 0xf0u));
    assert(!nt_xcom_camera_guard(true, true, true, true, 0x9fu, 1u, NT_XCOM_CAMERA_FIRST, 0xf0u));
    assert(!nt_xcom_camera_guard(true, true, true, true, NT_XCOM_CAMERA_JUMP, 0u, NT_XCOM_CAMERA_FIRST, 0xf0u));
    assert(!nt_xcom_camera_guard(true, true, true, true, NT_XCOM_CAMERA_JUMP, 1u, 0x9cu, 0xf0u));
    assert(!nt_xcom_camera_guard(true, true, true, true, NT_XCOM_CAMERA_JUMP, 1u, NT_XCOM_CAMERA_FIRST, 0xefu));

    unsigned char cam_code[2 * NT_XCOM_CAMERA_ASSIGN + 1];
    memset(cam_code, 0, sizeof cam_code);
    uintptr_t lhs0 = 0x1111, lhs1 = 0x2222, ctx = 0x3333, loc = 0x4444;
    for (int i = 0; i < 2; ++i) {
        unsigned char *p = cam_code + i * NT_XCOM_CAMERA_ASSIGN;
        p[0] = 0x0f; p[1] = 0x01;
        uintptr_t lhs = i == 0 ? lhs0 : lhs1;
        memcpy(p + 2, &lhs, sizeof lhs);
        p[10] = 0x19; p[11] = 0x00;
        memcpy(p + 12, &ctx, sizeof ctx);
        p[20] = 9; p[21] = 0;
        memcpy(p + 22, &loc, sizeof loc);
        p[30] = 0; p[31] = 0x01;
        memcpy(p + 32, &loc, sizeof loc);
    }
    cam_code[2 * NT_XCOM_CAMERA_ASSIGN] = 0x04;
    assert(nt_xcom_camera_shape(cam_code));
    cam_code[2 * NT_XCOM_CAMERA_ASSIGN] = 0x05;
    assert(!nt_xcom_camera_shape(cam_code));

    /* Focus guard */
    assert(nt_xcom_focus_gate(true, true, true, true, true, NT_XCOM_FOCUS_CODE, NT_XCOM_FOCUS_LEN));
    assert(!nt_xcom_focus_gate(true, false, true, true, true, NT_XCOM_FOCUS_CODE, NT_XCOM_FOCUS_LEN));
    assert(!nt_xcom_focus_gate(true, true, true, true, true, 0x56u, NT_XCOM_FOCUS_LEN));

    unsigned char foc[18] = {0};
    static const unsigned char exp[10] = {0x1d, 0x86, 0x01, 0, 0, 0x2c, 32, 0x16, 0x04, 0x0b};
    memcpy(foc + 8, exp, sizeof exp);
    assert(nt_xcom_focus_shape(foc));
    foc[17] = 0x0c;
    assert(!nt_xcom_focus_shape(foc));
}

static void test_keys_and_queue(void) {
    /* Every valid NtXcomKeyId has a non-empty UE3 FName string */
    for (int k = NT_XCOM_KEY_NONE + 1; k < NT_XCOM_KEY_COUNT; ++k) {
        const char *name = nt_xcom_key_ue_name((NtXcomKeyId)k);
        assert(name != NULL && name[0] != '\0');
    }
    assert(nt_xcom_key_ue_name(NT_XCOM_KEY_NONE) == NULL);
    assert(nt_xcom_key_ue_name(NT_XCOM_KEY_COUNT) == NULL);

    /* Spot-check keyCode mappings */
    assert(nt_xcom_keycode_to_key(13) == NT_XCOM_KEY_W);
    assert(nt_xcom_keycode_to_key(0) == NT_XCOM_KEY_A);
    assert(nt_xcom_keycode_to_key(1) == NT_XCOM_KEY_S);
    assert(nt_xcom_keycode_to_key(2) == NT_XCOM_KEY_D);
    assert(nt_xcom_keycode_to_key(48) == NT_XCOM_KEY_TAB);
    assert(nt_xcom_keycode_to_key(49) == NT_XCOM_KEY_SPACE);
    assert(nt_xcom_keycode_to_key(53) == NT_XCOM_KEY_ESCAPE);
    assert(nt_xcom_keycode_to_key(56) == NT_XCOM_KEY_LSHIFT);
    assert(nt_xcom_keycode_to_key(103) == NT_XCOM_KEY_NONE); /* F11 not swallowed */

    /* Queue coalescing, invalid coords, wheel, keys, reset */
    NtXcomQueue q;
    memset(&q, 0, sizeof q);

    assert(!nt_xcom_queue_push(&q, NT_XCOM_EV_MOVE, NT_XCOM_KEY_NONE, -0.1f, 0.5f, 1.f, 0.f));
    assert(!nt_xcom_queue_push(&q, NT_XCOM_EV_MOVE, NT_XCOM_KEY_NONE, 0.5f, NAN, 1.f, 0.f));
    assert(!nt_xcom_queue_push(&q, NT_XCOM_EV_KEY_DOWN, NT_XCOM_KEY_NONE, 0.f, 0.f, 0.f, 0.f));
    assert(q.count == 0);

    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_MOVE, NT_XCOM_KEY_NONE, 0.25f, 0.5f, 3.f, -2.f));
    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_MOVE, NT_XCOM_KEY_NONE, 0.30f, 0.55f, 4.f, -1.f));
    assert(q.count == 1);
    assert(q.items[0].x == 0.30f && q.items[0].y == 0.55f);
    assert(q.items[0].dx == 7.f && q.items[0].dy == -3.f);

    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_RMB_DOWN, NT_XCOM_KEY_NONE, 0.30f, 0.55f, 0.f, 0.f));
    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_WHEEL_UP, NT_XCOM_KEY_NONE, 0.f, 0.f, 0.f, 0.f));
    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_KEY_DOWN, NT_XCOM_KEY_TAB, 0.f, 0.f, 0.f, 0.f));
    assert(q.count == 4);

    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_RESET, NT_XCOM_KEY_NONE, 0.f, 0.f, 0.f, 0.f));
    assert(q.count == 1 && q.items[0].kind == NT_XCOM_EV_RESET && q.focus_epoch == 1);

    /* A late up after reset is discarded, while a fresh click still completes. */
    assert(nt_xcom_is_mouse_up(NT_XCOM_EV_LMB_UP));
    assert(nt_xcom_is_mouse_up(NT_XCOM_EV_RMB_UP));
    assert(nt_xcom_is_mouse_up(NT_XCOM_EV_MMB_UP));
    assert(!nt_xcom_is_mouse_up(NT_XCOM_EV_MOVE));
    assert(!nt_xcom_is_mouse_up(NT_XCOM_EV_KEY_UP));
    assert(nt_xcom_unmatched_mouse_up(NT_XCOM_EV_LMB_UP, false, false, false));
    assert(nt_xcom_unmatched_mouse_up(NT_XCOM_EV_RMB_UP, true, false, true));
    assert(nt_xcom_unmatched_mouse_up(NT_XCOM_EV_MMB_UP, true, true, false));
    assert(!nt_xcom_unmatched_mouse_up(NT_XCOM_EV_LMB_DOWN, false, false, false));
    assert(!nt_xcom_unmatched_mouse_up(NT_XCOM_EV_LMB_UP, true, false, false));
    assert(!nt_xcom_unmatched_mouse_up(NT_XCOM_EV_RMB_UP, false, true, false));
    assert(!nt_xcom_unmatched_mouse_up(NT_XCOM_EV_MMB_UP, false, false, true));

    /* Out-of-range key IDs rejected */
    assert(!nt_xcom_queue_push(&q, NT_XCOM_EV_KEY_DOWN, (NtXcomKeyId)-1, 0.f, 0.f, 0.f, 0.f));
    assert(!nt_xcom_queue_push(&q, NT_XCOM_EV_KEY_UP, NT_XCOM_KEY_COUNT, 0.f, 0.f, 0.f, 0.f));

    /* Non-coalescing of MOVE across click */
    q.count = 0;
    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_MOVE, NT_XCOM_KEY_NONE, 0.1f, 0.1f, 1.f, 1.f));
    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_LMB_DOWN, NT_XCOM_KEY_NONE, 0.1f, 0.1f, 0.f, 0.f));
    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_MOVE, NT_XCOM_KEY_NONE, 0.2f, 0.2f, 2.f, 2.f));
    assert(q.count == 3 && q.items[0].dx == 1.f && q.items[2].dx == 2.f);

    /* Queue overflow triggers synthetic RESET + focus_epoch++ */
    q.count = 0;
    uint64_t ep_before = q.focus_epoch;
    for (int i = 0; i < NT_XCOM_QUEUE_CAP; ++i) {
        assert(nt_xcom_queue_push(&q, NT_XCOM_EV_WHEEL_UP, NT_XCOM_KEY_NONE, 0.f, 0.f, 0.f, 0.f));
    }
    assert(q.count == NT_XCOM_QUEUE_CAP && q.focus_epoch == ep_before);
    assert(nt_xcom_queue_push(&q, NT_XCOM_EV_WHEEL_UP, NT_XCOM_KEY_NONE, 0.f, 0.f, 0.f, 0.f));
    assert(q.count == 1 && q.items[0].kind == NT_XCOM_EV_RESET && q.focus_epoch == ep_before + 1);
}

int main(void) {
    test_titles_and_specs();
    test_extent_guard();
    test_ray_camera_focus_guards();
    test_keys_and_queue();
    puts("test_xcom_mouse: ALL PASS");
    return 0;
}
