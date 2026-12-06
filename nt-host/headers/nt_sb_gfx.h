/* Stellar Blade Complete Edition (0400341027E14000, UE 4.26 Sage) PC-grade graphics & resolution
 * CVar overrides via TAutoConsoleVariable game/render thread value pairs.
 * Build-ID gated (7dd1a600b0d3d1a623d1f77c44eb8f25) so mismatched updates safely no-op.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#define NT_SB_TITLE_ID  "0400341027E14000"
#define NT_SB_BUILD_ID  "7dd1a600b0d3d1a623d1f77c44eb8f25"

typedef enum {
    NT_SB_QUAL_STOCK = 0,
    NT_SB_QUAL_HIGH  = 1,
    NT_SB_QUAL_ULTRA = 2,
} NtSbQuality;

typedef struct {
    const char *name;
    uint64_t    obj_off;
    bool        is_float;
    int32_t     ival;
    float       fval;
} NtSbCvarSpec;

static inline NtSbQuality nt_sb_parse_quality(const char *env) {
    if (!env || !*env || !strcmp(env, "high") || !strcmp(env, "1")) return NT_SB_QUAL_HIGH;
    if (!strcmp(env, "ultra") || !strcmp(env, "2")) return NT_SB_QUAL_ULTRA;
    if (!strcmp(env, "stock") || !strcmp(env, "0") || !strcmp(env, "off")) return NT_SB_QUAL_STOCK;
    return NT_SB_QUAL_HIGH;
}

static inline bool nt_sb_match(const char *game_id, const char *build_id) {
    return game_id && build_id &&
           !strcmp(game_id, NT_SB_TITLE_ID) &&
           !strcmp(build_id, NT_SB_BUILD_ID);
}

static inline size_t nt_sb_cvar_specs(NtSbQuality q, const NtSbCvarSpec **out) {
    /* Verified via ue_cvar.find_all() on Stellar Blade main.patched.bin (7dd1a600b0d3d1a623d1f77c44eb8f25). */
    static const NtSbCvarSpec k_high[] = {
        {"r.DynamicRes.OperationMode",       0xeb06f38ull, false, 0,       0.f},
        {"r.DynamicRes.MinScreenPercentage", 0xeb10490ull, true,  0,     100.f},
        {"r.DynamicRes.MaxScreenPercentage", 0xeb104a8ull, true,  0,     100.f},
        {"r.ScreenPercentage",               0xe34c510ull, true,  0,     100.f},
        {"r.MaxAnisotropy",                  0xe34c708ull, false, 16,      0.f},
        {"r.AmbientOcclusionLevels",         0xea27768ull, false, 3,       0.f},
        {"r.ShadowQuality",                  0xe34c438ull, false, 4,       0.f},
        {"r.SSR.Quality",                    0xea9e140ull, false, 3,       0.f},
        {"r.DetailMode",                     0xe34c918ull, false, 2,       0.f},
        {"r.ViewDistanceScale",              0xe34c7e0ull, true,  0,      1.5f},
        {"foliage.DensityScale",             0xeb00ec8ull, true,  0,      1.0f},
        {"r.Streaming.PoolSize",             0xeb31648ull, false, 2048,    0.f},
    };
    static const NtSbCvarSpec k_ultra[] = {
        {"r.DynamicRes.OperationMode",       0xeb06f38ull, false, 0,       0.f},
        {"r.DynamicRes.MinScreenPercentage", 0xeb10490ull, true,  0,     133.3333f},
        {"r.DynamicRes.MaxScreenPercentage", 0xeb104a8ull, true,  0,     133.3333f},
        {"r.ScreenPercentage",               0xe34c510ull, true,  0,     133.3333f},
        {"r.MaxAnisotropy",                  0xe34c708ull, false, 16,      0.f},
        {"r.AmbientOcclusionLevels",         0xea27768ull, false, 3,       0.f},
        {"r.ShadowQuality",                  0xe34c438ull, false, 5,       0.f},
        {"r.SSR.Quality",                    0xea9e140ull, false, 4,       0.f},
        {"r.DetailMode",                     0xe34c918ull, false, 2,       0.f},
        {"r.PostProcessAAQuality",           0xe34c480ull, false, 6,       0.f},
        {"r.ViewDistanceScale",              0xe34c7e0ull, true,  0,      2.0f},
        {"foliage.DensityScale",             0xeb00ec8ull, true,  0,      1.0f},
        {"r.Streaming.PoolSize",             0xeb31648ull, false, 3072,    0.f},
    };
    if (q == NT_SB_QUAL_HIGH) {
        if (out) *out = k_high;
        return sizeof(k_high) / sizeof(k_high[0]);
    }
    if (q == NT_SB_QUAL_ULTRA) {
        if (out) *out = k_ultra;
        return sizeof(k_ultra) / sizeof(k_ultra[0]);
    }
    if (out) *out = NULL;
    return 0;
}
