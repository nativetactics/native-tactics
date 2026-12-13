#define NT_RDR_PC_KEYS_OWNER
#include "nt_rdr_pc_keys.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>

int main(void) {
    assert(nt_rdr_confirm_screen(false, true, false, false) == NT_RDR_SCREEN_PAUSE);
    assert(nt_rdr_confirm_screen(false, true, true, false) == NT_RDR_SCREEN_MAP);
    assert(nt_rdr_confirm_screen(false, true, false, true) == NT_RDR_SCREEN_SATCHEL);
    assert(nt_rdr_confirm_screen(false, true, true, true) == NT_RDR_SCREEN_NONE);
    assert(nt_rdr_confirm_screen(true, true, true, false) == NT_RDR_SCREEN_NONE);
    NtRdrConfirmPadRoute confirm = {0};
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_NONE, DM_BTN_B, 0) == DM_BTN_B);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_PAUSE, DM_BTN_B | DM_BTN_X, 0) == DM_BTN_X);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_PAUSE, 0, DM_BTN_B) == 0);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_PAUSE, DM_BTN_B, DM_BTN_B) == DM_BTN_A);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_MAP, DM_BTN_B, DM_BTN_B) == 0);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_MAP, 0, 0) == 0);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_MAP, 0, DM_BTN_A) == DM_BTN_B);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_SATCHEL, DM_BTN_A, 0) == DM_BTN_B);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_NONE, DM_BTN_A, 0) == 0);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_NONE, 0, 0) == 0);
    assert(nt_rdr_confirm_pad_bits(&confirm, NT_RDR_SCREEN_NONE, DM_BTN_A, DM_BTN_A) == DM_BTN_A);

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
        {11, DM_BTN_MINUS}, {46, 0}, {59, DM_BTN_LS}, {8, DM_BTN_RS}, {4, DM_BTN_UP},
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

    // M key direct map toggle state machine (3D -> Plus -> Pause FUI -> A -> Map, and Map -> Plus -> 3D)
    const uint64_t t0 = UINT64_C(1000000000);
    nt_rdr_map_toggle_trigger(t0, NT_RDR_MINIUI_NONE, NT_RDR_MENU_NONE, false);
    assert(nt_rdr_map_toggle_buttons(t0 + 1000, NT_RDR_MENU_NONE, false, false) == DM_BTN_PLUS);
    assert(nt_rdr_map_toggle_buttons(t0 + NT_RDR_MAP_TOGGLE_PULSE_NS, NT_RDR_MENU_NONE, false, false) == 0);
    // Pause FUI opens -> waits settle -> pulses A
    uint64_t t_fui = t0 + NT_RDR_MAP_TOGGLE_PULSE_NS + 50000000;
    assert(nt_rdr_map_toggle_buttons(t_fui, NT_RDR_MENU_FUI, false, false) == 0);
    assert(nt_rdr_map_toggle_buttons(t_fui + NT_RDR_MAP_TOGGLE_SETTLE_NS, NT_RDR_MENU_FUI, false, false) == DM_BTN_A);
    assert(nt_rdr_map_toggle_buttons(t_fui + NT_RDR_MAP_TOGGLE_SETTLE_NS + 1000, NT_RDR_MENU_FUI, true, false) == 0); // on map -> done!

    // Pressing M while on Map closes straight back to 3D via Plus
    uint64_t t1 = t_fui + 500000000;
    nt_rdr_map_toggle_trigger(t1, NT_RDR_MINIUI_NONE, NT_RDR_MENU_FUI, true);
    assert(nt_rdr_map_toggle_buttons(t1 + 1000, NT_RDR_MENU_FUI, true, false) == DM_BTN_PLUS);
    assert(nt_rdr_map_toggle_buttons(t1 + NT_RDR_MAP_TOGGLE_PULSE_NS, NT_RDR_MENU_NONE, false, false) == 0);

    // Physical gamepad cancels active toggle
    uint64_t t2 = t1 + 500000000;
    nt_rdr_map_toggle_trigger(t2, NT_RDR_MINIUI_NONE, NT_RDR_MENU_NONE, false);
    assert(nt_rdr_map_toggle_buttons(t2 + 1000, NT_RDR_MENU_NONE, false, true) == 0);
    assert(nt_rdr_map_toggle_buttons(t2 + 2000, NT_RDR_MENU_NONE, false, false) == 0);

    puts("test_rdr_pc_keys: PASS (PC bindings, B=Satchel, M=Map toggle, MiniUI capture guard, EULA scroll, gamepad yield)");
    return 0;
}
