#!/usr/bin/env python3
"""Verify that the merged macOS keyboard monitor publishes LEGO's physical keys."""

import argparse
import re
import subprocess
import tempfile
from pathlib import Path


FIXTURE = r"""
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include "front_mac_input.h"
#include "nt_lego_pc_keys.h"
#include "nt_lego_kbm_prompts.h"
#include "nt_qol.h"
#include "pad_slots.h"

#define DM_GAME_ID "010085500130A000"
static front_mac_input g_in;
static key_map g_keys;
static key_state g_key_state;
static nt_key_buttons g_nt_keys;
static NtLegoPcControlTap g_lego_ctrl;
static int g_w, g_a, g_s, g_d, g_rl, g_ru, g_rr, g_rd;
static int g_sparks_mouse_rx, g_sparks_mouse_ry, g_rdr_pause_timer;
static int g_kbd_sep, g_kbd_slot, g_kbd_owner;
static int g_mouse_look_captured, g_cp_cancel, g_cp_confirm;
static uint64_t g_mouse_look_buttons, g_rdr_wheel_button;
static void *g_mouse_look_motion;
static double g_mouse_look_last_move;
static struct { int phase; } g_cp;
enum { CP_OPEN = 1 };
static bool hid_active;
static bool lego_prompts_active, keyboard_prompts, p2_keyboard_prompts;
static bool shell_shortcuts;
static bool brake_context, p2_brake_context;
bool nt_lego_pc_handbrake_enabled(void) { return true; }
static int deliveries, failures, checks;
static int32_t x, y;
static uint64_t buttons;
static key_map g_lego_player2_keys;
static bool g_lego_shared_keyboard;
static pad_slots g_slots;
static key_state g_lego_shared_keys;
static const char g_lego_shared_owner;
static bool g_lego_shared_braking;
static uint64_t p2_buttons, p2_pending;
static int32_t p2_x, p2_y;
static unsigned p2_deliveries, p2_resets;
static uint32_t reported_players;
static bool p2_stale_at_disconnect;
static int p1_answer_key = -1, p1_photo_key = -1;

static bool kbd_hid_active(void) { return hid_active; }
static bool nt_is_kingdom_battle(const char *title) { return false; }
static bool nt_mario_mouse_mode(void) { return false; }
static bool nt_game_keyboard_event(unsigned short c, int down) { return false; }  // LEGO
static bool nt_nier_kbm_active(void) { return false; }
static bool nt_rdr_pc_keys_active(void) { return false; }
static bool nt_rdr_mouse_active(void) { return false; }
static bool cp_blocks_input(int phase) { return phase != 0; }
static void cp_poll(void) { abort(); }
static int kbd_slot_join(void *owner, const char *name) { abort(); }
static bool kbd_hid_should_join(int down, uint64_t held) { abort(); }
static void nt_rdr_prompts_keyboard(void) {}
static bool nt_lego_prompts_active(void) { return lego_prompts_active; }
bool nt_lego_shell_shortcuts_active(void) { return shell_shortcuts; }
bool nt_lego_vehicle_hints_active(void) { return false; }
bool nt_lego_pc_brake_context(int player) {
    return (player == 0 && brake_context) || (player == 1 && p2_brake_context);
}
void nt_lego_pc_end_brake(int player) {
    if (player != 1) abort();
    p2_buttons &= ~NT_LEGO_PC_BRAKE;
}
static void nt_lego_prompts_input(bool keyboard) { keyboard_prompts = keyboard; }
void nt_lego_prompts_player_input(int player, bool keyboard) {
    if (player == 0) nt_lego_prompts_input(keyboard);
    else if (player == 1) p2_keyboard_prompts = keyboard;
}
static void nt_lego_prompts_primary_communicator_keymap(const key_map *map, const key_map *reserved) {
    p1_answer_key = nt_lego_pda_communicator_key(map, 0, reserved, false);
    p1_photo_key = nt_lego_pda_communicator_key(map, 0, reserved, true);
}
static void cursor_hide_for_input(void) {}
static void kbd_hid_cancel_lego_ctrl(void) {}
static bool nt_overlay_key(NSEvent *event) { return false; }
static void nt_mouse_look_release(void) { abort(); }
static bool fn_shortcut(NSEvent *event) { return false; }
static void nt_mouse_look_sample(void *motion, double elapsed, int32_t *rx, int32_t *ry) { abort(); }
static void display_sleep_touch_changed(int source, uint64_t value,
                                        int32_t lx, int32_t ly, int32_t rx, int32_t ry) {}

void dm_input_set(uint64_t value, int32_t lx, int32_t ly, int32_t rx, int32_t ry) {
    if (rx || ry) abort();
    ++deliveries;
    buttons = value;
    x = lx;
    y = ly;
}

void dm_pad_set_player(int player, uint64_t value, int32_t lx, int32_t ly, int32_t rx, int32_t ry) {
    if (player != 1 || (value && !g_slots.owner[1])) abort();
    p2_pending |= value & ~p2_buttons & NT_LEGO_PC_MASK;
    p2_buttons = value;
    p2_x = lx;
    p2_y = ly;
    ++p2_deliveries;
}
void dm_pad_players(uint32_t mask) {
    if ((reported_players & 2) && !(mask & 2)) p2_stale_at_disconnect = p2_pending || p2_buttons;
    reported_players = mask;
}
static void nt_lego_pc_clear_delivery(int slot) {
    if (slot != 1 && slot != -1) abort();
    p2_pending = 0;
    ++p2_resets;
}

@PUSH@
@SHARED_BRAKE@
@SHARED_RESET@
@SHARED_KEY@
@SLOT_LEAVE@
static void reset_slots(void) {
@SLOTS_RESET@
}
@KEY@
@BOUND_MODIFIER@
@HID_GAME_KEY@

static void flags_event(unsigned short code, NSEventModifierFlags flags, bool eligible) {
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint
                         modifierFlags:flags timestamp:0 windowNumber:0 context:nil characters:@""
                         charactersIgnoringModifiers:@"" isARepeat:NO keyCode:code];
    if (!event) abort();
    nt_bound_modifier(event, eligible);
}

static NSEvent *filter_event(NSEvent *e) {
    // Both refer to window zero in the fixture. The app supplies its real window.
    NSWindow *win = nil;
    const bool lego_ctrl = true;
    @MONITOR@
}

static NSEvent *filter_key(unsigned short code, NSString *characters, bool down, NSEventModifierFlags modifiers) {
    NSEvent *event = [NSEvent keyEventWithType:down ? NSEventTypeKeyDown : NSEventTypeKeyUp
                         location:NSZeroPoint modifierFlags:modifiers timestamp:0 windowNumber:0 context:nil
                       characters:characters charactersIgnoringModifiers:characters isARepeat:NO keyCode:code];
    if (!event) abort();
    return filter_event(event);
}

static void send_key(unsigned short code, NSString *characters, bool down) {
    if (filter_key(code, characters, down, 0)) abort();
}

static void check(bool valid, const char *description) {
    ++checks;
    if (!valid) { fprintf(stderr, "FAIL %s\n", description); ++failures; }
}

int main(void) {
    @autoreleasepool {
        key_map_default(&g_keys);
        nt_lego_pc_keys_apply(&g_keys, DM_GAME_ID, "1");
        nt_lego_pc_context_map(&g_keys, DM_GAME_ID, "1");
        front_mac_input_init(&g_in, 0, 0, 0);

        send_key(13, @"ц", true);
        check(!deliveries, "unfocused keyboard is ignored");
        front_mac_input_sync(&g_in, 1, 0, 0);
        hid_active = true;
        send_key(13, @"ц", true);
        check(!deliveries, "AppKit does not duplicate active independent HID");
        hid_active = false;

        send_key(13, @"ц", true);
        check(x == 0 && y == NT_STICK_MAX, "physical W moves forward with RU characters");
        send_key(13, @"w", false);
        check(x == 0 && y == 0, "release after RU to EN clears W");
        send_key(0, @"ф", true);
        check(x == -NT_STICK_MAX && y == 0, "physical A moves left");
        send_key(0, @"a", false);
        send_key(1, @"ы", true);
        check(x == 0 && y == -NT_STICK_MAX, "physical S moves backward");
        send_key(1, @"s", false);
        send_key(2, @"в", true);
        check(x == NT_STICK_MAX && y == 0, "physical D moves right");
        send_key(13, @"w", true);
        check(x == y && x > 20000 && (int64_t)x * x + (int64_t)y * y <= NT_STICK_MAX_SQ,
              "W and D publish a bounded diagonal");
        send_key(1, @"ы", true);
        check(x == NT_STICK_MAX && y == 0, "S cancels held W");
        send_key(1, @"s", false);
        check(x == y && x > 20000, "releasing S restores held W");
        send_key(13, @"ц", false);
        send_key(2, @"d", false);
        check(x == 0 && y == 0, "all releases clear movement");
        brake_context = true;
        g_lego_ctrl.braking = true;
        check(!filter_key(0, @"ф", true, NSEventModifierFlagControl) &&
              x == -NT_STICK_MAX && (buttons & NT_LEGO_PC_BRAKE), "Ctrl and physical A steer while braking");
        check(filter_key(49, @" ", true, NSEventModifierFlagControl) && !(buttons & NT_LEGO_PC_SPACE),
              "Ctrl+Space remains an input-source shortcut");
        send_key(0, @"a", false);
        g_lego_ctrl.braking = false;
        brake_context = false;
        push();
        check(x == 0 && buttons == 0, "brake and steering release independently");

        send_key(36, @"\r", true);
        check(buttons == DM_BTN_PLUS, "Return publishes Start on the title screen");
        shell_shortcuts = true;
        send_key(36, @"\r", true);
        check(buttons == DM_BTN_PLUS, "holding Return from the title does not confirm the next menu");
        send_key(36, @"\r", false);
        send_key(36, @"\r", true);
        check(buttons == NT_LEGO_PC_SHELL_CONFIRM, "a new Return confirms in the active menu");
        send_key(53, @"\x1b", true);
        check(buttons == NT_LEGO_PC_SHELL_MASK, "Escape publishes Back independently of Return");
        shell_shortcuts = false;
        send_key(53, @"\x1b", false);
        send_key(36, @"\r", false);
        check(!buttons, "closing the menu does not prevent releasing its shortcuts");
        send_key(32, @"г", true);
        check(buttons == DM_BTN_X, "physical U publishes the Tag/Skip control");
        send_key(32, @"u", false);
        check(!buttons, "release after changing layout clears U");

        send_key(14, @"у", true);
        check(buttons == DM_BTN_LEFT, "physical E publishes digital Left with RU characters");
        send_key(123, @"\uf702", true);
        send_key(14, @"e", false);
        check(buttons == DM_BTN_LEFT, "releasing E after RU to EN keeps a held Left arrow");
        send_key(123, @"\uf702", false);
        check(!buttons, "releasing the last digital Left key clears the direction");

        lego_prompts_active = true;
        kbd_game_key_down(1);
        check(p2_keyboard_prompts && !keyboard_prompts,
              "a second player's HID keyboard selects its own prompts and leaves P1 alone");
        kbd_game_key_down(0);
        check(keyboard_prompts, "player one's HID keyboard selects keyboard prompts");
        lego_prompts_active = false;
        keyboard_prompts = false;
        kbd_game_key_down(0);
        check(!keyboard_prompts, "a profile with keyboard prompts disabled keeps the original prompts");

        g_lego_shared_keyboard = true;
        lego_prompts_active = true;
        p2_keyboard_prompts = false;
        nt_lego_pc_player2_map(&g_lego_player2_keys, &g_keys, true);
        static const char controller;
        g_slots.owner[1] = &controller;
        const NSEventModifierFlags right = NSEventModifierFlagControl | NX_DEVICERCTLKEYMASK;
        const NSEventModifierFlags left = NSEventModifierFlagControl | NX_DEVICELCTLKEYMASK;
        p2_brake_context = true;
        check(!nt_lego_shared_brake_flags(62, right, true) && !p2_buttons,
              "Right Ctrl cannot send a brake to a controller");
        send_key(76, @"\r", true);
        send_key(76, @"\r", false);
        check(g_slots.owner[1] == &controller && !p2_deliveries, "split cannot replace a gamepad in slot 1");
        g_slots.owner[1] = NULL;
        send_key(123, @"\uf702", true);
        check(buttons == DM_BTN_LEFT, "left arrow still routes to P1 before joining P2");
        send_key(76, @"\r", true);
        check(reported_players == 2 && p2_buttons == DM_BTN_PLUS && buttons == DM_BTN_LEFT,
              "keypad Enter explicitly joins P2 and preserves P1's held arrow");
        check(p2_keyboard_prompts && !keyboard_prompts, "split keyboard changes only P2's prompt source");
        send_key(76, @"\r", false);
        send_key(123, @"\uf702", false);
        check(!buttons && !p2_buttons, "releases are sent to the player that began the press");
        send_key(4, @"h", true);
        send_key(85, @"3", true);
        check(buttons == NT_LEGO_PC_HANDBRAKE && p2_buttons == NT_LEGO_PC_HANDBRAKE,
              "H and Num 3 tag the respective keyboard owners");
        send_key(4, @"h", false);
        send_key(85, @"3", false);
        check(!buttons && !p2_buttons, "handbrake tags release independently");
        check(nt_lego_shared_brake_flags(62, right, true) && p2_buttons == NT_LEGO_PC_BRAKE && !buttons,
              "Right Ctrl brakes the split keyboard driver only");
        check(!filter_key(123, @"\uf702", true, right) && p2_x == -NT_STICK_MAX &&
              (p2_buttons & NT_LEGO_PC_BRAKE), "P2 steers while holding Right Ctrl");
        check(filter_key(49, @" ", true, right) && !(p2_buttons & NT_LEGO_PC_SPACE),
              "P2 Right Ctrl+Space remains an input-source shortcut");
        send_key(123, @"\uf702", false);
        brake_context = true;
        g_lego_ctrl.braking = true;
        push();
        check(!filter_key(2, @"d", true, left | right) && x == NT_STICK_MAX &&
              (buttons & NT_LEGO_PC_BRAKE) && (p2_buttons & NT_LEGO_PC_BRAKE),
              "both keyboard drivers can hold their own brake and steer");
        send_key(2, @"d", false);
        check(nt_lego_shared_brake_flags(62, left, true) && !p2_buttons && (buttons & NT_LEGO_PC_BRAKE),
              "releasing Right Ctrl while Left Ctrl stays held releases only P2");
        g_lego_ctrl.braking = false;
        brake_context = false;
        push();
        p2_brake_context = false;
        check(nt_lego_shared_brake_flags(62, right, true) && !p2_buttons,
              "a non-driver does not brake");
        p2_brake_context = true;
        check(!nt_lego_shared_brake_flags(59, left | right, true) && !p2_buttons,
              "a different modifier must not start a stale right brake");
        nt_lego_shared_brake_flags(62, 0, true);
        send_key(13, @"ц", true);
        send_key(123, @"\uf702", true);
        send_key(75, @"/", true);
        check(y == NT_STICK_MAX && p2_x == -NT_STICK_MAX && p2_buttons == DM_BTN_UP,
              "P1 W and P2 movement and photo publish independently");
        nt_lego_shared_brake_flags(62, right, true);
        check(!nt_lego_shared_brake_flags(62, right, false) && !(p2_buttons & NT_LEGO_PC_BRAKE),
              "loss of input clears the P2 brake immediately");
        nt_lego_shared_reset();
        check(p2_resets == 1 && !p2_x && !p2_buttons && y == NT_STICK_MAX,
              "reset clears the owned slot and pending actions without cancelling P1");
        send_key(75, @"/", false);
        check(!p2_buttons, "released keypad key cannot recreate an action after reset");

        send_key(13, @"w", false);
        g_slots.owner[1] = NULL;
        key_map_default(&g_keys);
        nt_lego_pc_keys_apply(&g_keys, DM_GAME_ID, "1");
        check(!key_map_parse(&g_keys, "LUp=17"), "P1 custom key must parse");
        check(nt_lego_pc_player2_override(&g_lego_player2_keys, &g_keys, true, "Plus=89,A=86"),
              "P2 custom map must enable the independent bindings");
        send_key(76, @"\r", true);
        send_key(76, @"\r", false);
        check(!g_slots.owner[1], "old join key cannot join a remapped P2");
        send_key(89, @"7", true);
        check(g_slots.owner[1] == &g_lego_shared_owner && p2_buttons == DM_BTN_PLUS,
              "remapped Plus must join the free slot and send Start to P2");
        send_key(89, @"7", false);
        send_key(17, @"t", true);
        check(y == NT_STICK_MAX && !p2_y, "custom P1 movement must not leak into P2");
        send_key(126, @"\uf700", true);
        send_key(86, @"4", true);
        check(y == NT_STICK_MAX && p2_y == NT_STICK_MAX && p2_buttons == NT_LEGO_PC_J,
              "P2 keeps independent movement and a contextual remapped action");
        send_key(17, @"t", false);
        send_key(126, @"\uf700", false);
        send_key(86, @"4", false);
        check(!y && !p2_y && !p2_buttons, "both layouts must release independently");

        reset_slots();
        key_map_default(&g_keys);
        nt_lego_pc_keys_apply(&g_keys, DM_GAME_ID, "1");
        check(!key_map_parse(&g_keys, "Down=125,Up=126") &&
              nt_lego_pc_player2_override(&g_lego_player2_keys, &g_keys, true, "Plus=89,A=86"),
              "overlapping custom split fixture must parse");
        nt_lego_prompts_primary_communicator_keymap(&g_keys, NULL);
        send_key(125, @"\uf701", true);
        check(p1_answer_key == 125 && p1_photo_key == 126 && buttons == DM_BTN_DOWN,
              "P1 communicator arrows work before split join");
        send_key(125, @"\uf701", false);
        send_key(89, @"7", true);
        send_key(89, @"7", false);
        send_key(125, @"\uf701", true);
        check(p1_answer_key < 0 && p1_photo_key < 0 && !buttons && p2_y == -NT_STICK_MAX,
              "P1 hint must omit Down while the shared keyboard sends it to P2");
        send_key(125, @"\uf701", false);
        reset_slots();
        check(!g_slots.owner[1] && p1_answer_key == 125 && p1_photo_key == 126,
              "reassigning slots restores the P1 communicator keys");

        g_lego_shared_keyboard = false;
        static const char independent_keyboard;
        static const char replacement_pad;
        check(!setenv("DM_LEGO_PC_KEYS", "1", 1) && !key_map_parse(&g_keys, "LUp=17") &&
              key_map_fn(&g_keys, 59) != IM_LEGO_CTRL &&
              nt_lego_pc_player2_override(&g_lego_player2_keys, &g_keys, false, "A=86"),
              "independent P2 can bind a contextual key with no contextual Ctrl on P1");
        const unsigned resets_before_unplug = p2_resets;
        g_slots.owner[1] = &independent_keyboard;
        dm_pad_players(pad_slot_mask(&g_slots));
        send_key(17, @"t", true);
        key_state independent_state = {0};
        key_state_event(&independent_state, &g_lego_player2_keys, 86, true, 0);
        dm_pad_set_player(1, nt_lego_pc_keyboard_buttons(&independent_state, false), 0, 0, 0, 0);
        check((p2_pending & NT_LEGO_PC_J) && y == NT_STICK_MAX,
              "pending P2 J and held P1 movement are independent before unplug");
        kbd_slot_leave(&independent_keyboard, 1);
        check(!g_slots.owner[1] && !reported_players && !p2_stale_at_disconnect &&
              p2_resets == resets_before_unplug + 1 && y == NT_STICK_MAX,
              "detaching the independent keyboard invalidates its P2 deliveries only");
        g_slots.owner[1] = &replacement_pad;
        dm_pad_players(pad_slot_mask(&g_slots));
        dm_pad_set_player(1, DM_BTN_X, 0, 0, 0, 0);
        check(!p2_pending && p2_buttons == DM_BTN_X,
              "controller taking the released P2 slot cannot inherit old J");
        // Recreate an unread P2 key edge and the pad zeroing that precedes the
        // production AppKit reassignment block. The held state is not the queue.
        g_slots.owner[1] = &independent_keyboard;
        dm_pad_set_player(1, NT_LEGO_PC_J, 0, 0, 0, 0);
        dm_pad_set_player(1, 0, 0, 0, 0, 0);
        const unsigned before_reassign = p2_resets;
        check((p2_pending & NT_LEGO_PC_J) && key_map_fn(&g_keys, 59) != IM_LEGO_CTRL,
              "unread P2 J survives ordinary pad zeroing with remapped P1");
        g_lego_ctrl.armed = true;
        reset_slots();
        check(!p2_pending && p2_resets == before_reassign + 1 && !g_lego_ctrl.armed && !g_slots.owner[1],
              "reassign clears the unread P2 action before a replacement can join");
        g_slots.owner[1] = &replacement_pad;
        dm_pad_set_player(1, DM_BTN_X, 0, 0, 0, 0);
        check(!p2_pending && p2_buttons == DM_BTN_X,
              "a controller joining after reassign receives only its own input");
        check(unsetenv("DM_LEGO_PC_KEYS") == 0, "disable PC input in the test");
        const unsigned before_stock_reassign = p2_resets;
        reset_slots();
        check(p2_resets == before_stock_reassign, "stock reassignment does not clear a PC queue");

        key_map_default(&g_keys);
        key_state_clear(&g_key_state);
        g_kbd_sep = 0;
        g_lego_shared_keyboard = false;
        front_mac_input_sync(&g_in, 1, 0, 0);
        check(key_map_parse(&g_keys, "L=56,R=60,ZR=59") == 0, "allow independent left and right modifiers");
        flags_event(56, 0x20102, true);
        check(buttons == DM_BTN_L, "left Shift press");
        flags_event(60, 0x20106, true);
        check(buttons == (DM_BTN_L | DM_BTN_R), "hold both Shift keys");
        flags_event(56, 0x20104, true);
        check(buttons == DM_BTN_R, "release only left Shift");
        flags_event(60, NSEventModifierFlagCommand, false);
        check(!buttons, "release under Command even when blocked");
        flags_event(56, 0x20102 | NSEventModifierFlagCommand, true);
        flags_event(59, 0x40101, false);
        check(!buttons, "Command shortcuts and ineligible presses stay out");
        hid_active = true;
        flags_event(59, 0x40101, true);
        check(!buttons, "HID and AppKit must not both deliver");
        hid_active = false;
        flags_event(59, 0x40101, true);
        check(buttons == DM_BTN_ZR, "user-bound control fires exactly the chosen action");
        flags_event(59, 0, true);
        check(!buttons, "no lingering control");
        key_map_default(&g_keys);
        nt_lego_pc_context_map(&g_keys, DM_GAME_ID, "1");
        flags_event(59, 0x40101, true);
        check(!buttons, "default contextual Ctrl is owned by the brake handler");
        g_lego_shared_keyboard = true;
        check(nt_lego_pc_player2_override(&g_lego_player2_keys, &g_keys, true, "Plus=61,A=60"),
              "modifier join binding for second player");
        flags_event(61, 0x80140, true);
        check(g_slots.owner[1] == &g_lego_shared_owner && p2_buttons == DM_BTN_PLUS && !buttons,
              "right Option joins P2 only");
        flags_event(61, 0, true);
        flags_event(60, 0x20104, true);
        check(p2_buttons == NT_LEGO_PC_J && !buttons, "P2 Shift on a shared keyboard");
        flags_event(60, 0, true);
        flags_event(62, 0x42100, true);
        check(!p2_buttons && !buttons, "P2 default brake must never be treated as a general key");
    }
    if (failures) return 1;
    printf("LEGO AppKit keyboard: %d checks passed\n", checks);
    return 0;
}
"""


def extract(source, pattern):
    match = re.search(pattern, source, re.M | re.S)
    if not match:
        raise ValueError(f"Expected code missing from merged AppKit source: {pattern}")
    return match[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("front_mac", type=Path)
    args = parser.parse_args()
    front_mac = args.front_mac.read_text()
    bound_modifier = extract(front_mac, r"^(static void nt_bound_modifier\([^\n]+\) \{\n.*?^\})")
    if "nt_bound_modifier(e, input_eligible);" not in front_mac:
        raise ValueError("Missing flagsChanged dispatch")
    push = extract(front_mac, r"^(static void push\(void\) \{\n.*?^\})")
    key = extract(front_mac, r"^(static void on_key\(NSEvent \*e, int down\) \{\n.*?"
                            r"^    if \(!mario_kbd && !nt_rdr_pc_keys_active\(\) && !nier_kbd\) \{\n"
                            r".*?^    \})") + "\n    abort();\n}"
    monitor = extract(front_mac, r"\[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown"
                                 r" \| NSEventMaskKeyUp handler:\^NSEvent \*\(NSEvent \*e\) \{\n"
                                 r"(.*?)^        \}\];")
    hid_game_key = extract(front_mac, r"^(static void kbd_game_key_down\(int player\) \{\n.*?^\})")
    shared_brake = extract(front_mac, r"^(static bool nt_lego_shared_brake_bound\(void\) \{\n.*?"
                           r"^static bool nt_lego_appkit_brake_chord\([^\n]+\) \{\n.*?^\})")
    shared_reset = extract(front_mac, r"^(static void nt_lego_shared_reset\(void\) \{\n.*?^\})")
    shared_key = extract(front_mac, r"^(static bool nt_lego_shared_key\([^\n]+\) \{\n.*?^\})")
    slot_leave = extract(front_mac, r"^(static void kbd_slot_leave\([^\n]+\) \{\n.*?^\})")
    slots_reset = extract(front_mac, r"^(    if \([^\n]+\) \{\n(?:(?:        [^\n]*)\n)*?        nt_lego_pc_clear_delivery\(-1\);\n    \}\n    g_lego_shared_braking = false;\n    pad_slots_reset\(&g_slots\);\n"
                          r"    if \(g_lego_shared_keyboard\) nt_lego_prompts_primary_communicator_keymap\(&g_keys, NULL\);)")
    with tempfile.TemporaryDirectory(prefix="nt-lego-keyboard-") as directory:
        source = Path(directory) / "keyboard.m"
        program = source.with_suffix("")
        source.write_text(FIXTURE.replace("@PUSH@", push).replace("@KEY@", key)
                          .replace("@SHARED_BRAKE@", shared_brake)
                          .replace("@SHARED_RESET@", shared_reset).replace("@SHARED_KEY@", shared_key)
                          .replace("@SLOT_LEAVE@", slot_leave)
                          .replace("@SLOTS_RESET@", slots_reset)
                          .replace("@BOUND_MODIFIER@", bound_modifier)
                          .replace("@MONITOR@", monitor).replace("@HID_GAME_KEY@", hid_game_key))
        subprocess.run(["clang", "-O1", "-fobjc-arc", "-fsanitize=address,undefined",
                        "-I", str(args.front_mac.parent), "-framework", "Cocoa", "-framework", "QuartzCore",
                        str(source), "-o", str(program)], check=True)
        subprocess.run([program], check=True)


if __name__ == "__main__":
    main()
