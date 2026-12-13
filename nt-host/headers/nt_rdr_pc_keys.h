/* Keyboard and MiniUI input for RDR Switch 1.0.7. */
#pragma once

#include "dm_input.h"
#include "nt_rdr_mouse.h"
#include <stdbool.h>

typedef enum { NT_RDR_MINIUI_NONE, NT_RDR_MINIUI_MENU, NT_RDR_MINIUI_EULA } NtRdrMiniUI;
typedef enum { NT_RDR_MENU_NONE, NT_RDR_MENU_START, NT_RDR_MENU_FUI, NT_RDR_MENU_SWF } NtRdrMenu;
typedef enum { NT_RDR_SCREEN_NONE, NT_RDR_SCREEN_PAUSE, NT_RDR_SCREEN_MAP, NT_RDR_SCREEN_SATCHEL } NtRdrConfirmScreen;

typedef struct {
    uint64_t held, blocked;
    NtRdrConfirmScreen screen;
} NtRdrConfirmPadRoute;

static inline NtRdrConfirmScreen nt_rdr_confirm_screen(bool blocked, bool pause, bool map, bool satchel) {
    if (blocked || (map && satchel)) return NT_RDR_SCREEN_NONE;
    if (map) return NT_RDR_SCREEN_MAP;
    if (satchel) return NT_RDR_SCREEN_SATCHEL;
    return pause ? NT_RDR_SCREEN_PAUSE : NT_RDR_SCREEN_NONE;
}

static inline uint64_t nt_rdr_confirm_pad_bits(NtRdrConfirmPadRoute *route, NtRdrConfirmScreen screen,
                                               uint64_t held, uint64_t edges) {
    const uint64_t pair = DM_BTN_A | DM_BTN_B;
    if (screen != route->screen) {
        route->blocked |= route->held;
        route->screen = screen;
    }
    uint64_t buttons = (held | edges) & ~route->blocked;
    route->held = held & pair;
    route->blocked &= route->held;
    if (screen == NT_RDR_SCREEN_NONE) return buttons;
    return (buttons & ~pair) | ((buttons & DM_BTN_A) ? DM_BTN_B : 0) |
           ((buttons & DM_BTN_B) ? DM_BTN_A : 0);
}

static inline bool nt_rdr_pc_keys_requested(const char *title, const char *pc, const char *look) {
    const char *enabled = pc ? pc : look;
    return title && !strcmp(title, NT_RDR_TITLE_ID) && enabled && !strcmp(enabled, "1");
}

static inline uint64_t nt_rdr_pc_key(unsigned short code, NtRdrMiniUI mini, NtRdrMenu menu) {
    /* FUI swaps event indices 4 and 5 on Switch (main+0x412cc4), unlike the
     * low-level SWF focus action (main+0x1d6c34). MiniUI reads Nintendo A. */
    bool miniui = mini != NT_RDR_MINIUI_NONE;
    uint64_t back = miniui || menu == NT_RDR_MENU_FUI || menu == NT_RDR_MENU_START ? DM_BTN_B :
                    menu == NT_RDR_MENU_SWF ? DM_BTN_A : 0;
    switch (code) {
        case 36: case 76:                                     // Return, keypad Enter
            if (miniui || menu == NT_RDR_MENU_FUI) return DM_BTN_A;
            if (menu == NT_RDR_MENU_START) return DM_BTN_PLUS;
            return menu == NT_RDR_MENU_SWF ? DM_BTN_B : 0;
        case 51: return back;                                  // Backspace
        case 53: return back ? back : DM_BTN_PLUS;              // Esc
        case 38: case 15: return DM_BTN_A;                       // J, R
        case 40: return DM_BTN_B;                                // K
        case 56: case 60: return miniui || menu != NT_RDR_MENU_NONE ? 0 : DM_BTN_B; // Shift
        case 14: case 32: return DM_BTN_X;                       // E, U
        case 49: case 34: return DM_BTN_Y;                       // Space, I
        case 12: return DM_BTN_R;                                // Q
        case 48: return DM_BTN_L;                                // Tab
        case 35: case 122: return DM_BTN_PLUS;                   // P, F1
        case 11: return DM_BTN_MINUS;                            // B (Satchel / Kit)
        case 46: return 0;                                       // M (Map toggle via nt_rdr_map_toggle)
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
bool nt_rdr_camera_pad_active(void);
void nt_rdr_clear_front_edges(void);
NtRdrMiniUI nt_rdr_miniui_mode(void);
NtRdrMenu nt_rdr_fui_mode(void);
NtRdrConfirmScreen nt_rdr_fui_confirm_screen(void);
void nt_rdr_eula_wheel(float units);
void nt_rdr_eula_wheel_clear(void);
void nt_rdr_map_toggle_trigger(uint64_t now, NtRdrMiniUI mini, NtRdrMenu menu, bool on_map);
uint64_t nt_rdr_map_toggle_buttons(uint64_t now, NtRdrMenu menu, bool on_map, bool pad_active);
void nt_rdr_map_toggle_clear(void);

#ifdef NT_RDR_PC_KEYS_OWNER
#include <pthread.h>

#define NT_RDR_MAP_TOGGLE_PULSE_NS UINT64_C(120000000)
#define NT_RDR_MAP_TOGGLE_SETTLE_NS UINT64_C(150000000)
#define NT_RDR_MAP_TOGGLE_TIMEOUT_NS UINT64_C(1500000000)

typedef enum {
    NT_RDR_MAP_TOGGLE_IDLE = 0,
    NT_RDR_MAP_TOGGLE_OPEN_PLUS,
    NT_RDR_MAP_TOGGLE_OPEN_WAIT,
    NT_RDR_MAP_TOGGLE_OPEN_CONFIRM,
    NT_RDR_MAP_TOGGLE_CLOSE_PLUS,
} NtRdrMapToggleState;

static atomic_bool g_nt_rdr_pc_keys;
static _Atomic NtRdrMiniUI g_nt_rdr_miniui;
static _Atomic NtRdrMenu g_nt_rdr_fui;
static _Atomic NtRdrConfirmScreen g_nt_rdr_fui_confirm_screen;
static pthread_mutex_t g_nt_rdr_eula_lock = PTHREAD_MUTEX_INITIALIZER;
static float g_nt_rdr_eula_units;
static struct {
    NtRdrMapToggleState state;
    uint64_t deadline;
    uint64_t settle_until;
    uint64_t abort_at;
} g_nt_rdr_map_toggle;

void nt_rdr_map_toggle_clear(void) {
    pthread_mutex_lock(&g_nt_rdr_eula_lock);
    g_nt_rdr_map_toggle.state = NT_RDR_MAP_TOGGLE_IDLE;
    g_nt_rdr_map_toggle.deadline = 0;
    g_nt_rdr_map_toggle.settle_until = 0;
    g_nt_rdr_map_toggle.abort_at = 0;
    pthread_mutex_unlock(&g_nt_rdr_eula_lock);
}

void nt_rdr_map_toggle_trigger(uint64_t now, NtRdrMiniUI mini, NtRdrMenu menu, bool on_map) {
    if (mini != NT_RDR_MINIUI_NONE) return;
    pthread_mutex_lock(&g_nt_rdr_eula_lock);
    if (on_map) {
        g_nt_rdr_map_toggle.state = NT_RDR_MAP_TOGGLE_CLOSE_PLUS;
        g_nt_rdr_map_toggle.deadline = now + NT_RDR_MAP_TOGGLE_PULSE_NS;
        g_nt_rdr_map_toggle.settle_until = 0;
        g_nt_rdr_map_toggle.abort_at = now + NT_RDR_MAP_TOGGLE_TIMEOUT_NS;
    } else if (menu == NT_RDR_MENU_NONE && g_nt_rdr_map_toggle.state == NT_RDR_MAP_TOGGLE_IDLE) {
        g_nt_rdr_map_toggle.state = NT_RDR_MAP_TOGGLE_OPEN_PLUS;
        g_nt_rdr_map_toggle.deadline = now + NT_RDR_MAP_TOGGLE_PULSE_NS;
        g_nt_rdr_map_toggle.settle_until = 0;
        g_nt_rdr_map_toggle.abort_at = now + NT_RDR_MAP_TOGGLE_TIMEOUT_NS;
    }
    pthread_mutex_unlock(&g_nt_rdr_eula_lock);
}

uint64_t nt_rdr_map_toggle_buttons(uint64_t now, NtRdrMenu menu, bool on_map, bool pad_active) {
    uint64_t out = 0;
    pthread_mutex_lock(&g_nt_rdr_eula_lock);
    if (pad_active || (g_nt_rdr_map_toggle.abort_at && now >= g_nt_rdr_map_toggle.abort_at)) {
        g_nt_rdr_map_toggle.state = NT_RDR_MAP_TOGGLE_IDLE;
        g_nt_rdr_map_toggle.abort_at = 0;
    }
    switch (g_nt_rdr_map_toggle.state) {
        case NT_RDR_MAP_TOGGLE_IDLE:
            break;
        case NT_RDR_MAP_TOGGLE_OPEN_PLUS:
            if (now < g_nt_rdr_map_toggle.deadline) {
                out = DM_BTN_PLUS;
            } else {
                g_nt_rdr_map_toggle.state = NT_RDR_MAP_TOGGLE_OPEN_WAIT;
                g_nt_rdr_map_toggle.settle_until = 0;
            }
            break;
        case NT_RDR_MAP_TOGGLE_OPEN_WAIT:
            if (on_map) {
                g_nt_rdr_map_toggle.state = NT_RDR_MAP_TOGGLE_IDLE;
            } else if (menu == NT_RDR_MENU_FUI) {
                if (!g_nt_rdr_map_toggle.settle_until) {
                    g_nt_rdr_map_toggle.settle_until = now + NT_RDR_MAP_TOGGLE_SETTLE_NS;
                } else if (now >= g_nt_rdr_map_toggle.settle_until) {
                    g_nt_rdr_map_toggle.state = NT_RDR_MAP_TOGGLE_OPEN_CONFIRM;
                    g_nt_rdr_map_toggle.deadline = now + NT_RDR_MAP_TOGGLE_PULSE_NS;
                    out = DM_BTN_A;
                }
            }
            break;
        case NT_RDR_MAP_TOGGLE_OPEN_CONFIRM:
            if (!on_map && now < g_nt_rdr_map_toggle.deadline) {
                out = DM_BTN_A;
            } else {
                g_nt_rdr_map_toggle.state = NT_RDR_MAP_TOGGLE_IDLE;
            }
            break;
        case NT_RDR_MAP_TOGGLE_CLOSE_PLUS:
            if (now < g_nt_rdr_map_toggle.deadline) {
                out = DM_BTN_PLUS;
            } else {
                g_nt_rdr_map_toggle.state = NT_RDR_MAP_TOGGLE_IDLE;
            }
            break;
    }
    pthread_mutex_unlock(&g_nt_rdr_eula_lock);
    return out;
}

bool nt_rdr_pc_keys_active(void) { return atomic_load(&g_nt_rdr_pc_keys); }
NtRdrMiniUI nt_rdr_miniui_mode(void) { return atomic_load(&g_nt_rdr_miniui); }
NtRdrMenu nt_rdr_fui_mode(void) { return atomic_load(&g_nt_rdr_fui); }
NtRdrConfirmScreen nt_rdr_fui_confirm_screen(void) { return atomic_load(&g_nt_rdr_fui_confirm_screen); }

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
