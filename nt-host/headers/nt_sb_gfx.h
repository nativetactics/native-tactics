/* Stellar Blade Complete Edition (0400341027E14000, UE 4.26 Sage) PC-grade graphics,
 * full-res textures, shadows, SSR, LOD & native PC KBM unlock (Sage.EnableMouseAndKeyboard).
 * Build-ID gated (7dd1a600b0d3d1a623d1f77c44eb8f25) so mismatched updates safely no-op.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#define NT_SB_TITLE_ID             "0400341027E14000"
#define NT_SB_BUILD_ID             "7dd1a600b0d3d1a623d1f77c44eb8f25"
#define NT_SB_OFF_ENABLE_KBM_REF   0xe3caf70ull /* Sage.EnableMouseAndKeyboard int32 (.bss) */

typedef enum {
    NT_SB_QUAL_STOCK = 0,
    NT_SB_QUAL_HIGH  = 1,
    NT_SB_QUAL_ULTRA = 2,
} NtSbQuality;

typedef struct {
    const char *name;
    uint64_t    obj_off;
    bool        is_float;
    bool        is_direct_ref; /* true = direct int32/float at base+obj_off; false = TAutoConsoleVariable [base+obj_off+0x10] */
    int32_t     ival;
    float       fval;
} NtSbCvarSpec;

static inline NtSbQuality nt_sb_parse_quality(const char *env) {
    if (!env || !*env || !strcmp(env, "high") || !strcmp(env, "1")) return NT_SB_QUAL_HIGH;
    if (!strcmp(env, "ultra") || !strcmp(env, "2")) return NT_SB_QUAL_ULTRA;
    if (!strcmp(env, "stock") || !strcmp(env, "0") || !strcmp(env, "off")) return NT_SB_QUAL_STOCK;
    return NT_SB_QUAL_HIGH;
}

static inline bool nt_sb_parse_kbm_env(const char *env) {
    if (!env || !*env) return true; /* default ON for Stellar Blade on macOS */
    return !(env[0] == '0' && env[1] == '\0') && strcmp(env, "off") != 0 && strcmp(env, "false") != 0;
}

static inline bool nt_sb_match(const char *game_id, const char *build_id) {
    return game_id && build_id &&
           !strcmp(game_id, NT_SB_TITLE_ID) &&
           !strcmp(build_id, NT_SB_BUILD_ID);
}

static inline size_t nt_sb_cvar_specs(NtSbQuality q, const NtSbCvarSpec **out) {
    /* Verified via ue_cvar + static disassembly on Stellar Blade main.patched.bin (7dd1a600b0d3d1a623d1f77c44eb8f25). */
    static const NtSbCvarSpec k_high[] = {
        /* Resolution & DynamicRes unlock (native 1080p) */
        {"r.DynamicRes.OperationMode",                               0xeb06f38ull, false, false,    0,    0.f},
        {"r.DynamicRes.MinScreenPercentage",                         0xeb10490ull, true,  false,    0,  100.f},
        {"r.DynamicRes.MaxScreenPercentage",                         0xeb104a8ull, true,  false,    0,  100.f},
        {"r.ScreenPercentage",                                       0xe34c510ull, true,  false,    0,  100.f},
        /* Full-res textures (removes Switch 2's 1..2 mip drop!) */
        {"r.MaxAnisotropy",                                          0xe34c708ull, false, false,   16,    0.f},
        {"r.Streaming.PoolSize",                                     0xeb31648ull, false, false, 3072,    0.f},
        {"r.Streaming.EnvironmentTextureLODGroupMipBias",            0xeb31920ull, false, false,    0,    0.f},
        {"r.Streaming.CharacterTextureLODGroupMipBias",              0xeb31938ull, false, false,    0,    0.f},
        {"r.Streaming.EnvironmentTextureLODGroupPoolSizeContribution",0xeb31950ull,false, false, 3000,    0.f},
        {"r.Streaming.CharacterTextureLODGroupPoolSizeContribution", 0xeb31968ull, false, false, 1000,    0.f},
        /* Shadows, AO, Full-res SSR, Lighting & Meshes (PC High) */
        {"r.AmbientOcclusionLevels",                                 0xea27768ull, false, false,    3,    0.f},
        {"r.AmbientOcclusionRadiusScale",                            0xe34c408ull, true,  false,    0,   1.0f},
        {"r.ShadowQuality",                                          0xe34c438ull, false, false,    4,    0.f},
        {"r.Shadow.CSM.MaxCascades",                                 0xea18ee0ull, false, false,    4,    0.f},
        {"r.Shadow.MaxResolution",                                   0xe34c720ull, false, false, 2048,    0.f},
        {"r.Shadow.CSM.MaxResolution",                               0xe34c738ull, false, false, 2048,    0.f},
        {"r.Shadow.DistanceScale",                                   0xe34c8d0ull, true,  false,    0,  1.15f},
        {"r.SSR.Quality",                                            0xea9e140ull, false, false,    3,    0.f},
        {"r.SSR.HalfResSceneColor",                                  0xea9e158ull, false, true,     0,    0.f},
        {"r.DetailMode",                                             0xe34c918ull, false, false,    2,    0.f},
        {"r.LightDetailMode",                                        0xe34c930ull, false, false,    2,    0.f},
        {"r.MaterialQualityLevel",                                   0xe34c540ull, false, false,    1,    0.f},
        {"r.ViewDistanceScale",                                      0xe34c7e0ull, true,  false,    0,   1.5f},
        {"r.StaticMeshLODDistanceScale",                             0xea19f10ull, true,  false,    0,   0.7f},
        {"SB.CharacterSkeletalMeshLODBias",                          0xde1d280ull, false, true,    -1,    0.f},
        {"r.VHM.LodScale",                                           0xdd72ba8ull, true,  false,    0,   1.0f},
        {"foliage.DensityScale",                                     0xeb00ec8ull, true,  false,    0,   1.0f},
        {"r.Tonemapper.Sharpen",                                     0xea115b0ull, true,  false,    0,  0.25f},
        {"r.DOF.DeviceProfileOff",                                   0xea83d28ull, false, false,    0,    0.f},
    };
    static const NtSbCvarSpec k_ultra[] = {
        /* Resolution & DynamicRes unlock (1440p) */
        {"r.DynamicRes.OperationMode",                               0xeb06f38ull, false, false,    0,      0.f},
        {"r.DynamicRes.MinScreenPercentage",                         0xeb10490ull, true,  false,    0, 133.3333f},
        {"r.DynamicRes.MaxScreenPercentage",                         0xeb104a8ull, true,  false,    0, 133.3333f},
        {"r.ScreenPercentage",                                       0xe34c510ull, true,  false,    0, 133.3333f},
        /* Maximum textures (full-res + -1 env mip bias + 4 GB pool) */
        {"r.MaxAnisotropy",                                          0xe34c708ull, false, false,   16,      0.f},
        {"r.Streaming.PoolSize",                                     0xeb31648ull, false, false, 4096,      0.f},
        {"r.Streaming.EnvironmentTextureLODGroupMipBias",            0xeb31920ull, false, false,   -1,      0.f},
        {"r.Streaming.CharacterTextureLODGroupMipBias",              0xeb31938ull, false, false,    0,      0.f},
        {"r.Streaming.EnvironmentTextureLODGroupPoolSizeContribution",0xeb31950ull,false, false, 4096,      0.f},
        {"r.Streaming.CharacterTextureLODGroupPoolSizeContribution", 0xeb31968ull, false, false, 1024,      0.f},
        /* Shadows 4K 4-cascade, AO, Full-res SSR 4, Epic Material, PC Ultra LOD */
        {"r.AmbientOcclusionLevels",                                 0xea27768ull, false, false,    3,      0.f},
        {"r.AmbientOcclusionRadiusScale",                            0xe34c408ull, true,  false,    0,     1.0f},
        {"r.ShadowQuality",                                          0xe34c438ull, false, false,    5,      0.f},
        {"r.Shadow.CSM.MaxCascades",                                 0xea18ee0ull, false, false,    4,      0.f},
        {"r.Shadow.MaxResolution",                                   0xe34c720ull, false, false, 4096,      0.f},
        {"r.Shadow.CSM.MaxResolution",                               0xe34c738ull, false, false, 4096,      0.f},
        {"r.Shadow.DistanceScale",                                   0xe34c8d0ull, true,  false,    0,    1.35f},
        {"r.SSR.Quality",                                            0xea9e140ull, false, false,    4,      0.f},
        {"r.SSR.HalfResSceneColor",                                  0xea9e158ull, false, true,     0,      0.f},
        {"r.DetailMode",                                             0xe34c918ull, false, false,    2,      0.f},
        {"r.LightDetailMode",                                        0xe34c930ull, false, false,    2,      0.f},
        {"r.MaterialQualityLevel",                                   0xe34c540ull, false, false,    2,      0.f},
        {"r.PostProcessAAQuality",                                   0xe34c480ull, false, false,    6,      0.f},
        {"r.ViewDistanceScale",                                      0xe34c7e0ull, true,  false,    0,     2.0f},
        {"r.StaticMeshLODDistanceScale",                             0xea19f10ull, true,  false,    0,     0.7f},
        {"SB.CharacterSkeletalMeshLODBias",                          0xde1d280ull, false, true,    -1,      0.f},
        {"r.VHM.LodScale",                                           0xdd72ba8ull, true,  false,    0,     1.0f},
        {"foliage.DensityScale",                                     0xeb00ec8ull, true,  false,    0,     1.0f},
        {"r.Tonemapper.Sharpen",                                     0xea115b0ull, true,  false,    0,    0.25f},
        {"r.DOF.DeviceProfileOff",                                   0xea83d28ull, false, false,    0,      0.f},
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
