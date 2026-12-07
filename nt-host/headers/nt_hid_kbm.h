/* Native macOS Mouse + Keyboard -> nn::hid::MouseState (0x28 B) & nn::hid::KeyboardState (0x30 B)
 * Unlocks built-in UE4 PC Mouse & Keyboard in Stellar Blade (Sage.EnableMouseAndKeyboard=1)
 * and any Switch 1/2 title that polls nn::hid::GetMouseState / nn::hid::GetKeyboardState.
 */
#pragma once

#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

/* nn::hid::MouseButton bits (confirmed at main+0x8cd7884) */
#define NT_HID_MOUSE_LEFT    (1u << 0)
#define NT_HID_MOUSE_RIGHT   (1u << 1)
#define NT_HID_MOUSE_MIDDLE  (1u << 2)
#define NT_HID_MOUSE_FORWARD (1u << 3)
#define NT_HID_MOUSE_BACK    (1u << 4)

/* nn::hid::MouseAttribute bits (confirmed at main+0x8cd7838: tbnz w9, #1 = IsConnected) */
#define NT_HID_MOUSE_ATTR_TRANSFERABLE (1u << 0)
#define NT_HID_MOUSE_ATTR_CONNECTED    (1u << 1)

/* nn::hid::KeyboardModifier bits */
#define NT_HID_MOD_CTRL  (1u << 0)
#define NT_HID_MOD_SHIFT (1u << 1)
#define NT_HID_MOD_LALT  (1u << 2)
#define NT_HID_MOD_RALT  (1u << 3)
#define NT_HID_MOD_GUI   (1u << 4)

typedef struct {
    int64_t  sampling_number;
    int32_t  x;
    int32_t  y;
    int32_t  delta_x;
    int32_t  delta_y;
    int32_t  wheel_delta_x;
    int32_t  wheel_delta_y;
    uint32_t buttons;
    uint32_t attributes;
} NtHidMouseState;

typedef struct {
    int64_t  sampling_number;
    uint32_t modifiers;
    uint32_t reserved;
    uint64_t keys[4];
} NtHidKeyboardState;

_Static_assert(sizeof(NtHidMouseState) == 0x28, "MouseState must be 0x28 bytes");
_Static_assert(sizeof(NtHidKeyboardState) == 0x30, "KeyboardState must be 0x30 bytes");

static inline uint8_t nt_hid_mac_to_usb(uint16_t k) {
    /* Complete macOS Carbon virtual keyCode -> USB HID Keyboard Usage ID (0x04..0xE7) */
    switch (k) {
    case 0:  return 0x04; /* A */
    case 11: return 0x05; /* B */
    case 8:  return 0x06; /* C */
    case 2:  return 0x07; /* D */
    case 14: return 0x08; /* E */
    case 3:  return 0x09; /* F */
    case 5:  return 0x0A; /* G */
    case 4:  return 0x0B; /* H */
    case 34: return 0x0C; /* I */
    case 38: return 0x0D; /* J */
    case 40: return 0x0E; /* K */
    case 37: return 0x0F; /* L */
    case 46: return 0x10; /* M */
    case 45: return 0x11; /* N */
    case 31: return 0x12; /* O */
    case 35: return 0x13; /* P */
    case 12: return 0x14; /* Q */
    case 15: return 0x15; /* R */
    case 1:  return 0x16; /* S */
    case 17: return 0x17; /* T */
    case 32: return 0x18; /* U */
    case 9:  return 0x19; /* V */
    case 13: return 0x1A; /* W */
    case 7:  return 0x1B; /* X */
    case 16: return 0x1C; /* Y */
    case 6:  return 0x1D; /* Z */
    case 18: return 0x1E; /* 1 */
    case 19: return 0x1F; /* 2 */
    case 20: return 0x20; /* 3 */
    case 21: return 0x21; /* 4 */
    case 23: return 0x22; /* 5 */
    case 22: return 0x23; /* 6 */
    case 26: return 0x24; /* 7 */
    case 28: return 0x25; /* 8 */
    case 25: return 0x26; /* 9 */
    case 29: return 0x27; /* 0 */
    case 36: return 0x28; /* Return */
    case 53: return 0x29; /* Escape */
    case 51: return 0x2A; /* Backspace */
    case 48: return 0x2B; /* Tab */
    case 49: return 0x2C; /* Space */
    case 27: return 0x2D; /* - */
    case 24: return 0x2E; /* = */
    case 33: return 0x2F; /* [ */
    case 30: return 0x30; /* ] */
    case 42: return 0x31; /* \ */
    case 41: return 0x33; /* ; */
    case 39: return 0x34; /* ' */
    case 50: return 0x35; /* ` */
    case 43: return 0x36; /* , */
    case 47: return 0x37; /* . */
    case 44: return 0x38; /* / */
    case 57: return 0x39; /* CapsLock */
    case 122: return 0x3A; /* F1 */
    case 120: return 0x3B; /* F2 */
    case 99:  return 0x3C; /* F3 */
    case 118: return 0x3D; /* F4 */
    case 96:  return 0x3E; /* F5 */
    case 97:  return 0x3F; /* F6 */
    case 98:  return 0x40; /* F7 */
    case 100: return 0x41; /* F8 */
    case 101: return 0x42; /* F9 */
    case 109: return 0x43; /* F10 */
    case 103: return 0x44; /* F11 */
    case 111: return 0x45; /* F12 */
    case 115: return 0x4A; /* Home */
    case 116: return 0x4B; /* PageUp */
    case 117: return 0x4C; /* ForwardDelete */
    case 119: return 0x4D; /* End */
    case 121: return 0x4E; /* PageDown */
    case 124: return 0x4F; /* RightArrow */
    case 123: return 0x50; /* LeftArrow */
    case 125: return 0x51; /* DownArrow */
    case 126: return 0x52; /* UpArrow */
    case 76:  return 0x58; /* Keypad Enter */
    case 59:  return 0xE0; /* Left Control */
    case 56:  return 0xE1; /* Left Shift */
    case 58:  return 0xE2; /* Left Alt/Option */
    case 55:  return 0xE3; /* Left GUI/Command */
    case 62:  return 0xE4; /* Right Control */
    case 60:  return 0xE5; /* Right Shift */
    case 61:  return 0xE6; /* Right Alt/Option */
    case 54:  return 0xE7; /* Right GUI/Command */
    default:  return 0;
    }
}

typedef struct {
    pthread_mutex_t mu;
    int enabled;
    int64_t mouse_seq;
    int32_t x, y;
    double  dx_acc, dy_acc;
    double  wx_acc, wy_acc;
    uint32_t buttons;
    int64_t kbd_seq;
    uint32_t modifiers;
    uint64_t keys[4];
} NtHidKbmState;

static inline void nt_hid_kbm_init(NtHidKbmState *s) {
    memset(s, 0, sizeof *s);
    pthread_mutex_init(&s->mu, NULL);
    s->x = 960;
    s->y = 540;
}

static inline void nt_hid_kbm_set_usb_key(NtHidKbmState *s, uint8_t usb, bool down) {
    if (!usb) return;
    pthread_mutex_lock(&s->mu);
    uint64_t bit = 1ull << (usb & 63u);
    uint64_t prev = s->keys[usb >> 6];
    if (down) s->keys[usb >> 6] |= bit;
    else      s->keys[usb >> 6] &= ~bit;
    if (usb == 0xE0 || usb == 0xE4) {
        if ((s->keys[3] & ((1ull << (0xE0 & 63)) | (1ull << (0xE4 & 63))))) s->modifiers |= NT_HID_MOD_CTRL;
        else s->modifiers &= ~NT_HID_MOD_CTRL;
    } else if (usb == 0xE1 || usb == 0xE5) {
        if ((s->keys[3] & ((1ull << (0xE1 & 63)) | (1ull << (0xE5 & 63))))) s->modifiers |= NT_HID_MOD_SHIFT;
        else s->modifiers &= ~NT_HID_MOD_SHIFT;
    } else if (usb == 0xE2) {
        if (down) s->modifiers |= NT_HID_MOD_LALT; else s->modifiers &= ~NT_HID_MOD_LALT;
    } else if (usb == 0xE6) {
        if (down) s->modifiers |= NT_HID_MOD_RALT; else s->modifiers &= ~NT_HID_MOD_RALT;
    }
    if (s->keys[usb >> 6] != prev) s->kbd_seq++;
    pthread_mutex_unlock(&s->mu);
}

static inline void nt_hid_kbm_mouse_move_s(NtHidKbmState *s, int32_t abs_x, int32_t abs_y, double dx, double dy, bool has_abs) {
    pthread_mutex_lock(&s->mu);
    if (has_abs) {
        if (abs_x < 0) abs_x = 0; else if (abs_x > 1920) abs_x = 1920;
        if (abs_y < 0) abs_y = 0; else if (abs_y > 1080) abs_y = 1080;
        s->x = abs_x;
        s->y = abs_y;
    } else {
        int32_t nx = s->x + (int32_t)llround(dx);
        int32_t ny = s->y + (int32_t)llround(dy);
        if (nx < 0) nx = 0; else if (nx > 1920) nx = 1920;
        if (ny < 0) ny = 0; else if (ny > 1080) ny = 1080;
        s->x = nx;
        s->y = ny;
    }
    s->dx_acc += dx;
    s->dy_acc += dy;
    s->mouse_seq++;
    pthread_mutex_unlock(&s->mu);
}

static inline void nt_hid_kbm_mouse_btn_s(NtHidKbmState *s, uint32_t mask, bool down) {
    pthread_mutex_lock(&s->mu);
    uint32_t prev = s->buttons;
    if (down) s->buttons |= mask;
    else      s->buttons &= ~mask;
    if (s->buttons != prev) s->mouse_seq++;
    pthread_mutex_unlock(&s->mu);
}

static inline void nt_hid_kbm_mouse_wheel_s(NtHidKbmState *s, double dx, double dy) {
    pthread_mutex_lock(&s->mu);
    s->wx_acc += dx;
    s->wy_acc += dy;
    s->mouse_seq++;
    pthread_mutex_unlock(&s->mu);
}

static inline void nt_hid_kbm_reset_s(NtHidKbmState *s) {
    pthread_mutex_lock(&s->mu);
    s->buttons = 0;
    s->dx_acc = s->dy_acc = s->wx_acc = s->wy_acc = 0.0;
    s->modifiers = 0;
    memset(s->keys, 0, sizeof s->keys);
    s->mouse_seq++;
    s->kbd_seq++;
    pthread_mutex_unlock(&s->mu);
}

static inline void nt_hid_kbm_poll_mouse_s(NtHidKbmState *s, NtHidMouseState *out) {
    memset(out, 0, sizeof *out);
    pthread_mutex_lock(&s->mu);
    int32_t dx = (int32_t)trunc(s->dx_acc);
    int32_t dy = (int32_t)trunc(s->dy_acc);
    int32_t wx = (int32_t)trunc(s->wx_acc);
    int32_t wy = (int32_t)trunc(s->wy_acc);
    s->dx_acc -= (double)dx;
    s->dy_acc -= (double)dy;
    s->wx_acc -= (double)wx;
    s->wy_acc -= (double)wy;
    if (dx > 2048) dx = 2048; else if (dx < -2048) dx = -2048;
    if (dy > 2048) dy = 2048; else if (dy < -2048) dy = -2048;
    out->sampling_number = s->mouse_seq;
    out->x = s->x;
    out->y = s->y;
    out->delta_x = dx;
    out->delta_y = dy;
    out->wheel_delta_x = wx;
    out->wheel_delta_y = wy;
    out->buttons = s->buttons;
    out->attributes = NT_HID_MOUSE_ATTR_TRANSFERABLE | NT_HID_MOUSE_ATTR_CONNECTED;
    pthread_mutex_unlock(&s->mu);
}

static inline void nt_hid_kbm_poll_kbd_s(NtHidKbmState *s, NtHidKeyboardState *out) {
    memset(out, 0, sizeof *out);
    pthread_mutex_lock(&s->mu);
    out->sampling_number = s->kbd_seq;
    out->modifiers = s->modifiers;
    memcpy(out->keys, s->keys, sizeof out->keys);
    pthread_mutex_unlock(&s->mu);
}
