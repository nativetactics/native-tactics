#define NT_RDR_PC_KEYS_OWNER
#include "nt_rdr_pc_keys.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>

int main(void) {
    // Activation rules
    assert(nt_rdr_pc_keys_requested(NT_RDR_TITLE_ID, "1", NULL));
    assert(nt_rdr_pc_keys_requested(NT_RDR_TITLE_ID, NULL, "1"));
    assert(!nt_rdr_pc_keys_requested(NT_RDR_TITLE_ID, "0", "1"));
    assert(!nt_rdr_pc_keys_requested("010067300059A000", "1", "1"));

    // Core PC bindings
    assert(nt_rdr_pc_key(36) == DM_BTN_A);     // Return
    assert(nt_rdr_pc_key(15) == DM_BTN_A);     // R
    assert(nt_rdr_pc_key(51) == DM_BTN_B);     // Backspace
    assert(nt_rdr_pc_key(53) == DM_BTN_B);     // Esc
    assert(nt_rdr_pc_key(56) == DM_BTN_B);     // Left Shift
    assert(nt_rdr_pc_key(14) == DM_BTN_X);     // E
    assert(nt_rdr_pc_key(49) == DM_BTN_Y);     // Space
    assert(nt_rdr_pc_key(12) == DM_BTN_R);     // Q
    assert(nt_rdr_pc_key(48) == DM_BTN_L);     // Tab
    assert(nt_rdr_pc_key(35) == DM_BTN_PLUS);  // P
    assert(nt_rdr_pc_key(122) == DM_BTN_PLUS); // F1
    assert(nt_rdr_pc_key(46) == DM_BTN_MINUS); // M
    assert(nt_rdr_pc_key(59) == DM_BTN_LS);    // Left Ctrl
    assert(nt_rdr_pc_key(8) == DM_BTN_RS);     // C
    assert(nt_rdr_pc_key(4) == DM_BTN_UP);     // H

    // MiniUI state transitions & capture block
    assert(!nt_rdr_miniui_blocks_capture(NT_RDR_MINIUI_NONE));
    assert(nt_rdr_miniui_blocks_capture(NT_RDR_MINIUI_MENU));
    assert(nt_rdr_miniui_blocks_capture(NT_RDR_MINIUI_EULA));

    nt_rdr_miniui_set(1, 0x123456);
    assert(nt_rdr_miniui_mode() == NT_RDR_MINIUI_MENU);
    nt_rdr_miniui_set(1, 0xbdad98);
    assert(nt_rdr_miniui_mode() == NT_RDR_MINIUI_EULA);

    // EULA scroll wheel injection + physical gamepad priority
    nt_rdr_eula_wheel(-4.0f);
    float disp = 0.0f;
    nt_rdr_eula_scroll(&disp, -3200.0f, true);  // physical pad active -> yields!
    assert(disp == 0.0f);
    nt_rdr_eula_wheel(-4.0f);
    nt_rdr_eula_scroll(&disp, -3200.0f, false); // keyboard/mouse -> applies -4 * 100 = -400
    assert(fabsf(disp - (-400.0f)) < 0.01f);

    nt_rdr_miniui_set(0, 0);
    assert(nt_rdr_miniui_mode() == NT_RDR_MINIUI_NONE);

    // Pad deadzone threshold
    const int32_t idle[4] = {0, 0, 0, 0};
    const int32_t moved[4] = {0, 10000, 0, 0};
    assert(!nt_rdr_pad_has_input(0, idle));
    assert(nt_rdr_pad_has_input(DM_BTN_A, idle));
    assert(nt_rdr_pad_has_input(0, moved));

    puts("test_rdr_pc_keys: PASS (PC bindings, MiniUI capture guard, EULA scroll, gamepad yield)");
    return 0;
}
