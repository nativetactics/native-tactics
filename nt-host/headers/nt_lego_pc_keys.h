#ifndef NT_LEGO_PC_KEYS_H
#define NT_LEGO_PC_KEYS_H

#include <stdbool.h>
#include <stdlib.h>
#include "input_map.h"

typedef enum {
    NT_LEGO_PC_UNSCOPED, NT_LEGO_PC_MENU, NT_LEGO_PC_WALK, NT_LEGO_PC_DRIVE,
    NT_LEGO_PC_ROAD, NT_LEGO_PC_SCANNER, NT_LEGO_PC_REPEAT
} NtLegoPcMode;

enum { NT_LEGO_LOCAL_PLAYERS = 2 };

typedef enum {
    NT_LEGO_MISSION_NONE, NT_LEGO_MISSION_START, NT_LEGO_MISSION_FAILURE
} NtLegoMissionContext;

typedef struct {
    NtLegoPcMode mode;
    uint64_t held;
    uint64_t blocked;
    NtLegoMissionContext mission;
} NtLegoPcRoute;

typedef struct {
    bool down;
    bool armed;
    bool braking;
} NtLegoPcControlTap;

static inline bool nt_lego_pc_control_event(NtLegoPcControlTap *tap, bool down, bool alone) {
    if (down) {
        if (!tap->down) tap->armed = alone;
        tap->down = true;
        return false;
    }
    const bool emit = alone && tap->down && tap->armed;
    *tap = (NtLegoPcControlTap){0};
    return emit;
}

static inline bool nt_lego_pc_control_for_driver(NtLegoPcControlTap *tap, bool down, bool alone, bool road) {
    if (down && !tap->down) tap->braking = alone && road;
    return nt_lego_pc_control_event(tap, down, alone && !tap->braking);
}

static inline bool nt_lego_pc_brake_chord(unsigned code) {
    return code == 0 || code == 1 || code == 2 || code == 13;  // A, S, D, W
}

static inline int nt_lego_pc_keys_enabled(const char *title, const char *option) {
    return option && !strcmp(option, "1") && !strcmp(title, "010085500130A000");
}

static inline bool nt_lego_pc_default_pedals(const char *custom_keymap) {
    return !custom_keymap || !*custom_keymap;
}

static inline bool nt_lego_pc_is_driver(NtLegoPcMode mode) {
    return mode == NT_LEGO_PC_DRIVE || mode == NT_LEGO_PC_ROAD;
}

static inline int nt_lego_pc_pedal_function(bool accelerate) {
    const char *language = getenv("DM_LANG");
    // The Windows Japanese control region puts Jump on the accelerator.
    const bool jump_accelerates = language && (!strcmp(language, "ja") || !strcmp(language, "ja-JP"));
    return accelerate == jump_accelerates ? IM_LEGO_J : IM_LEGO_K;
}

bool nt_lego_vehicle_hints_active(void);
bool nt_lego_shell_shortcuts_active(void);
bool nt_lego_pc_handbrake_enabled(void);
bool nt_lego_pc_handbrake_requested(int player);
uint64_t nt_lego_pc_held_direct(int player);
void nt_lego_pc_end_brake(int player);
bool nt_lego_pc_brake_context(int player);
NtLegoMissionContext nt_lego_pc_mission_context(int player);

_Static_assert(IM_LEGO_SHELL < 32, "physical keyboard functions must fit key_state.held");

static inline int nt_lego_pc_key_event(key_state *state, const key_map *map, unsigned code,
                                       int down, int shift, bool shell) {
    if (down && !shift && shell && (code == 36 || code == 51 || code == 53)) {
        const int fn = key_map_fn(map, code);
        if ((code == 36 && fn == im_name("Plus", 4)) ||
            ((code == 51 || code == 53) && fn < 0)) {
            key_map shortcuts = *map;
            shortcuts.fn[code] = IM_LEGO_SHELL;
            return key_state_event(state, &shortcuts, code, down, shift);
        }
    }
    return key_state_event(state, map, code, down, shift);
}

static inline uint64_t nt_lego_pc_keyboard_buttons(const key_state *state, bool pedals) {
    uint64_t buttons = key_state_buttons(state->held);
    if (state->held & (UINT32_C(1) << IM_LEGO_SHELL)) {
        /* These actions share a function bit and retain their physical code in fn. */
        if (state->fn[36] == IM_LEGO_SHELL + 1) buttons |= NT_LEGO_PC_SHELL_CONFIRM;
        if (state->fn[51] == IM_LEGO_SHELL + 1 || state->fn[53] == IM_LEGO_SHELL + 1)
            buttons |= NT_LEGO_PC_SHELL_BACK;
        if (state->fn[15] == IM_LEGO_SHELL + 1 || state->fn[69] == IM_LEGO_SHELL + 1)
            buttons |= NT_LEGO_PC_ALTITUDE_DOWN;
        if (state->fn[45] == IM_LEGO_SHELL + 1 || state->fn[78] == IM_LEGO_SHELL + 1)
            buttons |= NT_LEGO_PC_ALTITUDE_UP;
    }
    if (pedals) {
        if (state->fn[13] == IM_LUP + 1) buttons |= NT_LEGO_PC_PEDAL_FORWARD;
        if (state->fn[1] == IM_LDOWN + 1) buttons |= NT_LEGO_PC_PEDAL_BACK;
    }
    return buttons;
}

static inline uint64_t nt_lego_pc_tag_handbrake(const key_state *state, uint64_t buttons, bool enabled) {
    if (!enabled || !(buttons & DM_BTN_Y)) return buttons;
    const unsigned action = im_name("Y", 1) + 1;
    if (state->fn[4] != action && state->fn[85] != action) return buttons; /* H, Num 3 */

    buttons |= NT_LEGO_PC_HANDBRAKE;
    for (unsigned code = 0; code < IM_KEYS; ++code)
        if (code != 4 && code != 85 && state->fn[code] == action) return buttons;
    return buttons & ~DM_BTN_Y;
}

/* PC camera, attack and PDA keys, using macOS physical key codes. */
static inline void nt_lego_pc_keys_apply(key_map *map, const char *title, const char *option) {
    if (!nt_lego_pc_keys_enabled(title, option)) return;

    map->fn[35] = IM_RUP;     /* P */
    map->fn[41] = IM_RDOWN;   /* semicolon */
    map->fn[37] = IM_RLEFT;   /* L */
    map->fn[39] = IM_RRIGHT;  /* apostrophe */
    map->fn[4] = im_name("Y", 1);      /* H: attack */
    map->fn[34] = im_name("Minus", 5); /* I: map */
    map->fn[18] = im_name("Down", 4);  /* 1: answer a communicator call */
    map->fn[19] = im_name("Right", 5); /* 2: open the scanner */
    map->fn[20] = im_name("Up", 2);    /* 3: enter photo mode */
}

static inline void nt_lego_pc_context_map(key_map *map, const char *title, const char *option) {
    if (!nt_lego_pc_keys_enabled(title, option)) return;
    // Applied only with the default keyboard mapping.
    if (map->fn[14] == im_name("R", 1)) map->fn[14] = im_name("Left", 4);  /* Windows E and Left share a digital direction. */
    if (map->fn[38] == im_name("A", 1)) map->fn[38] = IM_LEGO_J;
    if (map->fn[40] == im_name("B", 1)) map->fn[40] = IM_LEGO_K;
    if (map->fn[49] == IM_SHAKE) map->fn[49] = IM_LEGO_SPACE;
    map->fn[59] = IM_LEGO_CTRL;
    map->fn[15] = IM_LEGO_SHELL; /* R: descend */
    map->fn[45] = IM_LEGO_SHELL; /* N: ascend */
}

/* Windows' second keyboard uses the navigation block and the keypad. */
static inline void nt_lego_pc_player2_map(key_map *map, const key_map *primary, bool shared) {
    if (shared) {
        memset(map->fn, -1, sizeof map->fn);
        if (primary->fn[59] == IM_LEGO_CTRL) map->fn[62] = IM_LEGO_CTRL; /* Right Control */
    } else {
        *map = *primary;
    }
    static const struct { unsigned key, primary_key; } bindings[] = {
        {123, 0}, {124, 2}, {126, 13}, {125, 1},   /* Left stick: arrows */
        {117, 37}, {121, 39}, {115, 35}, {119, 41}, /* Right stick: Del, PgDn, Home, End */
        {76, 36}, {82, 49}, {83, 40}, {84, 38},    /* Start, Space action, special, jump */
        {85, 4}, {87, 32}, {88, 34},                /* Action, enter vehicle, map */
        {75, 20}, {89, 14}, {91, 18}, {92, 19},    /* Photo, scanner left, call, scanner right */
        {69, 15}, {78, 45},                        /* Num Plus descends, Num Minus ascends */
    };
    for (size_t i = 0; i < sizeof bindings / sizeof bindings[0]; ++i)
        map->fn[bindings[i].key] = primary->fn[bindings[i].primary_key];
}

static inline int nt_lego_pc_player2_entry(void *map, int function, const char *value, size_t length) {
    if (function == im_name("A", 1)) function = IM_LEGO_J;
    if (function == im_name("B", 1)) function = IM_LEGO_K;
    if (function == IM_SHAKE) function = IM_LEGO_SPACE;
    return im_key_one(map, function, value, length);
}

static inline bool nt_lego_pc_player2_override(key_map *map, const key_map *primary,
                                               bool shared, const char *spec) {
    if (!spec || !*spec) return false;
    key_map common, defaults;
    key_map_default(&common);
    nt_lego_pc_keys_apply(&common, "010085500130A000", "1");
    nt_lego_pc_context_map(&common, "010085500130A000", "1");
    nt_lego_pc_player2_map(&defaults, &common, shared);
    key_map updated = defaults;
    if (im_parse(spec, im_name, nt_lego_pc_player2_entry, &updated, 0)) return false;
    if (updated.fn[103] >= 0) return false;  /* AppKit consumes F11 before keyboard routing. */
    if (shared) {
        bool can_join = false;
        const int join = im_name("Plus", 4);
        for (size_t code = 0; code < IM_KEYS; ++code) {
            if (updated.fn[code] < 0) continue;
            // Stock split gives a few overlapping defaults, such as arrows, to
            // P2. Other primary bindings and the shell back keys keep priority.
            if (code == 51 || code == 53) return false;
            if (primary->fn[code] >= 0 && (defaults.fn[code] < 0 || primary->fn[code] != common.fn[code]))
                return false;
            can_join |= updated.fn[code] == join;
        }
        if (!can_join) return false;
    }
    *map = updated;
    return true;
}

static inline float nt_lego_pc_altitude(float original, uint64_t held) {
    if (original != 0.0f) return original;
    if (held & NT_LEGO_PC_ALTITUDE_UP) return 1.0f;
    if (held & NT_LEGO_PC_ALTITUDE_DOWN) return -1.0f;
    return original;
}

static inline uint64_t nt_lego_pc_menu_buttons(uint64_t buttons) {
    uint64_t mapped = buttons & ~NT_LEGO_PC_MASK;
    if (buttons & NT_LEGO_PC_J) mapped |= DM_BTN_A;
    if (buttons & NT_LEGO_PC_K) mapped |= DM_BTN_B;
    if (buttons & NT_LEGO_PC_HANDBRAKE) mapped |= DM_BTN_Y;
    return mapped;
}

static inline uint64_t nt_lego_pc_game_buttons(NtLegoPcMode mode, uint64_t keyed) {
    if (mode == NT_LEGO_PC_MENU || mode == NT_LEGO_PC_UNSCOPED) {
        uint64_t buttons = nt_lego_pc_menu_buttons(keyed);
        if (keyed & NT_LEGO_PC_SHELL_CONFIRM) buttons |= DM_BTN_A;
        if (keyed & NT_LEGO_PC_SHELL_BACK) buttons |= DM_BTN_B;
        return buttons;
    }
    uint64_t buttons = 0;
    const bool driving = nt_lego_pc_is_driver(mode);
    const bool jump_accelerates = driving && nt_lego_pc_pedal_function(true) == IM_LEGO_J;
    if (keyed & NT_LEGO_PC_J) buttons |= driving ? (jump_accelerates ? DM_BTN_ZR : DM_BTN_ZL) : DM_BTN_B;
    if (keyed & NT_LEGO_PC_K) buttons |= driving ? (jump_accelerates ? DM_BTN_ZL : DM_BTN_ZR) : DM_BTN_A;
    if (mode != NT_LEGO_PC_ROAD && (keyed & NT_LEGO_PC_HANDBRAKE)) buttons |= DM_BTN_Y;
    // Inside the scanner these are Close (Jump) and Action (Special).
    if (mode == NT_LEGO_PC_SCANNER) return buttons;
    if (keyed & NT_LEGO_PC_SPACE) buttons |= driving ? DM_BTN_R : DM_BTN_ZR;
    if (keyed & NT_LEGO_PC_CTRL) buttons |= driving ? DM_BTN_L : DM_BTN_ZL;
    if (mode == NT_LEGO_PC_ROAD) {
        uint64_t pedals = keyed & NT_LEGO_PC_PEDAL_MASK;
        if (pedals == NT_LEGO_PC_PEDAL_FORWARD) buttons |= DM_BTN_ZR;
        if (pedals == NT_LEGO_PC_PEDAL_BACK) buttons |= DM_BTN_ZL;
    }
    return buttons;
}

static inline uint64_t nt_lego_pc_route_with_mission(NtLegoPcRoute *route, NtLegoPcMode mode,
                                                   uint64_t held, uint64_t edges, NtLegoMissionContext mission) {
    uint64_t raw = held & NT_LEGO_PC_MASK;
    uint64_t keyed = (held | edges) & NT_LEGO_PC_MASK;
    uint64_t other = (held | edges) & ~NT_LEGO_PC_MASK;

    // The additional Start request poll sees the last confirmed held actions.
    // The main ReadPad owns any newly latched edges.
    if (mode == NT_LEGO_PC_REPEAT) {
        keyed = raw & route->held & ~route->blocked;
        mode = route->mode;
        mission = route->mission;
    } else {
        if (mode == NT_LEGO_PC_UNSCOPED) mode = NT_LEGO_PC_MENU;
        if (mode != route->mode) route->blocked |= route->held;
        if (mission != route->mission)
            route->blocked |= route->held & (NT_LEGO_PC_J | NT_LEGO_PC_K | NT_LEGO_PC_HANDBRAKE);
        keyed &= ~route->blocked;
        route->blocked &= raw;
        route->mode = mode;
        route->held = raw;
        route->mission = mission;
    }
    // The Switch pad's B/A buttons become the script's logical A/B in NUPAD.
    if (mission != NT_LEGO_MISSION_NONE) {
        if (keyed & NT_LEGO_PC_J) other |= DM_BTN_B;
        if (keyed & NT_LEGO_PC_K) other |= DM_BTN_A;
        keyed &= ~(NT_LEGO_PC_J | NT_LEGO_PC_K);
    }
    return other | nt_lego_pc_game_buttons(mode, keyed);
}

static inline uint64_t nt_lego_pc_route(NtLegoPcRoute *route, NtLegoPcMode mode,
                                       uint64_t held, uint64_t edges) {
    return nt_lego_pc_route_with_mission(route, mode, held, edges, NT_LEGO_MISSION_NONE);
}

#endif
