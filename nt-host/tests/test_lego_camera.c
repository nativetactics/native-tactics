#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "nt_lego_camera.h"
#include "nt_lego_pc_keys.h"

#define DM_GAME_ID getenv("DM_GAME_ID")
#define NT_LEGO_PS_TITLE "010085500130A000"
#define NT_LEGO_PS_BUILD ""
#define LOG(...) ((void)sizeof(fprintf(stderr, __VA_ARGS__)))

typedef struct {
    const char *name;
    size_t text_end, size;
    uint8_t *base;
} module_t;
typedef struct { const char *name; uintptr_t callback; } NtRdrHostHook;

static int g_nmod;
static module_t g_mod[1];
static uint64_t now;
static const char *dm_main_build(void) { return ""; }
static uint64_t test_direct[2];
static bool test_handbrake[2];
bool nt_lego_pc_handbrake_requested(int player) { return player >= 0 && player < 2 && test_handbrake[player]; }
uint64_t nt_lego_pc_held_direct(int player) { return player >= 0 && player < 2 ? test_direct[player] : 0; }
void nt_lego_pc_end_brake(int player) { test_direct[player] &= ~NT_LEGO_PC_BRAKE; }
static unsigned pointer_prompts[2];
void nt_lego_prompts_player_input(int player, bool keyboard) {
    if (player < 0 || player > 1 || !keyboard) abort();
    ++pointer_prompts[player];
}
static unsigned map_wheel_events;
static bool nt_lego_map_scroll_at(float x, float y, double notches) {
    const bool map = x > 0.5f && y < 0.5f && notches != 0;
    if (map) ++map_wheel_events;
    return map;
}

static uint64_t test_clock(clockid_t clock) {
    (void)clock;
    return now;
}

static bool nt_rdr_bind(const NtRdrHostHook *hooks, size_t count, uint8_t **slots) {
    (void)hooks;
    (void)count;
    (void)slots;
    return false;
}

#define clock_gettime_nsec_np test_clock
#include "nt_lego_camera_host.inc"
#undef clock_gettime_nsec_np

static uint8_t character[0xa78 + sizeof(void *)], player[0x770], camera[0xf0], other_camera[0xf0];
static uint8_t second_character[sizeof character], second_player[sizeof player];
static uint8_t chase_camera[0x32d1], other_chase_camera[0x32d1];
static uint8_t ride[0xd4], vehicle_input[0x466], mech_vehicle[0x40], target_info[0xb0], custom_profile;
static uint8_t api_vehicle[0x30c], another_vehicle[0x30c];
static uint8_t framework[0x24f0], world_hud[0xd9], countdown[12];
static uint8_t manager[0x1968 + 0x20], player_manager[0x15e8 + sizeof(void *)], shop[0x10];
static uint8_t second_manager[sizeof player_manager], second_shop[sizeof shop];
static uint8_t scanner[0xa00 + sizeof(void *)], second_scanner[sizeof scanner];
static uint8_t scanner_input[0x10], second_scanner_input[0x10];
static uint8_t scanner_modal[0x14d6], photo_mode, data_mode;
static unsigned scanner_zoom_axis_events, second_zoom_axis_events;
static uint32_t local_players;
static uint8_t pda[0x140], cutscenes, show_hud = 1;
static const void *framework_root = framework, *hud_root = world_hud, *pda_root = pda;
static const void *cutscene_root = &cutscenes, *old_cutscene;
static uint32_t pause_flag;
static bool cutscene_blocks, pda_busy, inverted_y;
static int frame_cookie, other_cookie;
static const void *charpad = &charpad;
static const void *second_pad = &second_pad;
static uint8_t screen_manager[0xe0], screen_state[0x14d8], split_screen;
static const void *split_screen_root = &split_screen;
static bool split, splitting, mini_cut, overlap;
static int full_player;

static void check(bool valid, const char *description) {
    if (valid) return;
    fprintf(stderr, "LEGO camera: %s\n", description);
    exit(EXIT_FAILURE);
}

static void put_pointer(uint8_t *object, size_t offset, const void *value) {
    memcpy(object + offset, &value, sizeof value);
}

static void put_word(uint8_t *object, size_t offset, uint32_t value) {
    memcpy(object + offset, &value, sizeof value);
}

static const uint8_t *find_player(int index) {
    if (index == 0) return character;
    check(index == 1 && local_players > 1, "read the second avatar before the guest exposed its slot");
    return second_character;
}

static const void *find_gamepad(const void *owner) {
    check(owner == character || owner == second_character, "the native driver has the wrong controller owner");
    return owner == character ? &charpad : &second_pad;
}

static const void *first_screen_player(void) { return character; }
static const void *second_screen_player(void) { return local_players > 1 ? second_character : NULL; }

static const void *screen_manager_for(const void *screen) {
    check(screen == &split_screen, "looked up the wrong split-screen manager");
    return screen_manager;
}

static bool is_split(const void *mgr) {
    check(mgr == screen_manager, "queried split mode on the wrong screen");
    return split;
}

static bool is_splitting(const void *mgr) {
    check(mgr == screen_manager, "queried split transition on the wrong screen");
    return splitting;
}

static bool in_mini_cut(const void *state) {
    check(state == screen_state, "queried mini-cut on the wrong split state");
    return mini_cut;
}

static int full_screen_player(const void *layout, const void *mgr) {
    check(layout == manager + 0x1968 && mgr == screen_manager, "wrong full-screen layout owner");
    return full_player;
}

static bool screen_contains(const void *mgr, const void *owner, int coordinates, const float point[4]) {
    check(mgr == screen_manager && coordinates == 1 && point[2] == 0 && point[3] == 0,
          "point was not passed to the native polygon in global normalized coordinates");
    // Diagonal boundary deliberately differs from a fixed half-window split.
    return overlap || ((owner == second_character) == (point[0] + point[1] > 1.0f));
}

static bool scanner_button_hit(const void *button, const void *touch) {
    check(button == scanner + 0x730 || button == scanner + 0x7a8 ||
          button == second_scanner + 0x730 || button == second_scanner + 0x7a8,
          "checked a button from the wrong scanner HUD");
    float x;
    memcpy(&x, (const uint8_t *)touch + 0x18, sizeof x);
    return x > 0.9f;
}

static bool is_cutscene(const void *root, void **output) {
    check(root == &cutscenes && output == NULL, "wrong native cinematic query context");
    return cutscene_blocks;
}

static bool is_pda_busy(const void *root) {
    check(root == pda, "wrong native PDA query context");
    return pda_busy;
}

static bool is_pitch_inverted(int index) {
    check(index == 0, "mouse options must belong to the first player");
    return inverted_y;
}

static float frame(const uint8_t *state, uint64_t ns, float px, float py, bool walk) {
    now += ns;
    if (walk) nt_lego_camera_walk(character, 0, &charpad);
    return nt_lego_camera_yaw(state, 0, &frame_cookie, chase_camera, 0.125f, px, py);
}

static void arm(void) {
    nt_lego_camera_mouse_cancel();
    frame(camera, 16000000, 0, 0, true);
    frame(camera, 16000000, 0, 0, true);
    check(g_lego_camera_motion.armed, "two eligible frames must arm the current camera");
}

static NtLegoCameraAngles scanner_frame(uint64_t period, float yaw, float vertical) {
    now += period;
    return nt_lego_scanner_camera(scanner_input, scanner + 0x430, yaw, vertical);
}

static void arm_scanner(void) {
    scanner_frame(16000000, 0, 0);
    scanner_frame(16000000, 0, 0);
    check(g_lego_scanner_motions[0].armed, "active scanner must collect displacement for its current mode");
}

static void test_scanner_camera(uint8_t *guest) {
    nt_lego_camera_mouse_cancel();
    put_pointer(guest, 0x20a2e28, scanner_modal);
    put_pointer(player_manager, 0x15e0, scanner);
    put_pointer(scanner, 0xa00, scanner_input);
    put_pointer(scanner, 0x8a8 + 3 * sizeof(void *), &photo_mode);
    put_pointer(scanner, 0x8a8 + 2 * sizeof(void *), &data_mode);
    put_word(scanner, 0x8e0, 3);
    put_word(scanner, 0x8e4, 2);
    put_word(second_scanner_input, 0xc, 1);
    arm_scanner();

    nt_lego_camera_mouse_delta(30, 20);
    NtLegoCameraAngles second = nt_lego_scanner_camera(second_scanner_input, other_camera, 0.1f, 0.2f);
    check(second.yaw == 0.1f && second.pitch == 0.2f, "mouse altered the second player's scanner");
    NtLegoCameraAngles result = scanner_frame(33000000, 0, 0);
    check(fabsf(result.yaw - 0.045f) < 0.000001f && fabsf(result.pitch - 0.03f) < 0.000001f,
          "scanner delta lost a sign, changed with frame rate or was dropped by P2");
    result = scanner_frame(16000000, 0, 0);
    check(!result.yaw && !result.pitch, "scanner applied a relative delta twice");

    nt_lego_camera_mouse_delta(500, -500);
    result = scanner_frame(16000000, 0, 0);
    check(fabsf(result.yaw - 0.18f) < 0.000001f && fabsf(result.pitch + 0.18f) < 0.000001f,
          "scanner delta could outrun the native angular limit");

    nt_lego_camera_mouse_delta(30, 20);
    result = scanner_frame(16000000, -0.02f, 0.1f);
    check(result.yaw == -0.02f && result.pitch == 0.1f, "mouse overrode stock analog input");
    arm_scanner();
    nt_lego_camera_mouse_delta(30, 20);
    put_word(scanner, 0x8e0, 2);
    result = scanner_frame(16000000, 0, 0);
    check(!result.yaw && !result.pitch, "mouse carried displacement into another scanner mode");

    arm_scanner();
    nt_lego_camera_mouse_delta(30, 20);
    put_word(scanner, 0x8e4, 3);
    result = scanner_frame(16000000, 0, 0);
    check(!result.yaw && !result.pitch, "scanner turned while closing");
    put_word(scanner, 0x8e4, 2);
    arm_scanner();
    nt_lego_camera_mouse_delta(30, 20);
    nt_lego_camera_mouse_cancel();
    result = scanner_frame(16000000, -0.0f, 0);
    check(signbit(result.yaw) && !result.pitch, "focus loss left movement or changed native signed zero");
    put_word(scanner, 0x8e0, 5);
    scanner_frame(16000000, 0, 0);
    scanner_frame(16000000, 0, 0);
    check(!g_lego_scanner_motions[0].armed, "snapshot preview claimed live camera input");
    put_pointer(player_manager, 0x15e0, NULL);
    result = scanner_frame(16000000, 0.1f, 0.2f);
    check(result.yaw == 0.1f && result.pitch == 0.2f,
          "an orphaned scanner callback did not return the stock axes");
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "scanner displacement leaked into the world camera");
    puts("LEGO scanner camera: native angular pair, P1/P2 ownership, mode and focus isolation");
}

static void scanner_use_pad_axes(const void *input) {
    check(input == scanner_input || input == second_scanner_input, "wheel zoom marked the wrong scanner input");
    if (input == scanner_input) ++scanner_zoom_axis_events;
    else ++second_zoom_axis_events;
}

static NtLegoScannerZoom scanner_zoom_frame(uint64_t period, float axis, float elapsed) {
    now += period;
    return nt_lego_scanner_zoom(scanner + 0x430, scanner_input, axis, elapsed);
}

static void test_scanner_zoom(void) {
    nt_lego_camera_mouse_cancel();
    put_pointer(player_manager, 0x15e0, scanner);
    put_word(scanner, 0x8e0, 3);
    put_word(scanner, 0x8e4, 2);
    g_lego_scanner_use_pad_axes = scanner_use_pad_axes;
    check(!nt_lego_scanner_scroll(1), "wheel was active without its guest hook");
    atomic_store(&g_lego_scanner_scroll_bound, true);
    check(!nt_lego_scanner_scroll(1), "wheel was accepted before the scanner's first frame");

    scanner_zoom_frame(33000000, 0, 0.033f);
    check(nt_lego_scanner_scroll(1), "an open scanner did not accept the wheel");
    NtLegoScannerZoom second = nt_lego_scanner_zoom(other_camera, second_scanner_input, 0.2f, 0.04f);
    check(second.axis == 0.2f && second.elapsed == 0.04f, "scroll changed the second player zoom");
    NtLegoScannerZoom result = scanner_zoom_frame(33000000, 0, 0.033f);
    check(result.axis == 1 && result.elapsed == 0.1f, "one positive notch did not step the native zoom");
    result = scanner_zoom_frame(8300000, 0, 0.0083f);
    check(!result.axis && result.elapsed == 0.0083f, "wheel delta replayed or replaced idle frame time");
    check(nt_lego_scanner_scroll(-1), "reverse scroll was rejected");
    result = scanner_zoom_frame(8300000, 0, 0.0083f);
    check(result.axis == -1 && result.elapsed == 0.1f, "reverse step changed with refresh rate");

    check(nt_lego_scanner_scroll(0.5) && nt_lego_scanner_scroll(0.25), "fractional scroll was rejected");
    result = scanner_zoom_frame(8300000, 0, 0.0083f);
    check(result.axis == 1 && fabsf(result.elapsed - 0.075f) < 0.000001f, "precise scroll did not accumulate");
    check(nt_lego_scanner_scroll(-300), "large scroll was rejected");
    result = scanner_zoom_frame(8300000, 0, 0.0083f);
    check(result.axis == -1 && result.elapsed == 0.3f, "large scroll exceeded the bounded time equivalent");

    check(nt_lego_scanner_scroll(2), "could not stage analog-priority control");
    result = scanner_zoom_frame(16000000, 0.5f, 0.016f);
    check(result.axis == 0.5f && result.elapsed == 0.016f && !nt_lego_scanner_scroll(2),
          "wheel took over an active analog zoom");
    result = scanner_zoom_frame(16000000, 0, 0.016f);
    check(!result.axis, "wheel queued during analog zoom replayed later");
    check(nt_lego_scanner_scroll(1), "could not stage mode switch control");
    put_word(scanner, 0x8e0, 2);
    result = scanner_zoom_frame(16000000, 0, 0.016f);
    check(!result.axis, "wheel crossed a scanner mode change");

    check(nt_lego_scanner_scroll(1), "could not stage focus control");
    nt_lego_camera_mouse_cancel();
    result = scanner_zoom_frame(16000000, 0, 0.016f);
    check(!result.axis, "wheel survived focus loss");
    check(nt_lego_scanner_scroll(1), "could not stage stale event control");
    result = scanner_zoom_frame(90000000, 0, 0.09f);
    check(!result.axis, "wheel survived a long stall");
    put_word(scanner, 0x8e4, 3);
    scanner_zoom_frame(16000000, 0, 0.016f);
    check(!nt_lego_scanner_scroll(1) && scanner_zoom_axis_events == 4,
          "closed scanner accepted a wheel event or signalled a discarded step");
    put_pointer(player_manager, 0x15e0, NULL);
    atomic_store(&g_lego_scanner_scroll_bound, false);
    puts("LEGO scanner zoom: signed wheel, stable steps, analog priority, mode, closed and focus gating");
}

static NtLegoCameraAngles second_scanner_frame(float yaw, float vertical) {
    return nt_lego_scanner_camera(second_scanner_input, second_scanner + 0x430, yaw, vertical);
}

static NtLegoScannerZoom second_zoom_frame(float axis) {
    return nt_lego_scanner_zoom(second_scanner + 0x430, second_scanner_input, axis, 0.016f);
}

static void arm_scanner_pair(void) {
    scanner_frame(16000000, 0, 0);
    second_scanner_frame(0, 0);
    scanner_frame(16000000, 0, 0);
    second_scanner_frame(0, 0);
    scanner_zoom_frame(0, 0, 0.016f);
    second_zoom_frame(0);
}

static void test_positioned_scanners(uint8_t *guest) {
    nt_lego_camera_mouse_cancel();
    local_players = 2;
    second_character[0x3b1] = 1;
    second_character[0x8dc] = 0;
    put_pointer(guest, 0x20aecf0, &split_screen_root);
    put_pointer(screen_manager, 0xd8, screen_state);
    put_pointer(manager, 0x1730, second_manager);
    put_pointer(player_manager, 0x15e0, scanner);
    put_pointer(second_manager, 0x15e0, second_scanner);
    put_pointer(second_scanner, 0xa00, second_scanner_input);
    put_pointer(second_scanner, 0x8a8 + 3 * sizeof(void *), &photo_mode);
    put_word(scanner, 0x8e0, 3);
    put_word(scanner, 0x8e4, 2);
    put_word(second_scanner, 0x8e0, 3);
    put_word(second_scanner, 0x8e4, 2);
    split = true;
    atomic_store(&g_lego_scanner_scroll_bound, true);
    arm_scanner_pair();
    memset(pointer_prompts, 0, sizeof pointer_prompts);

    check(nt_lego_camera_mouse_begin(0.35f, 0.8f), "right press was not staged for the second segment");
    nt_lego_camera_mouse_drag(30, 20);
    nt_lego_camera_mouse_end();
    nt_lego_camera_mouse_drag(80, 80);
    check(nt_lego_scanner_scroll_at(0.35f, 0.8f, 1) && nt_lego_scanner_scroll_at(0.6f, 0.1f, -2),
          "could not queue independent wheel events in each segment");
    check(!pointer_prompts[0] && !pointer_prompts[1], "queuing an event changed a player's prompt before use");
    NtLegoCameraAngles first = scanner_frame(16000000, 0, 0);
    NtLegoCameraAngles second = second_scanner_frame(0, 0);
    check(!first.yaw && !first.pitch && fabsf(second.yaw - 0.045f) < 0.000001f &&
          fabsf(second.pitch - 0.030f) < 0.000001f,
          "the native diagonal segment or normal release chose the wrong drag owner");
    check(!pointer_prompts[0] && pointer_prompts[1] == 1, "P2 drag did not update only P2's prompts");
    second = second_scanner_frame(0, 0);
    check(!second.yaw && !second.pitch, "second scanner replayed a released drag");
    NtLegoScannerZoom zoom = second_zoom_frame(0);
    check(zoom.axis == 1 && zoom.elapsed == 0.1f && second_zoom_axis_events == 1,
          "second scanner did not get exactly its wheel step");
    zoom = scanner_zoom_frame(0, 0, 0.016f);
    check(zoom.axis == -1 && zoom.elapsed == 0.2f, "first scanner received the second scanner wheel step");
    check(pointer_prompts[0] == 1 && pointer_prompts[1] == 2, "scanner wheel reported the wrong owners");

    check(nt_lego_camera_mouse_begin(0.35f, 0.8f) && nt_lego_scanner_scroll_at(0.35f, 0.8f, 1),
          "could not stage pad priority control");
    nt_lego_camera_mouse_drag(20, 10);
    second = second_scanner_frame(0.2f, -0.1f);
    zoom = second_zoom_frame(-0.4f);
    check(second.yaw == 0.2f && second.pitch == -0.1f && zoom.axis == -0.4f && zoom.elapsed == 0.016f,
          "physical mouse overrode the second native pad axes");
    check(pointer_prompts[0] == 1 && pointer_prompts[1] == 2, "ignored mouse input overrode gamepad prompts");
    arm_scanner_pair();
    nt_lego_camera_mouse_drag(20, 10);
    second = second_scanner_frame(0, 0);
    check(!second.yaw && !second.pitch && !second_zoom_frame(0).axis, "held input replayed after native pad use");

    check(nt_lego_camera_mouse_begin(0.35f, 0.8f), "could not stage pad replacement control");
    second_scanner_frame(0, 0);
    nt_lego_camera_mouse_drag(20, 10);
    check(nt_lego_scanner_scroll_at(0.35f, 0.8f, 1), "could not stage wheel before replacing pad");
    second_pad = &charpad;
    second = second_scanner_frame(0, 0);
    zoom = second_zoom_frame(0);
    check(!second.yaw && !second.pitch && !zoom.axis, "replaced pad inherited queued scanner input");
    second_pad = &second_pad;
    nt_lego_camera_mouse_cancel();
    arm_scanner_pair();

    overlap = true;
    check(nt_lego_scanner_scroll_at(0.35f, 0.8f, 2), "could not stage ambiguous wheel position");
    check(!second_zoom_frame(0).axis && !scanner_zoom_frame(0, 0, 0.016f).axis,
          "ambiguous native polygons allowed a wheel event to pick an arbitrary scanner");
    overlap = false;
    check(nt_lego_scanner_scroll_at(0.95f, 0.8f, 2) && !second_zoom_frame(0).axis,
          "scroll on a scanner action button also zoomed");

    put_pointer(player_manager, 0x15e0, NULL);
    camera[0x46] = 0;
    put_pointer(camera, 0xe8, guest + 0x2553f80);
    arm();
    scanner_frame(0, 0, 0);
    second_scanner_frame(0, 0);
    second_scanner_frame(0, 0);
    second_zoom_frame(0);
    check(nt_lego_camera_mouse_begin(0.35f, 0.8f), "could not stage scanner drag with ready world camera");
    nt_lego_camera_mouse_drag(20, 0);
    check(nt_lego_scanner_scroll_at(0.35f, 0.8f, 1) && nt_lego_scanner_scroll_at(0.6f, 0.1f, 1),
          "could not stage second scanner and first map wheel together");
    check(frame(camera, 16000000, 0, 0, true) == 0.125f && map_wheel_events == 1,
          "second scanner drag escaped into the first player's world or map wheel was lost");
    second = second_scanner_frame(0, 0);
    check(fabsf(second.yaw - 0.03f) < 0.000001f && second_zoom_frame(0).axis == 1,
          "ready world camera erased the second scanner queue");

    check(nt_lego_scanner_scroll_at(0.35f, 0.8f, 1), "could not stage wheel before scanner close");
    put_word(second_scanner, 0x8e4, 3);
    check(!second_zoom_frame(0).axis && map_wheel_events == 1,
          "closing the scanner transferred its queued wheel to the first player's map");
    put_word(second_scanner, 0x8e4, 2);
    second_scanner_frame(0, 0);
    second_scanner_frame(0, 0);
    second_zoom_frame(0);

    check(nt_lego_scanner_scroll_at(0.35f, 0.8f, 1), "could not stage wheel before focus loss");
    nt_lego_camera_mouse_drag(20, 20);
    nt_lego_camera_mouse_cancel();
    second_scanner_frame(0, 0);
    second_scanner_frame(0, 0);
    nt_lego_camera_mouse_drag(20, 20);
    second = second_scanner_frame(0, 0);
    check(!second.yaw && !second.pitch && !second_zoom_frame(0).axis,
          "focus loss allowed the held drag or wheel to resume");

    check(nt_lego_camera_mouse_begin(0.2f, 0.2f), "could not stage press before layout changed");
    nt_lego_camera_mouse_drag(20, 20);
    check(nt_lego_scanner_scroll_at(0.2f, 0.2f, 1), "could not stage wheel before layout changed");
    split = false;
    full_player = 1;
    put_word(manager, 0x1968, 1);
    second = second_scanner_frame(0, 0);
    check(!second.yaw && !second.pitch && !second_zoom_frame(0).axis,
          "an event from the previous split arrangement controlled the new view");
    check(nt_lego_scanner_scroll_at(0.2f, 0.2f, -1) && second_zoom_frame(0).axis == -1,
          "full-screen second player did not own the whole visible image");
    check(nt_lego_camera_mouse_begin(0.2f, 0.2f), "could not stage drag before second scanner closed");
    second_scanner_frame(0, 0);
    put_word(second_scanner, 0x8e4, 3);
    nt_lego_camera_mouse_drag(20, 20);
    second = second_scanner_frame(0, 0);
    check(!second.yaw && !second.pitch && !second_zoom_frame(0).axis, "closed second scanner consumed pointer input");
    put_pointer(second_manager, 0x15e0, NULL);

    split = true;
    put_word(manager, 0x1968, 0);
    arm();
    check(nt_lego_camera_mouse_begin(0.35f, 0.8f), "could not stage a drag in second player's world");
    nt_lego_camera_mouse_drag(20, 0);
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "P2 viewport wrongly turned the P1 world camera");
    check(nt_lego_camera_mouse_begin(0.6f, 0.1f), "could not start the world camera drag for P1");
    nt_lego_camera_mouse_drag(20, 0);
    check(fabsf(frame(camera, 16000000, 0, 0, true) - 0.155f) < 0.000001f,
          "P1 viewport lost the original world camera drag");
    nt_lego_camera_mouse_cancel();
    puts("LEGO positioned scanners: native segment, separate queues, release, owner changes, pad priority and world isolation");
}

static void test_pitch(void) {
    arm();
    nt_lego_camera_mouse_delta(0, 20);
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "vertical-only motion changed yaw");
    check(fabsf(nt_lego_camera_pitch(camera, &frame_cookie, 0.25f) - 0.28f) < 0.000001f,
          "AppKit down must match stock non-inverted down");
    check(nt_lego_camera_pitch(camera, &frame_cookie, 0.25f) == 0.25f, "vertical motion replayed");

    inverted_y = true;
    nt_lego_camera_mouse_delta(10, 20);
    check(fabsf(frame(camera, 33000000, 0, 0, true) - 0.14f) < 0.000001f,
          "horizontal motion was lost while also moving on the vertical axis");
    check(fabsf(nt_lego_camera_pitch(camera, &frame_cookie, 0.25f) - 0.22f) < 0.000001f,
          "vertical mouse did not honor native inversion");
    inverted_y = false;

    nt_lego_camera_mouse_delta(0, 20);
    frame(camera, 16000000, 0, 0, true);
    check(nt_lego_camera_pitch(camera, &other_cookie, 0.25f) == 0.25f,
          "a different stack frame used the vertical delta");
    check(nt_lego_camera_pitch(camera, &frame_cookie, 0.25f) == 0.25f,
          "rejected frame left a stale vertical delta");
    nt_lego_camera_mouse_delta(0, 20);
    frame(camera, 16000000, 0, 0, true);
    check(nt_lego_camera_pitch(other_camera, &frame_cookie, 0.25f) == 0.25f,
          "a different camera used the original frame's vertical delta");

    nt_lego_camera_mouse_delta(0, 20);
    frame(camera, 16000000, 0, 0, true);
    frame(camera, 16000000, 0, 0, true);
    check(nt_lego_camera_pitch(camera, &frame_cookie, 0.25f) == 0.25f,
          "reuse of the same stack frame revived an unconsumed vertical delta");

    nt_lego_camera_mouse_delta(0, 20);
    frame(camera, 16000000, 0, 0, true);
    nt_lego_camera_mouse_cancel();
    check(nt_lego_camera_pitch(camera, &frame_cookie, 0.25f) == 0.25f,
          "focus loss between callbacks left a vertical turn");
    arm();
    nt_lego_camera_mouse_delta(0, 20);
    frame(camera, 16000000, 0, 0, true);
    nt_lego_camera_walk(character, 1, &charpad);
    check(nt_lego_camera_pitch(camera, &frame_cookie, 0.25f) == 0.25f,
          "movement suppression between callbacks left a vertical turn");

    arm();
    nt_lego_camera_mouse_delta(0, -400);
    frame(camera, 16000000, 0, 0, true);
    check(fabsf(nt_lego_camera_pitch(camera, &frame_cookie, 0.25f) - 0.07f) < 0.000001f,
          "vertical mouse input was not bounded per frame");
    puts("LEGO camera: same-frame pitch, inversion, cancellation and signed limits passed");
}

static float drive_frame(const uint8_t *chase, bool steer) {
    now += 16000000;
    if (steer) nt_lego_camera_drive(character, vehicle_input);
    return nt_lego_camera_yaw(camera, 0, &frame_cookie, chase, 0.125f, 0, 0);
}

static void set_vehicle_target(void) {
    nt_lego_camera_target(chase_camera, target_info, mech_vehicle, 0);
    memcpy(chase_camera + 0x3220, target_info, sizeof target_info);
    chase_camera[0x32d0] = 2;
}

static void check_driver_brake(uint8_t *driver, int player) {
    const float stock = 0.375f;
    const int peer = 1 - player;
    g_lego_pc_brake_bound = true;
    nt_lego_pc_update_brake_mode(player, NT_LEGO_PC_ROAD);
    put_word(api_vehicle, 0x308, 1);
    test_direct[peer] = NT_LEGO_PC_BRAKE;
    check(nt_lego_pc_vehicle_brake(driver, vehicle_input, stock) == stock, "peer input affected the brake");
    test_direct[peer] = 0;
    test_direct[player] = NT_LEGO_PC_BRAKE;
    check(nt_lego_pc_vehicle_brake(driver, vehicle_input, stock) == 1, "the assigned driver did not brake");
    put_word(api_vehicle, 0x308, 2);
    check(nt_lego_pc_vehicle_brake(driver, vehicle_input, stock) == stock, "a different vehicle type braked");
    put_word(api_vehicle, 0x308, 1);
    put_pointer(vehicle_input, 0x38, another_vehicle);
    check(nt_lego_pc_vehicle_brake(driver, vehicle_input, stock) == stock, "a different vehicle braked");
    put_pointer(vehicle_input, 0x38, api_vehicle);
    vehicle_input[0x465] = 1;
    check(signbit(nt_lego_pc_vehicle_brake(driver, vehicle_input, -0.0f)), "stock reset lost its brake value");
    vehicle_input[0x465] = 0;
    nt_lego_pc_update_brake_mode(player, NT_LEGO_PC_WALK);
    check(nt_lego_pc_vehicle_brake(driver, vehicle_input, stock) == stock, "an unobserved road context braked");
    nt_lego_pc_update_brake_mode(player, NT_LEGO_PC_ROAD);
    check(nt_lego_pc_vehicle_brake(driver, vehicle_input, stock) == stock, "brake carried into a new road context");
    nt_lego_pc_update_brake_mode(player, NT_LEGO_PC_MENU);
    g_lego_pc_brake_bound = false;

    atomic_store(&g_lego_pc_handbrake_car[player], api_vehicle);
    test_handbrake[player] = true;
    check(nt_lego_pc_vehicle_handbrake(driver, vehicle_input, stock) == stock, "absent handbrake hook changed the car");
    g_lego_pc_handbrake_bound = true;
    check(nt_lego_pc_vehicle_handbrake(driver, vehicle_input, stock) == 1, "the assigned driver did not use the handbrake");
    atomic_store(&g_lego_pc_handbrake_car[player], another_vehicle);
    check(nt_lego_pc_vehicle_handbrake(driver, vehicle_input, stock) == stock, "handbrake authorization survived a car change");
    atomic_store(&g_lego_pc_handbrake_car[player], api_vehicle);
    test_handbrake[player] = false;
    test_handbrake[peer] = true;
    check(nt_lego_pc_vehicle_handbrake(driver, vehicle_input, stock) == stock, "peer input applied the handbrake");
    test_handbrake[peer] = false;
    g_lego_pc_handbrake_bound = false;
    atomic_store(&g_lego_pc_handbrake_car[player], NULL);
    put_word(api_vehicle, 0x308, 0);
}

static void test_vehicle(uint8_t *main) {
    put_pointer(main, 0x20a09b0, &local_players);
    local_players = 1;
    arm();
    nt_lego_camera_mouse_delta(20, 10);
    g_lego_camera_vehicle_bound = true;
    put_pointer(character, 0x310, ride);
    put_pointer(ride, 0, main + 0x1bbc308);
    put_word(ride, 0xa0, 1);
    put_word(ride, 0xd0, 4);
    put_pointer(ride, 0xc8, &api_vehicle);
    put_pointer(vehicle_input, 0x38, &api_vehicle);
    put_pointer(mech_vehicle, 0x38, &api_vehicle);
    put_pointer(chase_camera, 0x31e0, character);
    put_pointer(camera, 0xe8, main + 0x2554010);
    camera[0x49] = 1;
    check(drive_frame(chase_camera, true) == 0.125f, "a queued foot angle carried into the vehicle");
    drive_frame(chase_camera, true);
    check_driver_brake(character, 0);

    nt_lego_camera_mouse_delta(20, 10);
    check(fabsf(drive_frame(chase_camera, true) - 0.155f) < 0.000001f, "stationary driver could not turn");
    check(fabsf(nt_lego_camera_pitch(camera, &frame_cookie, 0.25f) - 0.265f) < 0.000001f,
          "stationary driver lost pitch from the admitted frame");
    camera[0x46] = 1;
    nt_lego_camera_walk(character, 1, &charpad);
    nt_lego_camera_mouse_delta(20, 0);
    check(fabsf(drive_frame(chase_camera, true) - 0.155f) < 0.000001f,
          "moving driver was blocked by the ordinary walking gate");

    nt_lego_camera_mouse_delta(20, 0);
    put_word(ride, 0xa0, 2);
    check(drive_frame(chase_camera, true) == 0.125f, "the passenger moved the driver camera");
    put_word(ride, 0xa0, 1);
    drive_frame(chase_camera, true);
    drive_frame(chase_camera, true);
    nt_lego_camera_mouse_delta(20, 0);
    put_word(ride, 0xd0, 5);
    check(drive_frame(chase_camera, true) == 0.125f, "the dismount kept a pending vehicle turn");
    put_word(ride, 0xd0, 4);
    drive_frame(chase_camera, true);
    drive_frame(chase_camera, true);
    nt_lego_camera_mouse_delta(20, 0);
    vehicle_input[0x465] = 1;
    check(drive_frame(chase_camera, true) == 0.125f, "the native input reset did not close the gate");
    vehicle_input[0x465] = 0;

    put_pointer(chase_camera, 0x31e0, NULL);
    put_pointer(camera, 0xe8, &custom_profile);
    check(drive_frame(chase_camera, true) == 0.125f && !g_lego_camera_motion.armed,
          "a custom profile opened without the game's vehicle target");
    set_vehicle_target();
    drive_frame(chase_camera, true);
    drive_frame(chase_camera, true);
    nt_lego_camera_mouse_delta(20, 0);
    check(drive_frame(other_chase_camera, true) == 0.125f, "a different chase camera used the driver delta");
    set_vehicle_target();
    drive_frame(chase_camera, true);
    drive_frame(chase_camera, true);
    nt_lego_camera_mouse_delta(20, 0);
    check(fabsf(drive_frame(chase_camera, true) - 0.155f) < 0.000001f,
          "the matching current vehicle target did not enable the custom camera");
    nt_lego_camera_mouse_delta(20, 0);
    chase_camera[0x3220 + 0xa0] ^= 1;
    check(drive_frame(chase_camera, true) == 0.125f, "a replaced camera target used the old vehicle observation");

    // The moving vehicle updates the same camera as the original publisher.
    target_info[0xa0] = chase_camera[0x3220 + 0xa0];
    nt_lego_camera_record_target(chase_camera, target_info, &api_vehicle, 0);
    drive_frame(chase_camera, true);
    drive_frame(chase_camera, true);
    nt_lego_camera_mouse_delta(20, 0);
    check(fabsf(drive_frame(chase_camera, true) - 0.155f) < 0.000001f,
          "the moving vehicle's new target did not enable mouse yaw");
    nt_lego_camera_record_target(chase_camera, target_info, &another_vehicle, 1);
    nt_lego_camera_mouse_delta(20, 0);
    check(fabsf(drive_frame(chase_camera, true) - 0.155f) < 0.000001f,
          "the second player's target took ownership of the first camera");
    nt_lego_camera_record_target(chase_camera, target_info, &another_vehicle, 0);
    nt_lego_camera_mouse_delta(20, 0);
    check(drive_frame(chase_camera, true) == 0.125f, "the moving camera accepted another vehicle's target");

    set_vehicle_target();
    drive_frame(chase_camera, true);
    drive_frame(chase_camera, true);
    nt_lego_camera_mouse_delta(20, 0);
    put_pointer(ride, 0xc8, &another_vehicle);
    put_pointer(vehicle_input, 0x38, &another_vehicle);
    check(drive_frame(chase_camera, true) == 0.125f, "the prior vehicle target matched the new driver vehicle");
    put_pointer(mech_vehicle, 0x38, &another_vehicle);
    set_vehicle_target();
    drive_frame(chase_camera, true);
    drive_frame(chase_camera, true);
    now += 81000000;
    check(drive_frame(chase_camera, true) == 0.125f && !g_lego_camera_motion.armed,
          "fresh steering kept a stale vehicle camera target active");
    set_vehicle_target();
    drive_frame(chase_camera, true);
    drive_frame(chase_camera, true);
    now += 81000000;
    set_vehicle_target();
    check(drive_frame(chase_camera, false) == 0.125f && !g_lego_camera_motion.armed,
          "a fresh camera target kept stale steering active");
    puts("LEGO camera: stationary/moving driver, passenger, exit, reset and vehicle target identity passed");
}

static void test_keyboard_players(uint8_t *main) {
    put_pointer(main, 0x20a09b0, &local_players);
    put_pointer(manager, 0x1730, second_manager);
    put_pointer(second_manager, 0x15e8, second_shop);
    put_pointer(second_character, 0xa78, second_player);
    put_pointer(character, 0x310, NULL);
    second_character[0x3b1] = 1;
    g_lego_pc_context_bound = true;
    local_players = 1;
    check(nt_lego_pc_world_mode(1) == NT_LEGO_PC_MENU, "an unopened second slot received actions");
    local_players = 2;
    now += 16000000;
    nt_lego_camera_walk(character, 0, &charpad);
    nt_lego_camera_walk(second_character, 0, &charpad);
    check(nt_lego_pc_world_mode(0) == NT_LEGO_PC_WALK, "first keyboard lost its walker");
    check(nt_lego_pc_world_mode(1) == NT_LEGO_PC_WALK, "second keyboard did not get its walker");

    put_pointer(ride, 0, main + 0x1bbc308);
    put_word(ride, 0xa0, 1);
    put_word(ride, 0xd0, 4);
    put_pointer(ride, 0xc8, &api_vehicle);
    put_pointer(second_character, 0x310, ride);
    put_pointer(vehicle_input, 0x38, &api_vehicle);
    vehicle_input[0x465] = 0;
    nt_lego_camera_drive(second_character, vehicle_input);
    check_driver_brake(second_character, 1);
    check(nt_lego_pc_world_mode(1) == NT_LEGO_PC_DRIVE, "second keyboard did not get its actual driver");
    check(nt_lego_pc_world_mode(0) == NT_LEGO_PC_WALK, "second driver's mode leaked to the first walker");
    second_manager[0xf5c] = 1;
    check(nt_lego_pc_world_mode(1) == NT_LEGO_PC_MENU, "second player's map did not block its driver");
    check(nt_lego_pc_world_mode(0) == NT_LEGO_PC_WALK, "second player's map blocked the first walker");
    second_manager[0xf5c] = 0;
    second_character[0x8dc] = 1;
    check(nt_lego_pc_world_mode(1) == NT_LEGO_PC_MENU, "a network ghost was treated as a local driver");
    g_lego_pc_player = 1;
    g_lego_pc_mode = NT_LEGO_PC_DRIVE;
    check(nt_lego_pc_poll_mode(0) == NT_LEGO_PC_REPEAT, "second ReadPad scope did not preserve the first slot's edges");
    check(nt_lego_pc_poll_mode(1) == NT_LEGO_PC_DRIVE, "second ReadPad scope missed its own HID slot");
    puts("LEGO keyboard: native player count, separate walking/driver/PDA and HID scope passed");
    puts("LEGO brake: each driver, stock fallback, road exit and re-entry passed");
}

static void test_mission_start_context(uint8_t *main) {
    uint8_t missions[2][0xe0] = {{0}};
    uint8_t hud[2][0x98] = {{0}};
    uint8_t request[2][0x18] = {{0}};
    uint8_t result_hud[2][0x78] = {{0}};
    uint8_t complete_state[sizeof(void *)] = {0};
    put_pointer(main, 0x209c910, missions);
    put_pointer(complete_state, 0, main + 0x1aa3028);
    second_character[0x8dc] = 0;
    const int saved_player = g_lego_pc_player;
    const NtLegoPcMode saved_mode = g_lego_pc_mode;
    g_lego_pc_mode = NT_LEGO_PC_ROAD;
    for (int p = 0; p < 2; ++p) {
        g_lego_pc_player = p;
        missions[p][0x2e] = 4;
        put_word(missions[p], 0x28, p);
        put_pointer(missions[p], 0xb0, hud[p]);
        put_pointer(hud[p], 0, main + 0x1aa25f0);
        put_word(hud[p], 0x78, p);
        hud[p][0x19] = 1;
        put_pointer(hud[p], 0x68, request[p]);
        put_pointer(request[p], 8, "MISSION_PROMPT");
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_START, "live mission invitation did not open for its player");
        check(nt_lego_pc_mission_context(1 - p) == NT_LEGO_MISSION_NONE, "mission invitation leaked to a different poll scope");
        put_word(hud[p], 0x78, 1 - p);
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_NONE, "invitation with a foreign owner admitted input");
        put_word(hud[p], 0x78, p);
        put_pointer(request[p], 8, "MISSION_COMPLETE");
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_NONE, "a different prompt admitted mission input");
        put_pointer(request[p], 8, "MISSION_PROMPT");
        missions[p][0x2e] = 5;
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_NONE, "post-start phase still admitted mission input");

        missions[p][0x18] = 1;
        missions[p][0x2e] = 8;
        put_pointer(missions[p], 0x50, "MISSION_FAIL_TIMEOUT");
        put_pointer(missions[p], 0xc0, result_hud[p]);
        put_pointer(result_hud[p], 0, main + 0x1aa2f40);
        put_pointer(result_hud[p], 0x58, complete_state);
        put_pointer(result_hud[p], 0x68, missions[p] + 0x50);
        put_word(result_hud[p], 0x70, p);
        check(nt_lego_mission_failure_hud(missions[p], result_hud[p], p), "queued failure did not recognize its own HUD");
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_NONE, "queued failure admitted input");
        missions[p][0x2e] = 9;
        result_hud[p][0x19] = 1;
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_NONE, "disabled failure admitted input");
        result_hud[p][0x20] = 1;
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_FAILURE, "active failure did not route its owner");
        check(nt_lego_pc_mission_context(1 - p) == NT_LEGO_MISSION_NONE, "failure leaked to the other poll scope");
        put_pointer(result_hud[p], 0x58, NULL);
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_NONE, "failure without a complete screen admitted input");
        put_pointer(result_hud[p], 0x58, complete_state);
        missions[p][0xa0] = 1;
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_NONE, "successful result admitted failure input");
        missions[p][0xa0] = 0;
        put_pointer(missions[p], 0x50, "UNREVIEWED_FAILURE");
        check(nt_lego_pc_mission_context(p) == NT_LEGO_MISSION_NONE, "unreviewed result admitted failure input");
    }
    missions[1][0x2e] = 4;
    second_manager[0xf5c] = 1;
    check(nt_lego_pc_mission_context(1) == NT_LEGO_MISSION_NONE, "open map allowed a mission invitation to capture input");
    second_manager[0xf5c] = 0;
    pause_flag = 1;
    check(nt_lego_pc_mission_context(1) == NT_LEGO_MISSION_NONE, "pause let the mission invitation capture input");
    pause_flag = 0;
    put_pointer(main, 0x209c910, NULL);
    second_character[0x8dc] = 1;
    g_lego_pc_player = saved_player;
    g_lego_pc_mode = saved_mode;
    puts("LEGO mission: native phase, exact request, local owner, map and pause gates passed");
}

static void test_call_prompt_owner(uint8_t *main) {
    uint8_t hubs[2][0x968] = {{0}};
    uint8_t queued_jobs[2][0x38] = {{0}};
    uint8_t missed[9] = {0}, sequencer[0x50] = {0};
    uint8_t pda_mutex[2 * sizeof(void *)] = {0};
    put_pointer(sequencer, 0x18, pda_mutex);
    put_pointer(manager, 0x1740, sequencer);
    uint8_t *phones[] = {player_manager + 0x1150, second_manager + 0x1150};
    for (unsigned index = 0; index < 2; ++index) {
        uint8_t *phone = phones[index], *button = hubs[index] + 0x260;
        queued_jobs[index][0x32] = 4;
        put_pointer(phone, 0x18, manager);
        put_pointer(phone, 0x48, hubs[index]);
        put_pointer(phone, 0x470, queued_jobs[index]);
        put_word(phone, 0x424, index);
        put_word(phone, 0x488, index);
        put_word(hubs[index], 0x964, index);
        put_pointer(button, 0, main + 0x1aa54d0);
        button[0x1bc] = button[0x1bd] = 1;
        uint8_t *photo = hubs[index] + 0x70;
        put_pointer(photo, 0, main + 0x1aa54d0);
        photo[0x1bc] = photo[0x1bd] = 1;
        put_word(hubs[index], 0x238, 1);
    }
    second_character[0x8dc] = 0;
    local_players = 1;
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) == 0, "an unjoined second phone made the call hint ambiguous");
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_PHOTO) == 0, "an unjoined P2 made the photo hint ambiguous");
    local_players = 2;
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) < 0, "two ready phones selected one player's key");
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_PHOTO) < 0, "two photo buttons selected one key");
    put_word(hubs[0], 0x238, 0);
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_PHOTO) == 1, "a disabled action mask displaced P2 photo");
    put_word(phones[0], 0x484, 1);
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) == 1, "an ongoing P1 call overrode P2's incoming call");
    put_pointer(main, 0x20b5ee0, missed);
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_MISSED) < 0, "pending call appeared as a missed call");
    missed[8] = 1;
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_MISSED) == 1, "P2's missed call had no owner");
    put_pointer(sequencer, 0x48, sequencer);
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_MISSED) < 0, "busy sequencer allowed replay hint");
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) < 0, "busy sequencer allowed an answer hint");
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_PHOTO) == 1, "busy call sequencer affected a photo hint");
    put_pointer(sequencer, 0x48, NULL);
    put_pointer(pda_mutex, sizeof(void *), phones[0]);
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) < 0, "foreign PDA mutex allowed an answer hint");
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_MISSED) < 0, "foreign PDA mutex allowed a replay hint");
    put_pointer(pda_mutex, sizeof(void *), sequencer + 0x18);
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) == 1, "owned PDA mutex rejected the answer hint");
    queued_jobs[1][0x32] = 0;
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) < 0, "unpowered call job allowed an answer hint");
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_MISSED) < 0, "unpowered call job allowed a replay hint");
    queued_jobs[1][0x32] = 4;
    hubs[1][0x260 + 0x1bd] = 0;
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) < 0, "native usability update left the answer hint active");
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_MISSED) < 0, "native usability update left the replay hint active");
    hubs[1][0x260 + 0x1bd] = 1;
    put_pointer(phones[1], 0x470, NULL);
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_MISSED) < 0, "a global missed flag supplied a stale owner");
    put_pointer(phones[1], 0x470, queued_jobs[1]);
    put_pointer(main, 0x20b5ee0, NULL);
    put_word(phones[1], 0x424, 0);
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) < 0, "a detached video owner received a call hint");
    put_word(phones[1], 0x424, 1);
    hubs[1][0x260 + 0x1be] = 1;
    check(nt_lego_pc_communicator_player(NT_LEGO_COMMUNICATOR_ANSWER) < 0, "an unusable phone received a call hint");
    put_pointer(manager, 0x1740, NULL);
    for (unsigned index = 0; index < 2; ++index) {
        put_pointer(phones[index], 0x18, NULL);
        put_pointer(phones[index], 0x48, NULL);
        put_pointer(phones[index], 0x470, NULL);
    }
    puts("LEGO communicator hints: unique answer, photo and replay owner, plus stock fallback passed");
}

int main(void) {
    check(unsetenv("DM_LEGO_CAMERA_MOUSE") == 0, "could not isolate test configuration");
    nt_lego_camera_post_load();
    check(!nt_lego_camera_mouse_enabled(), "camera option must be off by default");

    uint8_t *main = calloc(1, 0x2554011);
    check(main != NULL, "could not allocate the guest fixture");
    g_lego_camera_main = main;
    g_lego_camera_player = find_player;
    g_lego_camera_gamepad = find_gamepad;
    g_lego_camera_stopping = is_cutscene;
    g_lego_camera_busy_pda = is_pda_busy;
    g_lego_camera_invert_y = is_pitch_inverted;
    g_lego_screen_manager = screen_manager_for;
    g_lego_screen_character[0] = first_screen_player;
    g_lego_screen_character[1] = second_screen_player;
    g_lego_screen_split = is_split;
    g_lego_screen_splitting = is_splitting;
    g_lego_screen_mini_cut = in_mini_cut;
    g_lego_screen_full_player = full_screen_player;
    g_lego_screen_contains = screen_contains;
    g_lego_scanner_button_hit = scanner_button_hit;
    put_pointer(main, 0x20acb78, &framework_root);
    put_pointer(main, 0x20ab468, &pause_flag);
    put_pointer(main, 0x209c748, &hud_root);
    put_pointer(main, 0x20aeb68, &show_hud);
    put_pointer(main, 0x20affe8, &cutscene_root);
    put_pointer(main, 0x20a9d18, &old_cutscene);
    put_pointer(main, 0x20b2c08, &pda_root);
    put_pointer(main, 0x20b0d58, countdown);
    put_pointer(main, 0x20b4f40, chase_camera);
    put_pointer(pda, 0x138, manager);
    put_pointer(manager, 0x1728, player_manager);
    put_pointer(player_manager, 0x15e8, shop);
    put_pointer(character, 0xa78, player);
    put_pointer(camera, 0xe8, main + 0x2553f80);
    put_pointer(other_camera, 0xe8, main + 0x2553f80);
    character[0x3b1] = 1;
    world_hud[0xd8] = 1;
    atomic_store(&g_lego_camera_bound, true);

    frame(camera, 16000000, 0, 0, false);
    frame(camera, 16000000, 0, 0, false);
    nt_lego_camera_mouse_delta(20, 0);
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "a startup camera without live walk input moved");
    nt_lego_camera_mouse_delta(20, 0);
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "one eligible frame armed the camera");

    nt_lego_camera_mouse_delta(20, 0);
    check(fabsf(frame(camera, 33000000, 0.04f, 0, true) - 0.155f) < 0.000001f,
          "horizontal delta was scaled by time or small stick drift took priority");
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "one movement was used twice");
    nt_lego_camera_mouse_delta(300, 0);
    check(fabsf(frame(camera, 16000000, 0, 0, true) - 0.305f) < 0.000001f, "large mouse delta was not bounded");
    nt_lego_camera_mouse_delta(-20, 0);
    check(fabsf(frame(camera, 16000000, 0, 0, true) - 0.095f) < 0.000001f, "left mouse movement lost its sign");
    nt_lego_camera_mouse_delta(NAN, 0);
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "invalid mouse delta changed yaw");

    nt_lego_camera_mouse_delta(20, 0);
    check(frame(camera, 16000000, 0, 0.5f, true) == 0.125f, "active right stick did not take priority");
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "old mouse movement followed the stick");
    arm();
    nt_lego_camera_mouse_delta(20, 0);
    check(frame(other_camera, 16000000, 0, 0, true) == 0.125f, "old movement carried to a replacement camera");
    arm();
    nt_lego_camera_mouse_delta(20, 0);
    check(frame(camera, 100000000, 0, 0, true) == 0.125f, "paused or stalled camera received a stale delta");

    arm();
    nt_lego_camera_mouse_delta(20, 0);
    pause_flag = 1;
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "mouse moved the paused camera");
    pause_flag = 0;
    cutscene_blocks = true;
    check(!nt_lego_camera_world_ready(0), "cinematic blocker was ignored");
    cutscene_blocks = false;
    show_hud = 0;
    check(!nt_lego_camera_world_ready(0), "hidden gameplay HUD did not block the camera");
    show_hud = 1;
    shop[0xc] = 1;
    check(!nt_lego_camera_world_ready(0), "open shop did not block the camera");
    shop[0xc] = 0;
    manager[0x1964] = 1;
    check(!nt_lego_camera_world_ready(0), "scanner takeover did not block the camera");
    manager[0x1964] = 0;
    pda_busy = true;
    check(!nt_lego_camera_world_ready(0), "PDA did not block the camera");
    pda_busy = false;
    countdown[8] = 1;
    check(!nt_lego_camera_world_ready(0), "shop countdown did not block the camera");
    countdown[8] = 0;
    player_manager[0xf5c] = 1;
    check(!nt_lego_camera_world_ready(0), "open map did not block the camera");
    player_manager[0xf5c] = 0;
    player_manager[0xf5d] = 1;
    check(!nt_lego_camera_world_ready(0), "camera unlocked before the map finished closing");
    player_manager[0xf5d] = 0;

    arm();
    nt_lego_camera_mouse_delta(20, 0);
    nt_lego_camera_walk(character, 1, &charpad);
    check(frame(camera, 16000000, 0, 0, false) == 0.125f, "movement suppression left a queued turn");
    arm();
    nt_lego_camera_mouse_delta(20, 0);
    nt_lego_camera_mouse_cancel();
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "focus loss left a queued turn");
    arm();
    nt_lego_camera_mouse_delta(20, 0);
    put_pointer(camera, 0xe8, main + 0x2554010);
    check(frame(camera, 16000000, 0, 0, true) == 0.125f, "forwarded mouse movement to a vehicle profile");

    put_pointer(camera, 0xe8, main + 0x2553f80);
    puts("LEGO camera: native gates, one-shot signed yaw, stick priority, focus and stale motion passed");
    test_pitch();
    test_vehicle(main);
    test_keyboard_players(main);
    test_mission_start_context(main);
    test_call_prompt_owner(main);
    test_scanner_camera(main);
    test_scanner_zoom();
    test_positioned_scanners(main);
    free(main);
    return 0;
}
