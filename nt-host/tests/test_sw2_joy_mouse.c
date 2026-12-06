#include <assert.h>
#include <math.h>
#include <stdio.h>
#include "nt_sw2_joy_mouse.h"

int main(void) {
    /* Default enabled only for Stellar Blade; opt-in via env for other titles */
    assert(nt_sw2_joy_mouse_parse_env(NULL, "0400341027E14000") == 1);
    assert(nt_sw2_joy_mouse_parse_env("", "0400341027E14000") == 1);
    assert(nt_sw2_joy_mouse_parse_env("0", "0400341027E14000") == 0);
    assert(nt_sw2_joy_mouse_parse_env("off", "0400341027E14000") == 0);
    assert(nt_sw2_joy_mouse_parse_env(NULL, "01007820196A6000") == 0);
    assert(nt_sw2_joy_mouse_parse_env("1", "01007820196A6000") == 1);

    /* Sensitivity parsing & clamping */
    assert(fabsf(nt_sw2_joy_mouse_parse_sens(NULL) - 3.0f) < 1e-5f);
    assert(fabsf(nt_sw2_joy_mouse_parse_sens("bad") - 3.0f) < 1e-5f);
    assert(fabsf(nt_sw2_joy_mouse_parse_sens("0.01") - 0.1f) < 1e-5f);
    assert(fabsf(nt_sw2_joy_mouse_parse_sens("99.0") - 20.0f) < 1e-5f);
    assert(fabsf(nt_sw2_joy_mouse_parse_sens("4.5") - 4.5f) < 1e-5f);

    /* Subpixel accumulation & clamping */
    NtSw2JoyMouseAccum acc = {0};
    int32_t dx = 0, dy = 0;
    assert(nt_sw2_joy_mouse_step(&acc, 0.2, -0.2, 3.0f, &dx, &dy) == 0);
    assert(dx == 0 && dy == 0);
    assert(nt_sw2_joy_mouse_step(&acc, 0.2, -0.2, 3.0f, &dx, &dy) == 1);
    assert(dx == 1 && dy == -1);

    /* Large spike clamp */
    nt_sw2_joy_mouse_reset(&acc);
    assert(nt_sw2_joy_mouse_step(&acc, 5000.0, -5000.0, 3.0f, &dx, &dy) == 1);
    assert(dx == 2048 && dy == -2048);

    /* NaN safety */
    nt_sw2_joy_mouse_reset(&acc);
    assert(nt_sw2_joy_mouse_step(&acc, NAN, INFINITY, 3.0f, &dx, &dy) == 0);
    assert(dx == 0 && dy == 0);

    puts("test_sw2_joy_mouse: ALL PASS");
    return 0;
}
