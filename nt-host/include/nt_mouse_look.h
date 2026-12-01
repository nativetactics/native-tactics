#pragma once

#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include "nt_game_title.h"

#define NT_MOUSE_LOOK_RECENTER_SECONDS 0.045

typedef struct {
    double sensitivity, deadzone;
} nt_mouse_look_config;

typedef struct {
    double x, y;
} nt_mouse_look_vector;

static inline int nt_mouse_look_allowed(const char *title_id, const char *look_env,
                                        const char *mario_env, int mario_bridge_active) {
    if (!look_env || strcmp(look_env, "1")) return 0;
    const int mario_title = nt_is_kingdom_battle(title_id) ||
                            (title_id && !strcmp(title_id, NT_SPARKS_TITLE_ID));
    return !(mario_title && (mario_bridge_active || (mario_env && !strcmp(mario_env, "1"))));
}

static inline double nt_mouse_look_parse_number(const char *text, double fallback) {
    if (!text || !*text) return fallback;
    char *end;
    double value = strtod(text, &end);
    return end != text && !*end && isfinite(value) ? value : fallback;
}

static inline nt_mouse_look_config nt_mouse_look_read_config(const char *sens, const char *deadzone) {
    const double gain = nt_mouse_look_parse_number(sens, 1.0);
    const double dz = nt_mouse_look_parse_number(deadzone, 0.12);
    return (nt_mouse_look_config){gain > 0.0 ? gain : 1.0, dz >= 0.0 && dz < 1.0 ? dz : 0.12};
}

static inline nt_mouse_look_vector nt_mouse_look_delta(nt_mouse_look_config config,
                                                       double dx, double dy) {
    const double magnitude = hypot(dx, dy);
    if (!(magnitude > 0.0) || !isfinite(magnitude)) return (nt_mouse_look_vector){0};
    /* 16 delta units at default sensitivity reach the edge of the stick circle.
       Reserve the inner radius for the game's dead zone and preserve direction. */
    const double input = fmin(1.0, (magnitude / 16.0) * config.sensitivity);
    if (input == 0.0) return (nt_mouse_look_vector){0};
    const double scale = 32767.0 * (config.deadzone + (1.0 - config.deadzone) * input);
    return (nt_mouse_look_vector){(dx / magnitude) * scale, (-dy / magnitude) * scale};
}

static inline void nt_mouse_look_sample(nt_mouse_look_vector motion, double idle_seconds,
                                        int32_t *rx, int32_t *ry) {
    const double gain = fmax(0.0, 1.0 - fmax(0.0, idle_seconds) / NT_MOUSE_LOOK_RECENTER_SECONDS);
    *rx = (int32_t)(motion.x * gain);
    *ry = (int32_t)(motion.y * gain);
}
