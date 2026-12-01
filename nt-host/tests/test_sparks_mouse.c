/* Synthetic Sparks input objects. No guest code or AppKit window is executed. */
#define NT_MARIO_M5B_TEST 1
#define NT_MARIO_M5B_OWNER 1

#include <assert.h>
#include <stdint.h>
#include <stdio.h>

typedef struct {
    char name[16];
    uint8_t *base;
    int64_t patch_off;
    uint64_t patch_len, size;
} module_t;

static module_t g_mod[1];
static int g_nmod = 1;
static const char *dm_main_build(void) { return "3b39e0c06b8841f1baf0ea4d54286bfe"; }
#define LOG(...) do { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } while (0)
#include "nt_mario_m5b.h"

static uint8_t channels[NT_MOUSE_CHANNELS * 0x20];
static int alloc_calls;

static void alloc_channels(uint8_t *mouse, int n) {
    assert(n == NT_MOUSE_CHANNELS);
    ++alloc_calls;
    uint32_t count = (uint32_t)n;
    uint8_t *buffer = channels;
    memcpy(mouse + 0xc, &count, sizeof count);
    memcpy(mouse + 0x10, &buffer, sizeof buffer);
}

static float channel(unsigned index, unsigned offset) {
    float value;
    memcpy(&value, channels + index * 0x20 + offset, sizeof value);
    return value;
}

static uint32_t active_device(const uint8_t *input) {
    uint32_t device;
    memcpy(&device, input + 0x64, sizeof device);
    return device;
}

static void test_gate(void) {
    assert(nt_sparks_mouse_allowed(NT_SPARKS_TITLE_ID, NT_SPARKS_MAIN_BUILD, NULL));
    assert(nt_sparks_mouse_allowed(NT_SPARKS_TITLE_ID, NT_SPARKS_MAIN_BUILD, "1"));
    assert(!nt_sparks_mouse_allowed(NT_SPARKS_TITLE_ID, NT_SPARKS_MAIN_BUILD, "0"));
    assert(!nt_sparks_mouse_allowed(NT_SPARKS_TITLE_ID, NT_SPARKS_MAIN_BUILD, "yes"));
    assert(!nt_sparks_mouse_allowed(NT_SPARKS_TITLE_ID, dm_main_build(), "1"));
    assert(!nt_sparks_mouse_allowed(NT_MARIO_TITLE_ID, NT_SPARKS_MAIN_BUILD, "1"));
    assert(!nt_sparks_mouse_allowed(NULL, NT_SPARKS_MAIN_BUILD, "1"));
    assert(!nt_sparks_mouse_allowed(NT_SPARKS_TITLE_ID, NULL, "1"));
    unsetenv("DM_MARIO_MOUSE");
    assert(!nt_mario_mouse_enabled());
    setenv("DM_MARIO_MOUSE", "1", 1);
    assert(nt_mario_mouse_enabled());
}

static void test_patch_window(void) {
    uint8_t *start;
    uint64_t len;
    module_t m = {.base = (uint8_t *)(uintptr_t)0x100000000ull, .patch_off = -0x2000000,
                  .patch_len = 0x4000, .size = 0x10000000};
    assert(nt_mario_m5b_patch_window(&m, &start, &len));
    assert((uintptr_t)start == 0xfe000000ull && len == 0x4000);
    m.patch_len = 0x2004000;
    assert(!nt_mario_m5b_patch_window(&m, &start, &len));
    m.patch_len = 0;
    assert(!nt_mario_m5b_patch_window(&m, &start, &len));
    m.patch_off = INT64_MIN;
    assert(!nt_mario_m5b_patch_window(&m, &start, &len));
    uint8_t image[0x80];
    m = (module_t){.base = image, .patch_off = 0x40, .size = sizeof image};
    assert(nt_mario_m5b_patch_window(&m, &start, &len));
    assert(start == image + 0x40 && len == 0x40);
    m.patch_off = 0;
    assert(!nt_mario_m5b_patch_window(&m, &start, &len));
}

static void test_publish(void) {
    _Alignas(uint8_t *) uint8_t input[0x100] = {0}, mouse[0x20] = {0};
    uint8_t *reserved = mouse;
    g_sparks_mouse_alloc = alloc_channels;
    nt_sparks_mouse_tick(input);
    assert(!alloc_calls);
    g_sparks_mouse_bound = true;
    nt_sparks_mouse_tick(input);
    assert(!alloc_calls);
    memcpy(input + 0xf8, &reserved, sizeof reserved);
    nt_sparks_mouse_tick(input);
    assert(alloc_calls == 1 && channel(0, 8) == 1.f && !active_device(input));

    const double aspect = 1280.0 / 720.0;
    nt_mario_mouse_set_view(10.5, 699.5, 1280, 720, aspect, 7);
    nt_mario_mouse_set_view(10.5, 699.5, 1280, 720, aspect, 0);
    nt_sparks_mouse_tick(input);
    assert(mouse[8] && active_device(input) == 1);
    for (unsigned i = 1; i <= 8; ++i) assert(channel(i, 8) == (i <= 3 ? 1.f : 0.f));
    assert(channel(12, 8) == 10.5f && channel(13, 8) == 20.5f);

    nt_mario_mouse_set_view(14.5, 691.5, 1280, 720, aspect, 0);
    nt_mario_mouse_wheel(-1);
    nt_sparks_mouse_tick(input);
    assert(mouse[8] && active_device(input) == 1);
    assert(channel(1, 8) == 0.f && channel(1, 0xc) == 1.f);
    assert(channel(9, 8) == 4.f && channel(10, 8) == 8.f && channel(11, 8) == -1.f);
    assert(channel(12, 8) == 14.5f && channel(13, 8) == 28.5f);
    nt_mario_mouse_leave_bounds();
    nt_sparks_mouse_tick(input);
    assert(mouse[8] && channel(12, 8) == NT_MOUSE_PARKED && channel(13, 8) == NT_MOUSE_PARKED);
    nt_mario_m5b_set_device(input, 2);
    nt_sparks_mouse_tick(input);
    assert(alloc_calls == 1 && !mouse[8] && active_device(input) == 2);
}

int main(void) {
    test_gate();
    test_patch_window();
    test_publish();
    return 0;
}
