#ifndef NT_SW2_JOY_MOUSE_H
#define NT_SW2_JOY_MOUSE_H

#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    double rem_x;
    double rem_y;
} NtSw2JoyMouseAccum;

static inline int nt_sw2_joy_mouse_default_for_game(const char *game_id) {
    return game_id && strcmp(game_id, "0400341027E14000") == 0;
}

static inline int nt_sw2_joy_mouse_parse_env(const char *env_val, const char *game_id) {
    if (!env_val || !env_val[0]) return nt_sw2_joy_mouse_default_for_game(game_id);
    if (!strcmp(env_val, "0") || !strcmp(env_val, "off") || !strcmp(env_val, "false")) return 0;
    return 1;
}

static inline float nt_sw2_joy_mouse_parse_sens(const char *env_val) {
    if (!env_val || !env_val[0]) return 3.0f;
    char *end = NULL;
    float v = strtof(env_val, &end);
    if (!end || end == env_val || !isfinite(v)) return 3.0f;
    if (v < 0.1f) return 0.1f;
    if (v > 20.0f) return 20.0f;
    return v;
}

static inline void nt_sw2_joy_mouse_reset(NtSw2JoyMouseAccum *acc) {
    if (!acc) return;
    acc->rem_x = 0.0;
    acc->rem_y = 0.0;
}

/* Convert AppKit pointer deltas (points) into Joy-Con 2 optical sensor counts
 * with subpixel carry and clamp to [-2048, +2048] per event. */
static inline int nt_sw2_joy_mouse_step(
    NtSw2JoyMouseAccum *acc,
    double dx_pts,
    double dy_pts,
    float sens,
    int32_t *out_dx,
    int32_t *out_dy) {
    if (!acc || !out_dx || !out_dy) return 0;
    if (!isfinite(dx_pts)) dx_pts = 0.0;
    if (!isfinite(dy_pts)) dy_pts = 0.0;
    if (!isfinite(sens) || sens < 0.1f) sens = 0.1f;
    if (sens > 20.0f) sens = 20.0f;

    double sx = acc->rem_x + dx_pts * (double)sens;
    double sy = acc->rem_y + dy_pts * (double)sens;
    double ix_d = trunc(sx);
    double iy_d = trunc(sy);
    acc->rem_x = sx - ix_d;
    acc->rem_y = sy - iy_d;

    if (ix_d > 2048.0) ix_d = 2048.0;
    else if (ix_d < -2048.0) ix_d = -2048.0;
    if (iy_d > 2048.0) iy_d = 2048.0;
    else if (iy_d < -2048.0) iy_d = -2048.0;

    *out_dx = (int32_t)ix_d;
    *out_dy = (int32_t)iy_d;
    return (*out_dx != 0 || *out_dy != 0);
}

#endif /* NT_SW2_JOY_MOUSE_H */
