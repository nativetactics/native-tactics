#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "nt_rdr_miniui_icons.h"

static uint32_t count_opaque(const uint8_t *rgba, size_t pixels) {
    uint32_t n = 0;
    for (size_t i = 0; i < pixels; i++)
        if (rgba[i * 4u + 3u] > 200u) n++;
    return n;
}

int main(void) {
    /* 1. Verify hash helper and fast-reject rules */
    uint8_t dummy[NT_RDR_MINIUI_MIP0_BYTES];
    memset(dummy, 0x5a, sizeof(dummy));
    assert(nt_rdr_miniui_match_icon(40, 40, 0x4d, 1, dummy, sizeof(dummy), NT_RDR_PROMPTS_KBM) == NT_RDR_MINIUI_ICON_NONE);
    assert(nt_rdr_miniui_match_icon(40, 40, 0x4d, 1, NULL, sizeof(dummy), NT_RDR_PROMPTS_KBM) == NT_RDR_MINIUI_ICON_NONE);
    assert(nt_rdr_miniui_match_icon(128, 128, 0x4d, 1, dummy, sizeof(dummy), NT_RDR_PROMPTS_KBM) == NT_RDR_MINIUI_ICON_NONE);
    assert(nt_rdr_miniui_match_icon(40, 40, 0x25, 1, dummy, sizeof(dummy), NT_RDR_PROMPTS_KBM) == NT_RDR_MINIUI_ICON_NONE);
    assert(nt_rdr_miniui_match_icon(40, 40, 0x4d, 1, dummy, 1024, NT_RDR_PROMPTS_KBM) == NT_RDR_MINIUI_ICON_NONE);

    /* 2. Verify all 3 rendered icons produce crisp non-empty RGBA8 and valid mipmaps */
    uint8_t rgba[40 * 40 * 4];
    uint8_t mip[20 * 20 * 4];
    uint32_t mw = 0, mh = 0;

    nt_rdr_miniui_render_rgba(NT_RDR_MINIUI_ICON_KBM_ENTER, rgba);
    assert(count_opaque(rgba, 40 * 40) > 600);
    /* Center-right return arrow should be bright white */
    assert(rgba[(22 * 40 + 20) * 4 + 0] > 220);
    nt_rdr_miniui_downsample_2x(rgba, 40, 40, mip, &mw, &mh);
    assert(mw == 20 && mh == 20 && count_opaque(mip, 20 * 20) > 120);

    nt_rdr_miniui_render_rgba(NT_RDR_MINIUI_ICON_KBM_SCROLL, rgba);
    assert(count_opaque(rgba, 40 * 40) > 450);
    /* Upper-center scroll wheel should be bright white */
    assert(rgba[(15 * 40 + 20) * 4 + 0] > 220);

    nt_rdr_miniui_render_rgba(NT_RDR_MINIUI_ICON_PS4_CROSS, rgba);
    assert(count_opaque(rgba, 40 * 40) > 600);
    /* Center of Cross should be PlayStation blue (B > R) */
    assert(rgba[(20 * 40 + 20) * 4 + 2] > rgba[(20 * 40 + 20) * 4 + 0] + 60);

    printf("test_rdr_miniui_icons: PASS\n");
    return 0;
}
