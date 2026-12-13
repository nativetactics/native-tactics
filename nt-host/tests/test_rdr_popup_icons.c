#include <assert.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "nt_rdr_popup_icons.h"

static bool has_opaque_pixels(const uint8_t *rgba, uint32_t w, uint32_t h) {
    size_t count = 0;
    for (size_t i = 0; i < (size_t)w * h; i++) {
        if (rgba[i * 4 + 3] > 200) count++;
    }
    return count > 20;
}

int main(void) {
    assert(nt_rdr_popup_confirm_hash(NT_RDR_POPUP_HASH_A, false) == NT_RDR_POPUP_HASH_A);
    assert(nt_rdr_popup_confirm_hash(NT_RDR_POPUP_HASH_B, false) == NT_RDR_POPUP_HASH_B);
    assert(nt_rdr_popup_match_hash(80, 80, nt_rdr_popup_confirm_hash(NT_RDR_POPUP_HASH_A, true),
                                    NT_RDR_PROMPTS_PS4, false) == NT_RDR_POPUP_ICON_PS4_CROSS);
    assert(nt_rdr_popup_match_hash(80, 80, nt_rdr_popup_confirm_hash(NT_RDR_POPUP_HASH_B, true),
                                    NT_RDR_PROMPTS_PS4, false) == NT_RDR_POPUP_ICON_PS4_CIRCLE);
    assert(nt_rdr_popup_confirm_hash(NT_RDR_POPUP_HASH_X, true) == NT_RDR_POPUP_HASH_X);

    /* FNV-1a-32 standard test vectors */
    assert(nt_rdr_popup_fnv1a((const uint8_t *)"", 0) == 0x811c9dc5u);
    assert(nt_rdr_popup_fnv1a((const uint8_t *)"foobar", 6) == 0xbf9cf968u);

    /* BC3 decoder checks: (1) 8-alpha interpolation + RGB565 4-color interpolation, (2) 6-alpha + 0/255 */
    uint8_t bc3_interp[16] = {
        210, 70, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, /* px0->a[0]=210, px1->a[2]=190 */
        0x00, 0xF8, 0x1F, 0x00,                      /* c0=red(255,0,0), c1=blue(0,0,255) */
        0xE4, 0x00, 0x00, 0x00                       /* px0->c0, px1->c1, px2->c2(170,0,85), px3->c3(85,0,170) */
    };
    uint8_t dec4[4 * 4 * 4] = {0};
    nt_rdr_popup_decode_bc3_rgba(bc3_interp, 4, 4, dec4);
    assert(dec4[0] == 255 && dec4[1] == 0 && dec4[2] == 0 && dec4[3] == 210);
    assert(dec4[4] == 0 && dec4[5] == 0 && dec4[6] == 255 && dec4[7] == 190);
    assert(dec4[8] == 170 && dec4[9] == 0 && dec4[10] == 85 && dec4[11] == 210);
    assert(dec4[12] == 85 && dec4[13] == 0 && dec4[14] == 170 && dec4[15] == 210);

    /* a0 <= a1 mode: a[2..5] = {70, 90, 110, 130}, a[6] = 0, a[7] = 255
     * Pack 6 3-bit indices {2, 3, 4, 5, 6, 7} into abits = 2|(3<<3)|(4<<6)|(5<<9)|(6<<12)|(7<<15) = 0x3EB1A */
    uint8_t bc3_a6[16] = {
        50, 150, 0x1A, 0xEB, 0x03, 0x00, 0x00, 0x00,
        0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0
    };
    nt_rdr_popup_decode_bc3_rgba(bc3_a6, 4, 4, dec4);
    assert(dec4[0 * 4 + 3] == 70 && dec4[1 * 4 + 3] == 90 &&
           dec4[2 * 4 + 3] == 110 && dec4[3 * 4 + 3] == 130 &&
           dec4[4 * 4 + 3] == 0 && dec4[5 * 4 + 3] == 255);

    /* Candidate filter checks */
    assert(nt_rdr_popup_is_candidate(80, 80, NT_RDR_POPUP_NVN_FMT_BC3, 1, 1));
    assert(nt_rdr_popup_is_candidate(64, 64, NT_RDR_POPUP_NVN_FMT_BC3, 1, 1));
    assert(!nt_rdr_popup_is_candidate(80, 80, NT_RDR_POPUP_NVN_FMT_BC3, 1, 5));
    assert(!nt_rdr_popup_is_candidate(64, 64, 0x42, 1, 1));
    assert(!nt_rdr_popup_is_candidate(40, 40, NT_RDR_POPUP_NVN_FMT_BC3, 1, 1));
    assert(!nt_rdr_popup_is_candidate(80, 80, NT_RDR_POPUP_NVN_FMT_BC3, 2, 1));

    /* Known-hash tracker works independently of current mode (for live auto switching) */
    assert(nt_rdr_popup_is_known_hash(80, 80, NT_RDR_POPUP_HASH_A));
    assert(nt_rdr_popup_is_known_hash(64, 64, NT_RDR_POPUP_HASH_LSTICK_L));
    assert(!nt_rdr_popup_is_known_hash(80, 80, 0x12345678u));
    assert(!nt_rdr_popup_is_known_hash(64, 64, NT_RDR_POPUP_HASH_A));

    /* Switch mode never substitutes (uses decoded original BC3 pixels) */
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_A, NT_RDR_PROMPTS_SWITCH, true) == NT_RDR_POPUP_ICON_NONE);
    assert(nt_rdr_popup_match_hash(64, 64, NT_RDR_POPUP_HASH_LSTICK_L, NT_RDR_PROMPTS_SWITCH, false) == NT_RDR_POPUP_ICON_NONE);

    /* KBM mappings with DM_RDR_PC_KEYS=1 */
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_A, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_ENTER);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_B, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_ESC);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_X, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_E);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_Y, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_SPC);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_L, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_TAB);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_R, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_Q);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_ZL, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_Z);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_ZR, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_X);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_LSTICK_BG, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_STICK_BG);
    assert(nt_rdr_popup_match_hash(64, 64, NT_RDR_POPUP_HASH_LSTICK_L, NT_RDR_PROMPTS_KBM, true) == NT_RDR_POPUP_ICON_KBM_WASD);

    /* KBM mappings with DM_RDR_PC_KEYS=0 (default front_mac.m key_bit layout) */
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_A, NT_RDR_PROMPTS_KBM, false) == NT_RDR_POPUP_ICON_KBM_J);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_B, NT_RDR_PROMPTS_KBM, false) == NT_RDR_POPUP_ICON_KBM_K);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_X, NT_RDR_PROMPTS_KBM, false) == NT_RDR_POPUP_ICON_KBM_U);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_Y, NT_RDR_PROMPTS_KBM, false) == NT_RDR_POPUP_ICON_KBM_I);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_L, NT_RDR_PROMPTS_KBM, false) == NT_RDR_POPUP_ICON_KBM_Q);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_R, NT_RDR_PROMPTS_KBM, false) == NT_RDR_POPUP_ICON_KBM_E);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_ZL, NT_RDR_PROMPTS_KBM, false) == NT_RDR_POPUP_ICON_KBM_Z);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_ZR, NT_RDR_PROMPTS_KBM, false) == NT_RDR_POPUP_ICON_KBM_C);

    /* PS4 mappings matching pad_apple.h positional GameController mapping */
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_A, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_PS4_CIRCLE);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_B, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_PS4_CROSS);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_X, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_PS4_TRIANGLE);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_Y, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_PS4_SQUARE);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_L, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_PS4_L1);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_R, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_PS4_R1);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_ZL, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_PS4_L2);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_ZR, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_PS4_R2);
    assert(nt_rdr_popup_match_hash(80, 80, NT_RDR_POPUP_HASH_LSTICK_BG, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_NONE);
    assert(nt_rdr_popup_match_hash(64, 64, NT_RDR_POPUP_HASH_LSTICK_L, NT_RDR_PROMPTS_PS4, true) == NT_RDR_POPUP_ICON_NONE);

    /* Render every icon under UBSan and verify non-empty opaque output */
    uint8_t buf[80 * 80 * 4];
    for (int ic = NT_RDR_POPUP_ICON_KBM_ENTER; ic <= NT_RDR_POPUP_ICON_PS4_R2; ic++) {
        uint32_t dim = (ic == NT_RDR_POPUP_ICON_KBM_WASD) ? 64u : 80u;
        nt_rdr_popup_render_rgba((NtRdrPopupIcon)ic, dim, dim, buf);
        assert(has_opaque_pixels(buf, dim, dim));
    }

    printf("test_rdr_popup_icons: PASS (FNV-1a + BC3 decode + PC/default KBM + positional PS4 + 23 icons)\n");
    return 0;
}
