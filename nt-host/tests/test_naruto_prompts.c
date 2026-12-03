#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NT_NARUTO_PROMPTS_OWNER
#include "nt_naruto_prompts.h"

int main(void) {
    /* 1. Title ID & mode parsing */
    assert(nt_naruto_is_title("01005A20190A6000"));
    assert(nt_naruto_is_title("0100D2D0190A4000"));
    assert(!nt_naruto_is_title("01007820196A6000"));
    assert(!nt_naruto_is_title(NULL));

    assert(nt_naruto_parse_mode(NULL) == NT_NARUTO_PROMPTS_AUTO);
    assert(nt_naruto_parse_mode("") == NT_NARUTO_PROMPTS_AUTO);
    assert(nt_naruto_parse_mode("auto") == NT_NARUTO_PROMPTS_AUTO);
    assert(nt_naruto_parse_mode("ps") == NT_NARUTO_PROMPTS_PS);
    assert(nt_naruto_parse_mode("dualsense") == NT_NARUTO_PROMPTS_PS);
    assert(nt_naruto_parse_mode("kbm") == NT_NARUTO_PROMPTS_KBM);
    assert(nt_naruto_parse_mode("switch") == NT_NARUTO_PROMPTS_SWITCH);

    /* 2. Auto vs forced mode transitions */
    nt_naruto_prompts_init(NT_NARUTO_PROMPTS_AUTO, NT_NARUTO_PROMPTS_PS);
    assert(nt_naruto_prompts_effective() == NT_NARUTO_PROMPTS_PS);
    nt_naruto_prompts_set_live(NT_NARUTO_PROMPTS_KBM);
    assert(nt_naruto_prompts_effective() == NT_NARUTO_PROMPTS_KBM);
    nt_naruto_prompts_set_live(NT_NARUTO_PROMPTS_SWITCH);
    assert(nt_naruto_prompts_effective() == NT_NARUTO_PROMPTS_SWITCH);

    nt_naruto_prompts_init(NT_NARUTO_PROMPTS_PS, NT_NARUTO_PROMPTS_KBM);
    assert(nt_naruto_prompts_effective() == NT_NARUTO_PROMPTS_PS);
    nt_naruto_prompts_set_live(NT_NARUTO_PROMPTS_KBM);
    assert(nt_naruto_prompts_effective() == NT_NARUTO_PROMPTS_PS);

    /* 3. BC3 decoder (both a0 > a1 and a0 <= a1 alpha branches) */
    uint8_t blk_gt[16] = {200, 100, 0, 0, 0, 0, 0, 0, 0x00, 0xF8, 0x1F, 0x00, 0, 0, 0, 0};
    uint8_t out_gt[4 * 4 * 4] = {0};
    nt_naruto_decode_bc3(blk_gt, 4, 4, out_gt);
    assert(out_gt[0] == 255 && out_gt[1] == 0 && out_gt[2] == 0 && out_gt[3] == 200);

    uint8_t blk_le[16] = {100, 200, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xE0, 0x07, 0x00, 0x00, 0, 0, 0, 0};
    uint8_t out_le[4 * 4 * 4] = {0};
    nt_naruto_decode_bc3(blk_le, 4, 4, out_le);
    assert(out_le[0] == 0 && out_le[1] == 255 && out_le[2] == 0 && out_le[3] == 255);

    /* 4. Atlas rendering across all 4 atlases & modes (bounds + non-empty + Switch passthrough) */
    const uint32_t dims[4][2] = {{1024, 512}, {1024, 128}, {1024, 1024}, {256, 128}};
    const NtNarutoAtlasKind kinds[4] = {
        NT_NARUTO_ATLAS_XCMN, NT_NARUTO_ATLAS_GAUGE, NT_NARUTO_ATLAS_DBOSS, NT_NARUTO_ATLAS_DBOSS_L
    };
    for (int i = 0; i < 4; i++) {
        uint32_t w = dims[i][0], h = dims[i][1];
        size_t bc3_sz = ((size_t)w / 4u) * ((size_t)h / 4u) * 16u;
        uint8_t *bc3 = calloc(1, bc3_sz);
        uint8_t *rgba_ps = calloc(1, (size_t)w * h * 4u);
        uint8_t *rgba_kbm = calloc(1, (size_t)w * h * 4u);
        uint8_t *rgba_sw = calloc(1, (size_t)w * h * 4u);
        assert(bc3 && rgba_ps && rgba_kbm && rgba_sw);

        nt_naruto_render_atlas(kinds[i], NT_NARUTO_PROMPTS_PS, bc3, w, h, rgba_ps);
        nt_naruto_render_atlas(kinds[i], NT_NARUTO_PROMPTS_KBM, bc3, w, h, rgba_kbm);
        nt_naruto_render_atlas(kinds[i], NT_NARUTO_PROMPTS_SWITCH, bc3, w, h, rgba_sw);

        assert(memcmp(rgba_ps, rgba_sw, (size_t)w * h * 4u) != 0);
        assert(memcmp(rgba_kbm, rgba_sw, (size_t)w * h * 4u) != 0);
        assert(memcmp(rgba_ps, rgba_kbm, (size_t)w * h * 4u) != 0);

        free(bc3); free(rgba_ps); free(rgba_kbm); free(rgba_sw);
    }

    printf("test_naruto_prompts: ALL PASS\n");
    return 0;
}
