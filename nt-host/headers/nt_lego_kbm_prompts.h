#ifndef NT_LEGO_KBM_PROMPTS_H
#define NT_LEGO_KBM_PROMPTS_H

#include <stdbool.h>
#include <string.h>
#include <strings.h>
#include "input_map.h"
#include "nt_lego_pc_keys.h"

void nt_lego_prompts_player_input(int player, bool keyboard);

typedef enum {
    NT_LEGO_PROMPT_OTHER, NT_LEGO_PROMPT_START, NT_LEGO_PROMPT_SELECT, NT_LEGO_PROMPT_CANCEL,
    NT_LEGO_PROMPT_JUMP, NT_LEGO_PROMPT_INTERACT, NT_LEGO_PROMPT_ATTACK, NT_LEGO_PROMPT_TAG,
    NT_LEGO_PROMPT_MOVE
} NtLegoPromptRole;

static inline int nt_lego_prompt_key(const key_map *map, int button, int contextual) {
    for (unsigned key = 0; key < IM_KEYS; ++key) {
        const int fn = key_map_fn(map, key);
        if (fn == button || (contextual >= 0 && fn == contextual)) return (int)key;
    }
    return -1;
}

static inline NtLegoPromptRole nt_lego_prompt_role(const char *token) {
    if (!token) return NT_LEGO_PROMPT_OTHER;
    if (!strcasecmp(token, "start")) return NT_LEGO_PROMPT_START;
    if (!strcasecmp(token, "ntkbselect")) return NT_LEGO_PROMPT_SELECT;
    if (!strcasecmp(token, "ntkbcancel")) return NT_LEGO_PROMPT_CANCEL;
    if (!strcasecmp(token, "jump")) return NT_LEGO_PROMPT_JUMP;
    if (!strcasecmp(token, "special")) return NT_LEGO_PROMPT_INTERACT;
    if (!strcasecmp(token, "action")) return NT_LEGO_PROMPT_ATTACK;
    if (!strcasecmp(token, "tag")) return NT_LEGO_PROMPT_TAG;
    if (!strcasecmp(token, "lstick")) return NT_LEGO_PROMPT_MOVE;
    return NT_LEGO_PROMPT_OTHER;
}

static inline int nt_lego_prompt_action_key(const key_map *map, NtLegoPromptRole role) {
    switch (role) {
        case NT_LEGO_PROMPT_START: return nt_lego_prompt_key(map, im_name("Plus", 4), -1);
        case NT_LEGO_PROMPT_SELECT: return nt_lego_prompt_key(map, im_name("A", 1), IM_LEGO_J);
        case NT_LEGO_PROMPT_CANCEL: return nt_lego_prompt_key(map, im_name("B", 1), IM_LEGO_K);
        case NT_LEGO_PROMPT_JUMP: return nt_lego_prompt_key(map, im_name("B", 1), IM_LEGO_J);
        case NT_LEGO_PROMPT_INTERACT: return nt_lego_prompt_key(map, im_name("A", 1), IM_LEGO_K);
        case NT_LEGO_PROMPT_ATTACK: return nt_lego_prompt_key(map, im_name("Y", 1), -1);
        case NT_LEGO_PROMPT_TAG: return nt_lego_prompt_key(map, im_name("X", 1), -1);
        default: return -1;
    }
}

static inline bool nt_lego_prompt_uses_wasd(const key_map *map) {
    return key_map_fn(map, 13) == IM_LUP && key_map_fn(map, 0) == IM_LLEFT &&
           key_map_fn(map, 1) == IM_LDOWN && key_map_fn(map, 2) == IM_LRIGHT;
}

static inline const char *nt_lego_pad_prompt_token(const char *token, NtLegoPromptRole role) {
    if (role == NT_LEGO_PROMPT_SELECT) return "menuselect";
    if (role == NT_LEGO_PROMPT_CANCEL) return "menucancel";
    return token;
}

static inline bool nt_lego_is_legacy_tag(const char *token) {
    return token && (!strcmp(token, "[T]") || !strcmp(token, "[TAG]"));
}

static inline bool nt_lego_tag_shell_prompt(const char *text, NtLegoPromptRole role, char *out, size_t capacity) {
    if (!text || !out || !capacity) return false;
    const size_t length = strnlen(text, capacity);
    if (length == capacity) return false;

    const bool select = role == NT_LEGO_PROMPT_SELECT;
    if (!select && role != NT_LEGO_PROMPT_CANCEL) return false;
    const char *original = select ? "[[MENUSELECT]]" : "[[MENUCANCEL]]";
    const char *hit = strcasestr(text, original);
    if (!hit && !select) {
        original = "[[BACK]]";
        hit = strcasestr(text, original);
    }
    if (!hit) return false;
    const char *marker = select ? "[[NTKBSELECT]]" : "[[NTKBCANCEL]]";
    const size_t prefix = (size_t)(hit - text), marker_len = strlen(marker);
    const size_t original_len = strlen(original);
    const size_t tail = length - prefix - original_len;
    if (prefix + marker_len + tail >= capacity) return false;
    memcpy(out, text, prefix);
    memcpy(out + prefix, marker, marker_len);
    memcpy(out + prefix + marker_len, hit + original_len, tail + 1);
    return true;
}

static inline const char *nt_lego_kbm_key_label(bool keyboard, int key) {
    // Keep each physical-key label within the guest's seven-byte glyph buffer.
    static const char *const labels[IM_KEYS] = {
        [0] = "A", [1] = "S", [2] = "D", [3] = "F", [4] = "H", [5] = "G", [6] = "Z",
        [7] = "X", [8] = "C", [9] = "V", [10] = "§", [11] = "B", [12] = "Q", [13] = "W", [14] = "E",
        [15] = "R", [16] = "Y", [17] = "T", [18] = "1", [19] = "2", [20] = "3", [21] = "4",
        [22] = "6", [23] = "5", [24] = "=", [25] = "9", [26] = "7", [27] = "-", [28] = "8", [29] = "0",
        [30] = "]", [31] = "O", [32] = "U", [33] = "[", [34] = "I", [35] = "P",
        [36] = "Return", [37] = "L", [38] = "J", [39] = "'", [40] = "K", [41] = ";", [42] = "\\",
        [43] = ",", [44] = "/", [45] = "N", [46] = "M", [47] = ".", [48] = "Tab", [49] = "Space",
        [50] = "`", [51] = "Delete", [53] = "Esc",
        [56] = "LShift", [58] = "LAlt", [59] = "LCtrl",
        [60] = "RShift", [61] = "RAlt", [62] = "RCtrl",
        [65] = "Num .", [67] = "Num *", [69] = "Num +", [71] = "Clear",
        [75] = "Num /", [76] = "Enter", [78] = "Num -", [81] = "Num =",
        [82] = "Num 0", [83] = "Num 1", [84] = "Num 2", [85] = "Num 3",
        [86] = "Num 4", [87] = "Num 5", [88] = "Num 6", [89] = "Num 7", [91] = "Num 8", [92] = "Num 9",
        [96] = "F5", [97] = "F6", [98] = "F7", [99] = "F3", [100] = "F8", [101] = "F9",
        [109] = "F10", [111] = "F12", [115] = "Home", [116] = "Pg Up", [117] = "Del",
        [118] = "F4", [119] = "End", [120] = "F2", [121] = "Pg Dn", [122] = "F1",
        [123] = "Left", [124] = "Right", [125] = "Down", [126] = "Up",
    };
    if (!keyboard || key < 0 || key >= IM_KEYS) return NULL;
    return labels[key];
}

static inline int nt_lego_mission_accept_key(const key_map *map, int player) {
    if (player == 1 && key_map_fn(map, 84) == IM_LEGO_J) return 84;
    return nt_lego_prompt_key(map, im_name("B", 1), IM_LEGO_J);
}

static inline int nt_lego_mission_back_key(const key_map *map, int player) {
    const int tag = im_name("X", 1);
    if (player == 1 && key_map_fn(map, 87) == tag) return 87;
    return nt_lego_prompt_key(map, tag, -1);
}

static inline int nt_lego_mission_accept_player(const char *token) {
    if (token && !strcasecmp(token, "NTKBSTART1")) return 0;
    if (token && !strcasecmp(token, "NTKBSTART2")) return 1;
    return -1;
}

static inline int nt_lego_mission_back_player(const char *token) {
    if (token && !strcasecmp(token, "NTKBSTOP1")) return 0;
    if (token && !strcasecmp(token, "NTKBSTOP2")) return 1;
    return -1;
}

static inline bool nt_lego_tag_mission_button(const char *text, int player, bool back, char *out, size_t capacity) {
    if (!text || !out || !capacity || player < 0 || player > 1) return false;
    const size_t length = strnlen(text, capacity);
    if (length == capacity) return false;
    const char *button = back ? "[[BACK]]" : "[[ACCEPT]]";
    const size_t button_len = strlen(button);
    const char *hit = strcasestr(text, button);
    if (!hit || strcasestr(hit + button_len, button)) return false;
    const char *marker = back ? (player == 0 ? "[[NTKBSTOP1]]" : "[[NTKBSTOP2]]") :
                                (player == 0 ? "[[NTKBSTART1]]" : "[[NTKBSTART2]]");
    const size_t prefix = (size_t)(hit - text), marker_len = strlen(marker);
    const size_t tail = length - prefix - button_len;
    if (prefix + marker_len + tail >= capacity) return false;
    memcpy(out, text, prefix);
    memcpy(out + prefix, marker, marker_len);
    memcpy(out + prefix + marker_len, hit + button_len, tail + 1);
    return true;
}

static inline int nt_lego_pda_map_key(const key_map *map, int player) {
    const int minus = im_name("Minus", 5);
    if (player == 1 && key_map_fn(map, 88) == minus) return 88;
    return nt_lego_prompt_key(map, minus, -1);
}

static inline int nt_lego_pda_communicator_key(const key_map *map, int player,
                                               const key_map *reserved, bool photo) {
    const int action = photo ? im_name("Up", 2) : im_name("Down", 4);
    const int preferred = photo ? (player == 1 ? 75 : 20) : (player == 1 ? 91 : 18);
    key_map available = *map;
    if (reserved) {
        for (unsigned key = 0; key < IM_KEYS; ++key)
            if (key_map_fn(reserved, key) >= 0) available.fn[key] = -1;
    }
    if (key_map_fn(&available, preferred) == action) return preferred;
    return nt_lego_prompt_key(&available, action, -1);
}

typedef enum {
    NT_LEGO_COMMUNICATOR_NONE,
    NT_LEGO_COMMUNICATOR_ANSWER,
    NT_LEGO_COMMUNICATOR_MISSED,
    NT_LEGO_COMMUNICATOR_PHOTO,
} NtLegoCommunicatorHint;

static inline NtLegoCommunicatorHint nt_lego_communicator_hint(const char *name, unsigned id) {
    if (!name || !*name) return id == 2 ? NT_LEGO_COMMUNICATOR_ANSWER : NT_LEGO_COMMUNICATOR_NONE;
    if (!strcmp(name, "HINT_GENERIC_ANSWER_VIDEO_CALL")) return NT_LEGO_COMMUNICATOR_ANSWER;
    if (!strcmp(name, "HINT_GENERIC_MISSED_VIDEO_CALL")) return NT_LEGO_COMMUNICATOR_MISSED;
    if (!strcmp(name, "HINT_GENERIC_PHOTO_UNLOCK")) return NT_LEGO_COMMUNICATOR_PHOTO;
    return NT_LEGO_COMMUNICATOR_NONE;
}

static inline bool nt_lego_replace_communicator_hint(const char *text, bool photo,
                                                      const char *label, char *out, size_t capacity) {
    const char *token = photo ? "[[PADUP]]" : "[[PADDOWN]]";
    if (!text || !label || !out || !capacity) return false;
    const size_t length = strnlen(text, capacity);
    if (length == capacity) return false;
    const char *start = strcasestr(text, token);
    if (!start) return false;
    const char *end = start + strlen(token);
    const size_t prefix = (size_t)(start - text), suffix = length - (size_t)(end - text);
    const size_t label_size = strlen(label);
    if (label_size >= capacity - prefix - suffix) return false;
    memcpy(out, text, prefix);
    memcpy(out + prefix, label, label_size);
    memcpy(out + prefix + label_size, end, suffix + 1);
    return true;
}

static inline const char *nt_lego_scanner_camera_keys(const key_map *map, int player) {
    // Both game versions aim the scanner from the owner's left analog pair.
    if (player == 1) {
        if (key_map_fn(map, 126) == IM_LUP && key_map_fn(map, 125) == IM_LDOWN &&
            key_map_fn(map, 123) == IM_LLEFT && key_map_fn(map, 124) == IM_LRIGHT)
            return "Arrows";
    } else if (nt_lego_prompt_uses_wasd(map)) {
        return "WASD";
    }
    return NULL;
}

static inline bool nt_lego_refresh_pda_map_prompt(const char *current, const char *label, bool keyboard) {
    if (!current || !label) return false;
    return !strcmp(current, keyboard ? "[[select]]" : label);
}

static inline bool nt_lego_refresh_scanner_prompt(const char *current, const char *label,
                                                  const char *primary_label, bool keyboard) {
    if (!current || !*current) return false;
    const bool shows_keyboard = label && !strcmp(current, label);
    if (keyboard && label) return !shows_keyboard;
    return shows_keyboard || (primary_label && !strcmp(current, primary_label));
}

static inline int nt_lego_vehicle_hint_key(const key_map *map, bool accelerate, bool default_pedals) {
    if (default_pedals) {
        const int key = accelerate ? 13 : 1;
        const int axis = accelerate ? IM_LUP : IM_LDOWN;
        return key_map_fn(map, key) == axis ? key : -1;
    }
    const int contextual = nt_lego_prompt_key(map, nt_lego_pc_pedal_function(accelerate), -1);
    return contextual >= 0 ? contextual : nt_lego_prompt_key(map, im_name(accelerate ? "ZR" : "ZL", 2), -1);
}

static inline int nt_lego_altitude_hint_direction(unsigned id) {
    switch (id) {
        case 0x3b: case 0x3e: return 1;
        case 0x3c: case 0x3f: return -1;
        default: return 0;
    }
}

static inline bool nt_lego_replace_vehicle_hint(const char *text, bool accelerate,
                                               const char *label, char *out, size_t capacity) {
    if (!text || !label || !out || !capacity) return false;
    const size_t length = strnlen(text, capacity);
    if (length == capacity) return false;

    const char *first = accelerate ? "[[MENUSELECT]]" : "[[MENUCANCEL]]";
    const char *second = accelerate ? "[[RT]]" : "[[LT]]";
    const char *start = strcasestr(text, first);
    if (!start) return false;
    const char *connector = start + strlen(first);
    const char *end = strcasestr(connector, second);
    // Keep other markup intact when these tokens do not form one alternative.
    if (!end || strcspn(connector, "[]") != (size_t)(end - connector)) return false;
    end += strlen(second);

    const size_t prefix = (size_t)(start - text);
    const size_t suffix = length - (size_t)(end - text);
    const size_t label_size = strlen(label);
    if (label_size >= capacity - prefix - suffix) return false;
    memcpy(out, text, prefix);
    memcpy(out + prefix, label, label_size);
    memcpy(out + prefix + label_size, end, suffix + 1);
    return true;
}

#endif
