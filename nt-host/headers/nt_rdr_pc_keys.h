/* RDR Switch 1.0.7. The window publishes scroll events, the guest consumes them. */
#pragma once

#include "dm_input.h"
#include "nt_rdr_mouse.h"
#include <stdbool.h>

typedef enum { NT_RDR_MINIUI_NONE, NT_RDR_MINIUI_MENU, NT_RDR_MINIUI_EULA } NtRdrMiniUI;

static inline bool nt_rdr_pc_keys_requested(const char *title, const char *pc, const char *look) {
    const char *enabled = pc ? pc : look;
    return title && !strcmp(title, NT_RDR_TITLE_ID) && enabled && !strcmp(enabled, "1");
}

static inline uint64_t nt_rdr_pc_key(unsigned short code) {
    /* RAGE uses face-button positions: RDOWN=B, RLEFT=Y, RUP=X, RRIGHT=A.
     * MiniUI uses the Nintendo labels directly for confirm/cancel. */
    switch (code) {
        case 36: case 76: case 38: case 15: return DM_BTN_A;      // Return, keypad Enter, J, R
        case 51: case 53: case 40: case 56: case 60: return DM_BTN_B; // Backspace, Esc, K, Shift
        case 14: case 32: return DM_BTN_X;                       // E, U
        case 49: case 34: return DM_BTN_Y;                       // Space, I
        case 12: return DM_BTN_R;                                // Q
        case 48: return DM_BTN_L;                                // Tab
        case 35: case 122: return DM_BTN_PLUS;                   // P, F1
        case 46: return DM_BTN_MINUS;                            // M
        case 59: case 62: case 3: return DM_BTN_LS;              // Control, F
        case 8: case 5: return DM_BTN_RS;                        // C, G
        case 4: case 126: return DM_BTN_UP;                      // H, Up
        case 123: return DM_BTN_LEFT;
        case 124: return DM_BTN_RIGHT;
        case 125: return DM_BTN_DOWN;
        case 6: return DM_BTN_ZL;                                // Z
        case 7: return DM_BTN_ZR;                                // X
        default: return 0;
    }
}

static inline bool nt_rdr_pad_has_input(uint64_t buttons, const int32_t axes[4]) {
    if (buttons) return true;
    /* Same threshold as the Mac controller activity path. */
    const int32_t dead = DM_STICK_MAX * 15 / 100;
    for (int i = 0; i < 4; i++)
        if (axes[i] > dead || axes[i] < -dead) return true;
    return false;
}

static inline bool nt_rdr_miniui_blocks_capture(NtRdrMiniUI mode) {
    return mode != NT_RDR_MINIUI_NONE;
}

static inline float nt_rdr_wheel_units(double delta, bool precise) {
    if (!isfinite(delta)) return 0;
    return (float)fmax(-12, fmin(12, delta / (precise ? 12 : 1)));
}

bool nt_rdr_pc_keys_active(void);
bool nt_rdr_physical_active(void);
NtRdrMiniUI nt_rdr_miniui_mode(void);
void nt_rdr_eula_wheel(float units);
void nt_rdr_eula_wheel_clear(void);

#ifdef NT_RDR_PC_KEYS_OWNER
#include <pthread.h>

static atomic_bool g_nt_rdr_pc_keys;
static _Atomic NtRdrMiniUI g_nt_rdr_miniui;
static pthread_mutex_t g_nt_rdr_eula_lock = PTHREAD_MUTEX_INITIALIZER;
static float g_nt_rdr_eula_units;

bool nt_rdr_pc_keys_active(void) { return atomic_load(&g_nt_rdr_pc_keys); }
NtRdrMiniUI nt_rdr_miniui_mode(void) { return atomic_load(&g_nt_rdr_miniui); }

/* Return addresses of the EULA, terms of service and privacy-policy callers
 * of MiniUI::Run. The language selector and subtitle prompt use the menu mode. */
static void nt_rdr_miniui_set(unsigned enter, uintptr_t caller) {
    NtRdrMiniUI next = NT_RDR_MINIUI_NONE;
    if (enter)
        next = caller == 0xbdad98 || caller == 0xbdadc4 || caller == 0xbdadf0 ?
               NT_RDR_MINIUI_EULA : NT_RDR_MINIUI_MENU;
    pthread_mutex_lock(&g_nt_rdr_eula_lock);
    g_nt_rdr_eula_units = 0;
    atomic_store(&g_nt_rdr_miniui, next);
    pthread_mutex_unlock(&g_nt_rdr_eula_lock);
}

void nt_rdr_eula_wheel(float units) {
    pthread_mutex_lock(&g_nt_rdr_eula_lock);
    if (nt_rdr_miniui_mode() == NT_RDR_MINIUI_EULA && isfinite(units))
        g_nt_rdr_eula_units = fmaxf(-24, fminf(24, g_nt_rdr_eula_units + units));
    pthread_mutex_unlock(&g_nt_rdr_eula_lock);
}

void nt_rdr_eula_wheel_clear(void) {
    pthread_mutex_lock(&g_nt_rdr_eula_lock);
    g_nt_rdr_eula_units = 0;
    pthread_mutex_unlock(&g_nt_rdr_eula_lock);
}

/* ScrollTextBox adds the native right-stick displacement to the current
 * position and clamps it to [lower, 0]. A wheel notch is an RUp/RDown step
 * of 1/32 of that interval. Keep the stick's native rate and end/accept checks. */
static void nt_rdr_eula_scroll(float *displacement, float lower, bool physical) {
    pthread_mutex_lock(&g_nt_rdr_eula_lock);
    float units = g_nt_rdr_eula_units;
    g_nt_rdr_eula_units = 0;
    NtRdrMiniUI mode = nt_rdr_miniui_mode();
    pthread_mutex_unlock(&g_nt_rdr_eula_lock);

    if (mode == NT_RDR_MINIUI_EULA && !physical && *displacement == 0 &&
        lower < 0 && isfinite(lower) && units)
        *displacement = units * (-lower / 32.0f);
}
#endif
