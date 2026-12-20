// Compiled by test_joy_style.sh alongside the linked HID and applet fixture. No device input.
#define main upstream_hid_main
#include "tests/t_hid.c"
#undef main
#include "player_stubs.h"

static const uint32_t zero = 0, one = 1, hh = NPAD_HANDHELD;
enum { PAIR = 3 | DM_JOY_2, HALF = 2 | DM_JOY_2 | DM_JOY_ALONE };
static int scenarios, wrong;

static void request(const char *label, int low, int high, int accept, int count) {
    int8_t a[8] = {low, high};
    int32_t info[2] = {-1, -1};
    Result rc = h_hid_ShowCtrl(info, a);
    Result second = h_hid_ShowCtrl0(a);
    int ok = rc == (accept ? RES_OK : RES_CTRL_CANCELED) && second == rc &&
             info[0] == count && info[1] == (int32_t)(g_mode ? zero : hh);
    printf("%s %s min=%d max=%d accepted=%d count=%d first=%d expected=%d/%d\n",
           ok ? "PASS" : "FAIL", label, low, high, rc == RES_OK, info[0], info[1], accept, count);
    scenarios++;
    wrong += !ok;
}

static void dual(uint32_t id, uint64_t buttons, int x, int y) {
    NpadState s;
    h_hid_StateJoyDual(&s, &id);
    uint32_t attrs = ATTR_LEFT_CONN | ATTR_RIGHT_CONN;
    CHECK((h_hid_GetStyle(&id) & STYLE_JOYDUAL2) != 0, "has JoyDual2 style");
    CHECK((s.attributes & attrs) == attrs, "both halves connected");
    CHECK((s.buttons & 0xffff) == buttons && s.lx == x && s.ry == y, "buttons and both sticks follow the pair");
}

static void ordinary(uint32_t id) {
    NpadState s;
    h_hid_StateFullKey(&s, &id);
    CHECK(h_hid_GetStyle(&id) == STYLE_FULLKEY && (s.buttons & 0xffff) == DM_BTN_X && s.lx == 1400,
          "the conventional pad is still playable and follows its assignment");
}

int main(void) {
    g_mode = 1;
    ids((uint32_t[]){0, 1, NPAD_HANDHELD}, 3);
    dm_pad_players(1);
    h_hid_SetStyles(STYLE_JOYDUAL2);
    dm_joy_attach(0, PAIR);
    dm_joy_set(0, 0, DM_BTN_UP, -2300, 0);
    dm_joy_set(0, 1, DM_BTN_A, 0, 1700);
    dual(0, DM_BTN_UP | DM_BTN_A, -2300, 1700);
    request("one", 1, 2, 1, 1);
    h_hid_Swap(&zero, &one);
    CHECK(!h_hid_GetStyle(&zero) && dm_player_npad(0) == 1, "swap to empty seat");
    dual(1, DM_BTN_UP | DM_BTN_A, -2300, 1700);
    request("empty-restored", 1, 2, 1, 1);
    CHECK(dm_player_npad(0) == 0, "applet restores No1 when empty");

    dm_pad_players(3);
    dm_joy_attach(1, PAIR);
    dm_joy_set(1, 0, DM_BTN_DOWN, 3000, 0);
    dm_joy_set(1, 1, DM_BTN_B, 0, -1800);
    request("two", 2, 2, 1, 2);
    dual(1, DM_BTN_DOWN | DM_BTN_B, 3000, -1800);
    h_hid_Swap(&zero, &one);
    request("two-swapped", 2, 2, 1, 2);
    CHECK(dm_player_npad(0) == 1 && dm_player_npad(1) == 0, "two-player applet preserves swap");
    dual(1, DM_BTN_UP | DM_BTN_A, -2300, 1700);
    dual(0, DM_BTN_DOWN | DM_BTN_B, 3000, -1800);

    // Both seats exist, only the new first seat has a matching pair.
    dm_joy_attach(0, 0);
    dm_pad_set_player(0, DM_BTN_X, 1400, 0, 0, 0);
    request("mixed-swapped-one-required", 1, 2, 1, 1);
    request("mixed-swapped-two-required", 2, 2, 0, 2);
    dual(0, DM_BTN_DOWN | DM_BTN_B, 3000, -1800);
    ordinary(1);
    request("optional", 0, 2, 1, 2);
    h_hid_SetStyles(STYLE_FULLKEY | STYLE_JOYDUAL2);
    request("mixed-mask", 2, 2, 1, 2);
    h_hid_SetStyles(STYLE_JOYDUAL2);
    h_hid_Swap(&zero, &one);
    request("first-not-pair", 1, 2, 0, 2);
    ordinary(0);
    dual(1, DM_BTN_DOWN | DM_BTN_B, 3000, -1800);
    h_hid_Swap(&zero, &one);
    request("maximum-one", 1, 1, 0, 1);
    CHECK(dm_player_npad(0) == 0 && h_hid_GetStyle(&one) == 0, "maximum one resets the assignment and benches P2");
    request("unbench", 1, 2, 0, 2);
    h_hid_Swap(&zero, &one);
    dm_joy_attach(1, 0);
    dm_pad_players(1);
    CHECK(dm_player_npad(0) == 0 && !h_hid_GetStyle(&one), "disconnect returns P1 home and removes No2");
    request("pair-unplugged", 1, 2, 0, 1);
    ordinary(0);
    dm_pad_players(3);
    dm_joy_attach(1, PAIR);
    dual(1, 0, 0, 0);
    h_hid_Swap(&zero, &one);
    request("reconnected", 1, 2, 1, 1);

    g_mode = 0;
    dm_hid_opmode_changed();
    h_hid_Swap(&zero, &one);
    CHECK(dm_player_npad(0) == hh && !h_hid_GetStyle(&zero) && dm_player_npad(1) == 1,
          "handheld clears the swap and ignores a new one");
    NpadState hand;
    h_hid_StateHandheld(&hand, &hh);
    CHECK((hand.buttons & 0xffff) == DM_BTN_X && hand.lx == 1400, "handheld keeps P1 input");
    dual(1, 0, 0, 0);
    request("handheld-only-dual", 1, 2, 0, 2);
    h_hid_SetStyles(STYLE_HANDHELD | STYLE_JOYDUAL2);
    request("handheld-mixed", 1, 2, 1, 2);

    g_mode = 1;
    dm_hid_opmode_changed();
    dm_joy_attach(1, 0);
    dm_pad_players(1);
    dm_pad_set_player(0, 0, 0, 0, 0, 0);
    h_hid_SetStyles(STYLE_JOYDUAL2);
    dm_joy_attach(0, HALF);
    NpadState half;
    h_hid_StateJoyDual(&half, &zero);
    CHECK((h_hid_GetStyle(&zero) & STYLE_JOYDUAL2) && (half.attributes & ATTR_RIGHT_CONN) &&
          !(half.attributes & ATTR_LEFT_CONN), "one half reports JoyDual2 but lacks the left side");
    request("single-half", 1, 2, 0, 1);
    dm_joy_attach(0, PAIR);
    request("one-pair-cannot-be-two", 2, 2, 0, 1);
    request("one-after-rejection", 1, 2, 1, 1);
    CHECK(dm_players_reported() == 1 && !h_hid_GetStyle(&one), "rejected request did not split the pair");
    h_hid_JoySingle(&zero);
    request("explicitly-split", 2, 2, 0, 2);
    h_hid_JoyDual(&zero);
    request("explicitly-rejoined", 1, 2, 1, 1);
    printf("scenarios=%d mismatches=%d HID=%d failures=%d\n", scenarios, wrong, checks, fails);
    return wrong || fails;
}
