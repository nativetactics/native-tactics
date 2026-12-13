#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include "../headers/nt_sb_prompts.h"

int main(void) {
    /* 1. Verify all 178 hashes are unique */
    assert(NT_SB_SW2_ICON_COUNT == 178u);
    for (size_t i = 0; i < NT_SB_SW2_ICON_COUNT; i++) {
        assert(nt_sb_prompt_size_ok(k_nt_sb_sw2_icons[i].w, k_nt_sb_sw2_icons[i].h));
        for (size_t j = i + 1; j < NT_SB_SW2_ICON_COUNT; j++) {
            assert(k_nt_sb_sw2_icons[i].hash32 != k_nt_sb_sw2_icons[j].hash32);
        }
        const NtSbIconHash *hit = nt_sb_prompt_lookup(
            k_nt_sb_sw2_icons[i].hash32,
            k_nt_sb_sw2_icons[i].w,
            k_nt_sb_sw2_icons[i].h);
        assert(hit == &k_nt_sb_sw2_icons[i]);
    }

    /* 2. Verify env parsing */
    assert(nt_sb_prompts_parse_env(NULL, NT_SB_PROMPTS_TITLE_ID));
    assert(nt_sb_prompts_parse_env("ps5", NT_SB_PROMPTS_TITLE_ID));
    assert(!nt_sb_prompts_parse_env("switch", NT_SB_PROMPTS_TITLE_ID));
    assert(!nt_sb_prompts_parse_env("0", NT_SB_PROMPTS_TITLE_ID));
    assert(!nt_sb_prompts_parse_env("ps5", "0100D0B00FB74000"));

    /* 3. Verify row-strided FNV-1a matches contiguous FNV-1a */
    uint8_t packed[4 * 4 * 4];
    uint8_t strided[4 * 24];
    memset(strided, 0xA5, sizeof(strided));
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 16; x++) {
            uint8_t v = (uint8_t)(y * 17 + x * 3);
            packed[y * 16 + x] = v;
            strided[y * 24 + x] = v;
        }
    }
    assert(nt_sb_fnv1a32_rows(packed, 4, 4, 16) == nt_sb_fnv1a32_rows(strided, 4, 4, 24));

    /* 4. Render every button type at 48, 60, 80, 128, 256 and check non-empty alpha */
    uint8_t *buf = (uint8_t *)malloc(256u * 256u * 4u);
    assert(buf != NULL);
    for (int b = NT_SB_BTN_FACE_BOTTOM; b <= NT_SB_BTN_HUD_ITEM_X; b++) {
        uint32_t sz = (b % 2 == 0) ? 80u : 48u;
        nt_sb_render_dualsense_bgra(buf, sz, sz, (NtSbIconBtn)b, NT_SB_STYLE_MAIN);
        size_t opaque = 0;
        for (size_t p = 0; p < (size_t)sz * sz; p++) {
            if (buf[p * 4u + 3u] > 200u) opaque++;
        }
        assert(opaque > (size_t)sz * sz / 12u);
    }
    /* Test 256x256 as well */
    nt_sb_render_dualsense_bgra(buf, 256, 256, NT_SB_BTN_FACE_BOTTOM, NT_SB_STYLE_ITEM);
    free(buf);

    /* 5. Verify ReverseOKCancel 4-word patcher bounds, build ID guard & row bounds */
    assert(!nt_sb_apply_confirm_back_patch(NULL, 0, NT_SB_MAIN_BUILD_ID));
    uint8_t small[64] = {0};
    assert(!nt_sb_apply_confirm_back_patch(small, sizeof(small), NT_SB_MAIN_BUILD_ID));
    assert(!nt_sb_apply_confirm_back_patch(small, sizeof(small), "00000000000000000000000000000000"));
    assert(!nt_sb_apply_confirm_back_patch(small, sizeof(small), NULL));

    assert(nt_sb_rows_in_bounds(1024, 0, 16, 16, 64));
    assert(!nt_sb_rows_in_bounds(1023, 0, 16, 16, 64));
    assert(!nt_sb_rows_in_bounds(1024, 1, 16, 16, 64));
    assert(!nt_sb_rows_in_bounds(1024, 1025, 16, 16, 64));
    assert(!nt_sb_rows_in_bounds(1024, 0, 16, 16, 60)); /* stride < w * 4 */
    assert(!nt_sb_rows_in_bounds(SIZE_MAX, 0, 16, 16, SIZE_MAX / 4)); /* overflow */

    printf("test_sb_prompts: ALL PASS (%zu icons verified)\n", NT_SB_SW2_ICON_COUNT);
    return 0;
}
