#if TARGET_OS_OSX
#include "nt_lego_kbm_prompts.h"

static void (*g_lego_decode_codeword)(const char *, char *);
static void (*g_lego_set_prompt_text)(void *, const char *);
static void (*g_lego_expand_button)(const char *, char *, int);
static void (*g_lego_update_hub)(void *, float);
static void (*g_lego_update_scanner_hud)(void *, float);
static bool (*g_lego_prompt_visible)(const void *, int);
static const char *(*g_lego_get_prompt_text)(const void *);
static void (*g_lego_set_button_prompt)(void *, const char *, int, int);
static const char *(*g_lego_lookup_mission_text)(const char *, char **);
static void (*g_lego_set_mission_key)(void *, const char *, unsigned, unsigned, float);
static void (*g_lego_set_mission_text)(void *, unsigned, const char *, unsigned, float);
static const uint8_t *g_lego_prompts_main;
static _Atomic bool g_lego_prompts_bound;
static _Atomic bool g_lego_prompts_keyboard[NT_LEGO_LOCAL_PLAYERS] = {true, false};
static _Atomic int g_lego_pda_map_key[NT_LEGO_LOCAL_PLAYERS] = {-1, -1};
static _Atomic int g_lego_pda_answer_key[NT_LEGO_LOCAL_PLAYERS] = {-1, -1};
static _Atomic int g_lego_pda_photo_key[NT_LEGO_LOCAL_PLAYERS] = {-1, -1};
static _Atomic(const char *) g_lego_scanner_camera_keys[NT_LEGO_LOCAL_PLAYERS];
static _Atomic int g_lego_scanner_action_key[NT_LEGO_LOCAL_PLAYERS] = {-1, -1};
static _Atomic int g_lego_scanner_close_key[NT_LEGO_LOCAL_PLAYERS] = {-1, -1};
static _Atomic int g_lego_mission_accept_key[NT_LEGO_LOCAL_PLAYERS] = {-1, -1};
static _Atomic int g_lego_mission_back_key[NT_LEGO_LOCAL_PLAYERS] = {-1, -1};
static _Thread_local bool g_lego_scanner_stock_prompt;
static _Atomic bool g_lego_prompts_wasd = true;
static _Atomic bool g_lego_prompts_world_seen;
static _Atomic bool g_lego_vehicle_hints_bound;
static bool g_lego_prompts_gameplay;
static _Atomic int g_lego_accelerate_key = -1;
static _Atomic int g_lego_brake_key = -1;
static _Atomic int g_lego_road_accelerate_key = -1;
static _Atomic int g_lego_road_brake_key = -1;
static _Atomic bool g_lego_altitude_keys;
static _Atomic int g_lego_prompts_keys[NT_LEGO_PROMPT_MOVE] = {
    [NT_LEGO_PROMPT_START] = 36, [NT_LEGO_PROMPT_SELECT] = 38, [NT_LEGO_PROMPT_CANCEL] = 40,
    [NT_LEGO_PROMPT_JUMP] = 38, [NT_LEGO_PROMPT_INTERACT] = 40,
    [NT_LEGO_PROMPT_ATTACK] = 4, [NT_LEGO_PROMPT_TAG] = 32,
};

void nt_lego_prompts_player_input(int player, bool keyboard) {
    if (player >= 0 && player < NT_LEGO_LOCAL_PLAYERS)
        atomic_store(&g_lego_prompts_keyboard[player], keyboard);
}

void nt_lego_prompts_input(bool keyboard) {
    nt_lego_prompts_player_input(0, keyboard);
}

void nt_lego_prompts_primary_communicator_keymap(const key_map *map, const key_map *reserved) {
    atomic_store(&g_lego_pda_answer_key[0], nt_lego_pda_communicator_key(map, 0, reserved, false));
    atomic_store(&g_lego_pda_photo_key[0], nt_lego_pda_communicator_key(map, 0, reserved, true));
}

void nt_lego_prompts_pda_keymap(int player, const key_map *map) {
    if (player < 0 || player >= NT_LEGO_LOCAL_PLAYERS) return;
    atomic_store(&g_lego_pda_map_key[player], nt_lego_pda_map_key(map, player));
    atomic_store(&g_lego_pda_answer_key[player], nt_lego_pda_communicator_key(map, player, NULL, false));
    atomic_store(&g_lego_pda_photo_key[player], nt_lego_pda_communicator_key(map, player, NULL, true));
    atomic_store(&g_lego_scanner_camera_keys[player], nt_lego_scanner_camera_keys(map, player));
    const int action = player == 1 && key_map_fn(map, 83) == IM_LEGO_K ? 83 :
                       nt_lego_prompt_action_key(map, NT_LEGO_PROMPT_INTERACT);
    const int close = player == 1 && key_map_fn(map, 84) == IM_LEGO_J ? 84 :
                      nt_lego_prompt_action_key(map, NT_LEGO_PROMPT_JUMP);
    atomic_store(&g_lego_scanner_action_key[player], action);
    atomic_store(&g_lego_scanner_close_key[player], close);
    atomic_store(&g_lego_mission_accept_key[player], nt_lego_mission_accept_key(map, player));
    atomic_store(&g_lego_mission_back_key[player], nt_lego_mission_back_key(map, player));
}

void nt_lego_prompts_keymap(const key_map *map) {
    for (NtLegoPromptRole role = NT_LEGO_PROMPT_START; role < NT_LEGO_PROMPT_MOVE; ++role)
        atomic_store(&g_lego_prompts_keys[role], nt_lego_prompt_action_key(map, role));
    atomic_store(&g_lego_prompts_wasd, nt_lego_prompt_uses_wasd(map));
    nt_lego_prompts_pda_keymap(0, map);
    if (nt_lego_pc_keys_enabled(DM_GAME_ID, getenv("DM_LEGO_PC_KEYS"))) {
        atomic_store(&g_lego_accelerate_key, nt_lego_vehicle_hint_key(map, true, false));
        atomic_store(&g_lego_brake_key, nt_lego_vehicle_hint_key(map, false, false));
        atomic_store(&g_lego_road_accelerate_key, nt_lego_vehicle_hint_key(map, true, true));
        atomic_store(&g_lego_road_brake_key, nt_lego_vehicle_hint_key(map, false, true));
        atomic_store(&g_lego_altitude_keys, key_map_fn(map, 15) == IM_LEGO_SHELL &&
                                          key_map_fn(map, 45) == IM_LEGO_SHELL);
    }
}

bool nt_lego_prompts_active(void) {
    return atomic_load(&g_lego_prompts_bound);
}

bool nt_lego_vehicle_hints_active(void) {
    return atomic_load(&g_lego_vehicle_hints_bound);
}

static void nt_lego_decode_prompt(const char *token, char *out) {
    const NtLegoPromptRole role = nt_lego_prompt_role(token);
    const bool keyboard = !g_lego_scanner_stock_prompt && atomic_load(&g_lego_prompts_keyboard[0]) &&
                          (role < NT_LEGO_PROMPT_JUMP || g_lego_prompts_gameplay);
    const int back_player = nt_lego_mission_back_player(token);
    const int mission_player = back_player >= 0 ? back_player : nt_lego_mission_accept_player(token);
    const char *stock_token = token;
    const char *label = NULL;
    if (mission_player >= 0) {
        stock_token = back_player >= 0 ? "BACK" : "ACCEPT";
        const bool mission_keyboard = g_lego_prompts_gameplay && !g_lego_scanner_stock_prompt &&
                                      atomic_load(&g_lego_prompts_keyboard[mission_player]);
        const int key = back_player >= 0 ? atomic_load(&g_lego_mission_back_key[mission_player]) :
                                          atomic_load(&g_lego_mission_accept_key[mission_player]);
        label = nt_lego_kbm_key_label(mission_keyboard, key);
    } else if (role == NT_LEGO_PROMPT_MOVE) {
        if (keyboard && atomic_load(&g_lego_prompts_wasd)) label = "WASD";
    } else if (keyboard && (role == NT_LEGO_PROMPT_SELECT || role == NT_LEGO_PROMPT_CANCEL) &&
               nt_lego_shell_shortcuts_active()) {
        label = role == NT_LEGO_PROMPT_SELECT ? "Return" : "Esc";
    } else if (role != NT_LEGO_PROMPT_OTHER) {
        label = nt_lego_kbm_key_label(keyboard, atomic_load(&g_lego_prompts_keys[role]));
    }
    if (out && label) {
        // All labels fit the seven-byte string already used for a guest glyph.
        memcpy(out, label, strlen(label) + 1);
    } else {
        g_lego_decode_codeword(nt_lego_pad_prompt_token(stock_token, role), out);
    }
}

static void nt_lego_mission_prompt(void *hud, const char *key, unsigned element, unsigned flags, float time) {
    const bool failure = element == 0x18;
    if (hud && key && (element == 4 || failure) && g_lego_pc_context_bound && !strcmp(key, "MISSION_PROMPT")) {
        const uint32_t player = nt_lego_camera_word(hud, failure ? 0x70 : 0x78);
        const uint8_t *manager = player < NT_LEGO_LOCAL_PLAYERS ? nt_lego_mission_manager((int)player) : NULL;
        // OnEnter sets the text before ShowPrompt publishes its active phase.
        const bool start = !failure && manager && nt_lego_camera_pointer(manager, 0xb0) == hud &&
                           nt_lego_mission_start_key(hud, (int)player) == key;
        if (start || (failure && nt_lego_mission_failure_hud(manager, hud, (int)player))) {
            const char *localized = g_lego_lookup_mission_text(key, NULL);
            const void *missing = nt_lego_camera_global(0x20a06f8);
            if (localized && localized != missing) {
                char accept[1024], back[1024];
                const char *marked = localized;
                if (nt_lego_tag_mission_button(marked, (int)player, false, accept, sizeof accept)) marked = accept;
                if (failure && nt_lego_tag_mission_button(marked, (int)player, true, back, sizeof back)) marked = back;
                if (marked != localized) {
                    g_lego_set_mission_text(hud, element, marked, flags, time);
                    return;
                }
            }
        }
    }
    g_lego_set_mission_key(hud, key, element, flags, time);
}

static void nt_lego_legacy_tag(const char *token, char *out, int capacity) {
    const char *label = nt_lego_kbm_key_label(
        atomic_load(&g_lego_prompts_keyboard[0]), atomic_load(&g_lego_prompts_keys[NT_LEGO_PROMPT_TAG]));
    if (out && capacity > 0 && label && nt_lego_is_legacy_tag(token) && strlen(label) < (size_t)capacity) {
        memcpy(out, label, strlen(label) + 1);
        if (!strcmp(token, "[TAG]") && !atomic_exchange(&g_lego_prompts_world_seen, true))
            LOG("LEGO City: world Tag prompt rendered as %s", label);
        return;
    }
    g_lego_expand_button(token, out, capacity);
}

static const char *nt_lego_vehicle_hint(const char *raw, unsigned id) {
    const int altitude = nt_lego_altitude_hint_direction(id);
    if ((!altitude && id != 0x15 && id != 0x16) || !g_lego_prompts_gameplay ||
        !atomic_load(&g_lego_prompts_keyboard[0]))
        return raw;

    const NtLegoPcMode mode = nt_lego_pc_world_mode(0);
    if (!nt_lego_pc_is_driver(mode)) return raw;
    const bool positive = altitude ? altitude > 0 : id == 0x15;
    int key;
    if (altitude) {
        if (!g_lego_pc_altitude_bound || !atomic_load(&g_lego_altitude_keys)) return raw;
        key = positive ? 45 : 15;
    } else {
        const bool road_pedals = mode == NT_LEGO_PC_ROAD && nt_lego_pc_default_pedals(getenv("DM_KEYMAP"));
        key = road_pedals
            ? atomic_load(positive ? &g_lego_road_accelerate_key : &g_lego_road_brake_key)
            : atomic_load(positive ? &g_lego_accelerate_key : &g_lego_brake_key);
    }
    const char *label = nt_lego_kbm_key_label(true, key);
    // SmartTextEx consumes the string synchronously after this callback returns.
    static _Thread_local char text[512];
    return nt_lego_replace_vehicle_hint(raw, positive, label, text, sizeof text) ? text : raw;
}

static const char *nt_lego_draw_hint(const char *raw, unsigned id) {
    if (!g_lego_prompts_gameplay) return raw;
    // DrawHint_LEGO uses this active row to select the text passed to SmartTextEx.
    const uint8_t *state = nt_lego_camera_pointer(g_lego_prompts_main, 0x209f9a0);
    const uint8_t *row = nt_lego_camera_pointer(state, 0x58);
    const char *name = (const char *)nt_lego_camera_pointer(row, 0);
    const NtLegoCommunicatorHint hint = nt_lego_communicator_hint(name, id);
    if (hint == NT_LEGO_COMMUNICATOR_NONE) return nt_lego_vehicle_hint(raw, id);
    const bool photo = hint == NT_LEGO_COMMUNICATOR_PHOTO;
    const int player = nt_lego_pc_communicator_player(hint);
    if (player < 0 || !atomic_load(&g_lego_prompts_keyboard[player])) return raw;
    const char *label = nt_lego_kbm_key_label(true, atomic_load(photo ? &g_lego_pda_photo_key[player] :
                                                                   &g_lego_pda_answer_key[player]));
    static _Thread_local char text[512];
    return nt_lego_replace_communicator_hint(raw, photo, label, text, sizeof text) ? text : raw;
}

static void nt_lego_shell_prompt(void *element, const char *text, NtLegoPromptRole role) {
    char tagged[256];
    if (nt_lego_tag_shell_prompt(text, role, tagged, sizeof tagged)) text = tagged;
    g_lego_set_prompt_text(element, text);
}

static void nt_lego_shell_select(void *element, const char *text) {
    nt_lego_shell_prompt(element, text, NT_LEGO_PROMPT_SELECT);
}

static void nt_lego_shell_cancel(void *element, const char *text) {
    nt_lego_shell_prompt(element, text, NT_LEGO_PROMPT_CANCEL);
}

static void nt_lego_shell_badge(void *element, const char *text) {
    const uint8_t *framework = nt_lego_camera_pointer(nt_lego_camera_pointer(g_lego_prompts_main, 0x20acb78), 0);
    // The guest's GameFramework::IsGameInFrontend governs these shared menu buttons.
    if (framework && (framework[0x2ec4] & 1)) nt_lego_shell_select(element, text);
    else g_lego_set_prompt_text(element, text);
}

static void nt_lego_pda_map_prompt(void *hub, float dt) {
    g_lego_update_hub(hub, dt);
    if (!hub) return;
    const int player = (int)nt_lego_camera_word(hub, 0x964);
    if (player < 0 || player >= NT_LEGO_LOCAL_PLAYERS) return;
    const bool keyboard = atomic_load(&g_lego_prompts_keyboard[player]);
    const char *label = nt_lego_kbm_key_label(true, atomic_load(&g_lego_pda_map_key[player]));
    const size_t fields[] = {0x900, 0x8f8};
    for (size_t i = 0; i < sizeof fields / sizeof fields[0]; ++i) {
        void *element = (void *)nt_lego_camera_pointer(hub, fields[i]);
        if (element && g_lego_prompt_visible(element, 1) &&
            nt_lego_refresh_pda_map_prompt(g_lego_get_prompt_text(element), label, keyboard))
            g_lego_set_prompt_text(element, keyboard ? label : "[[select]]");
    }
}

static void nt_lego_scanner_update_prompt(void *element, const char *stock, const char *label,
                                         const char *primary_label, int player, bool keyboard) {
    if (!element || !g_lego_prompt_visible(element, 1) ||
        !nt_lego_refresh_scanner_prompt(g_lego_get_prompt_text(element), label, primary_label, keyboard)) return;
    const bool prev = g_lego_scanner_stock_prompt;
    g_lego_scanner_stock_prompt = true;
    g_lego_set_button_prompt(element, keyboard && label ? label : stock, 1, player);
    g_lego_scanner_stock_prompt = prev;
}

static void nt_lego_scanner_prompts(void *hud, float dt) {
    g_lego_update_scanner_hud(hud, dt);
    if (!nt_lego_camera_pointer(hud, 0x40)) return;  // DetachUI clears the owning scene.
    const int player = (int)nt_lego_camera_word(hud, 0x58);
    if (player < 0 || player >= NT_LEGO_LOCAL_PLAYERS || !nt_lego_pc_scanner_ready(player)) return;
    const bool keyboard = atomic_load(&g_lego_prompts_keyboard[player]);
    const char *camera = atomic_load(&g_lego_scanner_camera_keys[player]);
    const char *action = nt_lego_kbm_key_label(true, atomic_load(&g_lego_scanner_action_key[player]));
    const char *close = nt_lego_kbm_key_label(true, atomic_load(&g_lego_scanner_close_key[player]));
    const char *primary_action = nt_lego_kbm_key_label(player == 1, atomic_load(&g_lego_scanner_action_key[0]));
    const char *primary_close = nt_lego_kbm_key_label(player == 1, atomic_load(&g_lego_scanner_close_key[0]));
    nt_lego_scanner_update_prompt((void *)nt_lego_camera_pointer(hud, 0xd0),
                                  "[[rstick]]", camera, NULL, player, keyboard);
    nt_lego_scanner_update_prompt((void *)nt_lego_camera_pointer(hud, 0x190 + 0x38),
                                  "[[SPECIAL]]", action, primary_action, player, keyboard);
    nt_lego_scanner_update_prompt((void *)nt_lego_camera_pointer(hud, 0x208 + 0x38),
                                  "[[JUMP]]", close, primary_close, player, keyboard);
}

static void nt_lego_kbm_prompts_post_load(void) {
    const char *mode = getenv("DM_LEGO_KBM_PROMPTS");
    if (!mode || strcmp(mode, "1")) return;
    if (strcmp(DM_GAME_ID, NT_LEGO_PS_TITLE) || strcmp(dm_main_build(), NT_LEGO_PS_BUILD)) return;
    for (int i = 0; i < g_nmod; ++i) {
        module_t *module = &g_mod[i];
        if (strcmp(module->name, "main")) continue;
        if (module->text_end < 0x6088b8) return;
        g_lego_prompts_main = module->base;
        g_lego_prompts_gameplay = nt_lego_pc_keys_enabled(DM_GAME_ID, getenv("DM_LEGO_PC_KEYS"));
        g_lego_decode_codeword = (void (*)(const char *, char *))(module->base + 0x608168);
        g_lego_set_prompt_text = (void (*)(void *, const char *))(module->base + 0x22a43c);
        const NtRdrHostHook hook = {"NTLGKBT0", (uintptr_t)nt_lego_decode_prompt};
        uint8_t *slot = NULL;
        atomic_store(&g_lego_prompts_bound, nt_rdr_bind(&hook, 1, &slot));
        LOG("LEGO City: keyboard start prompt %s", nt_lego_prompts_active() ? "enabled" : "not bound");
        if (nt_lego_prompts_active() && g_lego_prompts_gameplay) {
            LOG("LEGO City: keyboard action prompts enabled");
            g_lego_lookup_mission_text = (const char *(*)(const char *, char **))(module->base + 0x3672c0);
            g_lego_set_mission_key = (void (*)(void *, const char *, unsigned, unsigned, float))(module->base + 0x2501fc);
            g_lego_set_mission_text = (void (*)(void *, unsigned, const char *, unsigned, float))(module->base + 0x25035c);
            const NtRdrHostHook mission = {"NTLGMSAC", (uintptr_t)nt_lego_mission_prompt};
            uint8_t *mission_slot = NULL;
            LOG("LEGO City: per-player mission start prompt %s", nt_rdr_bind(&mission, 1, &mission_slot) ? "enabled" : "not bound");
            const NtRdrHostHook failure = {"NTLGMFAC", (uintptr_t)nt_lego_mission_prompt};
            LOG("LEGO City: per-player mission failure prompt %s", nt_rdr_bind(&failure, 1, &mission_slot) ? "enabled" : "not bound");
            g_lego_update_hub = (void (*)(void *, float))(module->base + 0x2a0390);
            g_lego_update_scanner_hud = (void (*)(void *, float))(module->base + 0x2f7f00);
            g_lego_prompt_visible = (bool (*)(const void *, int))(module->base + 0x22cdb0);
            g_lego_get_prompt_text = (const char *(*)(const void *))(module->base + 0x22d954);
            g_lego_set_button_prompt = (void (*)(void *, const char *, int, int))(module->base + 0x22cf9c);
            const NtRdrHostHook pda[] = {
                {"NTLGKBMP", (uintptr_t)nt_lego_pda_map_prompt},
                {"NTLGKBSC", (uintptr_t)nt_lego_scanner_prompts},
            };
            uint8_t *pda_slots[sizeof pda / sizeof *pda] = {0};
            LOG("LEGO City: per-player map and scanner prompts %s",
                nt_rdr_bind(pda, sizeof pda / sizeof *pda, pda_slots) ? "enabled" : "not bound");
            const NtRdrHostHook vehicle = {"NTLGDRHT", (uintptr_t)nt_lego_draw_hint};
            uint8_t *vehicle_slot = NULL;
            atomic_store(&g_lego_vehicle_hints_bound, nt_rdr_bind(&vehicle, 1, &vehicle_slot));
            LOG("LEGO City: keyboard vehicle hints %s",
                nt_lego_vehicle_hints_active() ? "enabled" : "not bound");
            if (module->text_end >= 0xc0ef24) {
                g_lego_expand_button = (void (*)(const char *, char *, int))(module->base + 0xc0ef20);
                const NtRdrHostHook legacy[] = {
                    {"NTLGKBSK", (uintptr_t)nt_lego_legacy_tag},
                    {"NTLGKBWT", (uintptr_t)nt_lego_legacy_tag},
                };
                uint8_t *slots[sizeof legacy / sizeof *legacy] = {0};
                LOG("LEGO City: legacy keyboard Tag prompts %s",
                    nt_rdr_bind(legacy, sizeof slots / sizeof *slots, slots) ? "enabled" : "not bound");
            }
        }
        if (nt_lego_prompts_active() && module->size >= 0x20acb78 + sizeof(void *)) {
            const NtRdrHostHook shell[] = {
                {"NTLGKBSL", (uintptr_t)nt_lego_shell_select},
                {"NTLGKBBK", (uintptr_t)nt_lego_shell_cancel},
                {"NTLGKBSA", (uintptr_t)nt_lego_shell_badge},
                {"NTLGKBSB", (uintptr_t)nt_lego_shell_badge},
            };
            uint8_t *slots[sizeof shell / sizeof *shell] = {0};
            LOG("LEGO City: keyboard Shell prompts %s",
                nt_rdr_bind(shell, sizeof slots / sizeof *slots, slots) ? "enabled" : "not bound");
        }
        return;
    }
}
#else
static void nt_lego_kbm_prompts_post_load(void) {}
#endif
