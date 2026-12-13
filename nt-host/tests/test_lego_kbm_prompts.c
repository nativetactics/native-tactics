#include <assert.h>
#include <stdio.h>

#include "nt_lego_kbm_prompts.h"
#include "nt_lego_pc_keys.h"

int main(void) {
    assert(!setenv("DM_LANG", "en-GB", 1));
    key_map map;
    key_map_default(&map);
    const int plus = im_name("Plus", 4), a = im_name("A", 1), b = im_name("B", 1);
    assert(nt_lego_prompt_key(&map, plus, -1) == 36);
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_prompt_key(&map, plus, -1)), "Return"));
    assert(!nt_lego_kbm_key_label(false, 36));
    const int codes[] = {56,58,59,60,61,62};
    const char *names[] = {"LShift","LAlt","LCtrl","RShift","RAlt","RCtrl"};
    for (int i = 0; i < 6; ++i) {
        const char *name = nt_lego_kbm_key_label(true, codes[i]);
        assert(name && strlen(name) <= 6 && !strcmp(name, names[i]));
        assert(!nt_lego_kbm_key_label(false, codes[i]));
    }
    assert(nt_lego_prompt_role("START") == NT_LEGO_PROMPT_START);
    assert(nt_lego_prompt_role("menuselect") == NT_LEGO_PROMPT_OTHER);
    assert(nt_lego_prompt_role("menucancel") == NT_LEGO_PROMPT_OTHER);
    assert(nt_lego_prompt_role("start to join") == NT_LEGO_PROMPT_OTHER);
    assert(nt_lego_prompt_role(NULL) == NT_LEGO_PROMPT_OTHER);
    assert(!key_map_parse(&map, "Plus=49"));
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_prompt_key(&map, plus, -1)), "Space"));
    assert(!key_map_parse(&map, "Plus=none"));
    assert(!nt_lego_kbm_key_label(true, nt_lego_prompt_key(&map, plus, -1)));
    assert(!nt_lego_kbm_key_label(true, IM_KEYS));

    nt_lego_pc_context_map(&map, "010085500130A000", "1");
    int select_key = nt_lego_prompt_key(&map, a, IM_LEGO_J);
    int cancel_key = nt_lego_prompt_key(&map, b, IM_LEGO_K);
    assert(!strcmp(nt_lego_kbm_key_label(true, select_key), "J"));
    assert(!strcmp(nt_lego_kbm_key_label(true, cancel_key), "K"));
    assert(nt_lego_pc_menu_buttons(NT_LEGO_PC_J) == DM_BTN_A);
    assert(nt_lego_pc_menu_buttons(NT_LEGO_PC_K) == DM_BTN_B);
    nt_lego_pc_keys_apply(&map, "010085500130A000", "1");
    assert(nt_lego_prompt_role("JUMP") == NT_LEGO_PROMPT_JUMP);
    assert(nt_lego_prompt_role("SPECIAL") == NT_LEGO_PROMPT_INTERACT);
    assert(nt_lego_prompt_role("ACTION") == NT_LEGO_PROMPT_ATTACK);
    assert(nt_lego_prompt_role("TAG") == NT_LEGO_PROMPT_TAG);
    assert(nt_lego_prompt_role("LSTICK") == NT_LEGO_PROMPT_MOVE);
    assert(nt_lego_prompt_role("PADNORTH") == NT_LEGO_PROMPT_OTHER);
    assert(nt_lego_prompt_action_key(&map, NT_LEGO_PROMPT_JUMP) == 38);
    assert(nt_lego_prompt_action_key(&map, NT_LEGO_PROMPT_INTERACT) == 40);
    assert(nt_lego_prompt_action_key(&map, NT_LEGO_PROMPT_ATTACK) == 4);
    assert(nt_lego_prompt_action_key(&map, NT_LEGO_PROMPT_TAG) == 32);
    assert(nt_lego_prompt_uses_wasd(&map));
    map.fn[13] = IM_SHAKE;
    assert(!nt_lego_prompt_uses_wasd(&map));
    key_map_default(&map);
    assert(!key_map_parse(&map, "A=36,B=53"));
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_prompt_key(&map, a, IM_LEGO_J)), "Return"));
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_prompt_key(&map, b, IM_LEGO_K)), "Esc"));

    char tagged[128];
    assert(nt_lego_tag_shell_prompt("Выбрать [[MENUSELECT]]", NT_LEGO_PROMPT_SELECT, tagged, sizeof tagged));
    assert(!strcmp(tagged, "Выбрать [[NTKBSELECT]]"));
    assert(nt_lego_tag_shell_prompt("[[BACK]] Back", NT_LEGO_PROMPT_CANCEL, tagged, sizeof tagged));
    assert(!strcmp(tagged, "[[NTKBCANCEL]] Back"));
    assert(nt_lego_tag_shell_prompt("[[menucancel]] Back", NT_LEGO_PROMPT_CANCEL, tagged, sizeof tagged));
    assert(!strcmp(tagged, "[[NTKBCANCEL]] Back"));
    assert(!nt_lego_tag_shell_prompt("[[LSTICK]]", NT_LEGO_PROMPT_SELECT, tagged, sizeof tagged));
    assert(!nt_lego_tag_shell_prompt("[[MENUCANCEL]]", NT_LEGO_PROMPT_SELECT, tagged, sizeof tagged));
    assert(!nt_lego_tag_shell_prompt("[[BACK]] Back", NT_LEGO_PROMPT_CANCEL, tagged, 14));
    assert(!strcmp(nt_lego_pad_prompt_token("ntkbselect", nt_lego_prompt_role("ntkbselect")), "menuselect"));
    assert(!strcmp(nt_lego_pad_prompt_token("ntkbcancel", nt_lego_prompt_role("ntkbcancel")), "menucancel"));
    assert(!strcmp(nt_lego_pad_prompt_token("tag", nt_lego_prompt_role("tag")), "tag"));
    assert(nt_lego_is_legacy_tag("[T]") && nt_lego_is_legacy_tag("[TAG]"));
    assert(!nt_lego_is_legacy_tag("[X]") && !nt_lego_is_legacy_tag("[S]"));
    assert(!strcmp(nt_lego_pad_prompt_token("back", nt_lego_prompt_role("back")), "back"));

    key_map_default(&map);
    assert(nt_lego_vehicle_hint_key(&map, true, true) == 13);
    assert(nt_lego_vehicle_hint_key(&map, false, true) == 1);
    map.fn[13] = IM_SHAKE;
    assert(nt_lego_vehicle_hint_key(&map, true, true) == -1);
    assert(nt_lego_vehicle_hint_key(&map, false, true) == 1);
    assert(nt_lego_vehicle_hint_key(&map, true, false) == 8);
    assert(nt_lego_vehicle_hint_key(&map, false, false) == 6);
    assert(!key_map_parse(&map, "ZR=12,ZL=14"));
    assert(nt_lego_vehicle_hint_key(&map, true, false) == 12);
    assert(nt_lego_vehicle_hint_key(&map, false, false) == 14);
    key_map_default(&map);
    map.fn[38] = IM_LEGO_J;
    map.fn[40] = IM_LEGO_K;
    assert(nt_lego_vehicle_hint_key(&map, true, false) == 40);
    assert(nt_lego_vehicle_hint_key(&map, false, false) == 38);
    assert(!setenv("DM_LANG", "ja", 1));
    assert(nt_lego_vehicle_hint_key(&map, true, false) == 38);
    assert(nt_lego_vehicle_hint_key(&map, false, false) == 40);
    assert(!key_map_parse(&map, "ZR=none,ZL=none"));
    map.fn[38] = map.fn[40] = -1;
    assert(nt_lego_vehicle_hint_key(&map, true, false) == -1);
    assert(nt_lego_vehicle_hint_key(&map, false, false) == -1);

    assert(nt_lego_replace_vehicle_hint("Hold [[MENUSELECT]] or [[RT]] to accelerate.",
                                        true, "W", tagged, sizeof tagged));
    assert(!strcmp(tagged, "Hold W to accelerate."));
    assert(nt_lego_replace_vehicle_hint("Press [[MENUCANCEL]] or [[LT]] to brake. Hold to reverse.",
                                        false, "S", tagged, sizeof tagged));
    assert(!strcmp(tagged, "Press S to brake. Hold to reverse."));
    assert(nt_lego_replace_vehicle_hint("Нажмите [[menuselect]] или [[rt]]. [[TAG]]",
                                        true, "Q", tagged, sizeof tagged));
    assert(!strcmp(tagged, "Нажмите Q. [[TAG]]"));
    assert(!nt_lego_replace_vehicle_hint("[[MENUSELECT]] [[TAG]] [[RT]]",
                                         true, "W", tagged, sizeof tagged));
    assert(!nt_lego_replace_vehicle_hint("[[MENUSELECT]] or [[LT]]",
                                         true, "W", tagged, sizeof tagged));
    assert(!nt_lego_replace_vehicle_hint("[[MENUSELECT]] or [[RT]]",
                                         true, NULL, tagged, sizeof tagged));
    assert(!nt_lego_replace_vehicle_hint("[[MENUSELECT]] or [[RT]]",
                                         true, "W", tagged, 8));
    assert(nt_lego_altitude_hint_direction(0x3b) == 1);
    assert(nt_lego_altitude_hint_direction(0x3c) == -1);
    assert(nt_lego_altitude_hint_direction(0x3e) == 1);
    assert(nt_lego_altitude_hint_direction(0x3f) == -1);
    assert(nt_lego_altitude_hint_direction(0x3d) == 0);
    assert(nt_lego_replace_vehicle_hint("Удерживайте [[MENUSELECT]] или [[RT]].",
                                        true, "N", tagged, sizeof tagged));
    assert(!strcmp(tagged, "Удерживайте N."));
    assert(nt_lego_replace_vehicle_hint("Hold [[MENUCANCEL]] or [[LT]] to descend.",
                                        false, "R", tagged, sizeof tagged));
    assert(!strcmp(tagged, "Hold R to descend."));
    assert(nt_lego_refresh_pda_map_prompt("[[select]]", "I", true));
    assert(nt_lego_refresh_pda_map_prompt("Num 6", "Num 6", false));
    assert(!nt_lego_refresh_pda_map_prompt("[[select]]", "Num 6", false));
    assert(!nt_lego_refresh_pda_map_prompt("[[BACK]]", "I", true));
    assert(!nt_lego_refresh_pda_map_prompt(NULL, "I", true));
    assert(nt_lego_refresh_scanner_prompt("[[rstick]]", "WASD", NULL, true));
    assert(!nt_lego_refresh_scanner_prompt("WASD", "WASD", NULL, true));
    assert(nt_lego_refresh_scanner_prompt("WASD", "WASD", NULL, false));
    assert(!nt_lego_refresh_scanner_prompt("[[rstick]]", "WASD", NULL, false));
    assert(!nt_lego_refresh_scanner_prompt("[[rstick]]", NULL, NULL, true));
    assert(!nt_lego_refresh_scanner_prompt("", "WASD", NULL, true));
    assert(nt_lego_refresh_scanner_prompt("K", "Num 1", "K", false));
    assert(nt_lego_refresh_scanner_prompt("J", NULL, "J", false));
    assert(nt_lego_refresh_scanner_prompt("[[SPECIAL]]", "Num 1", "K", true));
    assert(!nt_lego_refresh_scanner_prompt("Num 1", "Num 1", "K", true));

    key_map second;
    key_map_default(&map);
    nt_lego_pc_keys_apply(&map, "010085500130A000", "1");
    nt_lego_pc_context_map(&map, "010085500130A000", "1");
    nt_lego_pc_player2_map(&second, &map, true);
    assert(nt_lego_pda_map_key(&map, 0) == 34 && nt_lego_pda_map_key(&second, 1) == 88);
    assert(!strcmp(nt_lego_kbm_key_label(true, 88), "Num 6"));
    assert(!strcmp(nt_lego_scanner_camera_keys(&map, 0), "WASD"));
    assert(!strcmp(nt_lego_scanner_camera_keys(&second, 1), "Arrows"));
    assert(!nt_lego_scanner_camera_keys(&map, 1));
    map.fn[13] = -1;
    second.fn[126] = -1;
    assert(!nt_lego_scanner_camera_keys(&map, 0));
    assert(!nt_lego_scanner_camera_keys(&second, 1));
    key_map_default(&map);
    nt_lego_pc_keys_apply(&map, "010085500130A000", "1");
    nt_lego_pc_context_map(&map, "010085500130A000", "1");
    assert(nt_lego_pc_player2_override(&second, &map, true, "Minus=91,A=86,B=87"));
    assert(nt_lego_pda_map_key(&second, 1) == 91 && !strcmp(nt_lego_kbm_key_label(true, 91), "Num 8"));
    key_map function_keys;
    assert(nt_lego_pc_player2_override(&function_keys, &map, true, "Minus=120,Up=122,Down=99"));
    const int map_key = nt_lego_pda_map_key(&function_keys, 1);
    const int photo_key = nt_lego_pda_communicator_key(&function_keys, 1, NULL, true);
    const int answer_key = nt_lego_pda_communicator_key(&function_keys, 1, NULL, false);
    const char *map_label = nt_lego_kbm_key_label(true, map_key);
    const char *photo_label = nt_lego_kbm_key_label(true, photo_key);
    const char *answer_label = nt_lego_kbm_key_label(true, answer_key);
    assert(map_label && !strcmp(map_label, "F2"));
    assert(photo_label && !strcmp(photo_label, "F1"));
    assert(answer_label && !strcmp(answer_label, "F3"));
    assert(nt_lego_refresh_pda_map_prompt("[[select]]", map_label, true));
    assert(nt_lego_refresh_pda_map_prompt("F2", map_label, false));
    assert(!nt_lego_kbm_key_label(false, map_key));
    assert(nt_lego_replace_communicator_hint("Нажмите [[PADUP]]!", true, photo_label, tagged, sizeof tagged));
    assert(!strcmp(tagged, "Нажмите F1!"));
    assert(nt_lego_replace_communicator_hint("Нажмите [[PADDOWN]]!", false, answer_label, tagged, sizeof tagged));
    assert(!strcmp(tagged, "Нажмите F3!"));
    assert(!strcmp(nt_lego_kbm_key_label(true, 69), "Num +"));
    assert(!strcmp(nt_lego_kbm_key_label(true, 78), "Num -"));
    assert(!nt_lego_kbm_key_label(true, 103)); /* F11 is reserved by the AppKit monitor. */
    for (int code = 0; code < IM_KEYS; ++code) {
        const char *label = nt_lego_kbm_key_label(true, code);
        assert(!label || strlen(label) < 7);
    }
    assert(nt_lego_prompt_action_key(&second, NT_LEGO_PROMPT_JUMP) == 86);
    assert(nt_lego_prompt_action_key(&second, NT_LEGO_PROMPT_INTERACT) == 87);
    key_map_default(&map);
    nt_lego_pc_keys_apply(&map, "010085500130A000", "1");
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_pda_communicator_key(&map, 0, NULL, false)), "1"));
    nt_lego_pc_player2_map(&second, &map, true);
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_pda_communicator_key(&second, 1, NULL, false)), "Num 8"));
    assert(nt_lego_pda_communicator_key(&map, 0, &second, false) == 18);
    assert(!key_map_parse(&map, "Down=125"));
    assert(nt_lego_pda_communicator_key(&map, 0, NULL, false) == 125);
    assert(nt_lego_pda_communicator_key(&map, 0, &second, false) < 0);
    key_map_default(&map);
    nt_lego_pc_keys_apply(&map, "010085500130A000", "1");
    nt_lego_pc_player2_map(&second, &map, false);
    assert(nt_lego_pda_communicator_key(&second, 1, NULL, false) == 91);
    assert(!key_map_parse(&second, "Down=48"));
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_pda_communicator_key(&second, 1, NULL, false)), "Tab"));
    assert(!key_map_parse(&second, "Down=none"));
    assert(nt_lego_pda_communicator_key(&second, 1, NULL, false) < 0);
    assert(!nt_lego_kbm_key_label(false, nt_lego_pda_communicator_key(&map, 0, NULL, false)));
    assert(nt_lego_replace_communicator_hint("Нажмите [[paddown]]!", false, "Num 8", tagged, sizeof tagged));
    assert(!strcmp(tagged, "Нажмите Num 8!"));
    assert(!nt_lego_replace_communicator_hint("[[PADDOWN]]", false, NULL, tagged, sizeof tagged));
    assert(!nt_lego_replace_communicator_hint("[[PADUP]]", false, "1", tagged, sizeof tagged));
    assert(!nt_lego_replace_communicator_hint("[[PADDOWN]]", false, "1", tagged, 2));
    assert(nt_lego_communicator_hint(NULL, 2) == NT_LEGO_COMMUNICATOR_ANSWER);
    assert(nt_lego_communicator_hint("HINT_GENERIC_MISSED_VIDEO_CALL", 0) == NT_LEGO_COMMUNICATOR_MISSED);
    assert(nt_lego_communicator_hint("HINT_GENERIC_PHOTO_UNLOCK", 0) == NT_LEGO_COMMUNICATOR_PHOTO);
    assert(nt_lego_communicator_hint("HINT_GENERIC_CAMERA_USE", 2) == NT_LEGO_COMMUNICATOR_NONE);
    assert(nt_lego_communicator_hint("HINT_GENERIC_INVESTIGATION_CONTINUE", 2) == NT_LEGO_COMMUNICATOR_NONE);
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_pda_communicator_key(&map, 0, NULL, true)), "3"));
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_pda_communicator_key(&second, 1, NULL, true)), "Num /"));
    assert(!key_map_parse(&map, "Up=126"));
    assert(nt_lego_pda_communicator_key(&map, 0, NULL, true) == 126);
    assert(nt_lego_pda_communicator_key(&map, 0, &second, true) < 0);
    assert(!key_map_parse(&second, "Up=none"));
    assert(nt_lego_pda_communicator_key(&second, 1, NULL, true) < 0);
    assert(nt_lego_replace_communicator_hint("Нажмите [[padup]]!", true, "Num /", tagged, sizeof tagged));
    assert(!strcmp(tagged, "Нажмите Num /!"));
    assert(!nt_lego_replace_communicator_hint("[[PADDOWN]]", true, "3", tagged, sizeof tagged));
    puts("LEGO communicator hints: exact names, player remaps, locale tokens and stock fallback passed");

    key_map mission_primary, mission_secondary;
    key_map_default(&mission_primary);
    nt_lego_pc_context_map(&mission_primary, "010085500130A000", "1");
    nt_lego_pc_player2_map(&mission_secondary, &mission_primary, true);
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_mission_accept_key(&mission_primary, 0)), "J"));
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_mission_accept_key(&mission_secondary, 1)), "Num 2"));
    assert(!nt_lego_kbm_key_label(false, nt_lego_mission_accept_key(&mission_secondary, 1)));
    mission_secondary.fn[84] = -1;
    mission_secondary.fn[86] = IM_LEGO_J;
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_mission_accept_key(&mission_secondary, 1)), "Num 4"));
    assert(nt_lego_tag_mission_button("[[Accept]] Начать  [[BACK]] Отмена", 1, false, tagged, sizeof tagged));
    assert(!strcmp(tagged, "[[NTKBSTART2]] Начать  [[BACK]] Отмена"));
    assert(nt_lego_tag_mission_button("Start [[ACCEPT]]", 0, false, tagged, sizeof tagged));
    assert(!strcmp(tagged, "Start [[NTKBSTART1]]"));
    assert(nt_lego_mission_accept_player("ntkbstart1") == 0 && nt_lego_mission_accept_player("NTKBSTART2") == 1);
    assert(nt_lego_mission_accept_player("ACCEPT") == -1 && nt_lego_mission_accept_player(NULL) == -1);
    assert(!nt_lego_tag_mission_button("[[BACK]]", 0, false, tagged, sizeof tagged));
    assert(!nt_lego_tag_mission_button("[[ACCEPT]] [[ACCEPT]]", 0, false, tagged, sizeof tagged));
    assert(!nt_lego_tag_mission_button("[[ACCEPT]]", 0, false, tagged, 14));
    assert(!nt_lego_tag_mission_button("[[ACCEPT]]", 2, false, tagged, sizeof tagged));
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_mission_back_key(&mission_primary, 0)), "U"));
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_mission_back_key(&mission_secondary, 1)), "Num 5"));
    mission_secondary.fn[87] = -1;
    mission_secondary.fn[88] = im_name("X", 1);
    assert(!strcmp(nt_lego_kbm_key_label(true, nt_lego_mission_back_key(&mission_secondary, 1)), "Num 6"));
    assert(nt_lego_tag_mission_button("[[ACCEPT]] Начать  [[Back]] Отмена", 1, true, tagged, sizeof tagged));
    assert(!strcmp(tagged, "[[ACCEPT]] Начать  [[NTKBSTOP2]] Отмена"));
    assert(nt_lego_mission_back_player("ntkbstop1") == 0 && nt_lego_mission_back_player("NTKBSTOP2") == 1);
    assert(nt_lego_mission_back_player("BACK") == -1);
    assert(!nt_lego_tag_mission_button("[[BACK]] [[BACK]]", 0, true, tagged, sizeof tagged));
    puts("LEGO mission prompts: owner tokens, locale text, custom mapping and native fallback passed");
    puts("LEGO prompts: menu, action keys, vehicle, altitude, per-player map and scanner, and gamepad fallback passed");
}
