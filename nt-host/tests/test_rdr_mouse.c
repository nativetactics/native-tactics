#include <assert.h>
#include <pthread.h>
#include <stdio.h>

#define NT_RDR_MOUSE_OWNER 1
#include "nt_rdr_mouse.h"

static int aiming;
static int nt_rdr_target_held(void) { return aiming; }

static const float default_k = 0.001002f;
static uint8_t camera[0x448];
static int node, other_node;
static float out, other_out;

static void near(float got, float want) {
    assert(fabsf(got - want) <= 0.000002f);
}

static void test_config_and_roam(void) {
    assert(nt_rdr_mouse_allowed(NT_RDR_TITLE_ID, NT_RDR_MAIN_BUILD, "1", NULL));
    assert(nt_rdr_mouse_allowed(NT_RDR_TITLE_ID, NT_RDR_MAIN_BUILD, "1", "1"));
    assert(!nt_rdr_mouse_allowed(NT_RDR_TITLE_ID, NT_RDR_MAIN_BUILD, "1", "0"));
    assert(!nt_rdr_mouse_allowed(NT_RDR_TITLE_ID, NT_RDR_MAIN_BUILD, "1", ""));
    assert(!nt_rdr_mouse_allowed(NT_RDR_TITLE_ID, NT_RDR_MAIN_BUILD, NULL, "1"));
    assert(!nt_rdr_mouse_allowed(NT_RDR_TITLE_ID, NT_RDR_MAIN_BUILD, "0", "1"));
    assert(!nt_rdr_mouse_allowed("0100317013770000", NT_RDR_MAIN_BUILD, "1", "1"));
    assert(!nt_rdr_mouse_allowed(NT_RDR_TITLE_ID, "37531419da7654ec", "1", "1"));
    assert(!nt_rdr_mouse_allowed(NT_RDR_TITLE_ID, NT_RDR_MAIN_BUILD "4d2e4044", "1", "1"));

    RdrDelta delta = {11.0f, 22.0f};
    assert(!nt_rdr_mouse_active());
    assert(!nt_rdr_take_mouse(camera, NT_RDR_ROAM, 0.016f, &delta));
    assert(delta.yaw == 11.0f && delta.pitch == 22.0f);

    nt_rdr_mouse_start(NULL, NULL);
    assert(nt_rdr_mouse_active());
    nt_rdr_mouse_add(3.25f, -1.5f);
    nt_rdr_mouse_add(-0.5f, 5.0f);
    nt_rdr_mouse_add(NAN, 10.0f);
    assert(nt_rdr_take_mouse(camera, NT_RDR_ROAM, 0.016f, &delta));
    near(delta.yaw, -2.75f * default_k);
    near(delta.pitch, 3.5f * default_k);
    assert(!nt_rdr_cover(camera));  /* Motion was consumed by Roam. */

    aiming = 1;
    nt_rdr_mouse_add(-4.0f, 5.0f);
    assert(nt_rdr_take_mouse(camera, NT_RDR_ROAM, 0.12f, &delta));
    near(delta.yaw, 4.0f * default_k * 0.65f);
    near(delta.pitch, 5.0f * default_k * 0.65f);
    nt_rdr_mouse_start("1", "0.25");
    nt_rdr_mouse_add(2.0f, -3.0f);
    assert(nt_rdr_take_mouse(camera, NT_RDR_ROAM, 0.0f, &delta));
    near(delta.yaw, -2.0f * 0.000501f * 4.0f * 0.25f);
    near(delta.pitch, -3.0f * 0.000501f * 4.0f * 0.25f);

    nt_rdr_mouse_start("nan", "-1");
    nt_rdr_mouse_add(4.0f, 5.0f);
    assert(nt_rdr_take_mouse(camera, NT_RDR_ROAM, 1.0f, &delta));
    near(delta.yaw, -4.0f * default_k * 0.65f);
    near(delta.pitch, 5.0f * default_k * 0.65f);
    aiming = 0;
    nt_rdr_mouse_add(1.0f, -1.0f);
    nt_rdr_mouse_add(-1.0f, 1.0f);
    delta = (RdrDelta){11.0f, 22.0f};
    assert(!nt_rdr_take_mouse(camera, NT_RDR_ROAM, 0.016f, &delta));
    assert(delta.yaw == 11.0f && delta.pitch == 22.0f);
    nt_rdr_mouse_add(4.0f, 5.0f);
    nt_rdr_mouse_clear();
    assert(!nt_rdr_take_mouse(camera, NT_RDR_ROAM, 0.016f, &delta));
}

static void test_cover(void) {
    nt_rdr_write_float(camera, 0x16c, 1.0f / 60.0f);
    nt_rdr_write_float(camera, 0x3d0, 3.0f);
    nt_rdr_write_float(camera, 0x3d4, 0.25f);
    assert(!nt_rdr_cover(camera));
    near(nt_rdr_read_float(camera, 0x3d0), 3.0f);
    near(nt_rdr_read_float(camera, 0x3d4), 0.25f);
    aiming = 1;
    nt_rdr_mouse_add(10.0f, 20.0f);
    assert(nt_rdr_cover(camera));
    near(nt_rdr_read_float(camera, 0x3d0), -10.0f * default_k * 0.65f * 60.0f);
    near(nt_rdr_read_float(camera, 0x3d4), 0.25f - 20.0f * default_k * 0.65f);
    const float yaw = nt_rdr_read_float(camera, 0x3d0) / 60.0f;
    nt_rdr_write_float(camera, 0x16c, 0.0f);
    nt_rdr_mouse_add(10.0f, 0.0f);
    assert(!nt_rdr_cover(camera));
    nt_rdr_write_float(camera, 0x16c, 1.0f / 30.0f);
    assert(nt_rdr_cover(camera));
    near(nt_rdr_read_float(camera, 0x3d0) / 30.0f, yaw);
    nt_rdr_write_float(camera, 0x16c, 1.0f / 60.0f);
    aiming = 0;
    nt_rdr_mouse_add(3000.0f, -3000.0f);
    assert(nt_rdr_cover(camera));
    near(nt_rdr_read_float(camera, 0x3d0), -4.5f);
    near(nt_rdr_read_float(camera, 0x3d4), 0.8f);
    nt_rdr_mouse_add(-3000.0f, 3000.0f);
    assert(nt_rdr_cover(camera));
    near(nt_rdr_read_float(camera, 0x3d0), 4.5f);
    near(nt_rdr_read_float(camera, 0x3d4), -1.2f);
}

static void *other_thread(void *unused) {
    (void)unused;
    float pitch = 11.0f;
    assert(!nt_rdr_target_inner(&node, &out, &pitch));
    assert(pitch == 11.0f);
    return NULL;
}

static void test_target(void) {
    NtRdrTarget scope, nested;
    nt_rdr_write_float(camera, 0x16c, 0.02f);
    nt_rdr_write_float(camera, 0x440, 1.0f);
    nt_rdr_write_float(camera, 0x444, 5.0f);
    nt_rdr_mouse_add(-4.0f, 6.0f);
    float pitch = 11.0f;
    assert(!nt_rdr_target_inner(&node, &out, &pitch));
    nt_rdr_target_outer(camera, &node, &out, &scope);
    near(nt_rdr_read_float(camera, 0x440), 1.0f + 4.0f * default_k / 0.02f);
    near(nt_rdr_read_float(camera, 0x444), 5.0f);
    assert(!nt_rdr_target_inner(&other_node, &out, &pitch));
    assert(!nt_rdr_target_inner(&node, &other_out, &pitch));
    assert(pitch == 11.0f);
    assert(nt_rdr_target_inner(&node, &out, &pitch));
    near(pitch, 6.0f * default_k);

    pthread_t thread;
    assert(!pthread_create(&thread, NULL, other_thread, NULL));
    assert(!pthread_join(thread, NULL));

    /* A nested call without motion shadows the outer scope until its guest return. */
    nt_rdr_target_outer(camera, &node, &out, &nested);
    assert(!nt_rdr_target_inner(&node, &out, &pitch));
    nt_rdr_target_outer(NULL, NULL, NULL, &nested);
    assert(nt_rdr_target_inner(&node, &out, &pitch));
    nt_rdr_target_outer(NULL, NULL, NULL, &scope);
    assert(!nt_rdr_target_inner(&node, &out, &pitch));

    const float invalid_steps[] = {0.0f, -1.0f, INFINITY, NAN};
    aiming = 1;
    for (size_t i = 0; i < sizeof invalid_steps / sizeof invalid_steps[0]; i++) {
        nt_rdr_write_float(camera, 0x16c, invalid_steps[i]);
        nt_rdr_write_float(camera, 0x440, 1.0f);
        nt_rdr_mouse_add(4.0f, -6.0f);
        nt_rdr_target_outer(camera, &node, &out, &scope);
        near(nt_rdr_read_float(camera, 0x440), 1.0f);
        assert(nt_rdr_target_inner(&node, &out, &pitch));
        near(pitch, -6.0f * default_k * 0.65f);
        nt_rdr_target_outer(NULL, NULL, NULL, &scope);
        assert(!nt_rdr_target_inner(&node, &out, &pitch));
    }
    aiming = 0;
}

static _Atomic int producers = 2;

static void *add_pixels(void *unused) {
    (void)unused;
    for (int i = 0; i < 2000; i++) nt_rdr_mouse_add(1.0f, 2.0f);
    atomic_fetch_sub(&producers, 1);
    return NULL;
}

static void test_atomic_pair(void) {
    pthread_t a, b;
    assert(!pthread_create(&a, NULL, add_pixels, NULL));
    assert(!pthread_create(&b, NULL, add_pixels, NULL));
    long total = 0;
    int pending;
    do {
        pending = atomic_load(&producers);
        RdrDelta delta;
        if (nt_rdr_take_mouse(camera, NT_RDR_ROAM, 0.0f, &delta)) {
            near(delta.pitch, -2.0f * delta.yaw);
            total += lroundf(-delta.yaw / default_k);
        }
    } while (pending);
    assert(!pthread_join(a, NULL));
    assert(!pthread_join(b, NULL));
    assert(total == 4000);
}

int main(void) {
    test_config_and_roam();
    test_cover();
    test_target();
    test_atomic_pair();
    puts("test_rdr_mouse: config, three camera paths, TLS and atomic raw pixels PASS");
    return 0;
}
