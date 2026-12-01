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
    const struct { unsigned short key; uint64_t button; } gameplay[] = {
        {36, 0}, {76, 0}, {51, 0}, {53, DM_BTN_PLUS},
        {15, DM_BTN_A}, {38, DM_BTN_A}, {40, DM_BTN_B},
        {56, DM_BTN_B}, {60, DM_BTN_B}, {14, DM_BTN_X}, {49, DM_BTN_Y},
        {12, DM_BTN_R}, {48, DM_BTN_L}, {35, DM_BTN_PLUS}, {122, DM_BTN_PLUS},
        {46, DM_BTN_MINUS}, {59, DM_BTN_LS}, {8, DM_BTN_RS}, {4, DM_BTN_UP},
    };
    for (size_t i = 0; i < sizeof gameplay / sizeof gameplay[0]; i++)
        assert(nt_rdr_pc_key(gameplay[i].key, NT_RDR_MINIUI_NONE, NT_RDR_MENU_NONE) == gameplay[i].button);
    const struct { NtRdrMenu menu; uint64_t confirm, back; } menus[] = {
        {NT_RDR_MENU_START, DM_BTN_PLUS, DM_BTN_B},
        {NT_RDR_MENU_FUI, DM_BTN_A, DM_BTN_B},
        {NT_RDR_MENU_SWF, DM_BTN_B, DM_BTN_A},
    };
    for (size_t i = 0; i < sizeof menus / sizeof menus[0]; i++) {
        NtRdrMenu menu = menus[i].menu;
        assert(nt_rdr_pc_key(36, NT_RDR_MINIUI_NONE, menu) == menus[i].confirm);
        assert(nt_rdr_pc_key(76, NT_RDR_MINIUI_NONE, menu) == menus[i].confirm);
        assert(nt_rdr_pc_key(51, NT_RDR_MINIUI_NONE, menu) == menus[i].back);
        assert(nt_rdr_pc_key(53, NT_RDR_MINIUI_NONE, menu) == menus[i].back);
        assert(nt_rdr_pc_key(56, NT_RDR_MINIUI_NONE, menu) == 0);
        assert(nt_rdr_pc_key(60, NT_RDR_MINIUI_NONE, menu) == 0);
    }
    for (NtRdrMiniUI mini = NT_RDR_MINIUI_MENU; mini <= NT_RDR_MINIUI_EULA; mini++) {
        for (NtRdrMenu menu = NT_RDR_MENU_NONE; menu <= NT_RDR_MENU_SWF; menu++) {
            assert(nt_rdr_pc_key(36, mini, menu) == DM_BTN_A);
            assert(nt_rdr_pc_key(76, mini, menu) == DM_BTN_A);
            assert(nt_rdr_pc_key(51, mini, menu) == DM_BTN_B);
            assert(nt_rdr_pc_key(53, mini, menu) == DM_BTN_B);
            assert(nt_rdr_pc_key(56, mini, menu) == 0);
        }
    }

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
