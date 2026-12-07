#include "../headers/nt_hid_kbm.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    NtHidKbmState s;
    nt_hid_kbm_init(&s);

    /* Keycode mapping checks (Stellar Blade PC defaults) */
    assert(nt_hid_mac_to_usb(13) == 0x1A); /* W */
    assert(nt_hid_mac_to_usb(0)  == 0x04); /* A */
    assert(nt_hid_mac_to_usb(1)  == 0x16); /* S */
    assert(nt_hid_mac_to_usb(2)  == 0x07); /* D */
    assert(nt_hid_mac_to_usb(49) == 0x2C); /* Space */
    assert(nt_hid_mac_to_usb(56) == 0xE1); /* Left Shift */
    assert(nt_hid_mac_to_usb(59) == 0xE0); /* Left Ctrl */
    assert(nt_hid_mac_to_usb(58) == 0xE2); /* Left Alt */
    assert(nt_hid_mac_to_usb(53) == 0x29); /* Esc */

    /* Keyboard bitmask + modifiers */
    nt_hid_kbm_set_usb_key(&s, 0x1A, true); /* W */
    nt_hid_kbm_set_usb_key(&s, 0xE1, true); /* LShift */
    NtHidKeyboardState ks;
    nt_hid_kbm_poll_kbd_s(&s, &ks);
    assert(ks.sampling_number == 2);
    assert((ks.keys[0] & (1ull << 0x1A)) != 0);
    assert((ks.keys[3] & (1ull << (0xE1 & 63))) != 0);
    assert((ks.modifiers & NT_HID_MOD_SHIFT) != 0);

    /* Mouse move, subpixel accumulation, buttons, connected attribute */
    nt_hid_kbm_mouse_move_s(&s, 0, 0, 12.6, -4.4, false);
    nt_hid_kbm_mouse_btn_s(&s, NT_HID_MOUSE_LEFT | NT_HID_MOUSE_RIGHT, true);
    nt_hid_kbm_mouse_wheel_s(&s, 0.0, 2.0);
    NtHidMouseState ms;
    nt_hid_kbm_poll_mouse_s(&s, &ms);
    assert(ms.delta_x == 12 && ms.delta_y == -4);
    assert(ms.wheel_delta_y == 2);
    assert(ms.buttons == (NT_HID_MOUSE_LEFT | NT_HID_MOUSE_RIGHT));
    assert((ms.attributes & NT_HID_MOUSE_ATTR_CONNECTED) != 0);

    /* Second poll consumes deltas */
    nt_hid_kbm_poll_mouse_s(&s, &ms);
    assert(ms.delta_x == 0 && ms.delta_y == 0 && ms.wheel_delta_y == 0);

    /* Reset clears held keys & buttons */
    nt_hid_kbm_reset_s(&s);
    nt_hid_kbm_poll_kbd_s(&s, &ks);
    nt_hid_kbm_poll_mouse_s(&s, &ms);
    assert(ks.keys[0] == 0 && ks.keys[3] == 0 && ks.modifiers == 0 && ms.buttons == 0);

    puts("test_hid_kbm: PASS");
    return 0;
}
