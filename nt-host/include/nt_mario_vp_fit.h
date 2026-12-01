/* Mario M5a 1440p viewport/scissor fit — pure decision helpers (shared by nvn_mtl.m + tests).
 * R48: full 16-char shader key; 4/3 only for dark quads or confirmed 1×1 tex (not unresolved/bright).
 * R50: 1×1 must come from a resolved Metal texture (pool fallback OK); gone/missing → 0×0, not stale reg.
 */
#pragma once
#include <math.h>
#include <string.h>
#include "nt_game_title.h"

enum { NT_MARIO_FIT_W = 1920, NT_MARIO_FIT_H = 1080 };
#define NT_MARIO_INTRO_FRAG_KEY "1053e39ee35d9816"

/* env_fit: -1 = unset (auto), 0 = off, 1 = on. game_is_mario: strcmp(DM_GAME_ID, title)==0. */
static inline int nt_mario_vp_fit_on(int env_fit, int game_is_mario, long tw, long th) {
    if (!game_is_mario || env_fit == 0) return 0;
    if (env_fit == 1) return 1;
    /* Auto: current target 2560×1440 (re-checked every draw). */
    return tw == 2560 && th == 1440;
}

static inline int nt_mario_vp_stretch_full(int fit_on, long tw, long th, int fit_w, int fit_h,
                                          float vpx, float vpy, float vpw, float vph) {
    return fit_on && tw > fit_w && th > fit_h
        && vpx == 0.f && vpy == 0.f && vpw == (float)fit_w && vph == (float)fit_h;
}

/* Geometry gate for shader 1053e39ee35d9816: origin (0,0), size ~fit_w×fit_h (+6.5). */
static inline int nt_mario_vp_intro_geom(int fit_on, int already_fitted, long tw, long th,
                                        int fit_w, int fit_h,
                                        float vpx, float vpy, float vpw, float vph,
                                        const char *frag_key,
                                        float qb0, float qb1, float qb2, float qb3) {
    if (!fit_on || already_fitted) return 0;
    /* R48/M6e: full 16-char key, allowing nxnative route-B suffix "_b" ("1053e39ee35d9816" or "1053e39ee35d9816_b"). */
    if (!frag_key || strncmp(frag_key, NT_MARIO_INTRO_FRAG_KEY, 16) != 0) return 0;
    if (frag_key[16] != '\0' && strcmp(frag_key + 16, "_b") != 0) return 0;
    if ((long)tw * fit_h != (long)th * fit_w || tw <= fit_w) return 0;
    if (!(vpx == 0.f && vpy == 0.f && vpw == (float)tw && vph == (float)th)) return 0;
    if (!(fabsf(qb0) < 0.5f && fabsf(qb1) < 0.5f)) return 0;
    if (!(qb2 >= fit_w - 0.5f && qb2 <= fit_w + 6.5f)) return 0;
    if (!(qb3 >= fit_h - 0.5f && qb3 <= fit_h + 6.5f)) return 0;
    return 1;
}

/* Dark vertex colour OR resolved Metal 1×1. Unresolved/missing (0,0) and >1×1 bright → no 4/3.
 * Caller must pass sizes from the resolved texture (tex_by_id / pool fallback), never a stale gone reg. */
static inline int nt_mario_vp_intro_dark_or_tiny(int is_dark, unsigned tex_w, unsigned tex_h) {
    return is_dark || (tex_w == 1 && tex_h == 1);
}

static inline int nt_mario_vp_scissor_expand(int fitted, int sc_x, int sc_y, int sc_w, int sc_h,
                                            int fit_w, int fit_h) {
    return fitted == 1 && sc_x == 0 && sc_y == 0 && sc_w == fit_w && sc_h == fit_h;
}
