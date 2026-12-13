// Standalone. Include the staged host test fixture for real HID reads and a synthetic clock.
// clang -O1 -Wall -Werror -Wno-unused-function -I$host -I$host/gen/$game -I$host/../games/$game test_pad_replay.c $host/hle_haptics.c $host/hle_bigstack.c -o test_pad_replay
#define main upstream_hid_main
#include "tests/t_hid.c"
#undef main
#include "front_mac_input.h"

NtRdrPromptMode nt_rdr_prompts_current(void) { return NT_RDR_PROMPTS_AUTO; }
NtRdrConfirmScreen nt_rdr_fui_confirm_screen(void) { return NT_RDR_SCREEN_NONE; }

// The menu and game-specific turn gate are inactive in these input-only tests.
int nt_mario_m5c_gate_tick(void) { return 0; }
int nt_mario_m5c_p2_blocks_p1(void) { return 0; }
int nt_mario_m5c_p1_hold_kbd(void) { return 0; }
int nt_mario_m5c_p1_hold_pad1(void) { return 0; }
uint32_t nt_mario_m5c_hold_kbd_mask(void) { return 0; }
uint32_t nt_mario_m5c_hold_pad1_mask(void) { return 0; }
uint64_t nt_mario_m5c_p2_release_seq(void) { return 0; }
void nt_mario_m5c_note_p1_buttons(uint64_t b) { (void)b; }
void nt_mario_m5c_note_pad1_buttons(uint64_t b) { (void)b; }
void nt_mario_mouse_clear(void) {}
void nt_mario_mouse_ctl_set(float x, float y, uint8_t b) { (void)x; (void)y; (void)b; }
void nt_mario_mouse_wheel(double lines) { (void)lines; }

static void check_order(void) {
    pad_slots slots = {0};
    static char p1, p2, p2_new;
    CHECK(pad_slot_take(&slots, &p1, "Pro") == 0, "P1 starts first");
    dm_pad_players(pad_slot_mask(&slots));
    dm_pad_set_player(0, DM_BTN_X, 0, 0, 0, 0);
    CHECK(pad_slot_take(&slots, &p2, "DualSense") == 1, "P2 joins");
    dm_pad_players(pad_slot_mask(&slots));
    dm_pad_set_player(1, DM_BTN_Y, 0, 0, 0, 0);
    CHECK(buttons_of(0, STYLE_FULLKEY) == DM_BTN_X && buttons_of(1, STYLE_FULLKEY) == DM_BTN_Y,
          "P1 remains active and buttons stay separate");
    dm_pad_set_player(1, DM_BTN_A, 0, 0, 0, 0);
    pad_slot_free(&slots, &p2);
    dm_pad_players(pad_slot_mask(&slots));
    CHECK(pad_slot_take(&slots, &p2_new, "DualSense") == 1 &&
          pad_slot_take(&slots, &p1, "Pro") == 0, "reverse enumeration preserves P1");
    dm_pad_players(pad_slot_mask(&slots));
    CHECK(buttons_of(0, STYLE_FULLKEY) == DM_BTN_X && !buttons_of(1, STYLE_FULLKEY),
          "no stale P2 input while P1 remains pressed");
    dm_pad_set(0, 0, 0, 0, 0);
    dm_pad_players(1);
    uint64_t b; int32_t a[4]; dm_input_peek(&b, a);
}

static void check_slots(void) {
    int32_t axes[4];
    uint64_t peek;
    dm_pad_players(3);
    dm_pad_set_player(1, DM_BTN_A, 400, 0, 0, 0);
    dm_pad_set_player(1, 0, 0, 0, 0, 0);
    dm_pad_set_player(0, DM_BTN_B, 0, 0, 0, 0);
    dm_pad_set_player(0, 0, 0, 0, 0, 0);
    script_set(DM_BTN_X, 0, 0, 0, 0);
    script_set(0, 0, 0, 0, 0);
    dm_pad_players(1);
    dm_pad_players(3);
    dm_input_peek(&peek, axes);
    CHECK(peek == (DM_BTN_B | DM_BTN_X), "applet keeps other pad and replay, discards unplugged press");
    CHECK(!buttons_of(1, STYLE_FULLKEY), "no old confirm at reconnect");
    CHECK(buttons_of(0, STYLE_FULLKEY) == (DM_BTN_B | DM_BTN_X), "reconnect keeps other slot and script");
    CHECK(!buttons_of(0, STYLE_FULLKEY), "quick taps consumed once");

    dm_pad_set_player(1, DM_BTN_A, 400, 0, 0, 0);
    nt_lego_mac_detach_pad(1);
    dm_pad_set_player(1, DM_BTN_Y, 0, 0, 0, 0);
    CHECK(buttons_of(1, STYLE_FULLKEY) == DM_BTN_Y, "same-mask handoff uses only new press");
    dm_pad_set_player(1, DM_BTN_Y, 0, 0, 0, 0);
    dm_pad_set_player(1, 0, 0, 0, 0, 0);
    CHECK(!buttons_of(1, STYLE_FULLKEY), "repeated down does not rearm the latch");

    dm_joy_attach(1, 3);
    dm_joy_set(1, 0, DM_BTN_LEFT, 2000, 0);
    dm_joy_set(1, 1, DM_BTN_A, 2500, 0);
    dm_joy_attach(1, 1);
    dm_joy_attach(1, 3);
    CHECK(!g_joy_btn[1][1] && !g_joy_latch[1][1] && !g_joy_axes[1][1], "replaced right Joy-Con starts at rest");
    CHECK(g_joy_latch[1][0] == DM_BTN_LEFT && g_joy_axes[1][0], "left Joy-Con retains its own input");
    dm_joy_attach(1, 0);
    CHECK(!g_joy_latch[1][0], "last Joy-Con removed clears its latch");
    dm_pad_players(1);
}

static void check_focus(void) {
    for (int bg = 0; bg <= 1; ++bg) {
        front_mac_input state;
        front_mac_input_init(&state, bg, 1, 0);
        dm_pad_set(DM_BTN_A, 2500, 0, 0, 0);
        dm_input_set(DM_BTN_B, 0, 0, 0, 0);
        front_mac_input_diff d = front_mac_input_sync(&state, 0, 0, 0);
        CHECK(d.kbd_release && d.pad_release == !bg, "focus routing");
        dm_input_set(0, 0, 0, 0, 0);
        nt_rdr_clear_front_edges();
        if (d.pad_release) nt_lego_mac_detach_pad(0);
        CHECK(buttons_of(0, STYLE_FULLKEY) == (bg ? DM_BTN_A : 0), "focus drops pending input except background pad");
        CHECK(lx_of(0) == (bg ? 2500 : 0), "background stick policy");
        uint64_t b; int32_t a[4]; dm_input_peek(&b, a);
        CHECK(b == (bg ? DM_BTN_A : 0), "applet respects background pad policy");
        d = front_mac_input_sync(&state, 0, 1, 0);
        if (d.pad_release) nt_lego_mac_detach_pad(0);
        CHECK(!buttons_of(0, STYLE_FULLKEY) && !lx_of(0), "minimize releases the background pad");
        d = front_mac_input_sync(&state, 1, 0, 0);
        CHECK(d.pad_resume && !buttons_of(0, STYLE_FULLKEY), "focus restored neutral");
    }
}

static void check_recording(void) {
    g_nsteps = g_sync_next = g_sync_held = 0;
    char path[1024];
    int n = snprintf(path, sizeof path, "@%s/pad-route-XXXXXX", getenv("TMPDIR") ?: "/tmp");
    if (n <= 0 || (size_t)n >= sizeof path) { CHECK(0, "temporary path"); return; }
    int fd = mkstemp(path + 1);
    if (fd < 0) { CHECK(0, "create synthetic recording"); return; }
    const char data[] = "f1:A~f2,\r\nf3:A~f4,\n  \t,\nf7:~f1,\nf99:L0/0~f30,\n";
    CHECK(write(fd, data, sizeof data - 1) == sizeof data - 1, "write synthetic recording");
    close(fd);
    unsetenv("DM_CTL"); unsetenv("DM_REC"); setenv("DM_KEYS", path, 1);
    hid_keys_init();
    unsetenv("DM_KEYS"); unlink(path + 1);
    CHECK(g_nsteps == 2 && keys_framed() && g_sync_on, "blank and neutral tail ignored");
    atomic_store(&g_rec_on, 1); // Memory only, no file or flush thread.
    unsigned releases = 0, presses = 0;
    uint64_t prev = 0;
    for (test_frame = 0; test_frame < 10; ++test_frame) {
        uint64_t b = buttons_of(0, STYLE_FULLKEY);
        uint64_t peek; int32_t a[4]; dm_input_peek_raw(&peek, a);
        CHECK(b == (test_frame >= 1 && test_frame < 7 ? DM_BTN_A : 0), "exact frame interval");
        CHECK(!g_pad_btn[0] && !g_btn, "script never modifies physical input");
        CHECK(peek == b, "the condition sees only this frame's recorded mask");
        dm_input_peek(&peek, a);
        CHECK(g_rec_have && rec_idle(&g_rec_frame) && !g_rec_len, "real recorder sees only neutral input");
        CHECK(buttons_of(0, STYLE_FULLKEY) == b, "multiple readers in one frame");
        CHECK(g_sync_on == (test_frame < 7), "sync turns off on release frame");
        if (prev && !b) ++releases;
        if (!prev && b) ++presses;
        prev = b;
    }
    atomic_store(&g_rec_on, 0);
    CHECK(presses == 1 && releases == 1, "consecutive holds produce one press and one release");
}

int main(void) {
    check_order();
    check_slots();
    check_focus();
    check_recording();
    printf("pad replay and focus: %d checks, %d failed\n", checks, fails);
    return fails != 0;
}
