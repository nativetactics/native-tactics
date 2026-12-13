#include <assert.h>
#include <stdio.h>

#include "nt_lego_pc_keys.h"

static void test_independent_player2_map(const char *title) {
    key_map primary, secondary;
    key_map_default(&primary);
    nt_lego_pc_keys_apply(&primary, title, "1");
    assert(!key_map_parse(&primary, "LUp=17"));

    assert(nt_lego_pc_player2_override(&secondary, &primary, true, "A=86,B=87,Plus=89,Minus=91"));
    assert(primary.fn[17] == IM_LUP && primary.fn[13] < 0 && secondary.fn[17] < 0);
    assert(secondary.fn[126] == IM_LUP && secondary.fn[86] == IM_LEGO_J && secondary.fn[87] == IM_LEGO_K);
    assert(secondary.fn[89] == im_name("Plus", 4) && secondary.fn[91] == im_name("Minus", 5));
    assert(secondary.fn[76] < 0 && secondary.fn[83] < 0 && secondary.fn[84] < 0 && secondary.fn[88] < 0);

    const key_map good = secondary;
    assert(!nt_lego_pc_player2_override(&secondary, &primary, true, NULL));
    key_map with_ctrl = primary;
    assert(!key_map_parse(&with_ctrl, "L=59"));
    assert(!nt_lego_pc_player2_override(&secondary, &with_ctrl, true, "A=86,B=59"));
    assert(!nt_lego_pc_player2_override(&secondary, &primary, true, "A=17"));
    assert(!nt_lego_pc_player2_override(&secondary, &primary, true, "A=53"));
    assert(!nt_lego_pc_player2_override(&secondary, &primary, true, "Plus=103"));
    assert(!nt_lego_pc_player2_override(&secondary, &primary, false, "A=103"));
    assert(!nt_lego_pc_player2_override(&secondary, &primary, true, "Plus=none"));
    assert(!memcmp(&good, &secondary, sizeof secondary));
    assert(nt_lego_pc_player2_override(&secondary, &primary, true, "A=86,B=59"));
    assert(key_map_fn(&secondary, 59) == IM_LEGO_K);

    assert(nt_lego_pc_player2_override(&secondary, &primary, false, "A=17,B=none"));
    assert(primary.fn[17] == IM_LUP && secondary.fn[17] == IM_LEGO_J);
    assert(secondary.fn[38] < 0 && secondary.fn[40] < 0 && secondary.fn[83] < 0 && secondary.fn[84] < 0);
    assert(secondary.fn[13] == IM_LUP && secondary.fn[126] == IM_LUP);
}

static void test_vehicle_altitude(const char *title) {
    key_map primary, secondary;
    key_state state = {0};
    key_map_default(&primary);
    nt_lego_pc_context_map(&primary, title, "1");
    nt_lego_pc_player2_map(&secondary, &primary, true);

    assert(key_state_event(&state, &primary, 15, 1, 0));  /* R */
    uint64_t held = nt_lego_pc_keyboard_buttons(&state, false);
    assert(held == NT_LEGO_PC_ALTITUDE_DOWN && nt_lego_pc_altitude(0, held) == -1);
    assert(key_state_event(&state, &primary, 45, 1, 0));  /* N */
    held = nt_lego_pc_keyboard_buttons(&state, false);
    assert(held == NT_LEGO_PC_ALTITUDE_MASK && nt_lego_pc_altitude(0, held) == 1);
    assert(nt_lego_pc_altitude(-0.25f, held) == -0.25f);
    assert(key_state_event(&state, &primary, 15, 0, 0));
    assert(key_state_event(&state, &primary, 45, 0, 0));
    assert(nt_lego_pc_keyboard_buttons(&state, false) == 0);

    assert(key_state_event(&state, &secondary, 69, 1, 0));  /* Num Plus */
    assert(nt_lego_pc_keyboard_buttons(&state, false) == NT_LEGO_PC_ALTITUDE_DOWN);
    assert(key_state_event(&state, &secondary, 69, 0, 0));
    assert(key_state_event(&state, &secondary, 78, 1, 0));  /* Num Minus */
    assert(nt_lego_pc_keyboard_buttons(&state, false) == NT_LEGO_PC_ALTITUDE_UP);
}

static void test_contextual_keys(const char *title) {
    const uint64_t jk = NT_LEGO_PC_J | NT_LEGO_PC_K;
    key_map map;
    key_state state = {0};
    key_map_default(&map);
    nt_lego_pc_context_map(&map, title, "1");
    assert(key_state_event(&state, &map, 38, 1, 0));
    assert(key_state_buttons(state.held) == NT_LEGO_PC_J);
    assert(key_state_event(&state, &map, 40, 1, 0));
    assert(key_state_buttons(state.held) == jk);
    assert(key_state_event(&state, &map, 38, 0, 0));
    assert(key_state_buttons(state.held) == NT_LEGO_PC_K);
    assert(key_state_event(&state, &map, 40, 0, 0));
    assert(!key_state_buttons(state.held));

    NtLegoPcRoute route = {0};
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_UNSCOPED, NT_LEGO_PC_J, 0) == DM_BTN_A);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_WALK, NT_LEGO_PC_J, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_WALK, 0, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_REPEAT, NT_LEGO_PC_J, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_WALK, NT_LEGO_PC_J | DM_BTN_Y, 0) == (DM_BTN_B | DM_BTN_Y));
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_REPEAT, NT_LEGO_PC_J, 0) == DM_BTN_B);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_DRIVE, NT_LEGO_PC_J | DM_BTN_B, 0) == DM_BTN_B);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_DRIVE, NT_LEGO_PC_K, 0) == DM_BTN_ZR);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_DRIVE, jk, 0) == (DM_BTN_ZL | DM_BTN_ZR));
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_MENU, jk | DM_BTN_X, 0) == DM_BTN_X);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_MENU, 0, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_MENU, 0, NT_LEGO_PC_K) == DM_BTN_B);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_WALK, 0, NT_LEGO_PC_K) == DM_BTN_A);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_WALK, NT_LEGO_PC_J, 0) == DM_BTN_B);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_UNSCOPED, 0, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_UNSCOPED, NT_LEGO_PC_J, 0) == DM_BTN_A);
}

static void test_scanner_keys(void) {
    NtLegoPcRoute first = {0}, second = {0};
    const uint64_t non_scanner = NT_LEGO_PC_SPACE | NT_LEGO_PC_CTRL | NT_LEGO_PC_PEDAL_FORWARD;
    assert(nt_lego_pc_route(&first, NT_LEGO_PC_WALK, NT_LEGO_PC_J, 0) == DM_BTN_B);
    assert(!nt_lego_pc_route(&first, NT_LEGO_PC_SCANNER, NT_LEGO_PC_J, 0));
    assert(!nt_lego_pc_route(&first, NT_LEGO_PC_SCANNER, non_scanner, 0));
    assert(nt_lego_pc_route(&first, NT_LEGO_PC_SCANNER, NT_LEGO_PC_K, 0) == DM_BTN_A);
    assert(nt_lego_pc_route(&first, NT_LEGO_PC_REPEAT, NT_LEGO_PC_K, 0) == DM_BTN_A);
    assert(nt_lego_pc_route(&second, NT_LEGO_PC_MENU, NT_LEGO_PC_K, 0) == DM_BTN_B);
    assert(!nt_lego_pc_route(&first, NT_LEGO_PC_MENU, NT_LEGO_PC_K, 0));
    assert(nt_lego_pc_route(&first, NT_LEGO_PC_SCANNER, DM_BTN_R, NT_LEGO_PC_J) == (DM_BTN_R | DM_BTN_B));
}

static void test_digital_left(const char *title) {
    key_map map;
    key_map_default(&map);
    assert(key_map_fn(&map, 14) == im_name("R", 1));
    nt_lego_pc_context_map(&map, title, "1");
    key_state state = {0};
    assert(key_state_event(&state, &map, 14, 1, 0));  /* E */
    assert(key_state_buttons(state.held) == DM_BTN_LEFT);
    assert(key_state_event(&state, &map, 123, 1, 0));  /* Left arrow */
    assert(key_state_event(&state, &map, 14, 0, 0));
    assert(key_state_buttons(state.held) == DM_BTN_LEFT);
    assert(key_state_event(&state, &map, 123, 0, 0));
    assert(!state.held);
    assert(!key_map_parse(&map, "R=14"));
    assert(key_map_fn(&map, 14) == im_name("R", 1));
}

static void test_disguise_and_vehicle(const char *title) {
    key_map map;
    key_state state = {0};
    key_map_default(&map);
    nt_lego_pc_context_map(&map, title, "1");
    assert(key_state_event(&state, &map, 49, 1, 0));  /* Space */
    assert(key_state_buttons(state.held) == NT_LEGO_PC_SPACE);
    assert(key_state_event(&state, &map, 59, 1, 0));  /* Left Control */
    assert(key_state_buttons(state.held) == (NT_LEGO_PC_SPACE | NT_LEGO_PC_CTRL));
    assert(!key_state_event(&state, &map, 62, 1, 0)); /* Right Control */
    assert(key_state_event(&state, &map, 59, 0, 0));
    assert(key_state_event(&state, &map, 49, 0, 0));
    assert(!state.held);

    NtLegoPcRoute route = {0};
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_MENU, 0, NT_LEGO_PC_SPACE | NT_LEGO_PC_CTRL) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_WALK, NT_LEGO_PC_SPACE, 0) == DM_BTN_ZR);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_DRIVE, NT_LEGO_PC_SPACE, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_DRIVE, 0, NT_LEGO_PC_CTRL) == DM_BTN_L);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_DRIVE, 0, NT_LEGO_PC_SPACE) == DM_BTN_R);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_WALK, 0, NT_LEGO_PC_CTRL) == DM_BTN_ZL);
    assert(input_map_valid("L=59", 0));
    assert(!input_map_valid("L=55", 0));

    NtLegoPcControlTap tap = {0};
    assert(!nt_lego_pc_control_event(&tap, false, true));
    assert(!nt_lego_pc_control_event(&tap, true, true));
    assert(nt_lego_pc_control_event(&tap, false, true));
    assert(!nt_lego_pc_control_event(&tap, true, true));
    tap.armed = false;  /* a chord or pointer press */
    assert(!nt_lego_pc_control_event(&tap, true, true));
    assert(!nt_lego_pc_control_event(&tap, false, true));
    assert(!nt_lego_pc_control_event(&tap, true, false));
    assert(!nt_lego_pc_control_event(&tap, false, true));
    assert(!nt_lego_pc_control_event(&tap, true, true));
    assert(!nt_lego_pc_control_event(&tap, false, false));  /* input source changed */

    assert(!nt_lego_pc_control_for_driver(&tap, true, true, true) && tap.braking);
    assert(!nt_lego_pc_control_for_driver(&tap, true, true, false) && tap.braking);
    assert(!nt_lego_pc_control_for_driver(&tap, false, true, false) && !tap.braking);
    assert(!nt_lego_pc_control_for_driver(&tap, true, true, false) && !tap.braking);
    assert(!nt_lego_pc_control_for_driver(&tap, true, true, true) && !tap.braking);
    assert(nt_lego_pc_control_for_driver(&tap, false, true, true));
    assert(nt_lego_pc_brake_chord(0) && nt_lego_pc_brake_chord(13) && !nt_lego_pc_brake_chord(49));
}

static void test_mission_start(void) {
    NtLegoPcRoute route = {0};
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, NT_LEGO_PC_J, 0, NT_LEGO_MISSION_NONE) == DM_BTN_ZL);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, NT_LEGO_PC_J, 0, NT_LEGO_MISSION_START) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_REPEAT, NT_LEGO_PC_J, 0) == 0);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, 0, 0, NT_LEGO_MISSION_START) == 0);
    const uint64_t forward = NT_LEGO_PC_J | NT_LEGO_PC_PEDAL_FORWARD;
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, forward, 0, NT_LEGO_MISSION_START) == (DM_BTN_B | DM_BTN_ZR));
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_REPEAT, forward, 0) == (DM_BTN_B | DM_BTN_ZR));
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, forward, 0, NT_LEGO_MISSION_NONE) == DM_BTN_ZR);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_MENU, 0, 0, NT_LEGO_MISSION_START) == 0);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_MENU, 0, NT_LEGO_PC_K, NT_LEGO_MISSION_START) == DM_BTN_A);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_MENU, 0, NT_LEGO_PC_J, NT_LEGO_MISSION_START) == DM_BTN_B);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, 0, NT_LEGO_PC_K, NT_LEGO_MISSION_NONE) == DM_BTN_ZR);
    puts("LEGO mission: raw A/B parity, pedals, repeated poll and no held-key transition passed");
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, NT_LEGO_PC_J, 0, NT_LEGO_MISSION_START) == DM_BTN_B);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, NT_LEGO_PC_J, 0, NT_LEGO_MISSION_FAILURE) == 0);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_REPEAT, NT_LEGO_PC_J, 0, NT_LEGO_MISSION_NONE) == 0);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, 0, 0, NT_LEGO_MISSION_FAILURE) == 0);
    assert(nt_lego_pc_route_with_mission(&route, NT_LEGO_PC_ROAD, DM_BTN_X, NT_LEGO_PC_J, NT_LEGO_MISSION_FAILURE)
           == (DM_BTN_X | DM_BTN_B));
}

static void test_road_pedals(void) {
    key_map map;
    key_state state = {0};
    NtLegoPcRoute route = {0};
    key_map_default(&map);
    assert(nt_lego_pc_default_pedals(NULL) && nt_lego_pc_default_pedals(""));
    assert(!nt_lego_pc_default_pedals("LUp=13"));
    assert(key_state_event(&state, &map, 13, 1, 0));  /* W */
    assert(nt_lego_pc_keyboard_buttons(&state, false) == 0);
    const uint64_t forward = nt_lego_pc_keyboard_buttons(&state, true);
    assert(forward == NT_LEGO_PC_PEDAL_FORWARD);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_WALK, forward, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_ROAD, forward, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_ROAD, 0, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_ROAD, forward | DM_BTN_X, 0) == (DM_BTN_ZR | DM_BTN_X));
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_REPEAT, forward, 0) == DM_BTN_ZR);
    assert(key_state_event(&state, &map, 1, 1, 0));  /* S */
    assert(nt_lego_pc_keyboard_buttons(&state, true) == NT_LEGO_PC_PEDAL_MASK);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_ROAD, NT_LEGO_PC_PEDAL_MASK, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_ROAD, NT_LEGO_PC_PEDAL_BACK, 0) == DM_BTN_ZL);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_DRIVE, NT_LEGO_PC_PEDAL_BACK, 0) == 0);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_DRIVE, NT_LEGO_PC_J, 0) == DM_BTN_ZL);
    assert(nt_lego_pc_route(&route, NT_LEGO_PC_ROAD, 0, NT_LEGO_PC_K) == DM_BTN_ZR);
    key_state_clear(&state);
    assert(nt_lego_pc_keyboard_buttons(&state, true) == 0);
}

static void test_pda_keys(const key_map *map) {
    key_state state = {0};
    assert(key_state_event(&state, map, 34, 1, 0));  /* I */
    assert(key_state_buttons(state.held) == DM_BTN_MINUS);
    assert(key_state_event(&state, map, 48, 1, 0));  /* Tab */
    assert(key_state_event(&state, map, 34, 0, 0));
    assert(key_state_buttons(state.held) == DM_BTN_MINUS);
    assert(key_state_event(&state, map, 48, 0, 0));
    assert(!state.held);

    assert(key_state_event(&state, map, 18, 1, 0));  /* 1 */
    assert(key_state_buttons(state.held) == DM_BTN_DOWN);
    assert(key_state_event(&state, map, 18, 0, 0));
    assert(key_state_event(&state, map, 19, 1, 0));  /* 2 */
    assert(key_state_buttons(state.held) == DM_BTN_RIGHT);
    assert(key_state_event(&state, map, 19, 0, 0));
    assert(key_state_event(&state, map, 20, 1, 0));  /* 3 */
    assert(key_state_buttons(state.held) == DM_BTN_UP);
    assert(key_state_event(&state, map, 20, 0, 0));
    assert(!state.held);
}

static void test_shell_shortcuts(void) {
    key_map map;
    key_map_default(&map);
    key_state state = {0};
    assert(nt_lego_pc_key_event(&state, &map, 36, 1, 0, false));
    assert(!nt_lego_pc_key_event(&state, &map, 36, 1, 0, true));
    assert(nt_lego_pc_keyboard_buttons(&state, false) == DM_BTN_PLUS);
    assert(nt_lego_pc_key_event(&state, &map, 36, 0, 0, true));
    assert(nt_lego_pc_key_event(&state, &map, 36, 1, 0, true));
    assert(nt_lego_pc_keyboard_buttons(&state, false) == NT_LEGO_PC_SHELL_CONFIRM);
    assert(nt_lego_pc_key_event(&state, &map, 53, 1, 0, true));
    assert(nt_lego_pc_key_event(&state, &map, 51, 1, 0, true));
    assert(nt_lego_pc_key_event(&state, &map, 53, 0, 0, false));
    assert(nt_lego_pc_keyboard_buttons(&state, false) == NT_LEGO_PC_SHELL_MASK);
    assert(nt_lego_pc_key_event(&state, &map, 51, 0, 0, false));
    assert(nt_lego_pc_key_event(&state, &map, 36, 0, 0, false));
    assert(!nt_lego_pc_key_event(&state, &map, 53, 1, 0, false));
    assert(!nt_lego_pc_keyboard_buttons(&state, false));

    map.fn[36] = im_name("R", 1);
    map.fn[53] = im_name("L", 1);
    assert(nt_lego_pc_key_event(&state, &map, 36, 1, 0, true));
    assert(nt_lego_pc_key_event(&state, &map, 53, 1, 0, true));
    assert(nt_lego_pc_keyboard_buttons(&state, false) == (DM_BTN_R | DM_BTN_L));
    assert(nt_lego_pc_game_buttons(NT_LEGO_PC_MENU, NT_LEGO_PC_SHELL_MASK) == (DM_BTN_A | DM_BTN_B));
    assert(!nt_lego_pc_game_buttons(NT_LEGO_PC_WALK, NT_LEGO_PC_SHELL_MASK));
    assert(!nt_lego_pc_game_buttons(NT_LEGO_PC_ROAD, NT_LEGO_PC_SHELL_MASK));
}

static void test_vehicle_handbrake_key(const char *title) {
    key_map primary, secondary;
    key_map_default(&primary);
    nt_lego_pc_keys_apply(&primary, title, "1");
    nt_lego_pc_context_map(&primary, title, "1");
    nt_lego_pc_player2_map(&secondary, &primary, true);

    key_state state = {0};
    assert(key_state_event(&state, &primary, 4, 1, 0));  /* H */
    assert(nt_lego_pc_tag_handbrake(&state, DM_BTN_Y, false) == DM_BTN_Y);
    const uint64_t action = nt_lego_pc_tag_handbrake(&state, DM_BTN_Y, true);
    assert(action == NT_LEGO_PC_HANDBRAKE);
    assert(nt_lego_pc_game_buttons(NT_LEGO_PC_WALK, action) == DM_BTN_Y);
    assert(nt_lego_pc_game_buttons(NT_LEGO_PC_DRIVE, action) == DM_BTN_Y);
    assert(nt_lego_pc_game_buttons(NT_LEGO_PC_ROAD, action) == 0);

    primary.fn[5] = im_name("Y", 1);
    assert(key_state_event(&state, &primary, 5, 1, 0));  /* Another mapped Y */
    assert(nt_lego_pc_tag_handbrake(&state, DM_BTN_Y, true) == (action | DM_BTN_Y));
    assert(key_state_event(&state, &primary, 4, 0, 0));
    assert(nt_lego_pc_tag_handbrake(&state, DM_BTN_Y, true) == DM_BTN_Y);

    key_state_clear(&state);
    assert(key_state_event(&state, &secondary, 85, 1, 0));  /* Num 3 */
    assert(nt_lego_pc_tag_handbrake(&state, DM_BTN_Y, true) == action);
}

static void test_vehicle_pedal_languages(const char *title) {
    key_map primary, secondary;
    key_map_default(&primary);
    nt_lego_pc_context_map(&primary, title, "1");
    nt_lego_pc_player2_map(&secondary, &primary, true);

    static const struct { const char *language; bool jump_accelerates; } languages[] = {
        {"en-US", false}, {"en-GB", false}, {"ru", false}, {"ja", true}, {"ja-JP", true},
    };
    for (size_t i = 0; i < sizeof languages / sizeof languages[0]; ++i) {
        assert(!setenv("DM_LANG", languages[i].language, 1));
        const uint64_t k = languages[i].jump_accelerates ? DM_BTN_ZL : DM_BTN_ZR;
        const uint64_t j = languages[i].jump_accelerates ? DM_BTN_ZR : DM_BTN_ZL;
        key_state state = {0};
        assert(key_state_event(&state, &secondary, 83, 1, 0));  /* Num 1 */
        assert(nt_lego_pc_game_buttons(NT_LEGO_PC_ROAD, nt_lego_pc_keyboard_buttons(&state, false)) == k);
        assert(key_state_event(&state, &secondary, 83, 0, 0));
        assert(key_state_event(&state, &secondary, 84, 1, 0));  /* Num 2 */
        assert(nt_lego_pc_game_buttons(NT_LEGO_PC_DRIVE, nt_lego_pc_keyboard_buttons(&state, false)) == j);
        assert(nt_lego_pc_game_buttons(NT_LEGO_PC_WALK, NT_LEGO_PC_J) == DM_BTN_B);
        assert(nt_lego_pc_game_buttons(NT_LEGO_PC_ROAD, NT_LEGO_PC_PEDAL_FORWARD) == DM_BTN_ZR);
    }
    assert(!unsetenv("DM_LANG"));
    assert(nt_lego_pc_game_buttons(NT_LEGO_PC_ROAD, NT_LEGO_PC_K) == DM_BTN_ZR);
}

int main(void) {
    const char *title = "010085500130A000";
    test_vehicle_handbrake_key(title);
    test_vehicle_pedal_languages(title);
    assert(!setenv("DM_LANG", "en-GB", 1));
    key_map map, stock;
    key_map_default(&map);
    stock = map;

    nt_lego_pc_keys_apply(&map, title, NULL);
    nt_lego_pc_keys_apply(&map, title, "0");
    nt_lego_pc_keys_apply(&map, "0000000000000000", "1");
    assert(!memcmp(&map, &stock, sizeof map));

    nt_lego_pc_keys_apply(&map, title, "1");
    assert(key_map_fn(&map, 38) == key_map_fn(&stock, 38));  /* J */
    assert(key_map_fn(&map, 40) == key_map_fn(&stock, 40));  /* K */
    assert(key_map_fn(&map, 32) == key_map_fn(&stock, 32));  /* U */
    key_state state = {0};
    int32_t lx, ly, rx, ry;
    assert(key_state_event(&state, &map, 13, 1, 0));  /* W */
    assert(key_state_event(&state, &map, 35, 1, 0));  /* P */
    assert(key_state_event(&state, &map, 37, 1, 0));  /* L */
    key_state_sticks(state.held, &lx, &ly, &rx, &ry);
    assert(lx == 0 && ly == DM_STICK_MAX);
    assert(rx == -DM_STICK_MAX && ry == DM_STICK_MAX);
    assert(key_state_event(&state, &map, 41, 1, 1));  /* ;, with Shift held */
    assert(key_state_event(&state, &map, 39, 1, 0));  /* ' */
    key_state_sticks(state.held, &lx, &ly, &rx, &ry);
    assert(rx == 0 && ry == 0);
    assert(key_state_event(&state, &map, 35, 0, 0));
    assert(key_state_event(&state, &map, 37, 0, 0));
    key_state_sticks(state.held, &lx, &ly, &rx, &ry);
    assert(rx == DM_STICK_MAX && ry == -DM_STICK_MAX);

    assert(key_state_event(&state, &map, 4, 1, 0));   /* H */
    assert(key_state_buttons(state.held) == DM_BTN_Y);
    assert(key_state_event(&state, &map, 4, 0, 0));
    assert(!(key_state_buttons(state.held) & DM_BTN_Y));
    key_state_clear(&state);
    assert(!state.held);
    assert(!key_state_event(&state, &map, 41, 0, 0));

    test_pda_keys(&map);
    assert(!key_map_parse(&map, "RUp=50,Y=16,Minus=44"));
    assert(key_map_fn(&map, 35) < 0 && key_map_fn(&map, 4) < 0 && key_map_fn(&map, 34) < 0);
    assert(key_map_fn(&map, 50) == IM_RUP && key_map_fn(&map, 16) == im_name("Y", 1));
    assert(key_map_fn(&map, 48) < 0 && key_map_fn(&map, 44) == im_name("Minus", 5));
    assert(key_map_fn(&map, 126) == key_map_fn(&stock, 126));
    test_contextual_keys(title);
    test_scanner_keys();
    test_digital_left(title);
    test_disguise_and_vehicle(title);
    test_road_pedals();
    test_mission_start();
    test_shell_shortcuts();
    test_vehicle_altitude(title);
    test_independent_player2_map(title);
    puts("LEGO City PC keys: camera, PDA, contextual actions, Shell and independent P2 overrides OK");
    return 0;
}
