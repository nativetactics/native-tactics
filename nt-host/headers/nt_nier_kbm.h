/* PC Mouse & Keyboard profile for NieR:Automata The End of YoRHa Edition (0100B8E016F76000).
 * Routes mouse-look and PC-style keyboard bindings through the game's controller inputs.
 * DualSense physical gamepad works natively alongside via Player 1 OR/max-stick merge.
 */
#pragma once

#include "dm_input.h"
#include "nt_qol.h"
#include <stdbool.h>
#include <string.h>

#define NT_NIER_TITLE_ID "0100B8E016F76000"

static inline bool nt_nier_kbm_parse_env(const char *env, const char *game_id) {
    if (!game_id || strcmp(game_id, NT_NIER_TITLE_ID) != 0) return false;
    if (!env || !*env) return true; /* default ON on macOS for NieR:Automata */
    return !(env[0] == '0' && env[1] == '\0') && strcmp(env, "off") != 0 && strcmp(env, "false") != 0;
}

static inline uint64_t nt_nier_pc_key(unsigned short code) {
    switch (code) {
    case 49: return DM_BTN_B;                /* Space -> Jump / Menu Cancel */
    case 56: case 60: return DM_BTN_ZR;      /* Left/Right Shift -> Evade / Dash */
    case 12: return DM_BTN_R;                /* Q -> Pod Fire */
    case 15: case 18: return DM_BTN_L;       /* R / 1 -> Pod Program */
    case 14: case 3: case 36: case 76:
        return DM_BTN_A;                     /* E / F / Enter -> Interact / Menu Confirm */
    case 51: return DM_BTN_B;                /* Backspace -> Cancel */
    case 48: return DM_BTN_MINUS;            /* Tab -> Quick Menu / Map */
    case 53: case 35: return DM_BTN_PLUS;    /* Esc / P -> Pause / System Menu */
    case 8:  case 7:  return DM_BTN_RS;      /* C / X -> Reset Camera */
    case 9:  case 37: return DM_BTN_LS;      /* V / L -> Pod Light */
    case 19: case 126: return DM_BTN_UP;     /* 2 / Up -> Quick Menu Up */
    case 20: case 125: return DM_BTN_DOWN;   /* 3 / Down -> Quick Menu Down */
    case 21: case 123: return DM_BTN_LEFT;   /* 4 / Left -> Weapon / Left */
    case 23: case 124: return DM_BTN_RIGHT;  /* 5 / Right -> Pod / Right */
    default: return 0;
    }
}

static inline void nt_nier_shift_keys(nt_key_buttons *keys, bool left, bool right) {
    nt_key_set(keys, 56, left ? DM_BTN_ZR : 0);
    nt_key_set(keys, 60, right ? DM_BTN_ZR : 0);
}
