/* R57/R59: production HID stick latch (same body as hle_hid.c m5b_pad_note).
 * clang -std=c11 -Wall -Wextra -Werror -pthread -I../include -o /tmp/test_m5b_hid_stick test_m5b_hid_stick.c
 */
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>

#include "nt_mario_m5b.h"

static _Atomic uint64_t g_m5b_pad_latch;
static _Atomic uint32_t g_m5b_stick_prev[NT_M5B_STICK_SRC_COUNT];

/* Exact production latch from nt-host/patches/10_hle_hid_m5b_ctl.json / derived hle_hid.c. */
static void m5b_pad_note(int src, uint64_t press_edge, int32_t lx, int32_t ly, int32_t rx,
                         int32_t ry) {
    if (src < 0 || src >= NT_M5B_STICK_SRC_COUNT) return;
    uint64_t stick = nt_m5b_stick_bits(lx, ly, rx, ry);
    uint64_t rising = nt_m5b_stick_rising(&g_m5b_stick_prev[src], stick);
    uint64_t edge = press_edge | rising;
    if (edge) atomic_fetch_or(&g_m5b_pad_latch, edge);
}

static int dm_input_take_m5b_pad_event(void) {
    return atomic_exchange(&g_m5b_pad_latch, 0) != 0;
}

static int checks, failures;

static void check(int ok, const char *label) {
    checks++;
    if (ok) return;
    failures++;
    fprintf(stderr, "FAIL: %s\n", label);
}

/* R59: DM_KEYS + DM_CTL both publish SCRIPT — concurrent hammer must not race. */
static void *hammer_script(void *arg) {
    int phase = (int)(intptr_t)arg;
    for (int i = 0; i < 20000; i++) {
        if (((i + phase) & 1) == 0)
            m5b_pad_note(NT_M5B_STICK_SRC_SCRIPT, 0, 3000, 0, 0, 0);
        else
            m5b_pad_note(NT_M5B_STICK_SRC_SCRIPT, 0, 0, 0, 0, 0);
    }
    return NULL;
}

int main(void) {
    /* Pad stick over threshold → edge. */
    m5b_pad_note(NT_M5B_STICK_SRC_PAD0 + 0, 0, 3000, 0, 0, 0);
    check(dm_input_take_m5b_pad_event() == 1, "pad stick creates event");

    /* Neutral keyboard between same pad tilt must NOT create a false front. */
    m5b_pad_note(NT_M5B_STICK_SRC_INPUT, 0, 0, 0, 0, 0);
    check(dm_input_take_m5b_pad_event() == 0, "kb neutral alone no event");
    m5b_pad_note(NT_M5B_STICK_SRC_PAD0 + 0, 0, 3000, 0, 0, 0);
    check(dm_input_take_m5b_pad_event() == 0, "same pad tilt after kb neutral no false front");

    /* Script neutral similarly isolated. */
    m5b_pad_note(NT_M5B_STICK_SRC_SCRIPT, 0, 0, 0, 0, 0);
    m5b_pad_note(NT_M5B_STICK_SRC_PAD0 + 0, 0, 3000, 0, 0, 0);
    check(dm_input_take_m5b_pad_event() == 0, "same pad tilt after script neutral no false front");

    /* Own-source release then re-tilt is a real edge. */
    m5b_pad_note(NT_M5B_STICK_SRC_PAD0 + 0, 0, 0, 0, 0, 0);
    check(dm_input_take_m5b_pad_event() == 0, "pad release no rising");
    m5b_pad_note(NT_M5B_STICK_SRC_PAD0 + 0, 0, 3000, 0, 0, 0);
    check(dm_input_take_m5b_pad_event() == 1, "pad re-tilt after own release is real edge");

    /* Player 1 stick independent of player 0. */
    m5b_pad_note(NT_M5B_STICK_SRC_PAD0 + 1, 0, 3000, 0, 0, 0);
    check(dm_input_take_m5b_pad_event() == 1, "player1 stick edge independent");

    /* Concurrent SCRIPT publishes (real header + atomic prev). */
    (void)dm_input_take_m5b_pad_event();
    pthread_t t0, t1;
    check(pthread_create(&t0, NULL, hammer_script, (void *)(intptr_t)0) == 0, "spawn hammer 0");
    check(pthread_create(&t1, NULL, hammer_script, (void *)(intptr_t)1) == 0, "spawn hammer 1");
    check(pthread_join(t0, NULL) == 0, "join hammer 0");
    check(pthread_join(t1, NULL) == 0, "join hammer 1");
    /* Latch may or may not be set; prev mask must be a valid stick bitmask. */
    uint32_t final_prev = atomic_load_explicit(&g_m5b_stick_prev[NT_M5B_STICK_SRC_SCRIPT],
                                               memory_order_acquire);
    check((final_prev & ~((1u << 16) | (1u << 17) | (1u << 18) | (1u << 19))) == 0,
          "concurrent script prev is a valid stick mask");
    (void)dm_input_take_m5b_pad_event();

    printf("test_m5b_hid_stick: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
