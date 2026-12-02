/* RDR 1.0.7 MiniUI prompt icon replacement (Language Select & EULA/TOS/PP).
 * Matches the two 40x40 BC7 Switch icons from langselect.pkdswitch by their
 * exact 3072-byte mip0 FNV-1a hashes and synthesizes crisp 40x40 RGBA8 glyphs
 * for KBM (Enter / Mouse Scroll) and PlayStation (Blue Cross). */
#pragma once

#include "nt_rdr_prompts.h"
#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

enum {
    NT_RDR_MINIUI_ICON_W = 40,
    NT_RDR_MINIUI_ICON_H = 40,
    NT_RDR_MINIUI_BC7_FMT = 0x4du,
    NT_RDR_MINIUI_MIP0_BYTES = 3072u,
    NT_RDR_MINIUI_SELECT_HASH = 0x27d5f395u, /* Textures/switchSelect (A, 3072 B, mips=1) */
    NT_RDR_MINIUI_SCROLL_HASH = 0x6a6cdaf9u  /* Textures/switchAnalogue (R, 6144 B, mips=6) */
};

typedef enum {
    NT_RDR_MINIUI_ICON_NONE = 0,
    NT_RDR_MINIUI_ICON_KBM_ENTER = 1,
    NT_RDR_MINIUI_ICON_KBM_SCROLL = 2,
    NT_RDR_MINIUI_ICON_PS4_CROSS = 3
} NtRdrMiniUIIcon;

static inline uint32_t nt_rdr_miniui_fnv1a(const uint8_t *data, size_t len) {
    uint32_t h = 0x811c9dc5u;
    for (size_t i = 0; i < len; i++) {
        h ^= data[i];
        h *= 0x01000193u;
    }
    return h;
}

static inline NtRdrMiniUIIcon nt_rdr_miniui_match_icon(uint32_t w, uint32_t h, uint32_t fmt,
                                                       uint32_t target, const void *mem,
                                                       uint64_t size, NtRdrPromptMode mode) {
    if (w != NT_RDR_MINIUI_ICON_W || h != NT_RDR_MINIUI_ICON_H || fmt != NT_RDR_MINIUI_BC7_FMT ||
        target != 1u || !mem || size < NT_RDR_MINIUI_MIP0_BYTES)
        return NT_RDR_MINIUI_ICON_NONE;
    if (mode != NT_RDR_PROMPTS_KBM && mode != NT_RDR_PROMPTS_PS4)
        return NT_RDR_MINIUI_ICON_NONE;
    uint32_t hash = nt_rdr_miniui_fnv1a((const uint8_t *)mem, NT_RDR_MINIUI_MIP0_BYTES);
    if (hash == NT_RDR_MINIUI_SELECT_HASH)
        return mode == NT_RDR_PROMPTS_KBM ? NT_RDR_MINIUI_ICON_KBM_ENTER : NT_RDR_MINIUI_ICON_PS4_CROSS;
    if (hash == NT_RDR_MINIUI_SCROLL_HASH)
        return mode == NT_RDR_PROMPTS_KBM ? NT_RDR_MINIUI_ICON_KBM_SCROLL : NT_RDR_MINIUI_ICON_NONE;
    return NT_RDR_MINIUI_ICON_NONE;
}

static inline float nt_miniui_clamp01(float v) { return v < 0.0f ? 0.0f : (v > 1.0f ? 1.0f : v); }

static inline float nt_miniui_sd_round_box(float px, float py, float bx, float by, float r) {
    float qx = fabsf(px) - bx + r;
    float qy = fabsf(py) - by + r;
    float ox = qx > 0.0f ? qx : 0.0f;
    float oy = qy > 0.0f ? qy : 0.0f;
    float inside = qx > qy ? qx : qy;
    if (inside > 0.0f) inside = 0.0f;
    return hypotf(ox, oy) + inside - r;
}

static inline float nt_miniui_sd_segment(float px, float py, float ax, float ay, float bx, float by) {
    float pax = px - ax, pay = py - ay;
    float bax = bx - ax, bay = by - ay;
    float denom = bax * bax + bay * bay;
    float t = denom > 0.0f ? nt_miniui_clamp01((pax * bax + pay * bay) / denom) : 0.0f;
    return hypotf(pax - bax * t, pay - bay * t);
}

static inline void nt_miniui_blend(float *dst, float r, float g, float b, float a) {
    a = nt_miniui_clamp01(a);
    if (a <= 0.0f) return;
    float out_a = a + dst[3] * (1.0f - a);
    if (out_a > 0.0f) {
        dst[0] = (r * a + dst[0] * dst[3] * (1.0f - a)) / out_a;
        dst[1] = (g * a + dst[1] * dst[3] * (1.0f - a)) / out_a;
        dst[2] = (b * a + dst[2] * dst[3] * (1.0f - a)) / out_a;
        dst[3] = out_a;
    }
}

static inline void nt_rdr_miniui_render_rgba(NtRdrMiniUIIcon icon, uint8_t *out_rgba) {
    if (!out_rgba) return;
    memset(out_rgba, 0, NT_RDR_MINIUI_ICON_W * NT_RDR_MINIUI_ICON_H * 4u);
    if (icon == NT_RDR_MINIUI_ICON_NONE) return;

    for (int y = 0; y < NT_RDR_MINIUI_ICON_H; y++) {
        for (int x = 0; x < NT_RDR_MINIUI_ICON_W; x++) {
            float px = ((float)x + 0.5f) - 20.0f;
            float py = ((float)y + 0.5f) - 20.0f;
            float col[4] = {0.0f, 0.0f, 0.0f, 0.0f};

            if (icon == NT_RDR_MINIUI_ICON_KBM_ENTER) {
                /* Crisp dark rounded keycap with light border and white Return arrow */
                float d_cap = nt_miniui_sd_round_box(px, py, 16.5f, 15.0f, 5.5f);
                nt_miniui_blend(col, 0.09f, 0.09f, 0.09f, nt_miniui_clamp01(0.5f - d_cap) * 0.94f);
                float d_rim = fabsf(d_cap + 1.0f) - 1.15f;
                nt_miniui_blend(col, 0.86f, 0.86f, 0.86f, nt_miniui_clamp01(0.5f - d_rim));
                /* Return arrow: vertical stem (8.5, -5.5 -> 8.5, 2.5), horizontal bar (8.5, 2.5 -> -7.5, 2.5), head */
                float d1 = nt_miniui_sd_segment(px, py, 8.0f, -6.0f, 8.0f, 2.5f);
                float d2 = nt_miniui_sd_segment(px, py, 8.0f, 2.5f, -7.5f, 2.5f);
                float d3 = nt_miniui_sd_segment(px, py, -8.0f, 2.5f, -2.5f, -3.0f);
                float d4 = nt_miniui_sd_segment(px, py, -8.0f, 2.5f, -2.5f, 8.0f);
                float d_sym = fminf(fminf(d1, d2), fminf(d3, d4)) - 1.75f;
                nt_miniui_blend(col, 0.98f, 0.98f, 0.98f, nt_miniui_clamp01(0.5f - d_sym));
            } else if (icon == NT_RDR_MINIUI_ICON_KBM_SCROLL) {
                /* Mouse outline with highlighted scroll wheel + up/down arrows */
                float d_body = nt_miniui_sd_round_box(px, py, 11.5f, 16.0f, 10.5f);
                nt_miniui_blend(col, 0.09f, 0.09f, 0.09f, nt_miniui_clamp01(0.5f - d_body) * 0.94f);
                float d_rim = fabsf(d_body + 1.0f) - 1.25f;
                nt_miniui_blend(col, 0.86f, 0.86f, 0.86f, nt_miniui_clamp01(0.5f - d_rim));
                /* Subtle center button divider line */
                float d_div = nt_miniui_sd_segment(px, py, -9.5f, -1.5f, 9.5f, -1.5f) - 0.65f;
                nt_miniui_blend(col, 0.55f, 0.55f, 0.55f, nt_miniui_clamp01(0.5f - d_div));
                /* Bright scroll wheel pill */
                float d_whl = nt_miniui_sd_round_box(px, py + 4.5f, 2.4f, 4.6f, 2.2f);
                nt_miniui_blend(col, 0.98f, 0.98f, 0.98f, nt_miniui_clamp01(0.5f - d_whl));
                /* Up / down scroll chevrons below divider */
                float du1 = nt_miniui_sd_segment(px, py, 0.0f, 3.0f, -3.5f, 6.2f);
                float du2 = nt_miniui_sd_segment(px, py, 0.0f, 3.0f, 3.5f, 6.2f);
                float dd1 = nt_miniui_sd_segment(px, py, 0.0f, 11.8f, -3.5f, 8.6f);
                float dd2 = nt_miniui_sd_segment(px, py, 0.0f, 11.8f, 3.5f, 8.6f);
                float d_arr = fminf(fminf(du1, du2), fminf(dd1, dd2)) - 1.15f;
                nt_miniui_blend(col, 0.96f, 0.96f, 0.96f, nt_miniui_clamp01(0.5f - d_arr));
            } else if (icon == NT_RDR_MINIUI_ICON_PS4_CROSS) {
                /* PlayStation dark circle button with crisp PlayStation Blue Cross */
                float d_cir = hypotf(px, py) - 16.5f;
                nt_miniui_blend(col, 0.11f, 0.11f, 0.12f, nt_miniui_clamp01(0.5f - d_cir) * 0.95f);
                float d_rim = fabsf(d_cir + 1.0f) - 1.05f;
                nt_miniui_blend(col, 0.45f, 0.45f, 0.48f, nt_miniui_clamp01(0.5f - d_rim));
                float d1 = nt_miniui_sd_segment(px, py, -7.8f, -7.8f, 7.8f, 7.8f);
                float d2 = nt_miniui_sd_segment(px, py, -7.8f, 7.8f, 7.8f, -7.8f);
                float d_x = fminf(d1, d2) - 1.85f;
                nt_miniui_blend(col, 0.49f, 0.67f, 0.93f, nt_miniui_clamp01(0.5f - d_x));
            }

            size_t idx = ((size_t)y * NT_RDR_MINIUI_ICON_W + (size_t)x) * 4u;
            out_rgba[idx + 0] = (uint8_t)lroundf(nt_miniui_clamp01(col[0]) * 255.0f);
            out_rgba[idx + 1] = (uint8_t)lroundf(nt_miniui_clamp01(col[1]) * 255.0f);
            out_rgba[idx + 2] = (uint8_t)lroundf(nt_miniui_clamp01(col[2]) * 255.0f);
            out_rgba[idx + 3] = (uint8_t)lroundf(nt_miniui_clamp01(col[3]) * 255.0f);
        }
    }
}

static inline void nt_rdr_miniui_downsample_2x(const uint8_t *src, uint32_t sw, uint32_t sh,
                                               uint8_t *dst, uint32_t *out_w, uint32_t *out_h) {
    uint32_t dw = sw > 1u ? sw / 2u : 1u;
    uint32_t dh = sh > 1u ? sh / 2u : 1u;
    for (uint32_t y = 0; y < dh; y++) {
        for (uint32_t x = 0; x < dw; x++) {
            uint32_t sx0 = x * 2u, sy0 = y * 2u;
            uint32_t sx1 = (sx0 + 1u < sw) ? (sx0 + 1u) : sx0;
            uint32_t sy1 = (sy0 + 1u < sh) ? (sy0 + 1u) : sy0;
            const uint8_t *p00 = src + ((size_t)sy0 * sw + sx0) * 4u;
            const uint8_t *p10 = src + ((size_t)sy0 * sw + sx1) * 4u;
            const uint8_t *p01 = src + ((size_t)sy1 * sw + sx0) * 4u;
            const uint8_t *p11 = src + ((size_t)sy1 * sw + sx1) * 4u;
            uint8_t *o = dst + ((size_t)y * dw + x) * 4u;
            for (int c = 0; c < 4; c++)
                o[c] = (uint8_t)((p00[c] + p10[c] + p01[c] + p11[c] + 2u) / 4u);
        }
    }
    if (out_w) *out_w = dw;
    if (out_h) *out_h = dh;
}
