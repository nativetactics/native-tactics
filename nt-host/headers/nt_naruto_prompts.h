#pragma once
/*
 * Native Tactics — NARUTO X BORUTO Ultimate Ninja STORM CONNECTIONS
 * Host-side DualSense / PlayStation & KBM button prompt atlas renderer for GLES 3.0 Scaleform UI.
 *
 * Matches the 4 linear BC3 (DXT5) Switch button atlases by (width, height, byte_size, FNV-1a 64-bit),
 * decodes the original Switch atlas to RGBA8 (preserving all non-button elements untouched), and
 * repaints only the Switch button glyph rectangles with crisp anti-aliased PlayStation/DualSense
 * or KBM icons. Supports live Auto switching between DualSense/PS, KBM, and Switch.
 */
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define NT_NARUTO_EU_TITLE_ID "01005A20190A6000"
#define NT_NARUTO_US_TITLE_ID "0100D2D0190A4000"

typedef enum {
    NT_NARUTO_PROMPTS_AUTO = 0,
    NT_NARUTO_PROMPTS_PS = 1,
    NT_NARUTO_PROMPTS_KBM = 2,
    NT_NARUTO_PROMPTS_SWITCH = 3,
} NtNarutoPromptMode;

typedef enum {
    NT_NARUTO_ATLAS_NONE = 0,
    NT_NARUTO_ATLAS_XCMN = 1,      /* xcmn_btn_plat_I4: 1024x512 BC3 */
    NT_NARUTO_ATLAS_GAUGE = 2,     /* gauge_plat_I1:    1024x128 BC3 */
    NT_NARUTO_ATLAS_DBOSS = 3,     /* d_boss_plat_I1:   1024x1024 BC3 */
    NT_NARUTO_ATLAS_DBOSS_L = 4,   /* d_boss_plat_I13:  256x128 BC3 */
} NtNarutoAtlasKind;

#ifdef NT_NARUTO_PROMPTS_OWNER
_Atomic int g_nt_naruto_prompt_cfg = NT_NARUTO_PROMPTS_SWITCH;
_Atomic int g_nt_naruto_prompt_active = NT_NARUTO_PROMPTS_SWITCH;
#else
extern _Atomic int g_nt_naruto_prompt_cfg;
extern _Atomic int g_nt_naruto_prompt_active;
#endif

static inline bool nt_naruto_is_title(const char *tid) {
    if (!tid) return false;
    return !strcmp(tid, NT_NARUTO_EU_TITLE_ID) || !strcmp(tid, NT_NARUTO_US_TITLE_ID);
}

static inline NtNarutoPromptMode nt_naruto_parse_mode(const char *env) {
    if (!env || !*env || !strcmp(env, "auto")) return NT_NARUTO_PROMPTS_AUTO;
    if (!strcmp(env, "ps") || !strcmp(env, "ps5") || !strcmp(env, "ps4") || !strcmp(env, "dualsense"))
        return NT_NARUTO_PROMPTS_PS;
    if (!strcmp(env, "kbm") || !strcmp(env, "pc") || !strcmp(env, "keyboard"))
        return NT_NARUTO_PROMPTS_KBM;
    if (!strcmp(env, "switch") || !strcmp(env, "off"))
        return NT_NARUTO_PROMPTS_SWITCH;
    return NT_NARUTO_PROMPTS_AUTO;
}

static inline void nt_naruto_prompts_init(NtNarutoPromptMode cfg, NtNarutoPromptMode initial_active) {
    atomic_store(&g_nt_naruto_prompt_cfg, (int)cfg);
    if (cfg == NT_NARUTO_PROMPTS_AUTO) {
        atomic_store(&g_nt_naruto_prompt_active, (int)initial_active);
    } else {
        atomic_store(&g_nt_naruto_prompt_active, (int)cfg);
    }
}

static inline bool nt_naruto_prompts_is_auto(void) {
    return atomic_load(&g_nt_naruto_prompt_cfg) == NT_NARUTO_PROMPTS_AUTO;
}

static inline void nt_naruto_prompts_set_live(NtNarutoPromptMode active) {
    if (nt_naruto_prompts_is_auto()) {
        atomic_store(&g_nt_naruto_prompt_active, (int)active);
    }
}

static inline NtNarutoPromptMode nt_naruto_prompts_effective(void) {
    int cfg = atomic_load(&g_nt_naruto_prompt_cfg);
    if (cfg != NT_NARUTO_PROMPTS_AUTO) return (NtNarutoPromptMode)cfg;
    return (NtNarutoPromptMode)atomic_load(&g_nt_naruto_prompt_active);
}

static inline bool nt_naruto_prompts_enabled(void) {
    return atomic_load(&g_nt_naruto_prompt_cfg) != NT_NARUTO_PROMPTS_SWITCH;
}

static inline uint64_t nt_naruto_fnv1a64(const void *data, size_t len) {
    const uint8_t *p = (const uint8_t *)data;
    uint64_t h = 0xcbf29ce484222325ull;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint64_t)p[i];
        h *= 0x100000001b3ull;
    }
    return h;
}

static inline NtNarutoAtlasKind nt_naruto_match_atlas(uint32_t w, uint32_t h, const void *bc3, size_t bytes) {
    if (!bc3) return NT_NARUTO_ATLAS_NONE;
    if (w == 1024 && h == 512 && bytes == 524288u) {
        if (nt_naruto_fnv1a64(bc3, bytes) == 0xbea39a7682915b04ull) return NT_NARUTO_ATLAS_XCMN;
    } else if (w == 1024 && h == 128 && bytes == 131072u) {
        if (nt_naruto_fnv1a64(bc3, bytes) == 0x329db44bd9c113f9ull) return NT_NARUTO_ATLAS_GAUGE;
    } else if (w == 1024 && h == 1024 && bytes == 1048576u) {
        if (nt_naruto_fnv1a64(bc3, bytes) == 0x7fa048a8326fe1bbull) return NT_NARUTO_ATLAS_DBOSS;
    } else if (w == 256 && h == 128 && bytes == 32768u) {
        if (nt_naruto_fnv1a64(bc3, bytes) == 0x3213e01e7ed9a110ull) return NT_NARUTO_ATLAS_DBOSS_L;
    }
    return NT_NARUTO_ATLAS_NONE;
}

/* Standard BC3 (DXT5) linear decoder -> RGBA8 */
static inline void nt_naruto_decode_bc3(const uint8_t *src, uint32_t w, uint32_t h, uint8_t *dst) {
    uint32_t bx_count = (w + 3u) / 4u;
    uint32_t by_count = (h + 3u) / 4u;
    for (uint32_t by = 0; by < by_count; by++) {
        for (uint32_t bx = 0; bx < bx_count; bx++) {
            const uint8_t *blk = src + ((size_t)by * bx_count + bx) * 16u;
            uint8_t a[8];
            a[0] = blk[0];
            a[1] = blk[1];
            if (a[0] > a[1]) {
                a[2] = (uint8_t)((6 * a[0] + 1 * a[1] + 3) / 7);
                a[3] = (uint8_t)((5 * a[0] + 2 * a[1] + 3) / 7);
                a[4] = (uint8_t)((4 * a[0] + 3 * a[1] + 3) / 7);
                a[5] = (uint8_t)((3 * a[0] + 4 * a[1] + 3) / 7);
                a[6] = (uint8_t)((2 * a[0] + 5 * a[1] + 3) / 7);
                a[7] = (uint8_t)((1 * a[0] + 6 * a[1] + 3) / 7);
            } else {
                a[2] = (uint8_t)((4 * a[0] + 1 * a[1] + 2) / 5);
                a[3] = (uint8_t)((3 * a[0] + 2 * a[1] + 2) / 5);
                a[4] = (uint8_t)((2 * a[0] + 3 * a[1] + 2) / 5);
                a[5] = (uint8_t)((1 * a[0] + 4 * a[1] + 2) / 5);
                a[6] = 0;
                a[7] = 255;
            }
            uint64_t abits = 0;
            for (int i = 0; i < 6; i++) abits |= ((uint64_t)blk[2 + i]) << (8 * i);

            uint16_t c0 = (uint16_t)(blk[8] | ((uint16_t)blk[9] << 8));
            uint16_t c1 = (uint16_t)(blk[10] | ((uint16_t)blk[11] << 8));
            uint8_t c[4][3];
            c[0][0] = (uint8_t)(((c0 >> 11) & 31) * 255 / 31);
            c[0][1] = (uint8_t)(((c0 >> 5) & 63) * 255 / 63);
            c[0][2] = (uint8_t)((c0 & 31) * 255 / 31);
            c[1][0] = (uint8_t)(((c1 >> 11) & 31) * 255 / 31);
            c[1][1] = (uint8_t)(((c1 >> 5) & 63) * 255 / 63);
            c[1][2] = (uint8_t)((c1 & 31) * 255 / 31);
            for (int ch = 0; ch < 3; ch++) {
                c[2][ch] = (uint8_t)((2 * c[0][ch] + c[1][ch] + 1) / 3);
                c[3][ch] = (uint8_t)((c[0][ch] + 2 * c[1][ch] + 1) / 3);
            }
            uint32_t cbits = (uint32_t)blk[12] | ((uint32_t)blk[13] << 8) |
                             ((uint32_t)blk[14] << 16) | ((uint32_t)blk[15] << 24);
            for (uint32_t py = 0; py < 4; py++) {
                uint32_t y = by * 4u + py;
                if (y >= h) continue;
                for (uint32_t px = 0; px < 4; px++) {
                    uint32_t x = bx * 4u + px;
                    if (x >= w) continue;
                    uint32_t idx = py * 4u + px;
                    uint32_t ci = (cbits >> (idx * 2u)) & 3u;
                    uint32_t ai = (uint32_t)((abits >> (idx * 3u)) & 7u);
                    uint8_t *o = dst + ((size_t)y * w + x) * 4u;
                    o[0] = c[ci][0];
                    o[1] = c[ci][1];
                    o[2] = c[ci][2];
                    o[3] = a[ai];
                }
            }
        }
    }
}

/* ---- Anti-aliased SDF drawing primitives ---- */
static inline float nt_np_clampf(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline void nt_np_clear_rect(uint8_t *img, uint32_t W, uint32_t H, int x0, int y0, int rw, int rh) {
    int x1 = x0 + rw, y1 = y0 + rh;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > (int)W) x1 = (int)W;
    if (y1 > (int)H) y1 = (int)H;
    for (int y = y0; y < y1; y++) {
        memset(img + ((size_t)y * W + (size_t)x0) * 4u, 0, (size_t)(x1 - x0) * 4u);
    }
}

static inline void nt_np_blend(uint8_t *img, uint32_t W, uint32_t H, int x, int y,
                               uint8_t r, uint8_t g, uint8_t b, float a) {
    if (x < 0 || y < 0 || x >= (int)W || y >= (int)H || a <= 0.001f) return;
    if (a > 1.0f) a = 1.0f;
    uint8_t *p = img + ((size_t)y * W + (size_t)x) * 4u;
    float da = p[3] / 255.0f;
    float out_a = a + da * (1.0f - a);
    if (out_a <= 0.0001f) { p[0] = p[1] = p[2] = p[3] = 0; return; }
    p[0] = (uint8_t)nt_np_clampf((r * a + p[0] * da * (1.0f - a)) / out_a + 0.5f, 0.0f, 255.0f);
    p[1] = (uint8_t)nt_np_clampf((g * a + p[1] * da * (1.0f - a)) / out_a + 0.5f, 0.0f, 255.0f);
    p[2] = (uint8_t)nt_np_clampf((b * a + p[2] * da * (1.0f - a)) / out_a + 0.5f, 0.0f, 255.0f);
    p[3] = (uint8_t)nt_np_clampf(out_a * 255.0f + 0.5f, 0.0f, 255.0f);
}

static inline float nt_np_sd_seg(float px, float py, float ax, float ay, float bx, float by) {
    float pax = px - ax, pay = py - ay;
    float bax = bx - ax, bay = by - ay;
    float denom = bax * bax + bay * bay;
    float h = denom > 1e-6f ? nt_np_clampf((pax * bax + pay * bay) / denom, 0.0f, 1.0f) : 0.0f;
    float dx = pax - bax * h, dy = pay - bay * h;
    return sqrtf(dx * dx + dy * dy);
}

static inline float nt_np_sd_rbox(float px, float py, float cx, float cy, float hx, float hy, float r) {
    float qx = fabsf(px - cx) - hx + r;
    float qy = fabsf(py - cy) - hy + r;
    float mx = qx > 0.0f ? qx : 0.0f;
    float my = qy > 0.0f ? qy : 0.0f;
    float inside = qx > qy ? qx : qy;
    return sqrtf(mx * mx + my * my) + (inside < 0.0f ? inside : 0.0f) - r;
}

static inline void nt_np_draw_disc(uint8_t *img, uint32_t W, uint32_t H,
                                   int rx, int ry, int rw, int rh, bool raised, bool glow) {
    nt_np_clear_rect(img, W, H, rx, ry, rw, rh);
    float cx = rx + rw * 0.5f;
    float cy = ry + rh * 0.5f - (raised ? rh * 0.03f : 0.0f);
    float rad = (rw < rh ? rw : rh) * 0.45f;
    for (int y = ry; y < ry + rh; y++) {
        for (int x = rx; x < rx + rw; x++) {
            float px = x + 0.5f, py = y + 0.5f;
            if (raised) {
                float d_sh = hypotf(px - cx, py - (cy + rad * 0.14f)) - rad;
                float a_sh = nt_np_clampf(0.5f - d_sh, 0.0f, 1.0f);
                if (a_sh > 0.0f) nt_np_blend(img, W, H, x, y, 10, 10, 14, a_sh * 0.92f);
            }
            float d = hypotf(px - cx, py - cy) - rad;
            float a = nt_np_clampf(0.5f - d, 0.0f, 1.0f);
            if (a <= 0.0f) continue;
            float t = nt_np_clampf((py - (cy - rad)) / (2.0f * rad), 0.0f, 1.0f);
            uint8_t base = glow ? (uint8_t)(72 - t * 28) : (uint8_t)(60 - t * 28);
            uint8_t r = base, g = base, b = (uint8_t)(base + 6);
            if (d > -2.6f) {
                r = glow ? 230 : 120; g = glow ? 235 : 124; b = glow ? 245 : 134;
            }
            nt_np_blend(img, W, H, x, y, r, g, b, a);
        }
    }
}

static inline void nt_np_draw_pill(uint8_t *img, uint32_t W, uint32_t H,
                                   int rx, int ry, int rw, int rh, bool light_bg) {
    nt_np_clear_rect(img, W, H, rx, ry, rw, rh);
    float cx = rx + rw * 0.5f, cy = ry + rh * 0.5f;
    float hx = rw * 0.44f, hy = rh * 0.40f;
    float rad = hy * 0.45f;
    for (int y = ry; y < ry + rh; y++) {
        for (int x = rx; x < rx + rw; x++) {
            float d = nt_np_sd_rbox(x + 0.5f, y + 0.5f, cx, cy, hx, hy, rad);
            float a = nt_np_clampf(0.5f - d, 0.0f, 1.0f);
            if (a <= 0.0f) continue;
            bool border = d > -2.4f;
            if (light_bg) {
                nt_np_blend(img, W, H, x, y, border ? 25 : 242, border ? 25 : 244, border ? 30 : 248, a);
            } else {
                nt_np_blend(img, W, H, x, y, border ? 170 : 38, border ? 174 : 40, border ? 185 : 46, a);
            }
        }
    }
}

/* Paint a PlayStation geometric face symbol inside rect: sym = 'O','X','T','S' */
static inline void nt_np_draw_ps_face(uint8_t *img, uint32_t W, uint32_t H,
                                      int rx, int ry, int rw, int rh, char sym, bool raised, bool glow) {
    nt_np_draw_disc(img, W, H, rx, ry, rw, rh, raised, glow);
    float cx = rx + rw * 0.5f;
    float cy = ry + rh * 0.5f - (raised ? rh * 0.03f : 0.0f);
    float rad = (rw < rh ? rw : rh) * 0.24f;
    float stroke = (rw < rh ? rw : rh) * 0.048f;
    if (stroke < 2.2f) stroke = 2.2f;
    uint8_t cr = 245, cg = 245, cb = 250;
    if (sym == 'O') { cr = 255; cg = 96;  cb = 102; } /* DualSense / PS Circle red-coral */
    else if (sym == 'X') { cr = 102; cg = 168; cb = 255; } /* PS Cross blue */
    else if (sym == 'T') { cr = 72;  cg = 224; cb = 148; } /* PS Triangle green */
    else if (sym == 'S') { cr = 236; cg = 128; cb = 224; } /* PS Square pink */

    for (int y = ry; y < ry + rh; y++) {
        for (int x = rx; x < rx + rw; x++) {
            float px = x + 0.5f, py = y + 0.5f;
            float d = 1e9f;
            if (sym == 'O') {
                d = fabsf(hypotf(px - cx, py - cy) - rad) - stroke;
            } else if (sym == 'X') {
                float r = rad * 0.88f;
                float d1 = nt_np_sd_seg(px, py, cx - r, cy - r, cx + r, cy + r);
                float d2 = nt_np_sd_seg(px, py, cx - r, cy + r, cx + r, cy - r);
                d = (d1 < d2 ? d1 : d2) - stroke;
            } else if (sym == 'S') {
                float r = rad * 0.84f;
                float d1 = nt_np_sd_seg(px, py, cx - r, cy - r, cx + r, cy - r);
                float d2 = nt_np_sd_seg(px, py, cx + r, cy - r, cx + r, cy + r);
                float d3 = nt_np_sd_seg(px, py, cx + r, cy + r, cx - r, cy + r);
                float d4 = nt_np_sd_seg(px, py, cx - r, cy + r, cx - r, cy - r);
                float m1 = d1 < d2 ? d1 : d2, m2 = d3 < d4 ? d3 : d4;
                d = (m1 < m2 ? m1 : m2) - stroke;
            } else if (sym == 'T') {
                float tx = cx, ty = cy - rad * 1.02f;
                float blx = cx - rad * 0.98f, bly = cy + rad * 0.76f;
                float brx = cx + rad * 0.98f, bry = cy + rad * 0.76f;
                float d1 = nt_np_sd_seg(px, py, tx, ty, brx, bry);
                float d2 = nt_np_sd_seg(px, py, brx, bry, blx, bly);
                float d3 = nt_np_sd_seg(px, py, blx, bly, tx, ty);
                float m = d1 < d2 ? d1 : d2;
                d = (m < d3 ? m : d3) - stroke;
            }
            float a = nt_np_clampf(0.5f - d, 0.0f, 1.0f);
            if (a > 0.0f) nt_np_blend(img, W, H, x, y, cr, cg, cb, a);
        }
    }
}

/* Crisp 5x7 bitmap font for shoulder/trigger/KBM labels */
static inline uint8_t nt_np_glyph_row(char ch, int row) {
    if (row < 0 || row >= 7) return 0;
    switch (ch) {
        case '1': { static const uint8_t g[7]={0x04,0x0C,0x04,0x04,0x04,0x04,0x0E}; return g[row]; }
        case '2': { static const uint8_t g[7]={0x0E,0x11,0x01,0x02,0x04,0x08,0x1F}; return g[row]; }
        case 'A': { static const uint8_t g[7]={0x0E,0x11,0x11,0x1F,0x11,0x11,0x11}; return g[row]; }
        case 'B': { static const uint8_t g[7]={0x1E,0x11,0x11,0x1E,0x11,0x11,0x1E}; return g[row]; }
        case 'C': { static const uint8_t g[7]={0x0E,0x11,0x10,0x10,0x10,0x11,0x0E}; return g[row]; }
        case 'E': { static const uint8_t g[7]={0x1F,0x10,0x10,0x1E,0x10,0x10,0x1F}; return g[row]; }
        case 'I': { static const uint8_t g[7]={0x0E,0x04,0x04,0x04,0x04,0x04,0x0E}; return g[row]; }
        case 'J': { static const uint8_t g[7]={0x07,0x02,0x02,0x02,0x12,0x12,0x0C}; return g[row]; }
        case 'K': { static const uint8_t g[7]={0x11,0x12,0x14,0x18,0x14,0x12,0x11}; return g[row]; }
        case 'L': { static const uint8_t g[7]={0x10,0x10,0x10,0x10,0x10,0x10,0x1F}; return g[row]; }
        case 'N': { static const uint8_t g[7]={0x11,0x19,0x15,0x13,0x11,0x11,0x11}; return g[row]; }
        case 'O': { static const uint8_t g[7]={0x0E,0x11,0x11,0x11,0x11,0x11,0x0E}; return g[row]; }
        case 'P': { static const uint8_t g[7]={0x1E,0x11,0x11,0x1E,0x10,0x10,0x10}; return g[row]; }
        case 'Q': { static const uint8_t g[7]={0x0E,0x11,0x11,0x11,0x15,0x12,0x0D}; return g[row]; }
        case 'R': { static const uint8_t g[7]={0x1E,0x11,0x11,0x1E,0x14,0x12,0x11}; return g[row]; }
        case 'T': { static const uint8_t g[7]={0x1F,0x04,0x04,0x04,0x04,0x04,0x04}; return g[row]; }
        case 'U': { static const uint8_t g[7]={0x11,0x11,0x11,0x11,0x11,0x11,0x0E}; return g[row]; }
        case 'Z': { static const uint8_t g[7]={0x1F,0x01,0x02,0x04,0x08,0x10,0x1F}; return g[row]; }
        case '=': { static const uint8_t g[7]={0x00,0x1F,0x00,0x1F,0x00,0x1F,0x00}; return g[row]; } /* Options bars */
        default: return 0;
    }
}

static inline void nt_np_draw_text_pill(uint8_t *img, uint32_t W, uint32_t H,
                                        int rx, int ry, int rw, int rh, const char *txt,
                                        bool light_bg, bool disc_shape) {
    if (disc_shape) nt_np_draw_disc(img, W, H, rx, ry, rw, rh, false, light_bg);
    else nt_np_draw_pill(img, W, H, rx, ry, rw, rh, light_bg);
    size_t len = strlen(txt);
    if (!len) return;
    int gw = (int)(len * 6 - 1);
    int gh = 7;
    int scale_x = (int)((rw * 0.62f) / (float)gw);
    int scale_y = (int)((rh * 0.56f) / (float)gh);
    int sc = scale_x < scale_y ? scale_x : scale_y;
    if (sc < 2) sc = 2;
    int tw = gw * sc, th = gh * sc;
    int ox = rx + (rw - tw) / 2;
    int oy = ry + (rh - th) / 2;
    uint8_t cr = light_bg ? 24 : 246, cg = light_bg ? 26 : 248, cb = light_bg ? 32 : 252;
    for (size_t i = 0; i < len; i++) {
        for (int r = 0; r < 7; r++) {
            uint8_t bits = nt_np_glyph_row(txt[i], r);
            for (int c = 0; c < 5; c++) {
                if (!(bits & (1u << (4 - c)))) continue;
                int px0 = ox + ((int)i * 6 + c) * sc;
                int py0 = oy + r * sc;
                for (int dy = 0; dy < sc; dy++) {
                    for (int dx = 0; dx < sc; dx++) {
                        nt_np_blend(img, W, H, px0 + dx, py0 + dy, cr, cg, cb, 1.0f);
                    }
                }
            }
        }
    }
}

static inline void nt_np_draw_touchpad(uint8_t *img, uint32_t W, uint32_t H, int rx, int ry, int rw, int rh) {
    nt_np_clear_rect(img, W, H, rx, ry, rw, rh);
    float cx = rx + rw * 0.5f, cy = ry + rh * 0.5f;
    float hx = rw * 0.44f, hy = rh * 0.38f;
    for (int y = ry; y < ry + rh; y++) {
        for (int x = rx; x < rx + rw; x++) {
            float d = nt_np_sd_rbox(x + 0.5f, y + 0.5f, cx, cy, hx, hy, 3.0f);
            float a = nt_np_clampf(0.5f - d, 0.0f, 1.0f);
            if (a <= 0.0f) continue;
            bool border = d > -2.0f;
            nt_np_blend(img, W, H, x, y, border ? 230 : 48, border ? 234 : 52, border ? 245 : 60, a);
        }
    }
}

typedef struct { int x, y, w, h; char kind; uint8_t flags; } NtNarutoIconRect;
/* kind: 'A','B','X','Y','L','R','z'(ZL),'Z'(ZR),'+'(Plus),'-'(Minus)
 * flags: bit 0 = raised/3D, bit 1 = light/glow */

static inline void nt_naruto_paint_rect(uint8_t *rgba, uint32_t W, uint32_t H,
                                        const NtNarutoIconRect *ic, NtNarutoPromptMode mode) {
    bool raised = (ic->flags & 1u) != 0;
    bool glow = (ic->flags & 2u) != 0;
    if (mode == NT_NARUTO_PROMPTS_PS) {
        switch (ic->kind) {
            case 'A': nt_np_draw_ps_face(rgba, W, H, ic->x, ic->y, ic->w, ic->h, 'O', raised, glow); break;
            case 'B': nt_np_draw_ps_face(rgba, W, H, ic->x, ic->y, ic->w, ic->h, 'X', raised, glow); break;
            case 'X': nt_np_draw_ps_face(rgba, W, H, ic->x, ic->y, ic->w, ic->h, 'T', raised, glow); break;
            case 'Y': nt_np_draw_ps_face(rgba, W, H, ic->x, ic->y, ic->w, ic->h, 'S', raised, glow); break;
            case 'L': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "L1", glow, false); break;
            case 'R': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "R1", glow, false); break;
            case 'z': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "L2", glow, false); break;
            case 'Z': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "R2", glow, false); break;
            case '+': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "=", glow, false); break;
            case '-': nt_np_draw_touchpad(rgba, W, H, ic->x, ic->y, ic->w, ic->h); break;
            default: break;
        }
    } else if (mode == NT_NARUTO_PROMPTS_KBM) {
        switch (ic->kind) {
            case 'A': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "J", glow, true); break;
            case 'B': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "K", glow, true); break;
            case 'X': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "U", glow, true); break;
            case 'Y': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "I", glow, true); break;
            case 'L': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "Q", glow, false); break;
            case 'R': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "E", glow, false); break;
            case 'z': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "Z", glow, false); break;
            case 'Z': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "C", glow, false); break;
            case '+': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "ENT", glow, false); break;
            case '-': nt_np_draw_text_pill(rgba, W, H, ic->x, ic->y, ic->w, ic->h, "TAB", glow, false); break;
            default: break;
        }
    }
}

/* Render full RGBA8 atlas from original BC3 mip0 for the requested prompt mode. */
static inline void nt_naruto_render_atlas(NtNarutoAtlasKind kind, NtNarutoPromptMode mode,
                                          const uint8_t *bc3, uint32_t w, uint32_t h, uint8_t *rgba) {
    nt_naruto_decode_bc3(bc3, w, h, rgba);
    if (mode != NT_NARUTO_PROMPTS_PS && mode != NT_NARUTO_PROMPTS_KBM) return;

    static const NtNarutoIconRect k_xcmn[] = {
        {  4,   4, 88, 87, 'X', 0 }, {103,   5, 87, 83, 'A', 1 }, {396,   4, 87, 88, 'A', 0 },
        {592,  12, 88, 79, 'X', 0 }, {788,   5, 88, 83, 'X', 1 }, {887,  12, 87, 79, 'Y', 0 },
        {  4, 103, 88, 83, 'Y', 1 }, {103, 110, 87, 79, 'A', 0 }, {200, 102, 88, 87, 'B', 0 },
        {300, 103, 87, 83, 'B', 1 }, {398, 110, 87, 79, 'B', 0 }, {495, 102, 87, 87, 'Y', 0 },
        {612, 124, 50, 26, '-', 0 }, {904, 112, 54, 50, '+', 0 }, {906, 204, 54, 52, '+', 2 },
        {103, 207, 78, 58, 'Z', 0 }, {190, 210, 80, 54, 'L', 0 }, {366, 210, 80, 54, 'R', 0 },
        {454, 216, 80, 52, 'R', 0 }, {542, 217, 80, 52, 'L', 0 }, {631, 207, 78, 58, 'Z', 0 },
        {719, 207, 78, 58, 'z', 0 }, {807, 207, 78, 58, 'z', 0 },
    };
    static const NtNarutoIconRect k_gauge[] = {
        { 13, 30, 102, 65, 'z', 2 }, {134, 30, 112, 65, 'Z', 2 },
        {253,  1,  94, 94, 'A', 2 }, {351,  1,  94, 95, 'X', 2 },
        {474, 15,  48, 63, 'L', 2 }, {566, 16,  60, 65, 'R', 2 },
        {645,  1,  94, 94, 'Y', 2 }, {743,  1,  94, 95, 'B', 2 },
    };
    static const NtNarutoIconRect k_dboss[] = {
        {400, 190, 114, 135, 'A', 0 }, {574, 176, 133, 147, 'A', 1 }, {544,  14, 133, 142, 'A', 2 },
        {222, 192, 101, 127, 'B', 0 }, {761, 174, 120, 142, 'B', 1 }, {365,  13, 120, 136, 'B', 2 },
        {725,  22, 126, 136, 'X', 0 }, {381, 336, 143, 150, 'X', 1 }, { 15, 343, 143, 146, 'X', 2 },
        { 26, 190, 119, 138, 'Y', 0 }, {201, 333, 135, 153, 'Y', 1 }, {567, 340, 134, 147, 'Y', 2 },
        {553, 813, 136,  85, 'L', 0 }, {708, 813, 135,  86, 'R', 0 }, {859, 808, 145,  90, 'R', 2 },
        { 23, 523, 136, 108, 'z', 0 }, {382, 517, 145, 114, 'z', 2 },
        {205, 522, 136, 108, 'Z', 0 }, {751, 355, 145, 114, 'Z', 2 },
    };
    static const NtNarutoIconRect k_dboss_l[] = {
        {  6,  14, 145,  90, 'L', 2 },
    };

    const NtNarutoIconRect *list = NULL;
    size_t count = 0;
    switch (kind) {
        case NT_NARUTO_ATLAS_XCMN:    list = k_xcmn;    count = sizeof(k_xcmn) / sizeof(k_xcmn[0]); break;
        case NT_NARUTO_ATLAS_GAUGE:   list = k_gauge;   count = sizeof(k_gauge) / sizeof(k_gauge[0]); break;
        case NT_NARUTO_ATLAS_DBOSS:   list = k_dboss;   count = sizeof(k_dboss) / sizeof(k_dboss[0]); break;
        case NT_NARUTO_ATLAS_DBOSS_L: list = k_dboss_l; count = sizeof(k_dboss_l) / sizeof(k_dboss_l[0]); break;
        default: return;
    }
    for (size_t i = 0; i < count; i++) {
        nt_naruto_paint_rect(rgba, w, h, &list[i], mode);
    }
}
