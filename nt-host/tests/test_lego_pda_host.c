#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#define DM_GAME_ID getenv("DM_GAME_ID")
#define NT_LEGO_PS_TITLE "010085500130A000"
#define NT_LEGO_PS_BUILD ""
#define LOG(...) ((void)sizeof(fprintf(stderr, __VA_ARGS__)))

typedef struct {
    const char *name;
    size_t text_end, size;
    uint8_t *base;
} module_t;
typedef struct {
    const char *name;
    uintptr_t callback;
} NtRdrHostHook;

static int g_nmod;
static module_t g_mod[1];
static const char *dm_main_build(void) { return ""; }
static uint64_t now;
static unsigned pointer_prompts[2];
void nt_lego_prompts_player_input(int player, bool keyboard) {
    if (player < 0 || player > 1 || !keyboard) __builtin_trap();
    ++pointer_prompts[player];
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
#include "nt_lego_pda_host.inc"
#undef clock_gettime_nsec_np

static const void *card_vtable;
static uint8_t hud[0x14ac + sizeof(uint32_t)];
static uint8_t *const shop = hud + 0x170;
static uint8_t *const wheel = hud + 0x7d0;
static uint8_t *const select_button = hud + 0x1258;
static const void *select_vtable = &select_vtable;
static void *select_hit;
static uint8_t alternate_shop[0x3a8 + sizeof(void *)];
static uint8_t *list;
static uint8_t card[0x280 + sizeof(void *)];
static uint8_t modal[0xc];
static const void *modal_state = modal;
static uint8_t pda_system[0x138 + sizeof(void *)];
static const void *system_state = pda_system;
static const void *system_slot = &system_state;
static uint8_t manager[0x18d8 + sizeof(NtLegoTouchTargets)];
static uint8_t player_manager[0x15e8 + sizeof(void *)];
static uint8_t shop_screen[0x130 + sizeof(void *)];
static uint8_t player[0x2f1];
static uint8_t player2[0x2f1];
static uint8_t pad[0x68 + sizeof(void *)];
static uint8_t pad2[0x68 + sizeof(void *)];
static void *pad_state;
static void *pad2_state;
static void *hit = card;
static unsigned update_count, native_reads, presses, releases;
static unsigned select_presses, select_releases;
static bool select_usable = true;
static bool close_in_update, detach_in_update, detach_on_press, cancel_on_press;
static uint8_t selector[0x80], wheel_card[0x2a1];
static const void *wheel_card_vtable = &wheel_card_vtable;
static unsigned wheel_updates, wheel_presses, wheel_releases;
static int gamepad_selection = -1;
static bool wheel_locked, wheel_card_usable = true, change_wheel_mode, cancel_in_hit;
static bool scanner_ready, scanner_ready_p2;

static bool nt_lego_pc_scanner_ready(int index) {
    return index == 0 ? scanner_ready : scanner_ready_p2;
}

typedef struct {
    float x, y;
    bool down, went_down, went_up;
} TestTouch;

static NtLegoPdaSample native_touch = {.count = 1, .x = 0.1f, .y = 0.2f};
static NtLegoPdaSample native_touch2;
static NtLegoPdaSample queued_press;
static unsigned grid_starts, grid_moves, grid_releases, grid_stock_updates;

static void check(bool valid, const char *description) {
    if (valid) return;
    fprintf(stderr, "LEGO PDA host: %s\n", description);
    exit(EXIT_FAILURE);
}

static void write_pointer(void *address, const void *value) {
    memcpy(address, &value, sizeof value);
}

static void write_u32(void *address, uint32_t value) {
    memcpy(address, &value, sizeof value);
}

static void attach_list(void) {
    list = calloc(1, 0x270 + sizeof(void *));
    check(list != NULL, "could not allocate the native list fixture");
    write_pointer(list + 0x270, shop);
    write_pointer(shop + 0x3a8, list);
}

static void detach_list(void) {
    write_pointer(shop + 0x3a8, NULL);
    free(list);
    list = NULL;
}

static const uint8_t *find_player(int index) {
    check(index == 0 || index == 1, "mouse requested an invalid player");
    return index == 0 ? player : player2;
}

static void *find_pad(const void *p) {
    check(p == player || p == player2, "controller must belong to a local player");
    return p == player ? &pad_state : &pad2_state;
}

static void *find_card(const void *targets, const void *touch) {
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    check(packet.down && packet.x == queued_press.x && packet.y == queued_press.y,
          "hit test must use the original press coordinates");
    if (cancel_in_hit) nt_lego_pda_cancel();
    if (targets == hud + 0x28) return select_hit;
    const void *owner = nt_lego_pda_wheel_mode(hud) ? wheel : shop;
    check(targets == (const uint8_t *)owner + 0x28, "hit test needs the active owner's inline card list");
    return hit;
}

static const void *read_original_touch(const void *device) {
    check(device != NULL, "native getter called without its device");
    return device == pad2 ? &native_touch2 : &native_touch;
}

static void update_touch(void *touch, void *pad, float dt) {
    if (!pad) {
        check(touch == list + 0x1d0 && dt == 0.0f, "device loss must reset the live trigger's touch");
        write_u32(list + 0x1f0, 0);
        return;
    }
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    const NtLegoPdaSample *sample = nt_lego_pda_touch(nt_lego_pda_touch_device(pad));
    bool previous = packet.down;
    packet.down = sample->count != 0;
    packet.went_down = packet.down && !previous;
    packet.went_up = !packet.down && previous;
    check(g_lego_pda_scope != NULL, "native touch converter needs a scoped sample");
    if (packet.down) {
        check(dt > 0.0f, "a press needs elapsed native touch time");
        packet.x = sample->x;
        packet.y = sample->y;
    }
    memcpy(touch, &packet, sizeof packet);
}

static void native_update(void *owner, float dt) {
    (void)dt;
    check(owner == shop, "native update must still receive the original shop");
    ++update_count;
    const void *device = nt_lego_pda_touch_device(pad_state);
    if (!device) return;
    check(nt_lego_pda_touch(device) == &native_touch,
          "the scroll trigger must retain the device's ordinary touch data");
    ++native_reads;
    if (close_in_update) shop[0x3a0] = 0;
    if (detach_in_update) detach_list();
}

static void press_card(void *target, const void *touch) {
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    check(target == card && packet.down && packet.went_down,
          "the native card must receive a press packet");
    check(g_lego_pda_scope == NULL, "card callback inherited synthetic touch scope");
    ++presses;
    if (detach_on_press) detach_list();
    if (cancel_on_press) nt_lego_pda_cancel();
}

static void release_card(void *target, const void *touch) {
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    check((target == card || target == wheel_card) && !packet.down && packet.went_up &&
          packet.x == queued_press.x && packet.y == queued_press.y,
          "the same native card must receive one release at the press coordinates");
    if (target == wheel_card) ++wheel_releases;
    else ++releases;
}

static void queue_click(void) {
    queued_press = (NtLegoPdaSample){.count = 1, .x = 0.7f, .y = 0.5f};
    nt_lego_pda_input(&g_lego_pda, now, true, queued_press.x, queued_press.y);
    nt_lego_pda_input(&g_lego_pda, now, false, 0.0f, 0.0f);
    check(g_lego_pda.pending, "a click must be queued for the active shop");
}

static void update_wheel(void *owner, float dt) {
    check(owner == wheel && dt == 0.016f, "stock wheel update lost its original arguments");
    ++wheel_updates;
    if (gamepad_selection >= 0) write_u32(selector + 0x7c, (uint32_t)gamepad_selection);
    if (change_wheel_mode) write_u32(hud + 0x14ac, 6);
}

static void press_wheel_card(void *target, const void *touch) {
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    check(target == wheel_card && packet.down && packet.went_down && wheel_updates > 1,
          "the addressed wheel card must receive a press after the stock update");
    check(g_lego_pda_scope == NULL, "wheel card inherited the scoped touch sample");
    ++wheel_presses;
    write_u32(selector + 0x7c, wheel_card[0x2a0]);
    write_pointer(wheel + 0x80, wheel_card);
    if (cancel_on_press) nt_lego_pda_cancel();
}

static bool wheel_is_locked(const void *owner) {
    check(owner == wheel, "wheel lock check targeted a different owner");
    return wheel_locked;
}

static bool is_card_usable(const void *target) {
    if (target == select_button) return select_usable;
    check(target == wheel_card, "wheel usability check targeted a different card");
    return wheel_card_usable;
}

static void press_select(void *target, const void *touch) {
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    check(target == select_button && packet.went_down, "Select needs its own native press");
    ++select_presses;
    if (detach_on_press) detach_list();
    if (cancel_on_press) nt_lego_pda_cancel();
}

static void release_select(void *target, const void *touch) {
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    check(target == select_button && packet.went_up && packet.x == queued_press.x &&
          packet.y == queued_press.y, "Select needs its own release on the same target");
    ++select_releases;
}

static void test_select(void) {
    write_u32(hud + 0x14ac, 5);
    write_pointer(select_button, select_vtable);
    select_hit = select_button;
    hit = NULL;
    nt_lego_pda_update_characters(shop, 0.016f);
    queue_click();
    nt_lego_pda_update_characters(shop, 0.016f);
    check(select_presses == 1 && select_releases == 1, "an active grid could not click Select");

    queue_click();
    select_usable = false;
    nt_lego_pda_update_characters(shop, 0.016f);
    select_usable = true;
    queue_click();
    select_hit = card;
    nt_lego_pda_update_characters(shop, 0.016f);
    select_hit = select_button;
    queue_click();
    modal[8] = 1;
    nt_lego_pda_update_characters(shop, 0.016f);
    modal[8] = 0;
    nt_lego_pda_update_characters(shop, 0.016f);
    queue_click();
    pad[0] = 1;
    nt_lego_pda_update_characters(shop, 0.016f);
    pad[0] = 0;
    nt_lego_pda_update_characters(shop, 0.016f);
    check(select_presses == 1 && select_releases == 1, "Select received a disabled, unrelated, modal or cancelled click");

    queue_click();
    cancel_on_press = true;
    nt_lego_pda_update_characters(shop, 0.016f);
    cancel_on_press = false;
    queue_click();
    detach_on_press = true;
    nt_lego_pda_update_characters(shop, 0.016f);
    detach_on_press = false;
    attach_list();
    nt_lego_pda_update_characters(shop, 0.016f);
    check(select_presses == 3 && select_releases == 1, "cancelled Select reached the current or replacement list");
    puts("LEGO PDA Select: native press and release, disabled targets and cancellation");
}

static void release_grid(void *owner, const void *touch) {
    check(owner == list && touch == list + 0x1d0, "drag release must go to its own list");
    ++grid_releases;
}

static void clear_grid_target(void *trigger) {
    check(trigger == list + 0xb0, "drag must clear only its own trigger");
    write_pointer(list + 0x1c0, NULL);
}

static void update_grid(void *trigger, void *device_pad, float dt) {
    check(trigger == list + 0xb0 && device_pad == pad && dt == 0.016f,
          "grid must reach the native trigger with the original receiver and dt");
    grid_stock_updates += g_lego_pda_scope == NULL;
    const NtLegoPdaSample *sample = nt_lego_pda_touch(nt_lego_pda_touch_device(device_pad));
    const bool captured = nt_lego_pda_pointer(trigger, 0x110) != NULL;
    if (sample->count && !captured) {
        ++grid_starts;
        write_pointer(list + 0x1c0, list + 0x40);
        write_u32(list + 0x1f0, 0x3f800000);
    } else if (sample->count) {
        if (sample->y != queued_press.y) ++grid_moves;
    } else if (captured) {
        release_grid(list, list + 0x1d0);
        clear_grid_target(trigger);
        write_u32(list + 0x1f0, 0);
    }
}

static void grid_frame(void) {
    nt_lego_pda_update_grid_touch(list + 0xb0, pad, 0.016f);
    nt_lego_pda_update_characters(shop, 0.016f);
}

static void grid_mouse(bool down, float y) {
    const dm_touch point = {.x = queued_press.x, .y = y};
    nt_lego_pda_submit(down ? &point : NULL, down ? 1 : 0);
}

static void test_grid_drag(void) {
    g_lego_grid_bound = true;
    g_lego_thumbnail_update = update_grid;
    g_lego_grid_release = release_grid;
    g_lego_grid_clear_target = clear_grid_target;
    native_touch.count = 0;
    select_hit = NULL;
    hit = card;
    queued_press = (NtLegoPdaSample){.count = 1, .x = 0.7f, .y = 0.5f};
    const unsigned cards_before = releases;
    grid_frame();
    check(grid_stock_updates == 1, "idle grid touch must preserve the native device");
    grid_mouse(true, queued_press.y);
    grid_frame();
    grid_mouse(true, 0.7f);
    grid_frame();
    grid_mouse(false, 0.0f);
    grid_frame();
    check(grid_starts == 1 && grid_moves == 1 && grid_releases == 1 && releases == cards_before,
          "one drag must move the grid without selecting a card");
    grid_mouse(true, queued_press.y);
    grid_frame();
    grid_mouse(false, 0.0f);
    grid_frame();
    check(grid_releases == 2 && releases == cards_before + 1,
          "native grid release and short card click must coexist exactly once");

    grid_mouse(true, queued_press.y);
    grid_frame();
    const void *device = nt_lego_pda_touch_device(pad);
    write_pointer(pad + 0x68, NULL);
    // The guest can omit the grid trigger altogether while the device is unavailable.
    nt_lego_pda_update_characters(shop, 0.016f);
    write_pointer(pad + 0x68, device);
    grid_mouse(true, 0.8f);
    grid_frame();
    check(grid_starts == 3 && grid_releases == 3 && !g_lego_grid_contact.list,
          "a lost touch device must release once and discard stale moves after reconnect");
    grid_mouse(false, 0.0f);

    grid_mouse(true, queued_press.y);
    grid_frame();
    nt_lego_pda_cancel();
    grid_mouse(true, queued_press.y);
    grid_frame();
    check(grid_starts == 5 && grid_releases == 4,
          "a new press after focus cancellation must start independently");
    native_touch.count = 1;
    grid_frame();
    check(grid_starts == 6 && grid_releases == 5 && !g_lego_grid_contact.list,
          "a real touch must end synthetic ownership and retain stock capture");
    native_touch.count = 0;
    grid_mouse(true, 0.8f);
    grid_frame();
    check(grid_starts == 6 && grid_releases == 6 && releases == cards_before + 1,
          "real touch release must not revive the synthetic drag or select a card");
    grid_mouse(false, 0.0f);

    grid_mouse(true, queued_press.y);
    grid_frame();
    detach_in_update = true;
    nt_lego_pda_update_characters(shop, 0.016f);
    detach_in_update = false;
    attach_list();
    grid_frame();
    grid_mouse(true, 0.8f);
    grid_frame();
    check(grid_starts == 7 && grid_releases == 6 && !g_lego_grid_contact.list,
          "a replacement list must not receive the old list's contact or release");
    grid_mouse(false, 0.0f);

    grid_mouse(true, queued_press.y);
    grid_mouse(false, 0.0f);
    native_touch.count = 1;
    grid_frame();
    check(releases == cards_before + 1,
          "a separate native contact must take priority over a complete queued mouse tap");
    native_touch.count = 0;
    grid_frame();

    grid_mouse(true, queued_press.y);
    grid_mouse(false, 0.0f);
    native_touch = queued_press;
    native_touch.x -= 0.5f / 1280.0f;
    native_touch.y -= 0.25f / 720.0f;
    grid_frame();
    check(releases == cards_before + 2, "the mouse contact mirrored by native HID must still select one card");
    native_touch.count = 0;
    grid_frame();

    grid_mouse(true, queued_press.y);
    grid_frame();
    const unsigned starts_before_pad = grid_starts;
    const unsigned releases_before_pad = grid_releases;
    pad[0] = 1;
    nt_lego_pda_update_characters(shop, 0.016f);
    check(grid_releases == releases_before_pad + 1 && !g_lego_grid_contact.list,
          "pad navigation must release the active list even when the guest skips its trigger");
    pad[0] = 0;
    grid_frame();
    grid_mouse(true, 0.8f);
    grid_frame();
    check(grid_starts == starts_before_pad && grid_releases == releases_before_pad + 1,
          "pad navigation must cancel a held drag even when the guest skips its trigger");
    grid_mouse(false, 0.0f);
    puts("LEGO PDA drag: list tracking, one short click, device loss, focus, native touch and list replacement");
}

static void test_wheel(void) {
    queue_click();
    g_lego_wheel_bound = true;
    g_lego_wheel_card_vtable = wheel_card_vtable;
    g_lego_wheel_update = update_wheel;
    g_lego_wheel_card_press = press_wheel_card;
    g_lego_wheel_locked = wheel_is_locked;
    wheel[0xb8] = 1;
    write_u32(hud + 0x14ac, 7);
    write_pointer(wheel + 0x98, hud);
    write_pointer(wheel + 0xc0, selector);
    write_pointer(wheel_card, wheel_card_vtable);
    write_pointer(wheel_card + 0x280, wheel + 0x38);
    wheel_card[0x2a0] = 3;
    write_pointer(wheel + 0x40 + 3 * sizeof(void *), wheel_card);
    hit = wheel_card;

    nt_lego_pda_update_characters(shop, 0.016f);
    check(!g_lego_pda.pending, "a queued grid click survived entry into the wheel");
    nt_lego_pda_update_wheel(wheel, 0.016f);
    queue_click();
    nt_lego_pda_update_characters(shop, 0.016f);
    check(g_lego_pda.pending, "inactive grid cleared a live wheel click");
    write_u32(wheel + 0xd4, 1);
    nt_lego_pda_update_wheel(wheel, 0.016f);
    write_u32(wheel + 0xd4, 0);
    check(g_lego_pda.pending && wheel_releases == 0, "second player consumed the first player's click");
    nt_lego_pda_update_wheel(wheel, 0.016f);
    check(nt_lego_pda_wheel_index(selector) == 3 && wheel_presses == 1 && wheel_releases == 1,
          "coordinate click did not deliver press and release for the expected wheel card");

    queue_click();
    nt_lego_pda_update_wheel(wheel, 0.016f);
    check(wheel_presses == 2 && wheel_releases == 2,
          "click on an already highlighted wheel card must still deliver one native release");
    queue_click();
    gamepad_selection = 4;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    gamepad_selection = -1;
    check(nt_lego_pda_wheel_index(selector) == 4 && wheel_presses == 2 && wheel_releases == 2,
          "mouse overrode a stock controller selection");
    nt_lego_pda_update_wheel(wheel, 0.016f);

    queue_click();
    wheel_locked = true;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    wheel_locked = false;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    queue_click();
    wheel[0xd2] = 1;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    wheel[0xd2] = 0;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    queue_click();
    write_pointer(wheel + 0x40 + 3 * sizeof(void *), NULL);
    nt_lego_pda_update_wheel(wheel, 0.016f);
    write_pointer(wheel + 0x40 + 3 * sizeof(void *), wheel_card);
    queue_click();
    wheel_card_usable = false;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    wheel_card_usable = true;
    queue_click();
    cancel_in_hit = true;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    cancel_in_hit = false;
    queue_click();
    change_wheel_mode = true;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    change_wheel_mode = false;
    write_u32(hud + 0x14ac, 7);
    nt_lego_pda_update_wheel(wheel, 0.016f);
    check(wheel_presses == 2 && wheel_releases == 2 && presses == 3 && releases == 1,
          "blocked, stale or cancelled wheel target caused selection or a button event");

    queue_click();
    cancel_on_press = true;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    cancel_on_press = false;
    check(wheel_presses == 3 && wheel_releases == 2, "cancellation during the native press delivered a stale wheel release");

    queue_click();
    pad_state = NULL;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    check(g_lego_pda.pending, "a temporarily missing wheel device consumed the click");
    nt_lego_pda_cancel();
    pad_state = pad;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    check(wheel_releases == 2, "focus loss with a missing wheel device left a deferred click");
    queue_click();
    pad_state = NULL;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    now += 121000000;
    pad_state = pad;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    check(wheel_releases == 2 && !g_lego_pda.pending, "expired wheel click survived the device gap");

    queue_click();
    gamepad_selection = 5;
    pad_state = NULL;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    gamepad_selection = -1;
    pad_state = pad;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    check(nt_lego_pda_wheel_index(selector) == 5 && wheel_presses == 3 && wheel_releases == 2,
          "queued mouse click overrode a controller selection after the touch device returned");

    queue_click();
    pad_state = NULL;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    pad_state = pad;
    nt_lego_pda_update_wheel(wheel, 0.016f);
    check(nt_lego_pda_wheel_index(selector) == 3 && wheel_presses == 4 && wheel_releases == 3,
          "temporary wheel device loss without a controller action discarded a valid click");

    puts("LEGO PDA wheel: native press and release, pad priority, owner and transition checks");
}

static uint8_t map_manipulator[0x718], other_map[0x718];
static uint8_t *const map_trigger = map_manipulator + 0x2b8;
static uint8_t *const other_map_trigger = other_map + 0x2b8;
static void *map_stock_targets;
static unsigned map_stock_updates, map_starts, map_moves, map_releases, map_cancelled;
static unsigned map_expected_stock_count, map_zoom_steps;
static int map_zoom_level;
static bool map_close_on_update, map_axis_changes_on_update;

static void set_map_targets(void *trigger, void *targets) {
    check(trigger == map_trigger, "map target list must belong to P1");
    write_pointer(map_trigger + 0x108, targets);
}

static void clear_map_target(void *trigger) {
    check(trigger == map_trigger, "map capture must belong to P1");
    write_pointer(map_trigger + 0x110, NULL);
}

static void map_release(void *owner, const void *touch) {
    check(owner == map_manipulator && touch == map_trigger + 0x120,
          "map cancellation used another owner's touch");
    ++map_cancelled;
}

static void map_update_touch(void *touch, void *device_pad, float dt) {
    check(touch == map_trigger + 0x120, "map converter used another owner's touch");
    if (device_pad) update_touch(touch, device_pad, dt);
    else memset(touch, 0, sizeof(TestTouch));
}

static float map_last_y, map_pan_y;

static void map_update_trigger(void *trigger, void *touch, float dt) {
    const void *targets = nt_lego_pda_pointer(trigger, 0x108);
    const void *entries = nt_lego_pda_pointer(targets, 0);
    uint32_t capacity_and_count[2];
    check(trigger == map_trigger && touch == map_trigger + 0x120 && dt == 0.016f,
          "map must pass the native owner's trigger and elapsed time");
    check(entries && nt_lego_pda_pointer(entries, 0) == map_manipulator + 0x18,
          "map trigger must see only its native touch target");
    memcpy(capacity_and_count, (const uint8_t *)targets + sizeof(void *), sizeof capacity_and_count);
    check(capacity_and_count[0] == 1 && capacity_and_count[1] == 1, "map target list ABI changed");
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    const bool captured = nt_lego_pda_pointer(trigger, 0x110) != NULL;
    if (packet.went_down && packet.y < 0.75f) {
        write_pointer(map_trigger + 0x110, map_manipulator + 0x18);
        map_last_y = packet.y;
        ++map_starts;
    } else if (packet.down && captured && packet.y != map_last_y) {
        map_pan_y += packet.y - map_last_y;
        map_last_y = packet.y;
        ++map_moves;
    } else if (packet.went_up && captured) {
        ++map_releases;
        map_trigger[0x161] = 1;
    } else if (!packet.down) {
        map_trigger[0x161] = 0;
    }
}

static void map_update_stock(void *owner, float dt) {
    check(dt == 0.016f && (owner == map_manipulator || owner == other_map),
          "stock map update lost its receiver or time");
    check(nt_lego_pda_pointer((uint8_t *)owner + 0x2b8, 0x108) == map_stock_targets,
          "borrowed target list escaped to the stock map update");
    if (owner == map_manipulator && map_close_on_update) player_manager[0xf5c] = 0;
    if (owner == map_manipulator && map_axis_changes_on_update) pad[0x59] = 141;
    ++map_stock_updates;
}

static void map_frame_for(void *map) {
    now += 16000000;
    map_expected_stock_count = map_stock_updates + 1;
    nt_lego_pda_update_map(map, 0.016f);
}

static void map_frame(void) { map_frame_for(map_manipulator); }

static void test_map_pointer(void) {
    nt_lego_pda_cancel();
    native_touch.count = 0;
    g_lego_map_update = map_update_stock;
    g_lego_map_release = map_release;
    g_lego_pda_set_targets = set_map_targets;
    g_lego_pda_update_trigger = map_update_trigger;
    g_lego_grid_clear_target = clear_map_target;
    g_lego_touch_update = map_update_touch;
    write_pointer(player_manager + 0x370, map_manipulator);
    write_pointer(map_manipulator + 0x710, map_manipulator);
    player_manager[0xed8] = player_manager[0xf5c] = 1;
    map_manipulator[0x438] = map_manipulator[0x439] = map_manipulator[0x43b] = 1;
    pad[0x59] = pad[0x5a] = pad[0x5b] = 128;

    map_frame();
    grid_mouse(true, 0.25f);
    nt_lego_pda_update_map(other_map, 0.016f);
    map_frame();
    grid_mouse(true, 0.5f);
    map_frame();
    grid_mouse(false, 0.0f);
    map_frame();
    check(map_trigger[0x161], "map stopped ticking before its deferred tap resolved");
    map_frame();
    check(map_starts == 1 && map_moves == 1 && map_releases == 1 && map_stock_updates == 6 &&
          !g_lego_maps[0].capture && !nt_lego_pda_pointer(map_trigger, 0x110),
          "map did not deliver press, movement and release through its own trigger");

    const unsigned starts_before_fast = map_starts, moves_before_fast = map_moves;
    const unsigned releases_before_fast = map_releases;
    const float pan_before_fast = map_pan_y;
    grid_mouse(true, 0.25f);
    grid_mouse(true, 0.5f);
    grid_mouse(true, 0.25f);
    grid_mouse(false, 0.0f);
    map_frame();
    map_frame();
    map_frame();
    map_frame();
    map_frame();
    check(map_starts == starts_before_fast + 1 && map_moves == moves_before_fast + 2 &&
          map_releases == releases_before_fast + 1 && !g_lego_maps[0].capture && map_pan_y == pan_before_fast,
          "sub-frame round-trip motion became a click or left the map displaced");

    grid_mouse(true, 0.25f);
    map_frame();
    grid_mouse(true, 0.5f);
    grid_mouse(false, 0.0f);
    grid_mouse(true, 0.25f);
    map_frame();
    grid_mouse(true, 0.5f);
    map_frame();
    grid_mouse(true, 0.25f);
    map_frame();
    grid_mouse(false, 0.0f);
    check(map_starts == starts_before_fast + 2 && map_moves == moves_before_fast + 3 &&
          map_releases == releases_before_fast + 2 && !g_lego_maps[0].capture,
          "the second press extended a drag already waiting for release");

    grid_mouse(true, 0.25f);
    grid_mouse(true, 0.5f);
    grid_mouse(false, 0.0f);
    nt_lego_pda_cancel();
    map_frame();
    check(map_starts == starts_before_fast + 2 && map_moves == moves_before_fast + 3 &&
          map_releases == releases_before_fast + 2 && !g_lego_maps[0].capture,
          "focus loss replayed a sub-frame drag");
    map_starts = starts_before_fast;
    map_moves = moves_before_fast;
    map_releases = releases_before_fast;

    grid_mouse(true, 0.9f);
    map_frame();
    grid_mouse(false, 0.0f);
    map_frame();
    check(map_starts == 1 && map_releases == 1, "an off-map click bypassed the native hit test");

    grid_mouse(true, 0.25f);
    map_frame();
    player_manager[0xf5d] = 1;
    map_frame();
    player_manager[0xf5d] = 0;
    grid_mouse(true, 0.5f);
    map_frame();
    grid_mouse(false, 0.0f);
    map_frame();
    check(map_starts == 2 && map_cancelled == 1 && map_releases == 1 && !g_lego_maps[0].capture,
          "closing the map left a stale click or drag");

    grid_mouse(true, 0.25f);
    map_frame();
    nt_lego_pda_cancel();
    map_frame();
    check(map_starts == 3 && map_cancelled == 2 && map_releases == 1,
          "focus loss turned a map gesture into a click");

    map_frame();
    grid_mouse(true, 0.25f);
    map_frame();
    pad[0x59] = 141;
    map_frame();
    pad[0x59] = 140;
    grid_mouse(false, 0.0f);
    map_frame();
    check(map_starts == 4 && map_cancelled == 3 && map_releases == 1,
          "the right stick could not take over map zoom");

    grid_mouse(true, 0.25f);
    native_touch = (NtLegoPdaSample){.count = 1, .x = queued_press.x, .y = 0.25f};
    map_frame();
    native_touch.y = 0.9f;
    map_frame();
    native_touch.count = 0;
    grid_mouse(false, 0.0f);
    map_frame();
    check(map_starts == 5 && map_cancelled == 4 && map_releases == 1,
          "the map discarded its mirrored mouse or retained it over a real touch");

    map_stock_targets = &map_stock_targets;
    set_map_targets(map_trigger, map_stock_targets);
    map_frame();
    check(nt_lego_pda_pointer(map_trigger, 0x108) == map_stock_targets && map_starts == 5,
          "the pointer adapter replaced a stock map target list");
    puts("LEGO PDA map: stock target, press/move/release, deferred tap, P1, focus, pad and HID");
}

static void map_adjust_zoom(void *owner, int direction) {
    check(owner == map_manipulator && (direction == 1 || direction == -1) &&
          map_stock_updates == map_expected_stock_count, "map zoom escaped its owner or stock update order");
    ++map_zoom_steps;
    map_zoom_level += direction;
}

static void *map_wheel_target(const void *targets, const void *touch) {
    check(targets == manager + 0x18d8, "wheel must use the stock root list");
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    return packet.down && packet.x < 0.5f ? map_manipulator + 0x18 : NULL;
}

static bool test_map_scroll(double notches) {
    if (!nt_lego_map_scroll_at(0.25f, 0.25f, notches)) return false;
    void *(*previous_hit)(const void *, const void *) = g_lego_pda_find_target;
    void (*previous_update)(void *, void *, float) = g_lego_touch_update;
    g_lego_pda_find_target = map_wheel_target;
    g_lego_touch_update = update_touch;
    const uint8_t *maps[NT_LEGO_LOCAL_PLAYERS] = {map_manipulator};
    nt_lego_pda_resolve_map_scroll(manager, manager + 0x18d8, maps, 0.016f);
    g_lego_pda_find_target = previous_hit;
    g_lego_touch_update = previous_update;
    return true;
}

static void test_map_wheel(void) {
    nt_lego_pda_cancel();
    map_stock_targets = NULL;
    set_map_targets(map_trigger, NULL);
    g_lego_map_adjust_zoom = map_adjust_zoom;
    map_manipulator[0x43c] = 1;
    check(!test_map_scroll(1), "map wheel was accepted before an active update");
    map_frame();
    check(test_map_scroll(0.25), "map rejected precise scroll");
    map_frame();
    check(map_zoom_steps == 0, "a partial notch zoomed the map");
    check(test_map_scroll(0.75), "map dropped the rest of a precise scroll");
    map_frame();
    check(map_zoom_steps == 1 && map_zoom_level == 1, "one full notch did not increase stock zoom");
    map_frame();
    check(map_zoom_steps == 1, "the same notch applied twice");

    check(test_map_scroll(-100), "map rejected reverse wheel");
    for (unsigned n = 0; n < 3; ++n) {
        map_frame();
        check(map_zoom_steps == n + 2, "large scroll was not limited to one step per frame");
    }
    map_frame();
    check(map_zoom_steps == 4 && map_zoom_level == -2, "reverse wheel exceeded the queued magnitude");

    check(test_map_scroll(1), "could not stage analog-priority control");
    pad[0x59] = 141;
    map_frame();
    check(!test_map_scroll(1), "map wheel took over an active analog axis");
    pad[0x59] = 115;
    map_frame();
    check(map_zoom_steps == 4 && test_map_scroll(1), "map retained old wheel or misread neutral");
    map_axis_changes_on_update = true;
    map_frame();
    check(map_zoom_steps == 4 && !test_map_scroll(1), "wheel ignored the analog axis activated by stock");
    map_axis_changes_on_update = false;
    pad[0x59] = 128;
    map_frame();
    check(test_map_scroll(1), "map did not recover when the native axis cleared");

    grid_mouse(true, 0.25f);
    map_frame();
    check(!test_map_scroll(1), "wheel took over a captured map gesture");
    grid_mouse(false, 0.0f);
    map_frame();
    check(map_zoom_steps == 4, "wheel competed with the map release");
    map_frame();
    map_frame();
    check(test_map_scroll(1), "map did not accept a new wheel after release");
    map_trigger[0x161] = 1;
    map_frame();
    check(map_zoom_steps == 4 && !test_map_scroll(1), "wheel interrupted the stock tap series");
    map_trigger[0x161] = 0;
    map_frame();

    check(test_map_scroll(1), "could not stage demo-priority control");
    map_manipulator[0x43f] = 1;
    map_frame();
    check(map_zoom_steps == 4 && !test_map_scroll(1), "wheel zoomed during the stock demo");
    map_manipulator[0x43f] = 0;
    map_manipulator[0x43b] = 0;
    map_frame();
    check(test_map_scroll(1), "wheel depended on panning permission");
    map_frame();
    check(map_zoom_steps == 5 && map_zoom_level == -1, "disabled panning blocked enabled zoom");
    map_manipulator[0x43b] = 1;

    check(test_map_scroll(1), "could not stage map close during native update");
    map_close_on_update = true;
    map_frame();
    check(map_zoom_steps == 5 && !test_map_scroll(1), "wheel zoomed after stock closed the map");
    map_close_on_update = false;
    player_manager[0xf5c] = 1;
    map_frame();
    check(test_map_scroll(1), "could not stage map focus control");
    nt_lego_pda_cancel();
    map_frame();
    check(map_zoom_steps == 5, "wheel survived focus loss");
    check(test_map_scroll(1), "could not stage map stale event control");
    now += 130000000;
    map_frame();
    check(map_zoom_steps == 5, "wheel survived a long stall");
    map_manipulator[0x43c] = 0;
    map_frame();
    check(!test_map_scroll(1), "wheel ignored the native map zoom permission");
    puts("LEGO PDA map zoom: discrete levels, analog and touch priority, demo, close and focus gating");
}

static uint8_t scanner_storage[0x8e8];
static uint8_t scanner_storage2[0x8e8];
static uint8_t *const scanner_hud = scanner_storage + 0x5a0;
static uint8_t *const scanner_hud2 = scanner_storage2 + 0x5a0;
static uint8_t player_manager2[0x15e8 + sizeof(void *)];
static uint8_t *const scanner_trigger = manager + 0x1758;
static uint8_t *const scanner_stock_list = manager + 0x18d8;
static unsigned scanner_updates, scanner_actions, scanner_closes, scanner_cancelled;
static unsigned scanner_actions2, scanner_closes2;
static const void *scanner_last_pad;
static bool scanner_cancel_during_tap;

static void scanner_stock_update(void *system, void *level, float dt) {
    check(system == pda_system && level == player_manager && dt == 0.016f,
          "scanner must preserve the stock PDA update and original arguments");
    check(nt_lego_pda_pointer(scanner_trigger, 0x108) == scanner_stock_list,
          "scanner changed the stock list before the game update");
    ++scanner_updates;
}

static void scanner_set_list(void *trigger, void *list) {
    check(trigger == scanner_trigger, "scanner must use the root trigger");
    write_pointer(scanner_trigger + 0x108, list);
}

static void scanner_clear_target(void *trigger) {
    check(trigger == scanner_trigger, "scanner must clear only its root capture");
    write_pointer(scanner_trigger + 0x110, NULL);
}

static void scanner_touch(void *touch, void *device_pad, float dt) {
    if (touch == scanner_trigger + 0x120) scanner_last_pad = device_pad;
    else check(device_pad != NULL, "scanner hit-test must have a pad to build the contact");
    if (device_pad) update_touch(touch, device_pad, dt);
    else memset(touch, 0, sizeof(TestTouch));
}

static void scanner_release(void *trigger, const void *touch) {
    uint8_t *button = nt_lego_pda_pointer(trigger, 0x110);
    check(trigger == scanner_trigger && touch == scanner_trigger + 0x120 &&
          (nt_lego_pda_scanner_button(scanner_hud, button) || nt_lego_pda_scanner_button(scanner_hud2, button)),
          "scanner released a different target");
    if (button == scanner_hud + 0x190 || button == scanner_hud2 + 0x190)
        button[0x71] &= (uint8_t)~2u;
    ++scanner_cancelled;
}

static void *scanner_find_target(const void *targets, const void *touch) {
    const NtLegoTouchTargets *root = targets;
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    check(targets == scanner_stock_list && packet.went_down, "scanner must hit-test the stock list with its press");
    if (packet.y >= 0.75f) return NULL;
    for (uint32_t i = root->count; i > 0; --i) {
        uint8_t *hud = root->targets[i - 1];
        if (hud == scanner_hud2 && packet.x < 0.5f) continue;
        if ((hud == scanner_hud && scanner_ready) || (hud == scanner_hud2 && scanner_ready_p2))
            return hud + (packet.y < 0.5f ? 0x190 : 0x208);
    }
    return NULL;
}

static void scanner_update_trigger(void *trigger, void *touch, float dt) {
    check(trigger == scanner_trigger && touch == scanner_trigger + 0x120 && dt == 0.016f,
          "scanner received a foreign touch frame");
    const NtLegoTouchTargets *borrowed = nt_lego_pda_pointer(trigger, 0x108);
    check(borrowed && borrowed->capacity == 1 && borrowed->count == 1,
          "scanner dispatched to the map, another player, or an unrelated target");
    uint8_t *hud = borrowed->targets[0];
    check(hud == scanner_hud || hud == scanner_hud2, "scanner dispatched to a non-scanner target");
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    uint8_t *target = nt_lego_pda_pointer(trigger, 0x110);
    if (packet.went_down && packet.y < 0.75f) {
        target = hud + (packet.y < 0.5f ? 0x190 : 0x208);
        write_pointer(scanner_trigger + 0x110, target);
        if (target == hud + 0x190) {
            target[0x71] |= 2;
            if (hud == scanner_hud) ++scanner_actions;
            else ++scanner_actions2;
        }
    } else if (packet.went_up && target) {
        check(nt_lego_pda_scanner_button(hud, target), "release moved to another HUD");
        if (target == hud + 0x190) target[0x71] &= (uint8_t)~2u;
        if (target == hud + 0x208) {
            target[0x80] = 1; // Stock OnTap fires during release, before the HUD tick.
            scanner_trigger[0x161] = 1;
            if (scanner_cancel_during_tap) nt_lego_pda_cancel();
        }
    } else if (!packet.down && scanner_trigger[0x161]) {
        scanner_trigger[0x161] = 0;
    }
}

static void scanner_frame(void) {
    now += 16000000;
    nt_lego_pda_update_scanner(pda_system, player_manager, 0.016f);
    if (scanner_hud[0x208 + 0x80]) ++scanner_closes;
    scanner_hud[0x208 + 0x80] = 0;
    if (scanner_hud2[0x208 + 0x80]) ++scanner_closes2;
    scanner_hud2[0x208 + 0x80] = 0;
    check(nt_lego_pda_pointer(scanner_trigger, 0x108) == scanner_stock_list,
          "temporary scanner target escaped the frame");
}

static void test_mouse_view_handoff(void) {
    nt_lego_pda_cancel();
    const uint64_t epoch = atomic_load(&g_lego_pda_cancel_epoch);
    g_lego_maps[0].input = (NtLegoPdaInput){.thumbnail = map_manipulator, .observed_ns = now};
    g_lego_scanner_pointer = (NtLegoPdaInput){0};
    grid_mouse(true, 0.6f);
    check(g_lego_maps[0].input.pointer.count == 1, "map must own the physical press");

    // Both views can still have a recent observation between guest updates.
    g_lego_scanner_pointer = (NtLegoPdaInput){.thumbnail = scanner_hud, .observed_ns = now};
    grid_mouse(true, 0.25f);
    check(!g_lego_scanner_pointer.pointer.count && !g_lego_scanner_pointer.pending,
          "a held map press became a fresh scanner press");
    check(!g_lego_maps[0].input.pointer.count && !g_lego_maps[0].input.pending &&
          atomic_load(&g_lego_pda_cancel_epoch) != epoch,
          "a panel change did not invalidate the original press");
    grid_mouse(true, 0.25f);
    check(!g_lego_scanner_pointer.pointer.count, "continued drag bypassed the panel change");
    grid_mouse(false, 0.0f);
    grid_mouse(true, 0.25f);
    check(g_lego_scanner_pointer.pointer.count == 1, "the next physical press must reach the scanner");
    grid_mouse(false, 0.0f);
    nt_lego_pda_cancel();

    g_lego_pda = (NtLegoPdaInput){.thumbnail = list, .observed_ns = now, .click_only = true};
    g_lego_maps[0].input = (NtLegoPdaInput){0};
    g_lego_scanner_pointer = (NtLegoPdaInput){0};
    grid_mouse(true, 0.25f);
    check(g_lego_pda.pointer.count == 1, "grid must own its press before a view opens");
    g_lego_maps[0].input = (NtLegoPdaInput){.thumbnail = map_manipulator, .observed_ns = now};
    grid_mouse(false, 0.0f);
    check(!g_lego_pda.pointer.count && !g_lego_pda.pending && !g_lego_maps[0].input.pending,
          "release after a grid-to-map change left an old click");
    grid_mouse(true, 0.6f);
    check(g_lego_maps[0].input.pointer.count == 1, "the next physical press must reach the map");
    grid_mouse(false, 0.0f);
    nt_lego_pda_cancel();
    puts("LEGO PDA: a physical press cannot move from one open panel to another");
}

static void test_released_click_after_grid_close(void) {
    nt_lego_pda_cancel();
    g_lego_touch_update = update_touch;
    g_lego_pda = (NtLegoPdaInput){.thumbnail = list, .observed_ns = now, .click_only = true};
    const unsigned before = presses;
    shop[0x3a0] = 1;
    queue_click();
    check(!g_lego_pda.pointer.count, "the queued click must already be released");

    close_in_update = true;
    nt_lego_pda_update_characters(shop, 0.016f);
    close_in_update = false;
    check(!g_lego_pda.pending && presses == before, "stock closure dispatched a queued click");

    g_lego_maps[0].input = (NtLegoPdaInput){.thumbnail = map_manipulator, .observed_ns = now};
    shop[0x3a0] = 1;
    nt_lego_pda_update_characters(shop, 0.016f);
    check(presses == before && !g_lego_maps[0].input.pending,
          "reopening the same list or observing the map replayed a closed grid click");
    puts("LEGO PDA: an already-released click is discarded when the stock shop closes");
}

static void test_scanner_pointer(void) {
    g_lego_pda_find_target = scanner_find_target;
    g_lego_pda_update_trigger = scanner_update_trigger;
    g_lego_pda_set_targets = scanner_set_list;
    g_lego_pda_release_target = scanner_release;
    g_lego_grid_clear_target = scanner_clear_target;
    g_lego_pda_level_update = scanner_stock_update;
    g_lego_touch_update = scanner_touch;
    void *targets[] = {map_manipulator + 0x18, scanner_hud, other_map};
    NtLegoTouchTargets registered = {targets, 3, 3};
    memcpy(scanner_stock_list, &registered, sizeof registered);
    scanner_set_list(scanner_trigger, scanner_stock_list);
    write_pointer(player_manager + 0x15e0, scanner_storage);
    write_pointer(scanner_hud + 0x40, scanner_hud);
    scanner_hud[8] = 6;
    scanner_ready = true;
    native_touch.count = 0;
    scanner_hud[0x190 + 0x71] = 1; // Existing gamepad state remains owned by the game.

    scanner_frame();
    grid_mouse(true, 0.25f);
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_actions == 1 && scanner_hud[0x190 + 0x71] == 3, "scanner lost a short left click");
    scanner_frame();
    check(scanner_hud[0x190 + 0x71] == 1 && !g_lego_scanner_capture.manager,
          "scanner normal release lost gamepad input or left a touch capture");

    grid_mouse(true, 0.6f);
    scanner_frame();
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_closes == 1, "scanner did not dispatch Close on the native tap frame");
    scanner_frame();
    check(scanner_closes == 1 && !g_lego_scanner_capture.manager, "scanner repeated Close after release");

    grid_mouse(true, 0.6f);
    scanner_frame();
    grid_mouse(false, 0.0f);
    nt_lego_pda_cancel();
    scanner_frame();
    check(scanner_closes == 1 && scanner_cancelled == 1 && !scanner_trigger[0x161],
          "focus loss activated the queued Close release");

    scanner_frame();
    grid_mouse(true, 0.25f);
    scanner_frame();
    scanner_ready = false;
    scanner_frame();
    scanner_ready = true;
    grid_mouse(true, 0.25f);
    scanner_frame();
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_actions == 2 && scanner_cancelled == 2 && scanner_hud[0x190 + 0x71] == 1,
          "scanner phase change leaked a held click into the next phase");

    grid_mouse(true, 0.6f);
    scanner_frame();
    write_pointer(player_manager + 0x15e0, NULL);
    scanner_frame();
    check(scanner_cancelled == 2 && !g_lego_scanner_capture.manager &&
          !nt_lego_pda_pointer(scanner_trigger, 0x110), "scanner replacement released a stale target");
    grid_mouse(false, 0.0f);
    write_pointer(player_manager + 0x15e0, scanner_storage);
    targets[1] = other_map;
    scanner_frame();
    grid_mouse(true, 0.25f);
    scanner_frame();
    check(scanner_actions == 2 && scanner_closes == 1 && scanner_updates == 17,
          "unregistered scanner received input or bypassed stock processing");

    grid_mouse(false, 0.0f);
    targets[1] = scanner_hud;
    scanner_frame();
    grid_mouse(true, 0.6f);
    native_touch = (NtLegoPdaSample){.count = 1, .x = queued_press.x, .y = 0.6f};
    scanner_frame();
    check(nt_lego_pda_pointer(scanner_trigger, 0x110) == scanner_hud + 0x208,
          "scanner rejected the matching HID sample");
    native_touch.y = 0.2f;
    scanner_frame();
    native_touch.count = 0;
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_cancelled == 3 && scanner_closes == 1, "an independent touch completed the mouse gesture");

    grid_mouse(true, 0.6f);
    scanner_frame();
    scanner_clear_target(scanner_trigger); // The game invalidated its root capture.
    scanner_frame();
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_cancelled == 3 && scanner_closes == 1 && !g_lego_scanner_capture.manager,
          "scanner reused a capture cleared by the game");

    grid_mouse(true, 0.6f);
    scanner_frame();
    grid_mouse(false, 0.0f);
    scanner_cancel_during_tap = true;
    scanner_frame();
    scanner_cancel_during_tap = false;
    check(scanner_cancelled == 4 && scanner_closes == 1 && !g_lego_scanner_capture.manager,
          "focus loss during native dispatch leaked the freshly set Close flag into the HUD");
    puts("LEGO PDA scanner: scoped root target, native action/close, gamepad, phase and focus cancellation");
}

static void test_scanner_split_pointer(void) {
    nt_lego_pda_cancel();
    player_manager[0xf5c] = 0;
    void *targets[] = {scanner_hud, other_map, scanner_hud2};
    const NtLegoTouchTargets registered = {targets, 3, 3};
    memcpy(scanner_stock_list, &registered, sizeof registered);
    write_pointer(manager + 0x1730, player_manager2);
    write_pointer(player_manager2 + 0x15e0, scanner_storage2);
    write_pointer(scanner_hud2 + 0x40, scanner_hud2);
    write_u32(scanner_hud2 + 0x58, 1);
    scanner_hud2[8] = 6;
    player2[0x2f0] = 1;
    pad2_state = pad2;
    write_pointer(pad2 + 0x68, pad2);
    scanner_ready_p2 = true;
    const unsigned p1_actions = scanner_actions;
    memset(pointer_prompts, 0, sizeof pointer_prompts);

    scanner_frame();
    queued_press.x = 0.75f;
    grid_mouse(true, 0.25f);
    check(!pointer_prompts[0] && !pointer_prompts[1], "queuing a click changed a player's prompt before use");
    scanner_frame();
    check(scanner_actions2 == 1 && scanner_actions == p1_actions && scanner_last_pad == pad2,
          "native overlapping target priority must choose only P2 and its pad");
    check(!pointer_prompts[0] && pointer_prompts[1] == 1, "P2 click changed the wrong prompt");
    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    scanner_frame();
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_actions2 == 1 && scanner_actions == p1_actions && !g_lego_scanner_capture.manager &&
          !(scanner_hud2[0x190 + 0x71] & 2), "crossing the divider transferred a held press or its release");

    grid_mouse(true, 0.25f);
    grid_mouse(false, 0.0f);
    scanner_frame();
    scanner_frame();
    check(scanner_actions == p1_actions + 1 && scanner_actions2 == 1 && scanner_last_pad == pad,
          "P2 support removed P1's original mouse action");
    check(pointer_prompts[0] == 1, "a valid P1 click did not restore its keyboard prompt");

    const unsigned p2_prompts = pointer_prompts[1];
    queued_press.x = 0.75f;
    grid_mouse(true, 0.9f);
    scanner_frame();
    grid_mouse(true, 0.25f);
    scanner_frame();
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_actions2 == 1, "a press outside the scanner acquired a target while dragging");
    check(pointer_prompts[0] == 1 && pointer_prompts[1] == p2_prompts,
          "a missed click changed one of the players' prompts");

    grid_mouse(true, 0.6f);
    scanner_frame();
    check(nt_lego_pda_pointer(scanner_trigger, 0x110) == scanner_hud2 + 0x208,
          "P2 close target was not captured");
    native_touch2 = (NtLegoPdaSample){.count = 1, .x = 0.125f, .y = 0.25f};
    scanner_frame();
    native_touch2.count = 0;
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_closes2 == 0 && !g_lego_scanner_capture.manager,
          "an independent P2 touch completed the mouse close");

    grid_mouse(true, 0.6f);
    scanner_frame();
    pad2_state = NULL;
    scanner_frame();
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_closes2 == 0 && !g_lego_scanner_capture.manager,
          "losing P2's pad completed a held close through P1's pad");

    grid_mouse(true, 0.6f);
    grid_mouse(false, 0.0f);
    scanner_frame();
    scanner_frame();
    check(scanner_closes2 == 0, "a P2 hit used a pad belonging to P1");
    pad2_state = pad2;

    pad_state = NULL;
    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    grid_mouse(false, 0.0f);
    scanner_frame();
    scanner_frame();
    check(scanner_actions == p1_actions + 1, "a P1 hit used a pad belonging to P2");
    pad_state = pad;

    queued_press.x = 0.75f;
    grid_mouse(true, 0.6f);
    grid_mouse(false, 0.0f);
    scanner_frame();
    scanner_frame();
    check(scanner_closes2 == 1 && scanner_last_pad == pad2, "the restored P2 pad did not accept a new close");

    grid_mouse(true, 0.6f);
    scanner_frame();
    scanner_ready_p2 = false;
    scanner_frame();
    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    scanner_frame();
    grid_mouse(false, 0.0f);
    scanner_frame();
    check(scanner_actions == p1_actions + 1 && scanner_closes2 == 1,
          "closing the P2 scanner moved the existing press onto P1");

    scanner_ready = false;
    scanner_ready_p2 = true;
    player_manager[0xf5c] = 1;
    scanner_frame();
    check(g_lego_scanner_pointer.thumbnail == manager && g_lego_scanner_huds[1] == scanner_hud2,
          "an open P1 map hid the P2 scanner from pointer routing");
    player_manager[0xf5c] = 0;
    scanner_frame();
    check(g_lego_scanner_pointer.thumbnail == manager, "P2 scanner did not take over after the map closed");

    write_pointer(manager + 0x1730, NULL);
    g_lego_pda_find_target = find_card;
    puts("LEGO PDA split scanner: stock targeting, stable owner, missed press, independent touch and pad loss");
}

static uint8_t corner_hubs[2][0x964 + sizeof(uint32_t)];
static unsigned corner_clicks[2][2];
static unsigned corner_cancelled;
static unsigned corner_taps;
static bool corner_defer_tap;
static const void *corner_vtable = &corner_vtable;

static void *corner_find_target(const void *targets, const void *touch) {
    check(targets == scanner_stock_list, "photo and call must use the native root hit-test");
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    const unsigned player = packet.x > 0.5f;
    if (packet.y >= 0.5f) return NULL;
    return corner_hubs[player] + (packet.y < 0.25f ? 0x70 : 0x260);
}

static void corner_set_targets(void *trigger, void *target) {
    if (trigger == map_trigger) set_map_targets(trigger, target);
    else scanner_set_list(trigger, target);
}

static void corner_clear_target(void *trigger) {
    if (trigger == map_trigger) clear_map_target(trigger);
    else scanner_clear_target(trigger);
}

static void corner_update_trigger(void *trigger, void *touch, float dt) {
    if (trigger == map_trigger) {
        map_update_trigger(trigger, touch, dt);
        return;
    }
    check(trigger == scanner_trigger && touch == scanner_trigger + 0x120, "button received a foreign touch");
    const NtLegoTouchTargets *borrowed = nt_lego_pda_pointer(trigger, 0x108);
    check(borrowed && borrowed->count == 1, "button update exposed another target");
    uint8_t *button = borrowed->targets[0];
    unsigned player = button == corner_hubs[1] + 0x70 || button == corner_hubs[1] + 0x260;
    unsigned action = button == corner_hubs[player] + 0x260;
    check(button == corner_hubs[player] + (action ? 0x260 : 0x70), "dispatch did not keep its exact button");
    check(scanner_last_pad == (player ? pad2 : pad), "photo or call used another player's pad");
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    if (packet.went_down) {
        write_pointer(scanner_trigger + 0x110, button);
    } else if (packet.down && (packet.x > 0.5f) != player) {
        button[0x1c2] = 1;
    } else if (packet.went_up) {
        check(nt_lego_pda_pointer(trigger, 0x110) == button, "release lost the pressed button");
        if (!button[0x1c2]) ++corner_clicks[player][action];
        if (corner_defer_tap) scanner_trigger[0x161] = 1;
        else scanner_clear_target(trigger);
    } else if (scanner_trigger[0x161] && !packet.down) {
        if (!button[0x1c2]) ++corner_taps;
        button[0x1c2] = 0;
        scanner_trigger[0x161] = 0;
        scanner_clear_target(trigger);
    }
}

static void corner_cancel_release(void *trigger, const void *touch) {
    const uint8_t *button = nt_lego_pda_pointer(trigger, 0x110);
    check(trigger == scanner_trigger && touch == scanner_trigger + 0x120 && button && button[0x1c2],
          "cancellation could call the live button's click action");
    ++corner_cancelled;
}

static void test_photo_and_call_pointer(void) {
    nt_lego_pda_cancel();
    scanner_ready = scanner_ready_p2 = false;
    g_lego_pda_find_target = corner_find_target;
    g_lego_pda_update_trigger = corner_update_trigger;
    g_lego_pda_set_targets = corner_set_targets;
    g_lego_grid_clear_target = corner_clear_target;
    g_lego_pda_release_target = corner_cancel_release;
    g_lego_corner_button_vtable = corner_vtable;
    write_pointer(manager + 0x1730, player_manager2);
    pad_state = pad;
    pad2_state = pad2;
    write_pointer(pad + 0x68, pad);
    write_pointer(pad2 + 0x68, pad2);
    pad[0x59] = pad[0x5a] = pad[0x5b] = 128;
    pad2[0x59] = pad2[0x5a] = pad2[0x5b] = 128;
    void *parents[] = {player_manager + 0xee0 + 0x18, player_manager2 + 0xee0 + 0x18};
    void *children[2][2];
    for (unsigned i = 0; i < 2; ++i) {
        uint8_t *owner = i ? player_manager2 : player_manager;
        owner[0xee0 + 0x38] = 1;
        write_u32(owner + 0xee0 + 0x70, i);
        write_pointer(owner + 0x1170 + 0x28, corner_hubs[i]);
        write_u32(corner_hubs[i] + 0x964, i);
        children[i][0] = corner_hubs[i] + 0x70;
        children[i][1] = corner_hubs[i] + 0x260;
        for (unsigned button = 0; button < 2; ++button) {
            uint8_t *entry = children[i][button];
            write_pointer(entry, corner_vtable);
            entry[0x1bc] = entry[0x1bd] = 1;
        }
        const NtLegoTouchTargets list = {children[i], 2, 2};
        memcpy((uint8_t *)parents[i] + 0x10, &list, sizeof list);
    }
    const NtLegoTouchTargets root = {parents, 2, 2};
    memcpy(scanner_stock_list, &root, sizeof root);
    scanner_set_list(scanner_trigger, scanner_stock_list);
    player_manager[0xf5c] = 0;
    queued_press.x = 0.75f;
    scanner_frame();
    g_lego_pda = (NtLegoPdaInput){.thumbnail = list, .observed_ns = now, .click_only = true};
    grid_mouse(true, 0.125f);
    check(g_lego_pda.pointer.count && !g_lego_scanner_pointer.pointer.count,
          "background buttons stole a click from the foreground costume list");
    grid_mouse(false, 0);
    nt_lego_pda_clear(&g_lego_pda);
    grid_mouse(true, 0.125f);
    scanner_frame();
    check(g_lego_corner_capture.player == 1 && g_lego_corner_capture.button == children[1][0] &&
          !corner_clicks[1][0], "P2 photo must capture on press and activate only on release");
    grid_mouse(false, 0);
    scanner_frame();
    check(corner_clicks[1][0] == 1 && !corner_clicks[0][0], "photo release did not go to P2 exactly once");

    grid_mouse(true, 0.375f);
    scanner_frame();
    queued_press.x = 0.25f;
    grid_mouse(true, 0.375f);
    scanner_frame();
    grid_mouse(false, 0);
    scanner_frame();
    check(!corner_clicks[0][1] && !corner_clicks[1][1] && !((uint8_t *)children[1][1])[0x1c2],
          "a drag from P2 clicked or left its call button cancelled");

    grid_mouse(true, 0.375f);
    scanner_frame();
    nt_lego_pda_cancel();
    scanner_frame();
    check(corner_cancelled == 1 && !corner_clicks[0][1] && !((uint8_t *)children[0][1])[0x1c2],
          "losing focus accepted a call or left the button cancelled");
    grid_mouse(false, 0);

    queued_press.x = 0.75f;
    grid_mouse(true, 0.375f);
    scanner_frame();
    player_manager2[0xee0 + 0x38] = 0;
    scanner_frame();
    queued_press.x = 0.25f;
    grid_mouse(true, 0.375f);
    scanner_frame();
    grid_mouse(false, 0);
    scanner_frame();
    check(corner_cancelled == 1 && !corner_clicks[0][1] && !corner_clicks[1][1] && !g_lego_corner_capture.input,
          "closing MapMenu used a detached child or transferred the held click");
    player_manager2[0xee0 + 0x38] = 1;

    player_manager[0xf5c] = 1;
    write_pointer(player_manager + 0x370, map_manipulator);
    map_manipulator[0x43b] = 0; // A live corner button need not permit map panning.
    const unsigned map_before = map_starts;
    scanner_frame();
    map_frame();
    queued_press.x = 0.25f;
    grid_mouse(true, 0.375f);
    grid_mouse(false, 0);
    map_frame();
    map_frame();
    check(corner_clicks[0][1] == 1 && map_starts == map_before,
          "MapMenu did not give its live call button priority over map panning");

    map_manipulator[0x43b] = 1;
    pad[0x5a] = 150;
    queued_press.x = 0.75f;
    ((uint8_t *)children[1][1])[0x1c2] = 1;
    corner_defer_tap = true;
    grid_mouse(true, 0.375f);
    grid_mouse(false, 0);
    map_frame();
    map_frame();
    check(g_lego_corner_capture.input && scanner_trigger[0x161] && !corner_taps &&
          !((uint8_t *)children[1][1])[0x1c2], "releasing early restored the guest byte before the tap series");
    map_frame();
    check(corner_clicks[1][1] == 1 && map_starts == map_before && ((uint8_t *)children[1][1])[0x1c2],
          "P2's fresh click failed or overwrote the guest's prior drag state");
    check(corner_taps == 1 && !g_lego_corner_capture.input && !scanner_trigger[0x161],
          "native tap series did not finish and release mouse ownership");
    corner_defer_tap = false;
    pad[0x5a] = 128;

    grid_mouse(true, 0.375f);
    map_frame();
    pad2[0x5a] = 150;
    grid_mouse(false, 0);
    map_frame();
    check(corner_cancelled == 2 && corner_clicks[1][1] == 1, "P2's pad failed to cancel its own click");
    pad2[0x5a] = 128;
    map_frame();
    queued_press.x = 0.25f;
    grid_mouse(true, 0.625f);
    map_frame();
    grid_mouse(false, 0);
    map_frame();
    map_frame();
    check(map_starts == map_before + 1 && corner_clicks[0][1] == 1, "map surface lost its original drag path");

    player_manager[0xf5c] = 0;
    write_pointer(manager + 0x1730, NULL);
    memset(scanner_stock_list, 0, sizeof(NtLegoTouchTargets));
    g_lego_pda_find_target = find_card;
    g_lego_corner_button_vtable = NULL;
    puts("LEGO PDA corner buttons: native photo/call, own pad, release, cancellation, foreground priority and map fallback");
}

typedef struct {
    uint8_t *hud, *list, *card, *wheel_card;
    unsigned previews, confirms, wheel_clicks, drags;
} CostumeFixture;
static CostumeFixture costumes[2];
static uint8_t costume_hud2[sizeof hud], costume_screen2[sizeof shop_screen];
static uint8_t costume_list2[0x270 + sizeof(void *)], costume_card2[sizeof card];
static uint8_t costume_wheel_card2[sizeof wheel_card], costume_selector2[sizeof selector];
static const void *costume_last_pad;
static bool costume_select, costume_drag, costume_overlap, costume_close_next;

static void costume_touch(void *touch, void *owner_pad, float dt) {
    (void)dt;
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    const NtLegoPdaSample *sample = owner_pad ? nt_lego_pda_touch(nt_lego_pda_touch_device(owner_pad)) : NULL;
    const bool down = sample && sample->count;
    packet = (TestTouch){down ? sample->x : packet.x, down ? sample->y : packet.y,
                         down, down && !packet.down, !down && packet.down};
    memcpy(touch, &packet, sizeof packet);
    if (owner_pad) costume_last_pad = owner_pad;
}

static void *costume_target(const void *targets, const void *touch) {
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    const unsigned player = packet.x > 0.5f;
    if (targets == scanner_stock_list) {
        uint8_t *owner = costumes[player].hud;
        if (costume_drag) return NULL;
        if (nt_lego_pda_wheel_mode(owner)) return costumes[player].wheel_card;
        return costume_select ? owner + 0x1258 : costumes[player].card;
    }
    for (unsigned i = 0; i < 2; ++i) {
        const CostumeFixture view = costumes[i];
        if (i != player && !costume_overlap) continue;
        if (targets == view.list + 0x230 && costume_drag) return view.list + 0x40;
        if (targets == view.hud + 0x28 && costume_select) return view.hud + 0x1258;
        if (targets == view.hud + 0x198 && !costume_select && !costume_drag) return view.card;
        if (targets == view.hud + 0x7f8 && !costume_drag) return view.wheel_card;
    }
    return NULL;
}

static void costume_press(void *target, const void *touch) {
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    check(target && packet.went_down, "costume press did not enter the native target");
}

static void costume_release(void *target, const void *touch) {
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    check(packet.went_up, "costume release did not end the original contact");
    for (unsigned i = 0; i < 2; ++i) {
        CostumeFixture *view = &costumes[i];
        if (target != view->card && target != view->hud + 0x1258 && target != view->wheel_card) continue;
        check(costume_last_pad == (i ? pad2 : pad), "costume click used the other player's device");
        if (target == view->card) ++view->previews;
        if (target == view->hud + 0x1258) ++view->confirms;
        if (target == view->wheel_card) ++view->wheel_clicks;
        return;
    }
    check(false, "costume click escaped both registered shops");
}

static void costume_grid_update(void *trigger, void *owner_pad, float dt) {
    for (unsigned i = 0; i < 2; ++i) {
        CostumeFixture *view = &costumes[i];
        if (trigger != view->list + 0xb0) continue;
        costume_touch((uint8_t *)trigger + 0x120, owner_pad, dt);
        TestTouch packet;
        memcpy(&packet, (uint8_t *)trigger + 0x120, sizeof packet);
        if (packet.down) {
            ++view->drags;
            write_pointer((uint8_t *)trigger + 0x110, view->list + 0x40);
        } else write_pointer((uint8_t *)trigger + 0x110, NULL);
        return;
    }
    check(false, "unexpected stock costume trigger");
}

static void costume_stock_update(void *owner, float dt) {
    (void)dt;
    if (costume_close_next && owner == costume_hud2 + 0x170) costume_screen2[0xc] = 0;
}

static void costume_grid_release(void *list_owner, const void *touch) {
    check(touch == (const uint8_t *)list_owner + 0x1d0, "grid released through a foreign touch");
}

static void costume_clear_target(void *trigger) {
    write_pointer((uint8_t *)trigger + 0x110, NULL);
}

static bool costume_usable(const void *target) {
    return target == hud + 0x1258 || target == costume_hud2 + 0x1258 ||
           target == wheel_card || target == costume_wheel_card2;
}

static bool costume_wheel_locked(const void *target) {
    check(target == wheel || target == costume_hud2 + 0x7d0, "unexpected wheel lock check");
    return false;
}

static void test_costumes_two_players(void) {
    costumes[0] = (CostumeFixture){.hud = hud, .list = list, .card = card, .wheel_card = wheel_card};
    costumes[1] = (CostumeFixture){.hud = costume_hud2, .list = costume_list2,
                                  .card = costume_card2, .wheel_card = costume_wheel_card2};
    void *parents[] = {hud + 0x18, costume_hud2 + 0x18};
    const NtLegoTouchTargets roots = {parents, 2, 2};
    memcpy(scanner_stock_list, &roots, sizeof roots);
    scanner_set_list(scanner_trigger, scanner_stock_list);
    void *backgrounds[2][1];
    for (unsigned i = 0; i < 2; ++i) {
        CostumeFixture view = costumes[i];
        write_u32(view.hud + 0x40, i);
        write_u32(view.hud + 0x390, i);
        write_u32(view.hud + 0x14ac, 3);
        view.hud[0x170 + 0x3a0] = 1;
        write_pointer(view.hud + 0x170 + 0x3a8, view.list);
        write_pointer(view.list + 0x270, view.hud + 0x170);
        write_pointer(view.card, g_lego_card_vtable);
        write_pointer(view.card + 0x280, view.hud + 0x1a8);
        write_pointer(view.hud + 0x1258, g_lego_select_vtable);
        backgrounds[i][0] = view.list + 0x40;
        const NtLegoTouchTargets background = {backgrounds[i], 1, 1};
        memcpy(view.list + 0x230, &background, sizeof background);
        write_pointer(view.list + 0x1b8, view.list + 0x230);
    }
    write_pointer(manager + 0x1730, player_manager2);
    write_pointer(player_manager2 + 0x15e8, costume_screen2);
    write_pointer(costume_screen2 + 0x130, costume_hud2);
    costume_screen2[0xc] = shop_screen[0xc] = 1;
    write_pointer(pad + 0x68, pad);
    write_pointer(pad2 + 0x68, pad2);
    pad_state = pad;
    pad2_state = pad2;
    player[0x2f0] = player2[0x2f0] = 1;
    memset(pad, 0, 0x60);
    memset(pad2, 0, 0x60);
    g_lego_pda_find_target = costume_target;
    g_lego_card_usable = costume_usable;
    g_lego_wheel_locked = costume_wheel_locked;
    g_lego_touch_update = costume_touch;
    g_lego_touch_data = read_original_touch;
    native_touch.count = native_touch2.count = 0;
    g_lego_shop_update = g_lego_wheel_update = costume_stock_update;
    g_lego_pda_card_press = g_lego_pda_select_press = g_lego_wheel_card_press = costume_press;
    g_lego_pda_card_release = g_lego_pda_select_release = costume_release;
    g_lego_grid_release = costume_grid_release;
    g_lego_grid_clear_target = costume_clear_target;
    g_lego_thumbnail_update = costume_grid_update;
    g_lego_pda = g_lego_maps[0].input = g_lego_scanner_pointer = (NtLegoPdaInput){0};
    nt_lego_pda_cancel();
    uint8_t *second_shop = costume_hud2 + 0x170;
    nt_lego_pda_update_characters(second_shop, 0.016f);
    queued_press.x = 0.75f;
    costume_overlap = true;
    grid_mouse(true, 0.75f);
    grid_mouse(false, 0);
    nt_lego_pda_update_characters(shop, 0.016f);
    nt_lego_pda_update_characters(second_shop, 0.016f);
    check(costumes[1].previews == 1 && !costumes[0].previews, "root winner lost to update order or overlap");

    costume_select = true;
    grid_mouse(true, 0.75f);
    grid_mouse(false, 0);
    nt_lego_pda_update_characters(second_shop, 0.016f);
    nt_lego_pda_update_characters(shop, 0.016f);
    check(costumes[1].confirms == 1 && !costumes[0].confirms, "P2 confirm did not use its own HUD");
    costume_select = costume_overlap = false;

    costume_drag = true;
    grid_mouse(true, 0.75f);
    nt_lego_pda_update_characters(shop, 0.016f);
    nt_lego_pda_update_grid_touch(costume_list2 + 0xb0, pad2, 0.016f);
    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    native_touch = (NtLegoPdaSample){.count = 1, .x = 0.25f, .y = 0.25f};
    nt_lego_pda_update_grid_touch(list + 0xb0, pad, 0.016f);
    check(!costumes[0].drags, "mirrored HID contact started a second background drag");
    native_touch.x = 0.10f;
    nt_lego_pda_update_grid_touch(list + 0xb0, pad, 0.016f);
    check(costumes[0].drags == 1, "unrelated native touch must retain its stock grid path");
    native_touch.count = 0;
    nt_lego_pda_update_grid_touch(list + 0xb0, pad, 0.016f);
    nt_lego_pda_update_grid_touch(costume_list2 + 0xb0, pad2, 0.016f);
    grid_mouse(false, 0);
    nt_lego_pda_update_grid_touch(costume_list2 + 0xb0, pad2, 0.016f);
    check(costumes[1].drags == 2 && costumes[0].drags == 1 && !g_lego_grid_contact.list,
          "P2's held grid contact crossed to P1 or failed to release");

    queued_press.x = 0.75f;
    nt_lego_pda_update_characters(second_shop, 0.016f);
    grid_mouse(true, 0.75f);
    nt_lego_pda_update_characters(second_shop, 0.016f);
    nt_lego_pda_update_grid_touch(costume_list2 + 0xb0, pad2, 0.016f);
    check(costumes[1].drags == 3 && g_lego_grid_contact.list == costume_list2, "second drag failed to capture");
    write_pointer(pad2 + 0x68, pad);
    nt_lego_pda_update_grid_touch(costume_list2 + 0xb0, pad2, 0.016f);
    check(costumes[1].drags == 3 && !g_lego_grid_contact.list && g_lego_pda_ignore_until_up,
          "replacement device accepted the drag from its predecessor");
    write_pointer(pad2 + 0x68, pad2);
    grid_mouse(false, 0);
    costume_drag = false;

    nt_lego_pda_update_characters(shop, 0.016f);
    grid_mouse(true, 0.75f);
    grid_mouse(false, 0);
    costume_close_next = true;
    nt_lego_pda_update_characters(second_shop, 0.016f);
    costume_close_next = false;
    costume_screen2[0xc] = 1;
    nt_lego_pda_update_characters(shop, 0.016f);
    nt_lego_pda_update_characters(second_shop, 0.016f);
    check(costumes[1].previews == 1 && !costumes[0].previews, "closing P2 replayed an already queued click");

    uint8_t *second_wheel = costume_hud2 + 0x7d0;
    write_u32(costume_hud2 + 0x14ac, 7);
    write_u32(second_wheel + 0xd4, 1);
    second_wheel[0xb8] = 1;
    write_pointer(second_wheel + 0x98, second_wheel);
    write_pointer(second_wheel + 0xc0, costume_selector2);
    write_pointer(second_wheel + 0x40, costume_wheel_card2);
    write_pointer(costume_wheel_card2, g_lego_wheel_card_vtable);
    write_pointer(costume_wheel_card2 + 0x280, second_wheel + 0x38);
    g_lego_wheel_bound = true;
    nt_lego_pda_update_wheel(second_wheel, 0.016f);
    const unsigned p1_prompts = pointer_prompts[0], p2_prompts = pointer_prompts[1];
    grid_mouse(true, 0.75f);
    grid_mouse(false, 0);
    nt_lego_pda_update_characters(shop, 0.016f);
    nt_lego_pda_update_wheel(second_wheel, 0.016f);
    check(costumes[1].wheel_clicks == 1 && !costumes[0].wheel_clicks && costumes[1].confirms == 1,
          "P2 wheel did not own its category click or applied a costume directly");
    check(pointer_prompts[0] == p1_prompts && pointer_prompts[1] == p2_prompts + 1,
          "P2 wheel click changed the wrong player's prompts");
    puts("LEGO costumes P2: root order, card/confirm, background drag, closure and independent wheel passed");
}

static void *mixed_pda_target(const void *targets, const void *touch) {
    if (targets != scanner_stock_list) return costume_target(targets, touch);
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    if (packet.y >= 0.75f) return NULL;
    if (packet.x > 0.5f && scanner_ready_p2) return scanner_hud2 + 0x190;
    if (packet.x < 0.5f && scanner_ready) return scanner_hud + 0x190;
    if (packet.x < 0.5f && player_manager[0xf5c]) return map_manipulator + 0x18;
    if (packet.x > 0.5f && player_manager2[0xf5c]) return other_map + 0x18;
    return costume_target(targets, touch);
}

static void mixed_pda_trigger(void *trigger, void *touch, float dt) {
    if (trigger == map_trigger) map_update_trigger(trigger, touch, dt);
    else scanner_update_trigger(trigger, touch, dt);
}

static void mixed_pda_targets(void *trigger, void *targets) {
    if (trigger == map_trigger) set_map_targets(trigger, targets);
    else scanner_set_list(trigger, targets);
}

static void mixed_pda_clear(void *trigger) {
    if (trigger == map_trigger) clear_map_target(trigger);
    else scanner_clear_target(trigger);
}

static void mixed_pda_touch(void *touch, void *owner_pad, float dt) {
    if (touch == scanner_trigger + 0x120) scanner_last_pad = owner_pad;
    costume_touch(touch, owner_pad, dt);
}

static void test_mixed_pda(void) {
    nt_lego_pda_cancel();
    g_lego_pda_find_target = mixed_pda_target;
    g_lego_pda_level_update = scanner_stock_update;
    g_lego_touch_update = mixed_pda_touch;
    g_lego_pda_update_trigger = mixed_pda_trigger;
    g_lego_pda_set_targets = mixed_pda_targets;
    g_lego_grid_clear_target = mixed_pda_clear;
    g_lego_pda_release_target = scanner_release;
    g_lego_map_update = map_update_stock;
    g_lego_map_release = map_release;
    void *parents[] = {hud + 0x18, costume_hud2 + 0x18, scanner_hud2, map_manipulator + 0x18};
    const NtLegoTouchTargets roots = {parents, 4, 4};
    memcpy(scanner_stock_list, &roots, sizeof roots);
    costume_screen2[0xc] = 0;
    shop_screen[0xc] = 1;
    scanner_ready = false;
    scanner_ready_p2 = true;
    player_manager[0xf5c] = 0;
    nt_lego_pda_observe_costumes();
    scanner_frame();
    unsigned p1_previews = costumes[0].previews, p2_actions = scanner_actions2;
    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    grid_mouse(false, 0);
    check(g_lego_mixed_pointer.pending, "mixed panels did not preserve the released contact for arbitration");
    scanner_frame();
    nt_lego_pda_update_characters(shop, 0.016f);
    check(costumes[0].previews == p1_previews + 1 && scanner_actions2 == p2_actions,
          "P2 scanner stole an already-released costume click from P1");

    grid_mouse(true, 0.25f);
    grid_mouse(false, 0);
    write_pointer(scanner_trigger + 0x110, other_map);
    scanner_frame();
    write_pointer(scanner_trigger + 0x110, NULL);
    scanner_frame();
    nt_lego_pda_update_characters(shop, 0.016f);
    check(costumes[0].previews == p1_previews + 1 && !g_lego_mixed_pointer.pending,
          "released mixed click replayed after another root capture ended");

    queued_press.x = 0.75f;
    grid_mouse(true, 0.25f);
    scanner_frame();
    check(scanner_actions2 == p2_actions + 1 && g_lego_mixed_route == &g_lego_scanner_pointer,
          "P2 scanner did not capture its native button beside P1 costumes");
    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    nt_lego_pda_update_characters(shop, 0.016f);
    scanner_frame();
    grid_mouse(false, 0);
    scanner_frame();
    check(costumes[0].previews == p1_previews + 1 && scanner_actions2 == p2_actions + 1 && !g_lego_mixed_route,
          "crossing to costumes reassigned the scanner press");

    shop_screen[0xc] = 0;
    nt_lego_pda_observe_costumes();
    player_manager[0xed8] = player_manager[0xf5c] = 1;
    player_manager[0xf5d] = 0;
    map_manipulator[0x438] = map_manipulator[0x439] = map_manipulator[0x43b] = 1;
    pad[0x59] = pad[0x5a] = pad[0x5b] = 128;
    write_pointer(map_manipulator + 0x710, map_manipulator);
    map_frame();
    scanner_frame();
    const unsigned maps = map_starts;
    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    grid_mouse(false, 0);
    scanner_frame();
    map_frame();
    map_frame();
    map_frame();
    check(map_starts == maps + 1 && scanner_actions2 == p2_actions + 1,
          "P1 map click did not survive an active scanner");
    queued_press.x = 0.75f;
    grid_mouse(true, 0.25f);
    grid_mouse(false, 0);
    scanner_frame();
    scanner_frame();
    check(scanner_actions2 == p2_actions + 2 && map_starts == maps + 1,
          "P1 map blocked an isolated click on P2's scanner");

    map_manipulator[0x43c] = 1;
    map_manipulator[0x43f] = 0;
    map_frame();
    const unsigned zoom = map_zoom_steps;
    check(nt_lego_map_scroll_at(0.25f, 0.25f, 1), "open map did not accept its wheel while the other scanner was visible");
    scanner_frame();
    map_frame();
    check(map_zoom_steps == zoom + 1, "idle scanner erased an already-routed map zoom step");

    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    write_pointer(map_manipulator + 0x710, NULL);
    scanner_frame();
    check(g_lego_pda_ignore_until_up && !g_lego_mixed_route, "inactive map geometry accepted a mixed press");
    grid_mouse(false, 0);
    write_pointer(map_manipulator + 0x710, map_manipulator);
    map_frame();
    grid_mouse(true, 0.25f);
    nt_lego_pda_cancel();
    scanner_frame();
    map_frame();
    check(map_starts == maps + 1, "focus loss completed a queued mixed press");

    scanner_ready_p2 = false;
    costume_screen2[0xc] = 1;
    nt_lego_pda_observe_costumes();
    scanner_frame();
    const unsigned wheel_clicks = costumes[1].wheel_clicks;
    queued_press.x = 0.75f;
    grid_mouse(true, 0.25f);
    grid_mouse(false, 0);
    scanner_frame();
    map_frame();
    nt_lego_pda_update_wheel(costume_hud2 + 0x7d0, 0.016f);
    check(costumes[1].wheel_clicks == wheel_clicks + 1 && map_starts == maps + 1,
          "P1 map stole an already-released wheel click from P2");
    puts("LEGO mixed PDA: root destination, early release, stable owner, geometry, focus and wheel passed");
}

static unsigned map2_starts, map2_moves, map2_releases, map2_cancels, map2_zoom;

static void two_map_trigger(void *trigger, void *touch, float dt) {
    if (trigger != other_map_trigger) {
        mixed_pda_trigger(trigger, touch, dt);
        return;
    }
    const NtLegoTouchTargets *targets = nt_lego_pda_pointer(trigger, 0x108);
    check(targets && targets->count == 1 && targets->targets[0] == other_map + 0x18 &&
          touch == other_map_trigger + 0x120 && dt == 0.016f, "P2 did not receive its own map target");
    TestTouch packet;
    memcpy(&packet, touch, sizeof packet);
    if (packet.went_down && packet.x > 0.5f) {
        ++map2_starts;
        write_pointer(other_map_trigger + 0x110, other_map + 0x18);
    } else if (packet.down && nt_lego_pda_pointer(trigger, 0x110)) {
        ++map2_moves;
    } else if (packet.went_up && nt_lego_pda_pointer(trigger, 0x110)) {
        ++map2_releases;
    }
}

static void two_map_targets(void *trigger, void *targets) {
    if (trigger == other_map_trigger) write_pointer(other_map_trigger + 0x108, targets);
    else mixed_pda_targets(trigger, targets);
}

static void two_map_clear(void *trigger) {
    if (trigger == other_map_trigger) write_pointer(other_map_trigger + 0x110, NULL);
    else mixed_pda_clear(trigger);
}

static void two_map_touch(void *touch, void *owner_pad, float dt) {
    if (touch == other_map_trigger + 0x120 && owner_pad)
        check(owner_pad == pad2, "P2 gesture was delivered through P1's pad");
    mixed_pda_touch(touch, owner_pad, dt);
}

static void two_map_release(void *map, const void *touch) {
    if (map == other_map) {
        check(touch == other_map_trigger + 0x120, "P2 cancellation used another trigger");
        ++map2_cancels;
    } else map_release(map, touch);
}

static void two_map_zoom(void *map, int direction) {
    if (map == other_map) {
        check(direction == 1 && map_stock_updates == map_expected_stock_count, "P2 zoom bypassed native update");
        ++map2_zoom;
    } else map_adjust_zoom(map, direction);
}

static void test_second_map(void) {
    nt_lego_pda_cancel();
    memset(g_lego_costume_views, 0, sizeof g_lego_costume_views);
    nt_lego_pda_clear(&g_lego_pda);
    g_lego_pda_update_trigger = two_map_trigger;
    g_lego_pda_set_targets = two_map_targets;
    g_lego_grid_clear_target = two_map_clear;
    g_lego_touch_update = two_map_touch;
    g_lego_map_release = two_map_release;
    g_lego_map_adjust_zoom = two_map_zoom;
    void *parents[] = {scanner_hud, map_manipulator + 0x18, other_map + 0x18};
    const NtLegoTouchTargets roots = {parents, 3, 3};
    memcpy(scanner_stock_list, &roots, sizeof roots);
    write_pointer(player_manager2 + 0x370, other_map);
    write_pointer(other_map + 0x710, other_map);
    player_manager2[0xed8] = player_manager2[0xf5c] = 1;
    player_manager2[0xf5d] = 0;
    other_map[0x438] = other_map[0x439] = other_map[0x43b] = other_map[0x43c] = 1;
    pad2[0x59] = pad2[0x5a] = pad2[0x5b] = 128;
    scanner_frame();
    map_frame();
    map_frame_for(other_map);
    const unsigned p1 = pointer_prompts[0], p2 = pointer_prompts[1], starts = map_starts, zoom = map_zoom_steps;
    queued_press.x = 0.75f;
    grid_mouse(true, 0.25f);
    scanner_frame();
    map_frame();
    map_frame_for(other_map);
    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    map_frame();
    map_frame_for(other_map);
    grid_mouse(false, 0);
    map_frame_for(other_map);
    check(map2_starts == 1 && map2_moves == 1 && map2_releases == 1 && map_starts == starts &&
          pointer_prompts[0] == p1 && pointer_prompts[1] > p2, "P2 drag crossed to P1 or used its prompts");
    map_frame_for(other_map);

    check(nt_lego_map_scroll_at(0.75f, 0.25f, 1) && nt_lego_map_scroll_at(0.5f, 0.25f, 1),
          "could not queue P2 zoom and an off-map wheel event");
    scanner_frame();
    map_frame();
    map_frame_for(other_map);
    check(map2_zoom == 1 && map_zoom_steps == zoom, "P2 wheel or a seam hit zoomed P1");
    check(nt_lego_map_scroll_at(0.75f, 0.25f, 1), "could not stage zoom before P2 closed");
    player_manager2[0xf5d] = 1;
    scanner_frame();
    map_frame_for(other_map);
    player_manager2[0xf5d] = 0;
    map_frame_for(other_map);
    check(map2_zoom == 1, "P2 map reopened with a stale zoom");

    check(nt_lego_map_scroll_at(0.75f, 0.25f, 1), "could not stage wheel before P2 device replacement");
    write_pointer(pad2 + 0x68, pad);
    scanner_frame();
    map_frame_for(other_map);
    write_pointer(pad2 + 0x68, pad2);
    map_frame_for(other_map);
    check(map2_zoom == 1, "P2 wheel crossed to a replacement device");
    map_frame();
    check(nt_lego_map_scroll_at(0.75f, 0.25f, 1) && nt_lego_map_scroll_at(0.25f, 0.25f, 1),
          "could not queue simultaneous zoom events for the two maps");
    scanner_frame();
    pad2[0x59] = 150;
    map_frame_for(other_map);
    pad2[0x59] = 128;
    map_frame();
    check(map2_zoom == 1 && map_zoom_steps == zoom + 1, "P2 analog priority also discarded P1 zoom");
    map_frame_for(other_map);
    check(nt_lego_map_scroll_at(0.75f, 0.25f, 1), "could not stage P2 wheel before native touch");
    scanner_frame();
    native_touch2 = (NtLegoPdaSample){.count = 1, .x = 0.8f, .y = 0.8f};
    map_frame_for(other_map);
    native_touch2.count = 0;
    map_frame_for(other_map);
    check(map2_zoom == 1, "P2 wheel displaced a native touch or survived after it");

    player_manager[0xf5c] = 0;
    scanner_ready = true;
    scanner_frame();
    map_frame();
    queued_press.x = 0.75f;
    grid_mouse(true, 0.25f);
    scanner_frame();
    map_frame_for(other_map);
    write_pointer(pad2 + 0x68, pad);
    map_frame_for(other_map);
    write_pointer(pad2 + 0x68, pad2);
    grid_mouse(false, 0);
    check(map2_starts == 2 && map2_cancels == 1 && map2_releases == 1,
          "P2 map missed a mixed press or completed it through a replacement device");
    const unsigned scanner_before = scanner_actions;
    queued_press.x = 0.25f;
    grid_mouse(true, 0.25f);
    grid_mouse(false, 0);
    scanner_frame();
    scanner_frame();
    check(scanner_actions == scanner_before + 1 && map2_starts == 2,
          "P2 map stole P1's scanner click");

    player_manager[0xf5c] = 1;
    scanner_ready = false;
    scanner_frame();
    map_frame();
    map_frame_for(other_map);
    const unsigned fast_p1 = map_starts, fast_p2 = map2_starts;
    const unsigned fast_moves = map2_moves, fast_releases = map2_releases;
    queued_press.x = 0.75f;
    grid_mouse(true, 0.25f);
    queued_press.x = 0.25f;
    grid_mouse(true, 0.5f);
    grid_mouse(false, 0);
    scanner_frame();
    map_frame();
    map_frame_for(other_map);
    map_frame_for(other_map);
    map_frame_for(other_map);
    check(map_starts == fast_p1 && map2_starts == fast_p2 + 1 &&
          map2_moves == fast_moves + 1 && map2_releases == fast_releases + 1,
          "sub-frame P2 drag was lost or crossed to P1 at the seam");
    puts("LEGO second map: two native targets, own pad and prompts, geometry-scoped wheel, closure and device loss");
}

int main(void) {
    check(unsetenv("DM_LEGO_PDA_TOUCH") == 0, "could not isolate test configuration");
    nt_lego_pda_post_load();
    const void *device = &pad;
    card_vtable = &card_vtable;
    g_lego_card_vtable = card_vtable;
    g_lego_select_vtable = select_vtable;
    g_lego_card_usable = is_card_usable;
    g_lego_modal_slot = &modal_state;
    g_lego_system_slot = &system_slot;
    g_lego_player = find_player;
    g_lego_player_gamepad = find_pad;
    g_lego_touch_data = read_original_touch;
    g_lego_touch_update = update_touch;
    g_lego_pda_find_target = find_card;
    g_lego_pda_card_press = press_card;
    g_lego_pda_card_release = release_card;
    g_lego_pda_select_press = press_select;
    g_lego_pda_select_release = release_select;
    g_lego_shop_update = native_update;
    atomic_store(&g_lego_pda_bound, true);
    write_pointer(pda_system + 0x138, manager);
    write_pointer(manager + 0x1728, player_manager);
    write_pointer(player_manager + 0x15e8, shop_screen);
    write_pointer(shop_screen + 0x130, hud);
    shop_screen[0xc] = 1;
    player[0x2f0] = 1;
    attach_list();
    write_pointer(card, card_vtable);
    write_pointer(card + 0x280, shop + 0x38);
    shop[0x3a0] = 1;
    g_lego_pda = (NtLegoPdaInput){
        .thumbnail = list,
        .observed_ns = now,
        .click_only = true,
    };

    queue_click();
    nt_lego_pda_update_characters(shop, 0.016f);
    check(g_lego_pda.pending, "a missing pad consumed the queued click");
    pad_state = pad;
    nt_lego_pda_update_characters(shop, 0.016f);
    check(update_count == 2 && native_reads == 0, "native update ran without reading missing devices");
    check(g_lego_pda.pending, "a missing touch device consumed the queued click");

    write_pointer(pad + 0x68, device);
    now += 16000000;
    nt_lego_pda_update_characters(shop, 0.016f);
    now += 16000000;
    nt_lego_pda_update_characters(shop, 0.016f);
    check(native_reads == 2 && presses == 1 && releases == 1 && !g_lego_pda.pending,
          "valid device must allow one completed click and retain native updates");

    queue_click();
    now += 100000000;
    pad_state = NULL;
    nt_lego_pda_update_characters(shop, 0.016f);
    pad_state = pad;
    now += 21000000;
    nt_lego_pda_update_characters(shop, 0.016f);
    check(presses == 1 && releases == 1 && !g_lego_pda.pending,
          "a missing device must not refresh the queued click past its deadline");
    puts("LEGO PDA host: one native press/release, temporary and expired device loss");

    queue_click();
    hit = NULL;
    nt_lego_pda_update_characters(shop, 0.016f);
    hit = card;
    queue_click();
    write_pointer(card + 0x280, alternate_shop + 0x38);
    nt_lego_pda_update_characters(shop, 0.016f);
    write_pointer(card + 0x280, shop + 0x38);
    queue_click();
    write_pointer(card, &modal);
    nt_lego_pda_update_characters(shop, 0.016f);
    write_pointer(card, card_vtable);
    check(presses == 1 && releases == 1, "empty area, wrong container or wrong card type caused a click");

    queue_click();
    modal[8] = 1;
    nt_lego_pda_update_characters(shop, 0.016f);
    modal[8] = 0;
    nt_lego_pda_update_characters(shop, 0.016f);
    queue_click();
    pad[0] = 1;
    nt_lego_pda_update_characters(shop, 0.016f);
    pad[0] = 0;
    nt_lego_pda_update_characters(shop, 0.016f);
    check(presses == 1 && releases == 1, "modal or pad navigation left a deferred click");

    queue_click();
    write_pointer(pad + 0x68, NULL);
    pad[0] = 1;
    nt_lego_pda_update_characters(shop, 0.016f);
    pad[0] = 0;
    write_pointer(pad + 0x68, device);
    nt_lego_pda_update_characters(shop, 0.016f);
    check(presses == 1 && releases == 1 && !g_lego_pda.pending,
          "queued grid click survived navigation without the touch device");

    puts("LEGO PDA host: misses, unrelated targets, modal UI and navigation leave no click");

    queue_click();
    detach_in_update = true;
    nt_lego_pda_update_characters(shop, 0.016f);
    detach_in_update = false;
    attach_list();
    nt_lego_pda_update_characters(shop, 0.016f);
    check(presses == 1 && releases == 1, "the native update must not leave a click for a replacement list");

    queue_click();
    detach_on_press = true;
    nt_lego_pda_update_characters(shop, 0.016f);
    detach_on_press = false;
    attach_list();
    nt_lego_pda_update_characters(shop, 0.016f);
    check(presses == 2 && releases == 1, "an owner's detachment during press must prevent release");
    queue_click();
    cancel_on_press = true;
    nt_lego_pda_update_characters(shop, 0.016f);
    cancel_on_press = false;
    check(presses == 3 && releases == 1, "a cancelled dispatch must not release on another screen");
    nt_lego_pda_update_characters(shop, 0.016f);
    check(presses == 3 && releases == 1, "a cancelled click must not retry later");
    puts("LEGO PDA host: no deferred click when the native update or press destroys the list");
    test_wheel();
    test_select();
    test_grid_drag();
    test_map_pointer();
    test_map_wheel();
    test_scanner_pointer();
    test_scanner_split_pointer();
    test_photo_and_call_pointer();
    test_mouse_view_handoff();
    test_released_click_after_grid_close();
    test_costumes_two_players();
    test_mixed_pda();
    test_second_map();
    detach_list();
    return 0;
}
