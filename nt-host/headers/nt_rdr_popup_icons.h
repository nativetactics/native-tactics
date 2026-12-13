/* Host-side RGBA8 icon replacement for RDR Switch 1.0.7 Flash popup.wsf prompts
 * (Pause Menu, World Map, Satchel, HUD UIPromptStrip).
 *
 * Matches the 10 dedicated prompts_SWITCH DXT5 (BC3, fmt=0x44, levels=1) mip0
 * textures by exact dimensions (80x80 / 64x64) and FNV-1a-32 hash of the
 * deswizzled BC3 payload, and synthesizes crisp anti-aliased RGBA8 icons for
 * KBM (both DM_RDR_PC_KEYS=1 and default front_mac.m key_bit layouts) and PS4
 * (matching pad_apple.h positional GameController mapping: A=Circle, B=Cross,
 * X=Triangle, Y=Square). Switch mode renders the original decoded BC3 pixels,
 * enabling instant live switching in DM_RDR_PROMPTS=auto without cache stalls. */
#pragma once

#include "nt_rdr_prompts.h"
#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define NT_RDR_POPUP_NVN_FMT_BC3 0x44u
#define NT_RDR_POPUP_NVN_TARGET_2D 1

/* Exact FNV-1a-32 hashes of deswizzled BC3 mip0 payloads from RDR 1.0.7 popup.wsf. */
#define NT_RDR_POPUP_HASH_A          0xf254b326u /* 80x80 Switch A  (DM_BTN_A) */
#define NT_RDR_POPUP_HASH_B          0x3231405bu /* 80x80 Switch B  (DM_BTN_B) */
#define NT_RDR_POPUP_HASH_X          0x76dfd323u /* 80x80 Switch X  (DM_BTN_X) */
#define NT_RDR_POPUP_HASH_Y          0x790f6be8u /* 80x80 Switch Y  (DM_BTN_Y) */
#define NT_RDR_POPUP_HASH_L          0x6f6dd104u /* 80x80 Switch L  (DM_BTN_L) */
#define NT_RDR_POPUP_HASH_R          0xa177b5ceu /* 80x80 Switch R  (DM_BTN_R) */
#define NT_RDR_POPUP_HASH_ZL         0x648e340fu /* 80x80 Switch ZL (DM_BTN_ZL) */
#define NT_RDR_POPUP_HASH_ZR         0x7889b22bu /* 80x80 Switch ZR (DM_BTN_ZR) */
#define NT_RDR_POPUP_HASH_LSTICK_BG  0x7929db52u /* 80x80 Switch Stick Base Circle */
#define NT_RDR_POPUP_HASH_LSTICK_L   0x4f402c90u /* 64x64 Switch Left Stick 'L' label */

typedef enum {
    NT_RDR_POPUP_ICON_NONE = 0,
    /* KBM (PC keycaps: DM_RDR_PC_KEYS=1) */
    NT_RDR_POPUP_ICON_KBM_ENTER,
    NT_RDR_POPUP_ICON_KBM_ESC,
    NT_RDR_POPUP_ICON_KBM_E,
    NT_RDR_POPUP_ICON_KBM_SPC,
    NT_RDR_POPUP_ICON_KBM_TAB,
    NT_RDR_POPUP_ICON_KBM_Q,
    NT_RDR_POPUP_ICON_KBM_Z,
    NT_RDR_POPUP_ICON_KBM_X,
    /* KBM (default front_mac.m key_bit layout when DM_RDR_PC_KEYS=0) */
    NT_RDR_POPUP_ICON_KBM_J,
    NT_RDR_POPUP_ICON_KBM_K,
    NT_RDR_POPUP_ICON_KBM_U,
    NT_RDR_POPUP_ICON_KBM_I,
    NT_RDR_POPUP_ICON_KBM_C,
    /* KBM shared stick plate + WASD */
    NT_RDR_POPUP_ICON_KBM_STICK_BG,
    NT_RDR_POPUP_ICON_KBM_WASD,
    /* PS4 (PlayStation prompts, positional pad_apple.h mapping) */
    NT_RDR_POPUP_ICON_PS4_CROSS,
    NT_RDR_POPUP_ICON_PS4_CIRCLE,
    NT_RDR_POPUP_ICON_PS4_SQUARE,
    NT_RDR_POPUP_ICON_PS4_TRIANGLE,
    NT_RDR_POPUP_ICON_PS4_L1,
    NT_RDR_POPUP_ICON_PS4_R1,
    NT_RDR_POPUP_ICON_PS4_L2,
    NT_RDR_POPUP_ICON_PS4_R2,
} NtRdrPopupIcon;

static inline uint32_t nt_rdr_popup_fnv1a(const uint8_t *data, size_t len) {
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < len; i++) {
        h ^= data[i];
        h *= 16777619u;
    }
    return h;
}

static inline bool nt_rdr_popup_is_candidate(uint32_t w, uint32_t h, uint32_t fmt, int target, uint32_t levels) {
    if (target != NT_RDR_POPUP_NVN_TARGET_2D || fmt != NT_RDR_POPUP_NVN_FMT_BC3 || levels != 1u) return false;
    return (w == 80u && h == 80u) || (w == 64u && h == 64u);
}

static inline bool nt_rdr_popup_is_known_hash(uint32_t w, uint32_t h, uint32_t hash) {
    if (w == 80u && h == 80u) {
        switch (hash) {
            case NT_RDR_POPUP_HASH_A:
            case NT_RDR_POPUP_HASH_B:
            case NT_RDR_POPUP_HASH_X:
            case NT_RDR_POPUP_HASH_Y:
            case NT_RDR_POPUP_HASH_L:
            case NT_RDR_POPUP_HASH_R:
            case NT_RDR_POPUP_HASH_ZL:
            case NT_RDR_POPUP_HASH_ZR:
            case NT_RDR_POPUP_HASH_LSTICK_BG:
                return true;
            default:
                return false;
        }
    }
    return w == 64u && h == 64u && hash == NT_RDR_POPUP_HASH_LSTICK_L;
}

static inline NtRdrPopupIcon nt_rdr_popup_match_hash(uint32_t w, uint32_t h, uint32_t hash,
                                                     NtRdrPromptMode mode, bool pc_keys) {
    if (mode != NT_RDR_PROMPTS_KBM && mode != NT_RDR_PROMPTS_PS4) return NT_RDR_POPUP_ICON_NONE;
    if (w == 80u && h == 80u) {
        if (mode == NT_RDR_PROMPTS_KBM) {
            if (pc_keys) {
                switch (hash) {
                    case NT_RDR_POPUP_HASH_A:         return NT_RDR_POPUP_ICON_KBM_ENTER;
                    case NT_RDR_POPUP_HASH_B:         return NT_RDR_POPUP_ICON_KBM_ESC;
                    case NT_RDR_POPUP_HASH_X:         return NT_RDR_POPUP_ICON_KBM_E;
                    case NT_RDR_POPUP_HASH_Y:         return NT_RDR_POPUP_ICON_KBM_SPC;
                    case NT_RDR_POPUP_HASH_L:         return NT_RDR_POPUP_ICON_KBM_TAB;
                    case NT_RDR_POPUP_HASH_R:         return NT_RDR_POPUP_ICON_KBM_Q;
                    case NT_RDR_POPUP_HASH_ZL:        return NT_RDR_POPUP_ICON_KBM_Z;
                    case NT_RDR_POPUP_HASH_ZR:        return NT_RDR_POPUP_ICON_KBM_X;
                    case NT_RDR_POPUP_HASH_LSTICK_BG: return NT_RDR_POPUP_ICON_KBM_STICK_BG;
                    default: return NT_RDR_POPUP_ICON_NONE;
                }
            }
            /* Default front_mac.m key_bit() layout: J/K/U/I -> A/B/X/Y, Q/E/Z/C -> L/R/ZL/ZR. */
            switch (hash) {
                case NT_RDR_POPUP_HASH_A:         return NT_RDR_POPUP_ICON_KBM_J;
                case NT_RDR_POPUP_HASH_B:         return NT_RDR_POPUP_ICON_KBM_K;
                case NT_RDR_POPUP_HASH_X:         return NT_RDR_POPUP_ICON_KBM_U;
                case NT_RDR_POPUP_HASH_Y:         return NT_RDR_POPUP_ICON_KBM_I;
                case NT_RDR_POPUP_HASH_L:         return NT_RDR_POPUP_ICON_KBM_Q;
                case NT_RDR_POPUP_HASH_R:         return NT_RDR_POPUP_ICON_KBM_E;
                case NT_RDR_POPUP_HASH_ZL:        return NT_RDR_POPUP_ICON_KBM_Z;
                case NT_RDR_POPUP_HASH_ZR:        return NT_RDR_POPUP_ICON_KBM_C;
                case NT_RDR_POPUP_HASH_LSTICK_BG: return NT_RDR_POPUP_ICON_KBM_STICK_BG;
                default: return NT_RDR_POPUP_ICON_NONE;
            }
        }
        /* pad_apple.h maps DualSense/DualShock face buttons by position:
         * Right (Circle) -> DM_BTN_A, Bottom (Cross) -> DM_BTN_B,
         * Top (Triangle) -> DM_BTN_X, Left (Square) -> DM_BTN_Y. */
        switch (hash) {
            case NT_RDR_POPUP_HASH_A:  return NT_RDR_POPUP_ICON_PS4_CIRCLE;
            case NT_RDR_POPUP_HASH_B:  return NT_RDR_POPUP_ICON_PS4_CROSS;
            case NT_RDR_POPUP_HASH_X:  return NT_RDR_POPUP_ICON_PS4_TRIANGLE;
            case NT_RDR_POPUP_HASH_Y:  return NT_RDR_POPUP_ICON_PS4_SQUARE;
            case NT_RDR_POPUP_HASH_L:  return NT_RDR_POPUP_ICON_PS4_L1;
            case NT_RDR_POPUP_HASH_R:  return NT_RDR_POPUP_ICON_PS4_R1;
            case NT_RDR_POPUP_HASH_ZL: return NT_RDR_POPUP_ICON_PS4_L2;
            case NT_RDR_POPUP_HASH_ZR: return NT_RDR_POPUP_ICON_PS4_R2;
            default: return NT_RDR_POPUP_ICON_NONE;
        }
    }
    if (w == 64u && h == 64u && mode == NT_RDR_PROMPTS_KBM && hash == NT_RDR_POPUP_HASH_LSTICK_L)
        return NT_RDR_POPUP_ICON_KBM_WASD;
    return NT_RDR_POPUP_ICON_NONE;
}

static inline uint32_t nt_rdr_popup_confirm_hash(uint32_t hash, bool ps_confirm) {
    if (!ps_confirm) return hash;
    if (hash == NT_RDR_POPUP_HASH_A) return NT_RDR_POPUP_HASH_B;
    if (hash == NT_RDR_POPUP_HASH_B) return NT_RDR_POPUP_HASH_A;
    return hash;
}

/* Decode linear DXT5 (BC3) mip0 into RGBA8 so Switch mode (and live Switch<->KBM/PS4 switches)
 * can repaint the original Switch icon pixels into the same shared MTLTexture. */
static inline void nt_rdr_popup_decode_bc3_rgba(const uint8_t *bc3, uint32_t w, uint32_t h, uint8_t *rgba) {
    const uint32_t bw = w / 4u, bh = h / 4u;
    for (uint32_t by = 0; by < bh; by++) {
        for (uint32_t bx = 0; bx < bw; bx++) {
            const uint8_t *blk = bc3 + ((size_t)by * bw + bx) * 16u;
            uint8_t a[8];
            a[0] = blk[0];
            a[1] = blk[1];
            if (a[0] > a[1]) {
                for (unsigned i = 0; i < 6u; i++) a[2u + i] = (uint8_t)(((6u - i) * a[0] + (1u + i) * a[1]) / 7u);
            } else {
                for (unsigned i = 0; i < 4u; i++) a[2u + i] = (uint8_t)(((4u - i) * a[0] + (1u + i) * a[1]) / 5u);
                a[6] = 0u;
                a[7] = 255u;
            }
            uint64_t abits = 0;
            for (unsigned i = 0; i < 6u; i++) abits |= ((uint64_t)blk[2u + i]) << (8u * i);

            uint16_t c0 = (uint16_t)blk[8] | ((uint16_t)blk[9] << 8);
            uint16_t c1 = (uint16_t)blk[10] | ((uint16_t)blk[11] << 8);
            uint32_t cbits = (uint32_t)blk[12] | ((uint32_t)blk[13] << 8) |
                             ((uint32_t)blk[14] << 16) | ((uint32_t)blk[15] << 24);
            uint8_t col[4][3];
            col[0][0] = (uint8_t)(((c0 >> 11) & 31u) * 255u / 31u);
            col[0][1] = (uint8_t)(((c0 >> 5) & 63u) * 255u / 63u);
            col[0][2] = (uint8_t)((c0 & 31u) * 255u / 31u);
            col[1][0] = (uint8_t)(((c1 >> 11) & 31u) * 255u / 31u);
            col[1][1] = (uint8_t)(((c1 >> 5) & 63u) * 255u / 63u);
            col[1][2] = (uint8_t)((c1 & 31u) * 255u / 31u);
            for (unsigned ch = 0; ch < 3u; ch++) {
                col[2][ch] = (uint8_t)((2u * col[0][ch] + col[1][ch]) / 3u);
                col[3][ch] = (uint8_t)((col[0][ch] + 2u * col[1][ch]) / 3u);
            }
            for (uint32_t py = 0; py < 4u; py++) {
                for (uint32_t px = 0; px < 4u; px++) {
                    unsigned idx = py * 4u + px;
                    unsigned ai = (unsigned)((abits >> (3u * idx)) & 7u);
                    unsigned ci = (cbits >> (2u * idx)) & 3u;
                    size_t dst = ((size_t)(by * 4u + py) * w + (bx * 4u + px)) * 4u;
                    rgba[dst + 0] = col[ci][0];
                    rgba[dst + 1] = col[ci][1];
                    rgba[dst + 2] = col[ci][2];
                    rgba[dst + 3] = a[ai];
                }
            }
        }
    }
}

static inline float nt_popup_sd_rbox(float px, float py, float bx, float by, float r) {
    float qx = fabsf(px) - bx + r;
    float qy = fabsf(py) - by + r;
    float ox = qx > 0.0f ? qx : 0.0f;
    float oy = qy > 0.0f ? qy : 0.0f;
    float m = qx > qy ? qx : qy;
    return sqrtf(ox * ox + oy * oy) + (m < 0.0f ? m : 0.0f) - r;
}

static inline float nt_popup_sd_seg(float px, float py, float ax, float ay, float bx, float by) {
    float pax = px - ax, pay = py - ay;
    float bax = bx - ax, bay = by - ay;
    float denom = bax * bax + bay * bay;
    float h = denom > 1e-6f ? (pax * bax + pay * bay) / denom : 0.0f;
    if (h < 0.0f) h = 0.0f;
    if (h > 1.0f) h = 1.0f;
    float dx = pax - bax * h, dy = pay - bay * h;
    return sqrtf(dx * dx + dy * dy);
}

static inline float nt_popup_cov(float d, float aa) {
    float t = (aa - d) / (2.0f * aa);
    if (t < 0.0f) return 0.0f;
    if (t > 1.0f) return 1.0f;
    return t * t * (3.0f - 2.0f * t);
}

static inline void nt_popup_blend(float *r, float *g, float *b, float *a,
                                  float sr, float sg, float sb, float sa) {
    float out_a = sa + (*a) * (1.0f - sa);
    if (out_a > 1e-6f) {
        *r = (sr * sa + (*r) * (*a) * (1.0f - sa)) / out_a;
        *g = (sg * sa + (*g) * (*a) * (1.0f - sa)) / out_a;
        *b = (sb * sa + (*b) * (*a) * (1.0f - sa)) / out_a;
    }
    *a = out_a;
}

/* Crisp 5x7 uppercase bitmap font for compact keycap labels. */
static inline bool nt_popup_glyph_bit(char ch, int gx, int gy) {
    if (gx < 0 || gx >= 5 || gy < 0 || gy >= 7) return false;
    static const struct { char c; uint8_t rows[7]; } font[] = {
        {'A', {0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11}},
        {'B', {0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E}},
        {'C', {0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E}},
        {'D', {0x1E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1E}},
        {'E', {0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F}},
        {'I', {0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E}},
        {'J', {0x07, 0x02, 0x02, 0x02, 0x12, 0x12, 0x0C}},
        {'K', {0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11}},
        {'L', {0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F}},
        {'P', {0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10}},
        {'Q', {0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D}},
        {'R', {0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11}},
        {'S', {0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E}},
        {'T', {0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04}},
        {'U', {0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E}},
        {'W', {0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11}},
        {'X', {0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11}},
        {'Z', {0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F}},
        {'1', {0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E}},
        {'2', {0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F}},
    };
    for (size_t i = 0; i < sizeof font / sizeof font[0]; i++) {
        if (font[i].c == ch) return ((font[i].rows[gy] >> (4 - gx)) & 1) != 0;
    }
    return false;
}

static inline float nt_popup_text_cov(float x, float y, const char *s, float cx, float cy, float cell) {
    size_t len = strlen(s);
    if (!len) return 0.0f;
    float total_w = (float)(len * 6u - 1u) * cell;
    float total_h = 7.0f * cell;
    float lx = (x - (cx - total_w * 0.5f)) / cell;
    float ly = (y - (cy - total_h * 0.5f)) / cell;
    if (lx < -0.5f || ly < -0.5f || lx >= (float)(len * 6u) || ly >= 7.5f) return 0.0f;
    float hits = 0.0f;
    static const float off[2] = {-0.25f, 0.25f};
    for (int sy = 0; sy < 2; sy++) {
        for (int sx = 0; sx < 2; sx++) {
            int fx = (int)floorf(lx + off[sx]);
            int fy = (int)floorf(ly + off[sy]);
            if (fx >= 0 && fy >= 0 && fy < 7) {
                size_t ci = (size_t)(fx / 6);
                int gx = fx % 6;
                if (ci < len && gx < 5 && nt_popup_glyph_bit(s[ci], gx, fy)) hits += 0.25f;
            }
        }
    }
    return hits;
}

/* Render a popup prompt icon into w*h*4 RGBA8 bytes (w=h=80 or w=h=64). */
static inline void nt_rdr_popup_render_rgba(NtRdrPopupIcon icon, uint32_t w, uint32_t h, uint8_t *rgba) {
    memset(rgba, 0, (size_t)w * h * 4u);
    if (icon == NT_RDR_POPUP_ICON_NONE) return;
    const float cx = (float)w * 0.5f;
    const float cy = (float)h * 0.5f;

    for (uint32_t py = 0; py < h; py++) {
        for (uint32_t px = 0; px < w; px++) {
            float x = (float)px + 0.5f;
            float y = (float)py + 0.5f;
            float dx = x - cx, dy = y - cy;
            float r = 0.0f, g = 0.0f, b = 0.0f, a = 0.0f;

            switch (icon) {
                case NT_RDR_POPUP_ICON_KBM_ENTER:
                case NT_RDR_POPUP_ICON_KBM_ESC:
                case NT_RDR_POPUP_ICON_KBM_E:
                case NT_RDR_POPUP_ICON_KBM_SPC:
                case NT_RDR_POPUP_ICON_KBM_TAB:
                case NT_RDR_POPUP_ICON_KBM_Q:
                case NT_RDR_POPUP_ICON_KBM_Z:
                case NT_RDR_POPUP_ICON_KBM_X:
                case NT_RDR_POPUP_ICON_KBM_J:
                case NT_RDR_POPUP_ICON_KBM_K:
                case NT_RDR_POPUP_ICON_KBM_U:
                case NT_RDR_POPUP_ICON_KBM_I:
                case NT_RDR_POPUP_ICON_KBM_C:
                case NT_RDR_POPUP_ICON_KBM_STICK_BG: {
                    bool wide = (icon == NT_RDR_POPUP_ICON_KBM_ESC || icon == NT_RDR_POPUP_ICON_KBM_SPC ||
                                 icon == NT_RDR_POPUP_ICON_KBM_TAB);
                    float bx = wide ? 34.0f : 30.0f;
                    float by = wide ? 24.0f : 30.0f;
                    float d_out = nt_popup_sd_rbox(dx, dy, bx, by, 9.0f);
                    float d_in  = nt_popup_sd_rbox(dx, dy, bx - 3.0f, by - 3.0f, 6.5f);
                    nt_popup_blend(&r, &g, &b, &a, 0.06f, 0.06f, 0.06f, nt_popup_cov(d_out - 2.0f, 1.0f) * 0.90f);
                    nt_popup_blend(&r, &g, &b, &a, 0.88f, 0.88f, 0.88f, nt_popup_cov(d_out, 0.9f));
                    nt_popup_blend(&r, &g, &b, &a, 0.22f, 0.22f, 0.22f, nt_popup_cov(d_in, 0.9f));

                    if (icon == NT_RDR_POPUP_ICON_KBM_ENTER) {
                        float d1 = nt_popup_sd_seg(dx, dy, 12.0f, -11.0f, 12.0f, 5.0f);
                        float d2 = nt_popup_sd_seg(dx, dy, 12.0f, 5.0f, -12.0f, 5.0f);
                        float d3 = nt_popup_sd_seg(dx, dy, -12.0f, 5.0f, -3.5f, -3.5f);
                        float d4 = nt_popup_sd_seg(dx, dy, -12.0f, 5.0f, -3.5f, 13.5f);
                        float dm = d1 < d2 ? d1 : d2;
                        if (d3 < dm) dm = d3;
                        if (d4 < dm) dm = d4;
                        nt_popup_blend(&r, &g, &b, &a, 0.98f, 0.98f, 0.98f, nt_popup_cov(dm - 2.8f, 0.9f));
                    } else if (icon == NT_RDR_POPUP_ICON_KBM_ESC) {
                        nt_popup_blend(&r, &g, &b, &a, 0.98f, 0.98f, 0.98f, nt_popup_text_cov(x, y, "ESC", cx, cy, 3.0f));
                    } else if (icon == NT_RDR_POPUP_ICON_KBM_SPC) {
                        nt_popup_blend(&r, &g, &b, &a, 0.98f, 0.98f, 0.98f, nt_popup_text_cov(x, y, "SPC", cx, cy, 3.0f));
                    } else if (icon == NT_RDR_POPUP_ICON_KBM_TAB) {
                        nt_popup_blend(&r, &g, &b, &a, 0.98f, 0.98f, 0.98f, nt_popup_text_cov(x, y, "TAB", cx, cy, 3.0f));
                    } else if (icon != NT_RDR_POPUP_ICON_KBM_STICK_BG) {
                        const char *lbl = icon == NT_RDR_POPUP_ICON_KBM_E ? "E" :
                                          icon == NT_RDR_POPUP_ICON_KBM_Q ? "Q" :
                                          icon == NT_RDR_POPUP_ICON_KBM_Z ? "Z" :
                                          icon == NT_RDR_POPUP_ICON_KBM_X ? "X" :
                                          icon == NT_RDR_POPUP_ICON_KBM_J ? "J" :
                                          icon == NT_RDR_POPUP_ICON_KBM_K ? "K" :
                                          icon == NT_RDR_POPUP_ICON_KBM_U ? "U" :
                                          icon == NT_RDR_POPUP_ICON_KBM_I ? "I" : "C";
                        nt_popup_blend(&r, &g, &b, &a, 0.98f, 0.98f, 0.98f, nt_popup_text_cov(x, y, lbl, cx, cy, 5.0f));
                    }
                    break;
                }

                case NT_RDR_POPUP_ICON_KBM_WASD: {
                    float c1 = nt_popup_text_cov(x, y, "W", cx, cy - 11.0f, 2.4f);
                    float c2 = nt_popup_text_cov(x, y, "ASD", cx, cy + 10.0f, 2.2f);
                    float c = c1 > c2 ? c1 : c2;
                    nt_popup_blend(&r, &g, &b, &a, 0.98f, 0.98f, 0.98f, c);
                    break;
                }

                case NT_RDR_POPUP_ICON_PS4_CROSS:
                case NT_RDR_POPUP_ICON_PS4_CIRCLE:
                case NT_RDR_POPUP_ICON_PS4_SQUARE:
                case NT_RDR_POPUP_ICON_PS4_TRIANGLE: {
                    float dist = sqrtf(dx * dx + dy * dy);
                    nt_popup_blend(&r, &g, &b, &a, 0.05f, 0.05f, 0.05f, nt_popup_cov(dist - 34.0f, 1.0f) * 0.95f);
                    nt_popup_blend(&r, &g, &b, &a, 0.28f, 0.28f, 0.30f, nt_popup_cov(dist - 31.0f, 0.9f));
                    if (icon == NT_RDR_POPUP_ICON_PS4_CROSS) {
                        float d1 = nt_popup_sd_seg(dx, dy, -14.5f, -14.5f, 14.5f, 14.5f);
                        float d2 = nt_popup_sd_seg(dx, dy, 14.5f, -14.5f, -14.5f, 14.5f);
                        float dm = d1 < d2 ? d1 : d2;
                        nt_popup_blend(&r, &g, &b, &a, 0.45f, 0.67f, 0.98f, nt_popup_cov(dm - 3.4f, 0.9f));
                    } else if (icon == NT_RDR_POPUP_ICON_PS4_CIRCLE) {
                        float dm = fabsf(dist - 15.5f);
                        nt_popup_blend(&r, &g, &b, &a, 0.96f, 0.42f, 0.40f, nt_popup_cov(dm - 3.2f, 0.9f));
                    } else if (icon == NT_RDR_POPUP_ICON_PS4_SQUARE) {
                        float dm = fabsf(nt_popup_sd_rbox(dx, dy, 14.0f, 14.0f, 1.0f));
                        nt_popup_blend(&r, &g, &b, &a, 0.90f, 0.56f, 0.82f, nt_popup_cov(dm - 3.0f, 0.9f));
                    } else {
                        float d1 = nt_popup_sd_seg(dx, dy, 0.0f, -16.5f, 15.5f, 12.5f);
                        float d2 = nt_popup_sd_seg(dx, dy, 15.5f, 12.5f, -15.5f, 12.5f);
                        float d3 = nt_popup_sd_seg(dx, dy, -15.5f, 12.5f, 0.0f, -16.5f);
                        float dm = d1 < d2 ? d1 : d2;
                        if (d3 < dm) dm = d3;
                        nt_popup_blend(&r, &g, &b, &a, 0.34f, 0.88f, 0.68f, nt_popup_cov(dm - 3.0f, 0.9f));
                    }
                    break;
                }

                case NT_RDR_POPUP_ICON_PS4_L1:
                case NT_RDR_POPUP_ICON_PS4_R1:
                case NT_RDR_POPUP_ICON_PS4_L2:
                case NT_RDR_POPUP_ICON_PS4_R2: {
                    bool trigger = (icon == NT_RDR_POPUP_ICON_PS4_L2 || icon == NT_RDR_POPUP_ICON_PS4_R2);
                    float d_out = nt_popup_sd_rbox(dx, dy, 33.0f, trigger ? 26.0f : 21.0f, trigger ? 11.0f : 9.0f);
                    float d_in  = nt_popup_sd_rbox(dx, dy, 30.0f, trigger ? 23.0f : 18.0f, trigger ? 8.5f : 6.5f);
                    nt_popup_blend(&r, &g, &b, &a, 0.05f, 0.05f, 0.05f, nt_popup_cov(d_out - 2.0f, 1.0f) * 0.92f);
                    nt_popup_blend(&r, &g, &b, &a, 0.28f, 0.28f, 0.30f, nt_popup_cov(d_in, 0.9f));
                    const char *lbl = icon == NT_RDR_POPUP_ICON_PS4_L1 ? "L1" :
                                      icon == NT_RDR_POPUP_ICON_PS4_R1 ? "R1" :
                                      icon == NT_RDR_POPUP_ICON_PS4_L2 ? "L2" : "R2";
                    nt_popup_blend(&r, &g, &b, &a, 0.98f, 0.98f, 0.98f, nt_popup_text_cov(x, y, lbl, cx, cy, 4.0f));
                    break;
                }

                default: break;
            }

            size_t idx = ((size_t)py * w + px) * 4u;
            rgba[idx + 0] = (uint8_t)lroundf(fminf(fmaxf(r, 0.0f), 1.0f) * 255.0f);
            rgba[idx + 1] = (uint8_t)lroundf(fminf(fmaxf(g, 0.0f), 1.0f) * 255.0f);
            rgba[idx + 2] = (uint8_t)lroundf(fminf(fmaxf(b, 0.0f), 1.0f) * 255.0f);
            rgba[idx + 3] = (uint8_t)lroundf(fminf(fmaxf(a, 0.0f), 1.0f) * 255.0f);
        }
    }
}
