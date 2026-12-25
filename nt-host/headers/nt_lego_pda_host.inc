/* Included by loader.c after nt_rdr_bind and before the guest starts. */
#if TARGET_OS_OSX
#include "front.h"
#include "nt_lego_kbm_prompts.h"
#include "nt_lego_pda.h"
#include "nt_lego_pc_keys.h"
#include <float.h>
#include <math.h>
#include <stdatomic.h>
#include <time.h>

static pthread_mutex_t g_lego_pda_lock = PTHREAD_MUTEX_INITIALIZER;
static NtLegoPdaInput g_lego_pda;
static _Atomic uint64_t g_lego_pda_cancel_epoch;
static uint64_t g_lego_pda_press_id;
static bool g_lego_pda_ignore_until_up;
static float g_lego_pda_last_mouse[2];
static _Thread_local const NtLegoPdaSample *g_lego_pda_scope;
typedef struct {
    const uint8_t *list, *shop;
    const void *pad, *device;
    uint64_t press_id, epoch;
} NtLegoGridContact;
static NtLegoGridContact g_lego_grid_contact;
typedef struct {
    const uint8_t *hud, *list, *wheel;
} NtLegoCostumeView;
static NtLegoCostumeView g_lego_costume_views[NT_LEGO_LOCAL_PLAYERS];
static const char g_lego_costume_pointer;
typedef struct {
    const void *map, *pad, *device;
} NtLegoMapOwner;
typedef struct {
    NtLegoMapOwner owner;
    uint64_t observed_ns, queued_ns;
    float notches;
} NtLegoMapWheel;
typedef struct {
    NtLegoPdaInput input;
    const uint8_t *capture;
    const void *pad, *device;
    uint64_t capture_epoch;
    float last_mouse[2];
    NtLegoMapWheel wheel;
} NtLegoMap;
static NtLegoMap g_lego_maps[NT_LEGO_LOCAL_PLAYERS];
typedef struct {
    float x, y, notches;
    uint64_t time;
    NtLegoMapOwner owners[NT_LEGO_LOCAL_PLAYERS];
} NtLegoMapScroll;
static NtLegoMapScroll g_lego_map_scrolls[8];
static size_t g_lego_map_scroll_count;
static NtLegoPdaInput g_lego_scanner_pointer;
static float g_lego_scanner_last_mouse[2];
static bool g_lego_scanner_root_has_scanner;
static const uint8_t *g_lego_scanner_huds[NT_LEGO_LOCAL_PLAYERS];
typedef struct {
    const void *maps[NT_LEGO_LOCAL_PLAYERS], *scanner_root;
    const uint8_t *scanner_huds[NT_LEGO_LOCAL_PLAYERS];
    NtLegoCostumeView costumes[NT_LEGO_LOCAL_PLAYERS];
} NtLegoMixedScene;
static NtLegoMixedScene g_lego_mixed_scene;
static NtLegoPdaInput g_lego_mixed_pointer;
static NtLegoPdaInput *g_lego_mixed_route;
static uint64_t g_lego_mixed_press_id;
typedef struct {
    const uint8_t *manager, *hud, *target;
    const void *pad, *device;
    uint64_t epoch;
} NtLegoScannerCapture;
static NtLegoScannerCapture g_lego_scanner_capture;
typedef struct {
    NtLegoPdaInput *input;
    const void *owner, *pad, *device;
    const uint8_t *manager, *button;
    uint64_t epoch;
    int player;
    uint8_t prior_drag_cancel;
    bool contact_down;
} NtLegoCornerCapture;
static NtLegoCornerCapture g_lego_corner_capture;
typedef struct {
    void **targets;
    uint32_t capacity, count;
} NtLegoTouchTargets;
static void (*g_lego_thumbnail_update)(void *trigger, void *pad, float dt);
static void (*g_lego_shop_update)(void *shop, float dt);
static const uint8_t *(*g_lego_player)(int index);
static void *(*g_lego_player_gamepad)(const void *player);
static const void *(*g_lego_touch_data)(const void *device);
static void (*g_lego_touch_update)(void *touch, void *pad, float dt);
static void *(*g_lego_pda_find_target)(const void *targets, const void *touch);
static void (*g_lego_pda_card_press)(void *card, const void *touch);
static void (*g_lego_pda_card_release)(void *card, const void *touch);
static void (*g_lego_pda_select_press)(void *button, const void *touch);
static void (*g_lego_pda_select_release)(void *button, const void *touch);
static void (*g_lego_grid_release)(void *list, const void *touch);
static void (*g_lego_grid_clear_target)(void *trigger);
static void (*g_lego_wheel_update)(void *wheel, float dt);
static void (*g_lego_wheel_card_press)(void *card, const void *touch);
static bool (*g_lego_wheel_locked)(const void *wheel);
static void (*g_lego_map_update)(void *manipulator, float dt);
static void (*g_lego_map_release)(void *manipulator, const void *touch);
static void (*g_lego_map_adjust_zoom)(void *manipulator, int direction);
static void (*g_lego_pda_update_trigger)(void *trigger, void *touch, float dt);
static void (*g_lego_pda_set_targets)(void *trigger, void *targets);
static void (*g_lego_pda_release_target)(void *trigger, const void *touch);
static void (*g_lego_pda_level_update)(void *system, void *level, float dt);
static bool (*g_lego_card_usable)(const void *card);
static const void *g_lego_card_vtable;
static const void *g_lego_select_vtable;
static const void *g_lego_wheel_card_vtable;
static const void *g_lego_corner_button_vtable;
static const void *g_lego_modal_slot;
static const void *g_lego_system_slot;
static _Atomic bool g_lego_pda_bound;
static bool g_lego_wheel_bound;
static bool g_lego_grid_bound;
static bool g_lego_pda_trace;

static bool nt_lego_pc_scanner_ready(int index);

bool nt_lego_pda_enabled(void) {
    return atomic_load(&g_lego_pda_bound);
}

static bool nt_lego_map_same_owner(NtLegoMapOwner a, NtLegoMapOwner b) {
    return a.map == b.map && a.pad == b.pad && a.device == b.device;
}

bool nt_lego_map_scroll_at(float x, float y, double notches) {
    if (!nt_lego_pda_enabled() || !(x >= 0.0f && x <= 1.0f && y >= 0.0f && y <= 1.0f) ||
        !isfinite(notches) || notches == 0.0) return false;
    pthread_mutex_lock(&g_lego_pda_lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NtLegoMapScroll scroll = {.x = x, .y = y, .notches = (float)fmin(3.0, fmax(-3.0, notches)), .time = now};
    bool active = false;
    for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
        const NtLegoMapWheel *wheel = &g_lego_maps[i].wheel;
        if (wheel->owner.map && nt_lego_pda_fresh(now, wheel->observed_ns)) {
            scroll.owners[i] = wheel->owner;
            active = true;
        }
    }
    if (active) {
        if (g_lego_map_scroll_count == sizeof g_lego_map_scrolls / sizeof *g_lego_map_scrolls)
            --g_lego_map_scroll_count;
        g_lego_map_scrolls[g_lego_map_scroll_count++] = scroll;
    }
    pthread_mutex_unlock(&g_lego_pda_lock);
    return active;
}

static float *nt_lego_pda_last_mouse(NtLegoPdaInput *input) {
    for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i)
        if (input == &g_lego_maps[i].input) return g_lego_maps[i].last_mouse;
    if (input == &g_lego_scanner_pointer) return g_lego_scanner_last_mouse;
    return g_lego_pda_last_mouse;
}

static void nt_lego_pda_enqueue(NtLegoPdaInput *input, uint64_t now, bool down, const dm_touch *touch) {
    const bool starting = down && !input->pointer.count;
    nt_lego_pda_input(input, now, down, down ? touch[0].x : 0.0f, down ? touch[0].y : 0.0f);
    if (input == &g_lego_pda && starting && input->pointer.count) ++g_lego_pda_press_id;
    if (input->pointer.count) {
        float *last = nt_lego_pda_last_mouse(input);
        last[0] = input->pointer.x;
        last[1] = input->pointer.y;
    }
}

static bool nt_lego_pda_mixed_waiting(void) {
    return g_lego_mixed_pointer.pointer.count || g_lego_mixed_pointer.pending ||
           g_lego_mixed_pointer.unread_motion.count;
}

static bool nt_lego_map_releasing(const NtLegoPdaInput *input) {
    return !input->pointer.count && (input->pending || input->held_in_game);
}

void nt_lego_pda_submit(const dm_touch *touch, int count) {
    if (!nt_lego_pda_enabled()) return;
    pthread_mutex_lock(&g_lego_pda_lock);
    bool down = touch && count == 1;
    if (g_lego_pda_ignore_until_up) {
        g_lego_pda_ignore_until_up = down;
        if (!down) g_lego_mixed_route = NULL;
        pthread_mutex_unlock(&g_lego_pda_lock);
        return;
    }
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (g_lego_mixed_route) {
        if (g_lego_mixed_route->pointer.count) nt_lego_pda_enqueue(g_lego_mixed_route, now, down, touch);
        if (!down) g_lego_mixed_route = NULL;
        pthread_mutex_unlock(&g_lego_pda_lock);
        return;
    }
    if (nt_lego_pda_mixed_waiting()) {
        if (!nt_lego_pda_recent(&g_lego_mixed_pointer, now)) {
            nt_lego_pda_clear(&g_lego_mixed_pointer);
            g_lego_pda_ignore_until_up = down;
        } else if (g_lego_mixed_pointer.pointer.count) {
            nt_lego_pda_input(&g_lego_mixed_pointer, now, down, down ? touch[0].x : 0.0f, down ? touch[0].y : 0.0f);
        } else {
            g_lego_pda_ignore_until_up = down;
        }
        pthread_mutex_unlock(&g_lego_pda_lock);
        return;
    }
    NtLegoPdaInput *map1 = &g_lego_maps[0].input, *map2 = &g_lego_maps[1].input;
    if (down && ((nt_lego_pda_recent(map1, now) && nt_lego_map_releasing(map1)) ||
                 (nt_lego_pda_recent(map2, now) && nt_lego_map_releasing(map2)))) {
        // A second mouse press cannot extend the contact the guest is releasing.
        g_lego_pda_ignore_until_up = true;
        pthread_mutex_unlock(&g_lego_pda_lock);
        return;
    }
    const bool map_first = nt_lego_pda_recent(map1, now), map_second = nt_lego_pda_recent(map2, now);
    NtLegoPdaInput *map = map_first ? map1 : map_second ? map2 : NULL;
    const bool scanner = nt_lego_pda_recent(&g_lego_scanner_pointer, now);
    const bool costume = g_lego_pda.click_only && nt_lego_pda_recent(&g_lego_pda, now);
    const bool costume1 = costume && (g_lego_costume_views[0].list || g_lego_costume_views[0].wheel);
    const bool costume2 = costume && (g_lego_costume_views[1].list || g_lego_costume_views[1].wheel);
    const bool scanner1 = scanner && g_lego_scanner_huds[0];
    const bool scanner2 = scanner && g_lego_scanner_huds[1];
    const bool mixed = (map_first && (map_second || costume2 || scanner2)) ||
                       (map_second && (costume1 || scanner1)) || (costume1 && scanner2) || (costume2 && scanner1);
    if (down && mixed && !g_lego_pda.pointer.count && !map1->pointer.count && !map2->pointer.count &&
        !g_lego_scanner_pointer.pointer.count) {
        if (g_lego_pda.pending || map1->pending || map2->pending || g_lego_scanner_pointer.pending) {
            pthread_mutex_unlock(&g_lego_pda_lock);
            return;
        }
        g_lego_mixed_scene = (NtLegoMixedScene){.maps = {map_first ? map1->thumbnail : NULL,
                                                       map_second ? map2->thumbnail : NULL},
            .scanner_root = scanner ? g_lego_scanner_pointer.thumbnail : NULL};
        if (scanner) memcpy(g_lego_mixed_scene.scanner_huds, g_lego_scanner_huds, sizeof g_lego_scanner_huds);
        if (costume1 || costume2) memcpy(g_lego_mixed_scene.costumes, g_lego_costume_views, sizeof g_lego_costume_views);
        g_lego_mixed_pointer = (NtLegoPdaInput){.thumbnail = &g_lego_mixed_pointer, .observed_ns = now,
                                               .click_only = true, .keep_motion = map != NULL};
        ++g_lego_mixed_press_id;
        nt_lego_pda_input(&g_lego_mixed_pointer, now, true, touch[0].x, touch[0].y);
        pthread_mutex_unlock(&g_lego_pda_lock);
        return;
    }
    const bool foreground_click = !map && costume;
    NtLegoPdaInput *input = map ? map : &g_lego_pda;
    if (scanner && (!foreground_click || g_lego_scanner_root_has_scanner) &&
        (!map || g_lego_scanner_pointer.observed_ns >= map->observed_ns)) {
        input = &g_lego_scanner_pointer;
    }
    // Recent observations can overlap during a panel change. A held press
    // belongs to its original target until release, even between game ticks.
    if ((g_lego_pda.pointer.count && input != &g_lego_pda) ||
        (map1->pointer.count && input != map1) || (map2->pointer.count && input != map2) ||
        (g_lego_scanner_pointer.pointer.count && input != &g_lego_scanner_pointer)) {
        nt_lego_pda_abort(&g_lego_pda);
        nt_lego_pda_abort(map1);
        nt_lego_pda_abort(map2);
        nt_lego_pda_abort(&g_lego_scanner_pointer);
        g_lego_pda_ignore_until_up = down;
        atomic_fetch_add(&g_lego_pda_cancel_epoch, 1);
        pthread_mutex_unlock(&g_lego_pda_lock);
        return;
    }
    nt_lego_pda_enqueue(input, now, down, touch);
    pthread_mutex_unlock(&g_lego_pda_lock);
}

void nt_lego_pda_cancel(void) {
    if (!nt_lego_pda_enabled()) return;
    pthread_mutex_lock(&g_lego_pda_lock);
    nt_lego_pda_abort(&g_lego_pda);
    for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
        nt_lego_pda_abort(&g_lego_maps[i].input);
        g_lego_maps[i].wheel = (NtLegoMapWheel){0};
    }
    nt_lego_pda_abort(&g_lego_scanner_pointer);
    nt_lego_pda_clear(&g_lego_mixed_pointer);
    g_lego_mixed_route = NULL;
    g_lego_map_scroll_count = 0;
    g_lego_pda_ignore_until_up = false;
    atomic_fetch_add(&g_lego_pda_cancel_epoch, 1);
    pthread_mutex_unlock(&g_lego_pda_lock);
}

static void *nt_lego_pda_pointer(const void *object, size_t offset) {
    void *value = NULL;
    if (object) memcpy(&value, (const uint8_t *)object + offset, sizeof value);
    return value;
}

static const void *nt_lego_pda_touch_device(const void *pad) {
    return nt_lego_pda_pointer(pad, 0x68);
}

static void *nt_lego_pda_pad(int index) {
    const uint8_t *player = g_lego_player(index);
    return player && (player[0x2f0] & 1) ?
        nt_lego_pda_pointer(g_lego_player_gamepad(player), 0) : NULL;
}

static void *nt_lego_pda_first_pad(void) {
    return nt_lego_pda_pad(0);
}

static void nt_lego_pda_update(void *trigger, void *pad, float dt) {
    // DRCTouch::UpdateFromPad skips its getter without a pad and its touch device.
    if (!nt_lego_pda_touch_device(pad)) {
        g_lego_thumbnail_update(trigger, pad, dt);
        return;
    }

    bool cancel_release;
    pthread_mutex_lock(&g_lego_pda_lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (g_lego_pda.click_only && nt_lego_pda_recent(&g_lego_pda, now)) {
        pthread_mutex_unlock(&g_lego_pda_lock);
        g_lego_thumbnail_update(trigger, pad, dt);
        return;
    }
    const uint64_t epoch = atomic_load(&g_lego_pda_cancel_epoch);
    NtLegoPdaSample sample = nt_lego_pda_sample(
        &g_lego_pda, trigger, now, &cancel_release);
    pthread_mutex_unlock(&g_lego_pda_lock);
    if (cancel_release) {
        // Let the game end a drag without classifying the cancelled contact as a tap.
        const float held_seconds = FLT_MAX;
        memcpy((uint8_t *)trigger + 0x120 + 0x30, &held_seconds, sizeof held_seconds);
    }
    const NtLegoPdaSample *previous = g_lego_pda_scope;
    g_lego_pda_scope = &sample;
    g_lego_thumbnail_update(trigger, pad, dt);
    g_lego_pda_scope = previous;
    if (sample.count && !cancel_release && atomic_load(&g_lego_pda_cancel_epoch) == epoch &&
        pad == nt_lego_pda_first_pad() && nt_lego_pda_pointer(trigger, 0x110))
        nt_lego_prompts_player_input(0, true);
}

static const void *nt_lego_pda_live_system(void) {
    return nt_lego_pda_pointer(nt_lego_pda_pointer(g_lego_system_slot, 0), 0);
}

static const uint8_t *nt_lego_pda_player_manager(const void *manager, int index) {
    return nt_lego_pda_pointer(manager, 0x1728 + sizeof(void *) * index);
}

static const uint8_t *nt_lego_pda_live_hud(int player) {
    if (player < 0 || player >= NT_LEGO_LOCAL_PLAYERS) return NULL;
    const uint8_t *manager = nt_lego_pda_pointer(nt_lego_pda_live_system(), 0x138);
    const void *slot = nt_lego_pda_pointer(manager, 0x1728 + sizeof(void *) * player);
    const uint8_t *screen = nt_lego_pda_pointer(slot, 0x15e8);
    const uint8_t *hud = screen && screen[0xc] ? nt_lego_pda_pointer(screen, 0x130) : NULL;
    uint32_t owner;
    if (!hud) return NULL;
    memcpy(&owner, hud + 0x40, sizeof owner);
    return owner == (uint32_t)player ? hud : NULL;
}

static bool nt_lego_pda_modal_closed(void) {
    const uint8_t *modal = nt_lego_pda_pointer(g_lego_modal_slot, 0);
    if (!modal) return false;
    uint32_t modal_open;
    memcpy(&modal_open, modal + 8, sizeof modal_open);
    return modal_open == 0;
}

static bool nt_lego_pda_wheel_mode(const uint8_t *hud) {
    uint32_t mode;
    memcpy(&mode, hud + 0x14ac, sizeof mode);
    return mode == 7;
}

static const uint8_t *nt_lego_pda_character_list(const uint8_t *hud, const void *owner) {
    if (!hud || hud + 0x170 != owner || nt_lego_pda_wheel_mode(hud)) return NULL;
    const uint8_t *shop = hud + 0x170;
    if (!shop[0x3a0] || !nt_lego_pda_modal_closed()) return NULL;
    if (memcmp(shop + 0x220, hud + 0x40, sizeof(uint32_t))) return NULL;
    const uint8_t *list = nt_lego_pda_pointer(shop, 0x3a8);
    return nt_lego_pda_pointer(list, 0x270) == shop ? list : NULL;
}

static const uint8_t *nt_lego_pda_wheel(const uint8_t *hud) {
    if (!g_lego_wheel_bound || !hud || !nt_lego_pda_wheel_mode(hud) ||
        !nt_lego_pda_modal_closed()) return NULL;
    const uint8_t *wheel = hud + 0x7d0;
    if (!wheel[0xb8] || wheel[0xd2] || !nt_lego_pda_pointer(wheel, 0x98) ||
        memcmp(wheel + 0xd4, hud + 0x40, sizeof(uint32_t)) ||
        g_lego_wheel_locked(wheel)) return NULL;
    return wheel;
}

static NtLegoCostumeView nt_lego_pda_costume_view(int player) {
    const uint8_t *hud = nt_lego_pda_live_hud(player);
    const uint8_t *list = hud ? nt_lego_pda_character_list(hud, hud + 0x170) : NULL;
    const uint8_t *wheel = nt_lego_pda_wheel(hud);
    return (NtLegoCostumeView){hud, list, wheel};
}

static const void *nt_lego_pda_costume_panel(NtLegoCostumeView view) {
    return view.list ? view.list : view.wheel;
}

static int nt_lego_pda_shop_player(const void *shop) {
    for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
        const uint8_t *hud = nt_lego_pda_live_hud(i);
        if (hud && hud + 0x170 == shop) return i;
    }
    return -1;
}

static bool nt_lego_pda_targets_include(const NtLegoTouchTargets *list, const void *target);
static void nt_lego_pda_resolve_costume(void);

static void nt_lego_pda_observe_costumes(void) {
    NtLegoCostumeView views[NT_LEGO_LOCAL_PLAYERS];
    const void *watch = NULL;
    for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
        views[i] = nt_lego_pda_costume_view(i);
        const void *panel = nt_lego_pda_costume_panel(views[i]);
        if (panel) watch = watch ? &g_lego_costume_pointer : panel;
    }
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pthread_mutex_lock(&g_lego_pda_lock);
    const void *target = g_lego_pda.thumbnail;
    const bool held = g_lego_pda.click_only && (g_lego_pda.pointer.count || g_lego_pda.pending);
    if (held) {
        bool live = target == &g_lego_costume_pointer && !memcmp(views, g_lego_costume_views, sizeof views);
        for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
            if (target == nt_lego_pda_costume_panel(views[i]) &&
                (!g_lego_costume_views[i].hud || views[i].hud == g_lego_costume_views[i].hud)) live = true;
        }
        if (!live || !nt_lego_pda_recent(&g_lego_pda, now)) {
            g_lego_pda_ignore_until_up |= g_lego_pda.pointer.count != 0;
            nt_lego_pda_clear(&g_lego_pda);
            atomic_fetch_add(&g_lego_pda_cancel_epoch, 1);
        }
    }
    if ((!held || !g_lego_pda.thumbnail) && (watch || g_lego_pda.click_only)) {
        nt_lego_pda_clear(&g_lego_pda);
        g_lego_pda.thumbnail = watch;
        g_lego_pda.click_only = watch != NULL;
    }
    if (g_lego_pda.click_only && !g_lego_pda.pending) g_lego_pda.observed_ns = now;
    memcpy(g_lego_costume_views, views, sizeof views);
    pthread_mutex_unlock(&g_lego_pda_lock);
}

static void *nt_lego_pda_find_card(const uint8_t *owner, const void *touch, const void *expected_vtable) {
    // Both owners expose an inline TouchTargetList at +0x28.
    void *card = g_lego_pda_find_target(owner + 0x28, touch);
    if (!card) return NULL;
    const void *vtable, *container;
    memcpy(&vtable, card, sizeof vtable);
    if (vtable != expected_vtable) return NULL;
    memcpy(&container, (const uint8_t *)card + 0x280, sizeof container);
    return container == owner + 0x38 ? card : NULL;
}

static void *nt_lego_pda_find_select(const uint8_t *hud, const void *touch) {
    // ButtonSelect is embedded in the HUD and uses its own target list.
    void *button = g_lego_pda_find_target(hud + 0x28, touch);
    if (button != hud + 0x1258 || nt_lego_pda_pointer(button, 0) != g_lego_select_vtable)
        return NULL;
    return g_lego_card_usable(button) ? button : NULL;
}

static bool nt_lego_pda_pad_navigating(const void *pad) {
    uint32_t buttons;
    float stick[2];
    memcpy(&buttons, pad, sizeof buttons);
    memcpy(stick, (const uint8_t *)pad + 0x18, sizeof stick);
    // Same buttons and stick threshold used by the shop's pad navigation.
    return (buttons & 0xbu) || fabsf(stick[0]) > 0.1f || fabsf(stick[1]) > 0.1f;
}

static bool nt_lego_pda_touch_matches_mouse(const void *native, const float last_mouse[2]) {
    if (!native) return false;
    int32_t count;
    memcpy(&count, native, sizeof count);
    if (count != 1) return false;
    float position[2];
    memcpy(position, (const uint8_t *)native + sizeof count, sizeof position);
    return fabsf(position[0] - last_mouse[0]) <= 1.0f / 1280.0f + FLT_EPSILON &&
           fabsf(position[1] - last_mouse[1]) <= 1.0f / 720.0f + FLT_EPSILON;
}

static bool nt_lego_pda_has_other_touch(const void *device, const void *owner,
                                       const NtLegoPdaInput *input, const float last_mouse[2],
                                       bool captured) {
    // Called with g_lego_pda_lock held. dm_touch_set sends the same point to HID,
    // which rounds it to the Switch's 1280x720 touch grid.
    const void *native = device ? g_lego_touch_data(device) : NULL;
    int32_t count = 0;
    if (native) memcpy(&count, native, sizeof count);
    if (count <= 0) return false;
    if (count > 1 || input->thumbnail != owner ||
        (!input->pointer.count && !input->pending && !captured)) return true;
    return !nt_lego_pda_touch_matches_mouse(native, last_mouse);
}

static bool nt_lego_grid_has_other_touch(const void *device, const void *owner) {
    const bool captured = g_lego_grid_contact.list == owner && g_lego_grid_contact.press_id == g_lego_pda_press_id &&
                          g_lego_grid_contact.epoch == atomic_load(&g_lego_pda_cancel_epoch);
    return nt_lego_pda_has_other_touch(device, g_lego_pda.click_only ? owner : NULL,
                                      &g_lego_pda, g_lego_pda_last_mouse,
                                      g_lego_pda.click_only && captured);
}

static void nt_lego_pda_abandon_grid_contact(void) {
    pthread_mutex_lock(&g_lego_pda_lock);
    if (g_lego_pda.thumbnail == g_lego_grid_contact.list &&
        g_lego_pda_press_id == g_lego_grid_contact.press_id &&
        atomic_load(&g_lego_pda_cancel_epoch) == g_lego_grid_contact.epoch) {
        g_lego_pda_ignore_until_up = g_lego_pda.pointer.count != 0;
        nt_lego_pda_abort(&g_lego_pda);
        atomic_fetch_add(&g_lego_pda_cancel_epoch, 1);
    }
    pthread_mutex_unlock(&g_lego_pda_lock);
    g_lego_grid_contact = (NtLegoGridContact){0};
}

static void nt_lego_pda_cancel_grid_contact(const uint8_t *list) {
    nt_lego_pda_abandon_grid_contact();
    uint8_t *trigger = (uint8_t *)list + 0xb0;
    void *touch = trigger + 0x120;
    if (nt_lego_pda_pointer(trigger, 0x110) == list + 0x40) {
        g_lego_grid_release((void *)list, touch);
        g_lego_grid_clear_target(trigger);
    }
    // The device can disappear before stock Update can emit a release.
    g_lego_touch_update(touch, NULL, 0.0f);
}

static void nt_lego_pda_update_grid_touch(void *trigger, void *pad, float dt) {
    const uint8_t *hud = NULL, *list = NULL;
    int player;
    for (player = 0; player < NT_LEGO_LOCAL_PLAYERS; ++player) {
        const NtLegoCostumeView view = nt_lego_pda_costume_view(player);
        if (view.list && trigger == view.list + 0xb0) {
            hud = view.hud;
            list = view.list;
            break;
        }
    }
    const void *device = nt_lego_pda_touch_device(pad);
    const uint8_t *captured_list = g_lego_grid_contact.list;
    const bool captured = captured_list && trigger == captured_list + 0xb0;
    if (!list || !device || pad != nt_lego_pda_pad(player) ||
        nt_lego_pda_pad_navigating(pad)) {
        if (captured) nt_lego_pda_cancel_grid_contact(captured_list);
        g_lego_thumbnail_update(trigger, pad, dt);
        return;
    }

    pthread_mutex_lock(&g_lego_pda_lock);
    const uint64_t press_id = g_lego_pda_press_id;
    const uint64_t epoch = atomic_load(&g_lego_pda_cancel_epoch);
    const bool same_press = captured && g_lego_grid_contact.press_id == press_id &&
                            g_lego_grid_contact.epoch == epoch &&
                            g_lego_grid_contact.pad == pad && g_lego_grid_contact.device == device;
    const bool newer_press = captured && g_lego_grid_contact.press_id != press_id;
    NtLegoPdaSample sample = {0};
    if (g_lego_pda.thumbnail == list && g_lego_pda.click_only && g_lego_pda.pointer.count &&
        nt_lego_pda_recent(&g_lego_pda, clock_gettime_nsec_np(CLOCK_UPTIME_RAW)))
        sample = same_press && g_lego_pda.moved ? g_lego_pda.pointer : g_lego_pda.press;
    const bool mirrored_other = g_lego_pda.click_only && g_lego_pda.thumbnail != list &&
        (g_lego_pda.pointer.count || g_lego_pda.pending || (g_lego_grid_contact.list && !captured)) &&
        nt_lego_pda_touch_matches_mouse(g_lego_touch_data(device), g_lego_pda_last_mouse);
    const bool native_down = !mirrored_other && nt_lego_grid_has_other_touch(device, list);
    pthread_mutex_unlock(&g_lego_pda_lock);

    if (mirrored_other && !captured) {
        // The global HID touch can mirror the AppKit contact into a second grid.
        const NtLegoPdaSample *previous = g_lego_pda_scope;
        g_lego_pda_scope = &sample;
        g_lego_thumbnail_update(trigger, pad, dt);
        g_lego_pda_scope = previous;
        return;
    }
    if (captured && (!same_press || native_down)) {
        nt_lego_pda_cancel_grid_contact(list);
        if (!newer_press || native_down) {
            g_lego_thumbnail_update(trigger, pad, dt);
            return;
        }
    }
    if (native_down) {
        g_lego_thumbnail_update(trigger, pad, dt);
        return;
    }
    float held_seconds;
    memcpy(&held_seconds, (const uint8_t *)trigger + 0x140, sizeof held_seconds);
    if (!same_press && (!sample.count || held_seconds > 0.0f)) {
        g_lego_thumbnail_update(trigger, pad, dt);
        return;
    }

    // The list's OnTap is empty. The card and Select still use the separate short-click path.
    g_lego_grid_contact = sample.count ? (NtLegoGridContact){list, hud + 0x170, pad, device, press_id, epoch} :
                                         (NtLegoGridContact){0};
    const NtLegoPdaSample *previous = g_lego_pda_scope;
    g_lego_pda_scope = &sample;
    g_lego_thumbnail_update(trigger, pad, dt);
    g_lego_pda_scope = previous;
    if (sample.count && atomic_load(&g_lego_pda_cancel_epoch) == epoch && nt_lego_pda_pointer(trigger, 0x110))
        nt_lego_prompts_player_input(player, true);
}

static NtLegoPdaSample nt_lego_pda_take_click(const void *owner, bool navigating, const void *device,
                                              uint64_t *epoch) {
    pthread_mutex_lock(&g_lego_pda_lock);
    const bool interrupted = navigating || nt_lego_grid_has_other_touch(device, owner);
    if (g_lego_pda.click_only && g_lego_pda.thumbnail == owner && interrupted) {
        if (device && g_lego_pda.pointer.count) g_lego_pda_ignore_until_up = true;
        nt_lego_pda_clear(&g_lego_pda);
    }
    NtLegoPdaSample sample = {0};
    if (!interrupted && g_lego_pda.click_only && g_lego_pda.thumbnail == owner) {
        bool cancel_release;
        sample = nt_lego_pda_read(
            &g_lego_pda, owner, clock_gettime_nsec_np(CLOCK_UPTIME_RAW), true, &cancel_release);
        // This path dispatches the completed click in this update.
        g_lego_pda.held_in_game = false;
    }
    *epoch = atomic_load(&g_lego_pda_cancel_epoch);
    pthread_mutex_unlock(&g_lego_pda_lock);
    return sample;
}

static void nt_lego_pda_convert_touch(void *touch, void *pad, const NtLegoPdaSample *sample, float dt) {
    const NtLegoPdaSample *previous = g_lego_pda_scope;
    g_lego_pda_scope = sample;
    g_lego_touch_update(touch, pad, dt);
    g_lego_pda_scope = previous;
}

static void nt_lego_pda_click_packets(void *press, void *release, void *pad, const NtLegoPdaSample *sample) {
    const NtLegoPdaSample empty = {0};
    nt_lego_pda_convert_touch(press, pad, sample, 1.0f / 60.0f);
    memcpy(release, press, 0x40);
    nt_lego_pda_convert_touch(release, pad, &empty, 0.0f);
}

static void nt_lego_pda_update_characters(void *shop, float dt) {
    const int previous_player = nt_lego_pda_shop_player(shop);
    if (previous_player >= 0) {
        nt_lego_pda_observe_costumes();
        nt_lego_pda_resolve_costume();
    }
    g_lego_shop_update(shop, dt);
    const int player = nt_lego_pda_shop_player(shop);
    if (previous_player < 0 && player < 0) return;
    nt_lego_pda_observe_costumes();
    nt_lego_pda_resolve_costume();
    const uint8_t *hud = nt_lego_pda_live_hud(player);
    const uint8_t *list = nt_lego_pda_character_list(hud, shop);
    void *pad = list ? nt_lego_pda_pad(player) : NULL;
    const void *device = nt_lego_pda_touch_device(pad);
    const bool navigating = pad && nt_lego_pda_pad_navigating(pad);
    const uint8_t *captured_list = g_lego_grid_contact.list;
    if (captured_list && g_lego_grid_contact.shop == shop) {
        if (!hud || nt_lego_pda_pointer(shop, 0x3a8) != captured_list ||
            nt_lego_pda_pointer(captured_list, 0x270) != shop)
            nt_lego_pda_abandon_grid_contact();
        else if (!list || !device || navigating || g_lego_grid_contact.pad != pad ||
                 g_lego_grid_contact.device != device)
            nt_lego_pda_cancel_grid_contact(captured_list);
    }
    if (!list) return;
    // Let navigation cancel a queued click even during a touch-device gap.
    if (!navigating && !device) return;
    uint64_t epoch;
    const NtLegoPdaSample sample = nt_lego_pda_take_click(list, navigating, g_lego_grid_bound ? device : NULL, &epoch);
    if (!sample.count) return;

    // Let the guest construct both DRCTouch packets with its own coordinate conversion.
    _Alignas(8) uint8_t press[0x40] = {0}, release[0x40];
    nt_lego_pda_click_packets(press, release, pad, &sample);

    void *card = nt_lego_pda_find_card(shop, press, g_lego_card_vtable);
    void *select = card ? NULL : nt_lego_pda_find_select(hud, press);
    if (select) {
        if (atomic_load(&g_lego_pda_cancel_epoch) != epoch) return;
        g_lego_pda_select_press(select, press);
        const uint8_t *current_hud = nt_lego_pda_live_hud(player);
        if (current_hud == hud && nt_lego_pda_character_list(current_hud, shop) == list &&
            nt_lego_pda_pad(player) == pad && nt_lego_pda_touch_device(pad) == device &&
            nt_lego_pda_find_select(current_hud, press) == select &&
            atomic_load(&g_lego_pda_cancel_epoch) == epoch) {
            nt_lego_prompts_player_input(player, true);
            g_lego_pda_select_release(select, release);
            if (g_lego_pda_trace) LOG("LEGO City: costume select released x=%.3f y=%.3f", sample.x, sample.y);
        }
        return;
    }
    if (!card || atomic_load(&g_lego_pda_cancel_epoch) != epoch) {
        if (g_lego_pda_trace)
            LOG("LEGO City: costume tap %s x=%.3f y=%.3f", card ? "cancelled" : "missed", sample.x, sample.y);
        return;
    }
    g_lego_pda_card_press(card, press);
    const uint8_t *current_hud = nt_lego_pda_live_hud(player);
    const bool same_target = current_hud == hud && nt_lego_pda_character_list(current_hud, shop) == list &&
        nt_lego_pda_pad(player) == pad && nt_lego_pda_touch_device(pad) == device &&
        nt_lego_pda_find_card(shop, press, g_lego_card_vtable) == card &&
        atomic_load(&g_lego_pda_cancel_epoch) == epoch;
    if (same_target) {
        uint16_t preview_id = 0;
        if (g_lego_pda_trace) memcpy(&preview_id, (const uint8_t *)card + 0x268, sizeof preview_id);
        nt_lego_prompts_player_input(player, true);
        g_lego_pda_card_release(card, release);
        if (g_lego_pda_trace)
            LOG("LEGO City: costume preview player=%u id=%u", (unsigned)player, (unsigned)preview_id);
    }
    if (g_lego_pda_trace)
        LOG("LEGO City: costume tap %s x=%.3f y=%.3f", same_target ? "released" : "target changed",
            sample.x, sample.y);
}

static int nt_lego_pda_wheel_index(const void *selector) {
    // The guest uses a separate 32-bit selector index per player.
    int32_t index;
    memcpy(&index, (const uint8_t *)selector + 0x7c, sizeof index);
    return index;
}

static int nt_lego_pda_wheel_player(const uint8_t *wheel) {
    uint32_t player;
    memcpy(&player, wheel + 0xd4, sizeof player);
    return player < NT_LEGO_LOCAL_PLAYERS ? (int)player : -1;
}

static void *nt_lego_pda_wheel_card(const uint8_t *wheel, const void *touch) {
    uint8_t *card = nt_lego_pda_find_card(wheel, touch, g_lego_wheel_card_vtable);
    if (!card || !g_lego_card_usable(card)) return NULL;
    const uint8_t index = card[0x2a0];
    return index < 8 && nt_lego_pda_pointer(wheel, 0x40 + index * sizeof(void *)) == card ? card : NULL;
}

static bool nt_lego_pda_costume_hit(NtLegoCostumeView view, const void *root_hit, const void *touch) {
    if (view.wheel) return root_hit && nt_lego_pda_wheel_card(view.wheel, touch) == root_hit;
    if (!view.list) return false;
    if (root_hit) {
        return root_hit == nt_lego_pda_find_card(view.hud + 0x170, touch, g_lego_card_vtable) ||
               root_hit == nt_lego_pda_find_select(view.hud, touch);
    }
    const void *targets = view.list + 0x230;
    return nt_lego_pda_pointer(view.list + 0xb0, 0x108) == targets &&
           nt_lego_pda_targets_include(targets, view.list + 0x40) &&
           g_lego_pda_find_target(targets, touch) == view.list + 0x40;
}

static void nt_lego_pda_resolve_costume(void) {
    pthread_mutex_lock(&g_lego_pda_lock);
    const bool waiting = g_lego_pda.thumbnail == &g_lego_costume_pointer &&
                         (g_lego_pda.pending || g_lego_pda.pointer.count);
    const NtLegoPdaSample press = g_lego_pda.press;
    const uint64_t id = g_lego_pda_press_id, epoch = atomic_load(&g_lego_pda_cancel_epoch);
    pthread_mutex_unlock(&g_lego_pda_lock);
    if (!waiting) return;

    void *pad = nt_lego_pda_first_pad();
    if (!nt_lego_pda_touch_device(pad)) pad = nt_lego_pda_pad(1);
    if (!nt_lego_pda_touch_device(pad)) return;
    const uint8_t *manager = nt_lego_pda_pointer(nt_lego_pda_live_system(), 0x138);
    if (!manager) return;
    const void *roots = nt_lego_pda_pointer(manager + 0x1758, 0x108);
    const void *target = NULL;
    if (roots == manager + 0x18d8) {
        _Alignas(8) uint8_t touch[0x40] = {0};
        nt_lego_pda_convert_touch(touch, pad, &press, 1.0f / 60.0f);
        const void *root_hit = g_lego_pda_find_target(roots, touch);
        for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
            const NtLegoCostumeView view = g_lego_costume_views[i];
            if (!view.hud || !nt_lego_pda_targets_include(roots, view.hud + 0x18) ||
                !nt_lego_pda_costume_hit(view, root_hit, touch)) continue;
            if (target) {
                target = NULL;
                break;
            }
            target = nt_lego_pda_costume_panel(view);
        }
    }

    pthread_mutex_lock(&g_lego_pda_lock);
    if (id == g_lego_pda_press_id && atomic_load(&g_lego_pda_cancel_epoch) == epoch &&
        g_lego_pda.thumbnail == &g_lego_costume_pointer) {
        if (target) g_lego_pda.thumbnail = target;
        else {
            g_lego_pda_ignore_until_up |= g_lego_pda.pointer.count != 0;
            nt_lego_pda_abort(&g_lego_pda);
        }
    }
    pthread_mutex_unlock(&g_lego_pda_lock);
}

static void nt_lego_pda_update_wheel(void *owner, float dt) {
    const uint8_t *wheel = owner;
    const int player = nt_lego_pda_wheel_player(wheel);
    const uint8_t *hud = nt_lego_pda_live_hud(player);
    const bool matches = hud && hud + 0x7d0 == wheel;
    const void *selector = matches ? nt_lego_pda_pointer(wheel, 0xc0) : NULL;
    const bool active = selector && nt_lego_pda_wheel(hud) == wheel;
    const int previous_index = active ? nt_lego_pda_wheel_index(selector) : -1;
    if (matches) nt_lego_pda_observe_costumes();
    g_lego_wheel_update(owner, dt);
    if (!matches) return;
    nt_lego_pda_observe_costumes();
    nt_lego_pda_resolve_costume();
    if (!active || nt_lego_pda_wheel(nt_lego_pda_live_hud(player)) != wheel ||
        nt_lego_pda_wheel_player(wheel) != player || nt_lego_pda_pointer(wheel, 0xc0) != selector) {
        pthread_mutex_lock(&g_lego_pda_lock);
        if (g_lego_pda.click_only && g_lego_pda.thumbnail == wheel) nt_lego_pda_clear(&g_lego_pda);
        pthread_mutex_unlock(&g_lego_pda_lock);
        return;
    }

    void *pad = nt_lego_pda_pad(player);
    const void *device = nt_lego_pda_touch_device(pad);
    const bool navigating = nt_lego_pda_wheel_index(selector) != previous_index ||
                            (pad && nt_lego_pda_pad_navigating(pad));
    if (!navigating && !device) return;
    uint64_t epoch;
    const NtLegoPdaSample sample = nt_lego_pda_take_click(wheel, navigating, NULL, &epoch);
    if (!sample.count) return;

    _Alignas(8) uint8_t press[0x40] = {0}, release[0x40];
    nt_lego_pda_click_packets(press, release, pad, &sample);
    void *card = nt_lego_pda_wheel_card(wheel, press);
    if (!card || atomic_load(&g_lego_pda_cancel_epoch) != epoch) return;

    // The guest may change the selection or advance the screen while handling the click.
    // Dispatch after Wheel::Update has finished reading the current wheel.
    g_lego_wheel_card_press(card, press);
    if (nt_lego_pda_wheel(nt_lego_pda_live_hud(player)) == wheel &&
        nt_lego_pda_wheel_player(wheel) == player &&
        nt_lego_pda_pad(player) == pad && nt_lego_pda_touch_device(pad) == device &&
        nt_lego_pda_pointer(wheel, 0xc0) == selector &&
        nt_lego_pda_wheel_card(wheel, press) == card &&
        atomic_load(&g_lego_pda_cancel_epoch) == epoch) {
        nt_lego_prompts_player_input(player, true);
        g_lego_pda_card_release(card, release);
    }
}

static void nt_lego_pda_cancel_map(NtLegoMap *state, uint8_t *manipulator, uint8_t *trigger) {
    state->capture = state->pad = state->device = NULL;
    // Cancel only the target borrowed by this adapter. OnRelease clears the
    // manipulator's drag flags. Clear the trigger's deferred tap as well.
    if (nt_lego_pda_pointer(trigger, 0x110) == manipulator + 0x18) {
        g_lego_map_release(manipulator, trigger + 0x120);
        g_lego_grid_clear_target(trigger);
        trigger[0x160] = 0;
        trigger[0x161] = 0;
    }
    g_lego_touch_update(trigger + 0x120, NULL, 0.0f);
}

static bool nt_lego_pda_pad_moves_map(const uint8_t *pad) {
    // Stock pans with 0x5a/0x5b and zooms with 0x59. The three
    // unsigned axes have the same normalized dead zone of +/-0.1.
    for (size_t offset = 0x59; offset <= 0x5b; ++offset) {
        if (pad[offset] < 115 || pad[offset] > 140) return true;
    }
    return nt_lego_pda_pad_navigating(pad);
}

static bool nt_lego_pda_map_open(const uint8_t *player, const uint8_t *manipulator) {
    return player && nt_lego_pda_pointer(player, 0x370) == manipulator &&
           player[0xed8] && player[0xf5c] && !player[0xf5d] &&
           manipulator[0x438] && manipulator[0x439] && nt_lego_pda_modal_closed();
}

static void nt_lego_pda_update_map_wheel(int index, uint8_t *manipulator, const void *pad, const void *device,
                                         bool ready, uint64_t epoch) {
    pthread_mutex_lock(&g_lego_pda_lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NtLegoMap *state = &g_lego_maps[index];
    NtLegoMapWheel *wheel = &state->wheel;
    const bool touching = state->input.thumbnail == manipulator &&
                          (state->input.pointer.count || state->input.pending);
    int step = 0;
    if (ready && !touching && atomic_load(&g_lego_pda_cancel_epoch) == epoch &&
        !nt_lego_pda_has_other_touch(device, manipulator, &state->input, state->last_mouse, false)) {
        const NtLegoMapOwner owner = {manipulator, pad, device};
        if (!nt_lego_map_same_owner(owner, wheel->owner) || !nt_lego_pda_fresh(now, wheel->observed_ns) ||
            !nt_lego_pda_fresh(now, wheel->queued_ns)) wheel->notches = 0.0f;
        wheel->owner = owner;
        wheel->observed_ns = now;
        if (wheel->notches >= 1.0f) step = 1;
        if (wheel->notches <= -1.0f) step = -1;
        wheel->notches -= (float)step;
    } else if (wheel->owner.map == manipulator) {
        *wheel = (NtLegoMapWheel){0};
    }
    pthread_mutex_unlock(&g_lego_pda_lock);
    if (step && atomic_load(&g_lego_pda_cancel_epoch) == epoch) {
        nt_lego_prompts_player_input(index, true);
        g_lego_map_adjust_zoom(manipulator, step);
    }
}

static void nt_lego_pda_deliver_pointer(uint8_t *trigger, void *pad, float dt,
                                        const NtLegoPdaSample *sample, void *target, void *stock_targets) {
    // The guest borrows this list during Update. Only the chosen game target
    // can persist beyond the call.
    NtLegoTouchTargets only_target = {&target, 1, 1};
    const NtLegoPdaSample *previous = g_lego_pda_scope;
    g_lego_pda_scope = sample;
    g_lego_touch_update(trigger + 0x120, pad, dt);
    g_lego_pda_scope = previous;
    g_lego_pda_set_targets(trigger, &only_target);
    g_lego_pda_update_trigger(trigger, trigger + 0x120, dt);
    g_lego_pda_set_targets(trigger, stock_targets);
}

static const uint8_t *nt_lego_pda_corner_button(const uint8_t *manager, const void *roots, int index,
                                                 const void *chosen, bool require_usable) {
    if (!g_lego_corner_button_vtable || !manager || roots != manager + 0x18d8) return NULL;
    const uint8_t *player = nt_lego_pda_pointer(manager, 0x1728 + sizeof(void *) * index);
    if (!player) return NULL;
    const uint8_t *menu = player + 0xee0;
    uint32_t owner;
    memcpy(&owner, menu + 0x70, sizeof owner);
    const uint8_t *parent = menu + 0x18;
    if (owner != (uint32_t)index || !menu[0x38] || !nt_lego_pda_targets_include(roots, parent)) return NULL;

    // Both buttons are constructed by GroupCornerHub and registered as
    // children of this player's MapMenu by CreateStuff.
    const uint8_t *hub = nt_lego_pda_pointer(player + 0x1170, 0x28);
    static const size_t offsets[] = {0x70, 0x260};
    if (!hub) return NULL;
    memcpy(&owner, hub + 0x964, sizeof owner);
    if (owner != (uint32_t)index) return NULL;
    for (size_t i = 0; i < sizeof offsets / sizeof offsets[0]; ++i) {
        const uint8_t *button = hub + offsets[i];
        if ((!chosen || chosen == button) && nt_lego_pda_pointer(button, 0) == g_lego_corner_button_vtable &&
            (!require_usable || (button[0x1bc] && button[0x1bd] && !button[0x1be])) &&
            nt_lego_pda_targets_include((const NtLegoTouchTargets *)(parent + 0x10), button))
            return button;
    }
    return NULL;
}

static void nt_lego_pda_corner_abort_input(NtLegoPdaInput *input) {
    pthread_mutex_lock(&g_lego_pda_lock);
    g_lego_pda_ignore_until_up |= input->pointer.count != 0;
    nt_lego_pda_abort(input);
    pthread_mutex_unlock(&g_lego_pda_lock);
}

static void nt_lego_pda_corner_cancel(const uint8_t *manager, uint8_t *trigger, const void *roots) {
    const NtLegoCornerCapture previous = g_lego_corner_capture;
    g_lego_corner_capture = (NtLegoCornerCapture){0};
    if (!previous.input) return;
    nt_lego_pda_corner_abort_input(previous.input);
    if (manager != previous.manager || nt_lego_pda_pointer(trigger, 0x110) != previous.button) return;
    uint8_t *button = (uint8_t *)nt_lego_pda_corner_button(manager, roots, previous.player, previous.button, false);
    if (button && previous.contact_down) {
        // PDAButton::OnRelease skips the click when its drag cancellation bit is set.
        button[0x1c2] = 1;
        g_lego_pda_release_target(trigger, trigger + 0x120);
    }
    g_lego_grid_clear_target(trigger);
    trigger[0x160] = 0;
    trigger[0x161] = 0;
    memset(trigger + 0x164, 0, sizeof(uint32_t));
    g_lego_touch_update(trigger + 0x120, NULL, 0.0f);
    if (button) button[0x1c2] = previous.prior_drag_cancel;
}

static bool nt_lego_pda_update_corner(NtLegoPdaInput *input, const void *owner,
                                       const NtLegoPdaSample *sample, bool blocked, uint64_t epoch, float dt) {
    const NtLegoCornerCapture previous = g_lego_corner_capture;
    const bool captured = previous.input == input;
    if (!captured && (previous.input || blocked || !sample->count || !g_lego_corner_button_vtable)) return false;

    const uint8_t *manager = nt_lego_pda_pointer(nt_lego_pda_live_system(), 0x138);
    uint8_t *trigger = manager ? (uint8_t *)manager + 0x1758 : NULL;
    void *roots = nt_lego_pda_pointer(trigger, 0x108);
    const void *target = nt_lego_pda_pointer(trigger, 0x110);
    int player = previous.player;
    const uint8_t *button = NULL;
    if (captured) {
        if (!blocked && previous.owner == owner && previous.manager == manager && previous.epoch == epoch &&
            target == previous.button && nt_lego_pda_modal_closed())
            button = nt_lego_pda_corner_button(manager, roots, player, target, true);
        if (!button) {
            nt_lego_pda_corner_cancel(manager, trigger, roots);
            return true;
        }
    } else {
        if (!manager || roots != manager + 0x18d8 || target || !nt_lego_pda_modal_closed()) return false;
        void *pad = nt_lego_pda_first_pad();
        if (!nt_lego_pda_touch_device(pad)) {
            if (!nt_lego_pda_corner_button(manager, roots, 1, NULL, true)) return false;
            pad = nt_lego_pda_pad(1);
            if (!nt_lego_pda_touch_device(pad)) return false;
        }
        _Alignas(8) uint8_t press[0x40] = {0};
        nt_lego_pda_convert_touch(press, pad, sample, dt);
        target = g_lego_pda_find_target(roots, press);
        if (!target) return false;
        for (player = 0; player < NT_LEGO_LOCAL_PLAYERS; ++player) {
            button = nt_lego_pda_corner_button(manager, roots, player, target, true);
            if (button) break;
        }
        if (!button) return false;
        if (input != &g_lego_maps[player].input) {
            const uint8_t *owner_manager = nt_lego_pda_player_manager(manager, player);
            const uint8_t *map = nt_lego_pda_pointer(owner_manager, 0x370);
            if (map && nt_lego_pda_map_open(owner_manager, map)) return false;
        }
    }

    void *pad = nt_lego_pda_pad(player);
    const void *device = nt_lego_pda_touch_device(pad);
    const float *last = nt_lego_pda_last_mouse(input);
    pthread_mutex_lock(&g_lego_pda_lock);
    const bool eligible = device && !nt_lego_pda_pad_moves_map(pad) && atomic_load(&g_lego_pda_cancel_epoch) == epoch &&
        (!captured || (pad == previous.pad && device == previous.device)) &&
        !nt_lego_pda_has_other_touch(device, owner, input, last, captured);
    pthread_mutex_unlock(&g_lego_pda_lock);
    if (!eligible) {
        if (captured) nt_lego_pda_corner_cancel(manager, trigger, roots);
        else nt_lego_pda_corner_abort_input(input);
        return true;
    }

    // Keep guest drag cancellation local to this mouse contact.
    const uint8_t prior_drag_cancel = captured ? previous.prior_drag_cancel : button[0x1c2];
    if (!captured) ((uint8_t *)button)[0x1c2] = 0;
    nt_lego_pda_deliver_pointer(trigger, pad, dt, sample, (void *)button, roots);
    if (manager != nt_lego_pda_pointer(nt_lego_pda_live_system(), 0x138)) {
        g_lego_corner_capture = (NtLegoCornerCapture){0};
        if (sample->count) nt_lego_pda_corner_abort_input(input);
        return true;
    }
    target = nt_lego_pda_pointer(trigger, 0x110);
    roots = nt_lego_pda_pointer(trigger, 0x108);
    if ((sample->count || trigger[0x161]) && target == button) {
        g_lego_corner_capture = (NtLegoCornerCapture){
            .input = input, .owner = owner, .pad = pad, .device = device, .manager = manager,
            .button = button, .epoch = epoch, .player = player, .prior_drag_cancel = prior_drag_cancel,
            .contact_down = sample->count != 0,
        };
        if (atomic_load(&g_lego_pda_cancel_epoch) != epoch) nt_lego_pda_corner_cancel(manager, trigger, roots);
        else if (sample->count) nt_lego_prompts_player_input(player, true);
    } else {
        g_lego_corner_capture = (NtLegoCornerCapture){0};
        if (nt_lego_pda_corner_button(manager, roots, player, button, false))
            ((uint8_t *)button)[0x1c2] = prior_drag_cancel;
        if (target == button) g_lego_grid_clear_target(trigger);
        if (sample->count) nt_lego_pda_corner_abort_input(input);
    }
    return true;
}

static void nt_lego_pda_update_map(void *owner, float dt) {
    uint8_t *manipulator = owner;
    const uint8_t *manager = nt_lego_pda_pointer(nt_lego_pda_live_system(), 0x138);
    const uint8_t *player_manager = NULL;
    int player = 0;
    for (; player < NT_LEGO_LOCAL_PLAYERS; ++player) {
        player_manager = nt_lego_pda_player_manager(manager, player);
        if (nt_lego_pda_pointer(player_manager, 0x370) == manipulator ||
            g_lego_maps[player].capture == manipulator) break;
    }
    if (player == NT_LEGO_LOCAL_PLAYERS) {
        g_lego_map_update(owner, dt);
        return;
    }

    NtLegoMap *state = &g_lego_maps[player];
    const bool captured = state->capture == manipulator;
    uint8_t *trigger = manipulator + 0x2b8;
    void *pad = nt_lego_pda_pad(player);
    const void *device = nt_lego_pda_touch_device(pad);
    const bool active = nt_lego_pda_map_open(player_manager, manipulator);
    const bool pad_moves_map = device && nt_lego_pda_pad_moves_map(pad);
    const bool available = active && manipulator[0x43b] && nt_lego_pda_pointer(manipulator, 0x710) &&
                           device && !pad_moves_map &&
                           !nt_lego_pda_pointer(trigger, 0x108);
    const void *root_list = manager ? nt_lego_pda_pointer(manager + 0x1758, 0x108) : NULL;
    const uint8_t *other_player = nt_lego_pda_player_manager(manager, 1 - player);
    const uint8_t *other_map = nt_lego_pda_pointer(other_player, 0x370);
    const bool other_map_open = other_map && nt_lego_pda_map_open(other_player, other_map);
    const bool corner_available = active &&
        (nt_lego_pda_corner_button(manager, root_list, player, NULL, true) ||
         (!other_map_open && nt_lego_pda_corner_button(manager, root_list, 1 - player, NULL, true)));
    const bool can_read_pointer = available || corner_available;

    pthread_mutex_lock(&g_lego_pda_lock);
    const uint64_t epoch = atomic_load(&g_lego_pda_cancel_epoch);
    const bool already_cancelled = captured && (epoch != state->capture_epoch ||
        state->pad != pad || state->device != device);
    const bool competing_touch = available && nt_lego_pda_has_other_touch(
        device, manipulator, &state->input, state->last_mouse, captured && !already_cancelled);
    bool cancel_release = false;
    NtLegoPdaSample sample = {0};
    if (can_read_pointer && !competing_touch && !already_cancelled) {
        sample = nt_lego_pda_read(&state->input, manipulator,
                                 clock_gettime_nsec_np(CLOCK_UPTIME_RAW), false, &cancel_release);
        state->input.keep_motion = true;
    } else if (state->input.thumbnail == manipulator) {
        g_lego_pda_ignore_until_up |= state->input.pointer.count != 0;
        nt_lego_pda_clear(&state->input);
    }
    pthread_mutex_unlock(&g_lego_pda_lock);

    const bool blocked = !can_read_pointer || competing_touch || already_cancelled || cancel_release ||
        atomic_load(&g_lego_pda_cancel_epoch) != epoch;
    const bool corner = !captured && nt_lego_pda_update_corner(&state->input, manipulator, &sample, blocked, epoch, dt);
    if (!available || blocked) {
        if (captured) nt_lego_pda_cancel_map(state, manipulator, trigger);
    } else if (!corner && (sample.count || captured)) {
        void *target = manipulator + 0x18;
        nt_lego_pda_deliver_pointer(trigger, pad, dt, &sample, target, NULL);
        if (sample.count && atomic_load(&g_lego_pda_cancel_epoch) == epoch &&
            nt_lego_pda_pointer(trigger, 0x110) == target)
            nt_lego_prompts_player_input(player, true);
        state->capture = sample.count || trigger[0x161] ? manipulator : NULL;
        state->pad = pad;
        state->device = device;
        state->capture_epoch = epoch;
        if (!state->capture && nt_lego_pda_pointer(trigger, 0x110) == target)
            g_lego_grid_clear_target(trigger);
    }
    g_lego_map_update(owner, dt);
    // Stock can change the map state during Update. Recheck ownership before
    // touching the manipulator, and leave the release frame to the tap/drag.
    const uint8_t *current_manager = nt_lego_pda_pointer(nt_lego_pda_live_system(), 0x138);
    const bool still_open = active && manager == current_manager &&
        nt_lego_pda_map_open(nt_lego_pda_player_manager(current_manager, player), manipulator);
    const void *current_pad = still_open ? nt_lego_pda_pad(player) : NULL;
    const void *current_device = nt_lego_pda_touch_device(current_pad);
    const bool zoom_ready = still_open && current_device && current_pad == pad && current_device == device &&
                            !pad_moves_map && !nt_lego_pda_pad_moves_map(current_pad) &&
                            !corner && !captured && !sample.count && manipulator[0x43c] && !manipulator[0x43f] &&
                            !nt_lego_pda_pointer(trigger, 0x110) && !trigger[0x161];
    nt_lego_pda_update_map_wheel(player, manipulator, current_pad, current_device, zoom_ready, epoch);
}

static bool nt_lego_pda_targets_include(const NtLegoTouchTargets *list, const void *target) {
    if (!list->targets || list->count > list->capacity) return false;
    for (uint32_t i = 0; i < list->count; ++i) {
        if (list->targets[i] == target) return true;
    }
    return false;
}

static bool nt_lego_pda_scanner_button(const uint8_t *hud, const uint8_t *button) {
    return hud && (button == hud + 0x190 || button == hud + 0x208);
}

static const uint8_t *nt_lego_pda_scanner_hud(const uint8_t *manager, int index) {
    const uint8_t *player = nt_lego_pda_pointer(manager, 0x1728 + sizeof(void *) * index);
    const uint8_t *scanner = nt_lego_pda_pointer(player, 0x15e0);
    return scanner ? scanner + 0x5a0 : NULL;
}

static bool nt_lego_pda_scanner_hud_ready(const uint8_t *hud, const void *targets, int index) {
    if (!nt_lego_pda_pointer(hud, 0x40) || (hud[8] & 6u) != 6u) return false;
    uint32_t owner;
    memcpy(&owner, hud + 0x58, sizeof owner);
    return owner == (uint32_t)index && nt_lego_pc_scanner_ready(index) &&
           nt_lego_pda_targets_include(targets, hud);
}

typedef struct {
    NtLegoPdaInput *input;
    const void *owner;
} NtLegoPointerDestination;

static NtLegoPointerDestination nt_lego_pda_mixed_destination(const NtLegoMixedScene *scene,
        const uint8_t *manager, const void *roots, const uint8_t *const huds[NT_LEGO_LOCAL_PLAYERS],
        const uint8_t *const maps[NT_LEGO_LOCAL_PLAYERS], const void *touch) {
    const void *hit = g_lego_pda_find_target(roots, touch);
    const bool live_scanner = manager == scene->scanner_root;
    const NtLegoPointerDestination scanner_input = {&g_lego_scanner_pointer, manager};

    const void *costume = NULL;
    for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
        const uint8_t *map = maps[i];
        const bool live_map = map && map == scene->maps[i];
        const NtLegoPointerDestination map_input = {&g_lego_maps[i].input, map};
        if (live_map && hit == map + 0x18 && map[0x43b] && nt_lego_pda_pointer(map, 0x710)) return map_input;
        if (live_scanner && huds[i] == scene->scanner_huds[i] && nt_lego_pda_scanner_button(huds[i], hit))
            return scanner_input;
        if (hit && nt_lego_pda_modal_closed() &&
            nt_lego_pda_corner_button(manager, roots, i, hit, true)) {
            if (live_map) return map_input;
            if (live_scanner && !map) return scanner_input;
            break;
        }
        const NtLegoCostumeView view = nt_lego_pda_costume_view(i);
        const NtLegoCostumeView observed = scene->costumes[i];
        if (!view.hud || view.hud != observed.hud || view.list != observed.list || view.wheel != observed.wheel ||
            !nt_lego_pda_targets_include(roots, view.hud + 0x18) || !nt_lego_pda_costume_hit(view, hit, touch)) continue;
        if (costume) return (NtLegoPointerDestination){0};
        costume = nt_lego_pda_costume_panel(view);
    }
    return costume ? (NtLegoPointerDestination){&g_lego_pda, costume} : (NtLegoPointerDestination){0};
}

static void nt_lego_pda_resolve_mixed(const uint8_t *manager, const void *roots,
    const uint8_t *const huds[NT_LEGO_LOCAL_PLAYERS], const uint8_t *const maps[NT_LEGO_LOCAL_PLAYERS], float dt) {
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pthread_mutex_lock(&g_lego_pda_lock);
    const bool waiting = nt_lego_pda_mixed_waiting();
    if (!waiting || !nt_lego_pda_recent(&g_lego_mixed_pointer, now)) {
        if (waiting) {
            g_lego_pda_ignore_until_up |= g_lego_mixed_pointer.pointer.count != 0;
            nt_lego_pda_clear(&g_lego_mixed_pointer);
        }
        pthread_mutex_unlock(&g_lego_pda_lock);
        return;
    }
    const NtLegoPdaSample press = g_lego_mixed_pointer.press;
    const NtLegoMixedScene scene = g_lego_mixed_scene;
    const uint64_t id = g_lego_mixed_press_id, epoch = atomic_load(&g_lego_pda_cancel_epoch);
    pthread_mutex_unlock(&g_lego_pda_lock);
    NtLegoPointerDestination destination = {0};
    if (press.count && manager && roots == manager + 0x18d8 &&
        !nt_lego_pda_pointer(manager + 0x1758, 0x110)) {
        void *pad = nt_lego_pda_first_pad();
        if (!nt_lego_pda_touch_device(pad)) pad = nt_lego_pda_pad(1);
        if (!nt_lego_pda_touch_device(pad)) return;
        _Alignas(8) uint8_t touch[0x40] = {0};
        nt_lego_pda_convert_touch(touch, pad, &press, dt);
        destination = nt_lego_pda_mixed_destination(&scene, manager, roots, huds, maps, touch);
    }
    pthread_mutex_lock(&g_lego_pda_lock);
    if (id == g_lego_mixed_press_id && atomic_load(&g_lego_pda_cancel_epoch) == epoch &&
        nt_lego_pda_mixed_waiting()) {
        NtLegoPdaInput *input = destination.input;
        const bool map = input == &g_lego_maps[0].input || input == &g_lego_maps[1].input;
        const bool complete = !g_lego_mixed_pointer.pointer.count;
        if (input && !input->pointer.count && !input->pending && !input->held_in_game &&
            (map || !complete || g_lego_mixed_pointer.pending)) {
            *input = g_lego_mixed_pointer;
            input->thumbnail = destination.owner;
            input->observed_ns = now;
            input->click_only = input == &g_lego_pda;
            input->keep_motion = map;
            if (!map) {
                input->unread_motion.count = 0;
                input->motion_end.count = 0;
                input->motion_distance2 = 0.0f;
            }
            if (input->click_only) ++g_lego_pda_press_id;
            else input->pending = true;
            const NtLegoPdaSample point = input->pointer.count ? input->pointer :
                input->motion_end.count ? input->motion_end :
                input->unread_motion.count ? input->unread_motion : input->press;
            float *last = nt_lego_pda_last_mouse(input);
            last[0] = point.x;
            last[1] = point.y;
            if (input->pointer.count) g_lego_mixed_route = input;
        } else {
            g_lego_pda_ignore_until_up |= g_lego_mixed_pointer.pointer.count != 0;
        }
        nt_lego_pda_clear(&g_lego_mixed_pointer);
    }
    pthread_mutex_unlock(&g_lego_pda_lock);
}

static void nt_lego_pda_resolve_map_scroll(const uint8_t *manager, const void *roots,
        const uint8_t *const maps[NT_LEGO_LOCAL_PLAYERS], float dt) {
    NtLegoMapScroll events[sizeof g_lego_map_scrolls / sizeof *g_lego_map_scrolls];
    pthread_mutex_lock(&g_lego_pda_lock);
    const size_t count = g_lego_map_scroll_count;
    memcpy(events, g_lego_map_scrolls, count * sizeof *events);
    g_lego_map_scroll_count = 0;
    const uint64_t epoch = atomic_load(&g_lego_pda_cancel_epoch);
    pthread_mutex_unlock(&g_lego_pda_lock);
    if (!count || !manager || roots != manager + 0x18d8) return;
    void *pad = nt_lego_pda_first_pad();
    if (!nt_lego_pda_touch_device(pad)) pad = nt_lego_pda_pad(1);
    if (!nt_lego_pda_touch_device(pad)) return;

    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (size_t j = 0; j < count; ++j) {
        const NtLegoMapScroll *event = &events[j];
        if (!nt_lego_pda_fresh(now, event->time)) continue;
        const NtLegoPdaSample point = {.count = 1, .x = event->x, .y = event->y};
        _Alignas(8) uint8_t touch[0x40] = {0};
        nt_lego_pda_convert_touch(touch, pad, &point, dt);
        const void *hit = g_lego_pda_find_target(roots, touch);
        for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
            const uint8_t *map = maps[i];
            if (!map || hit != map + 0x18 || !nt_lego_pda_pointer(map, 0x710)) continue;
            const void *owner_pad = nt_lego_pda_pad(i);
            const NtLegoMapOwner owner = {map, owner_pad, nt_lego_pda_touch_device(owner_pad)};
            pthread_mutex_lock(&g_lego_pda_lock);
            NtLegoMapWheel *wheel = &g_lego_maps[i].wheel;
            if (atomic_load(&g_lego_pda_cancel_epoch) == epoch && nt_lego_map_same_owner(owner, event->owners[i]) &&
                nt_lego_map_same_owner(owner, wheel->owner) &&
                nt_lego_pda_fresh(now, wheel->observed_ns)) {
                if (!nt_lego_pda_fresh(now, wheel->queued_ns)) wheel->notches = 0.0f;
                wheel->notches = fminf(3.0f, fmaxf(-3.0f, wheel->notches + event->notches));
                wheel->queued_ns = now;
            }
            pthread_mutex_unlock(&g_lego_pda_lock);
            break;
        }
    }
}

static void nt_lego_pda_cancel_scanner(const uint8_t *manager, const uint8_t *hud, uint8_t *trigger) {
    const NtLegoScannerCapture previous = g_lego_scanner_capture;
    g_lego_scanner_capture = (NtLegoScannerCapture){0};
    if (previous.manager != manager) return;
    const uint8_t *target = nt_lego_pda_pointer(trigger, 0x110);
    if (target && target != previous.target) return;
    if (target && nt_lego_pda_scanner_button(hud, target) && hud == previous.hud)
        g_lego_pda_release_target(trigger, trigger + 0x120);
    g_lego_grid_clear_target(trigger);
    trigger[0x160] = 0;
    trigger[0x161] = 0;
    memset(trigger + 0x164, 0, sizeof(uint32_t));
    g_lego_touch_update(trigger + 0x120, NULL, 0.0f);
}

static void nt_lego_pda_update_scanner(void *system, void *level, float dt) {
    g_lego_pda_level_update(system, level, dt);
    const uint8_t *manager = system == nt_lego_pda_live_system() ? nt_lego_pda_pointer(system, 0x138) : NULL;
    uint8_t *trigger = manager ? (uint8_t *)manager + 0x1758 : NULL;
    void *stock_targets = nt_lego_pda_pointer(trigger, 0x108);
    const uint8_t *maps[NT_LEGO_LOCAL_PLAYERS] = {0};
    for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
        const uint8_t *player = nt_lego_pda_player_manager(manager, i);
        const uint8_t *map = nt_lego_pda_pointer(player, 0x370);
        if (map && nt_lego_pda_map_open(player, map)) maps[i] = map;
        if (g_lego_corner_capture.input == &g_lego_maps[i].input &&
            (g_lego_corner_capture.manager != manager || g_lego_corner_capture.owner != maps[i] ||
             g_lego_corner_capture.epoch != atomic_load(&g_lego_pda_cancel_epoch)))
            nt_lego_pda_corner_cancel(manager, trigger, stock_targets);
    }
    const uint8_t *target = nt_lego_pda_pointer(trigger, 0x110);
    const bool captured = g_lego_scanner_capture.manager != NULL;
    const uint8_t *captured_hud = NULL;
    const uint8_t *huds[NT_LEGO_LOCAL_PLAYERS] = {0};
    for (int i = 0; manager && i < NT_LEGO_LOCAL_PLAYERS; ++i) {
        const uint8_t *candidate = nt_lego_pda_scanner_hud(manager, i);
        if (captured && candidate == g_lego_scanner_capture.hud) captured_hud = candidate;
        if (stock_targets == manager + 0x18d8 && nt_lego_pda_scanner_hud_ready(candidate, stock_targets, i))
            huds[i] = candidate;
    }
    nt_lego_pda_resolve_mixed(manager, stock_targets, huds, maps, dt);
    nt_lego_pda_resolve_map_scroll(manager, stock_targets, maps, dt);
    const bool same_capture = captured && g_lego_scanner_capture.manager == manager &&
        (g_lego_scanner_capture.hud == huds[0] || g_lego_scanner_capture.hud == huds[1]) &&
        g_lego_scanner_capture.target == target;
    const uint8_t *hud = same_capture ? g_lego_scanner_capture.hud : NULL;
    const bool corner_here = g_lego_corner_capture.input == &g_lego_scanner_pointer;
    const bool corners_allowed = g_lego_corner_button_vtable && nt_lego_pda_modal_closed();
    const bool corner1 = corners_allowed && !maps[0] && nt_lego_pda_corner_button(manager, stock_targets, 0, NULL, true);
    const bool corner2 = corners_allowed && !maps[1] && nt_lego_pda_corner_button(manager, stock_targets, 1, NULL, true);
    const bool scanner_available = hud || huds[0] || huds[1];
    const bool active = (!target || same_capture || corner_here) && (scanner_available || corner1 || corner2);
    void *pad1 = active ? nt_lego_pda_first_pad() : NULL;
    void *pad2 = active && (huds[1] || corner2) ? nt_lego_pda_pad(1) : NULL;
    const void *device1 = nt_lego_pda_touch_device(pad1);
    const void *device2 = nt_lego_pda_touch_device(pad2);
    void *owner_pad = hud && hud == huds[1] ? pad2 : pad1;
    const void *owner_device = nt_lego_pda_touch_device(owner_pad);
    const bool available = device1 || device2;

    pthread_mutex_lock(&g_lego_pda_lock);
    const uint64_t epoch = atomic_load(&g_lego_pda_cancel_epoch);
    g_lego_scanner_root_has_scanner = scanner_available;
    memcpy(g_lego_scanner_huds, huds, sizeof g_lego_scanner_huds);
    const bool cancelled = captured && (!same_capture || epoch != g_lego_scanner_capture.epoch ||
        !owner_device || owner_pad != g_lego_scanner_capture.pad || owner_device != g_lego_scanner_capture.device);
    const bool competing_touch = nt_lego_pda_has_other_touch(
        device1, manager, &g_lego_scanner_pointer, g_lego_scanner_last_mouse, same_capture && !cancelled) ||
        (device2 != device1 && nt_lego_pda_has_other_touch(
            device2, manager, &g_lego_scanner_pointer, g_lego_scanner_last_mouse, same_capture && !cancelled));
    bool cancel_release = false;
    NtLegoPdaSample sample = {0};
    if (available && !competing_touch && !cancelled) {
        sample = nt_lego_pda_read(&g_lego_scanner_pointer, manager,
                                 clock_gettime_nsec_np(CLOCK_UPTIME_RAW), false, &cancel_release);
    } else {
        g_lego_pda_ignore_until_up |= g_lego_scanner_pointer.pointer.count != 0;
        nt_lego_pda_clear(&g_lego_scanner_pointer);
    }
    pthread_mutex_unlock(&g_lego_pda_lock);

    const bool blocked = !available || competing_touch || cancelled || cancel_release ||
        atomic_load(&g_lego_pda_cancel_epoch) != epoch;
    if (!captured && nt_lego_pda_update_corner(&g_lego_scanner_pointer, manager, &sample,
                                               blocked, epoch, dt)) return;
    if (blocked) {
        if (captured) nt_lego_pda_cancel_scanner(manager, captured_hud, trigger);
        return;
    }
    if (!sample.count && !captured) return;
    if (!hud) {
        // Use the stock root hit-test. It maps the shared contact into each
        // target's own Flash scene and resolves its reverse registration order.
        _Alignas(8) uint8_t press[0x40] = {0};
        nt_lego_pda_convert_touch(press, device1 ? pad1 : pad2, &sample, dt);
        const void *button = g_lego_pda_find_target(stock_targets, press);
        if (nt_lego_pda_scanner_button(huds[0], button)) hud = huds[0];
        else if (nt_lego_pda_scanner_button(huds[1], button)) hud = huds[1];
        if (atomic_load(&g_lego_pda_cancel_epoch) != epoch) return;
        owner_pad = hud && hud == huds[1] ? pad2 : pad1;
        owner_device = nt_lego_pda_touch_device(owner_pad);
        if (!hud || !owner_device) {
            pthread_mutex_lock(&g_lego_pda_lock);
            g_lego_pda_ignore_until_up |= g_lego_scanner_pointer.pointer.count != 0;
            nt_lego_pda_abort(&g_lego_scanner_pointer);
            pthread_mutex_unlock(&g_lego_pda_lock);
            return;
        }
    }
    uint8_t *close = (uint8_t *)hud + 0x208;
    const uint8_t previous_close = close[0x80];
    nt_lego_pda_deliver_pointer(trigger, owner_pad, dt, &sample, (void *)hud, stock_targets);
    target = nt_lego_pda_pointer(trigger, 0x110);
    const NtLegoScannerCapture next = {manager, hud, target, owner_pad, owner_device, epoch};
    if (atomic_load(&g_lego_pda_cancel_epoch) != epoch) {
        // A short release can set Close immediately, before the stock HUD
        // consumes it. Undo only the change made by this cancelled frame.
        close[0x80] = previous_close;
        g_lego_scanner_capture = next;
        nt_lego_pda_cancel_scanner(manager, hud, trigger);
        return;
    }
    if (sample.count && nt_lego_pda_scanner_button(hud, target))
        nt_lego_prompts_player_input(hud == huds[1] ? 1 : 0, true);
    if (sample.count || trigger[0x161])
        g_lego_scanner_capture = next;
    else {
        g_lego_scanner_capture = (NtLegoScannerCapture){0};
        if (nt_lego_pda_scanner_button(hud, target)) g_lego_grid_clear_target(trigger);
    }
}

static const void *nt_lego_pda_touch(const void *device) {
    return g_lego_pda_scope ? g_lego_pda_scope : g_lego_touch_data(device);
}

static void nt_lego_costume_written(const uint8_t *table, const uint8_t *entry, unsigned category) {
    // The guest already wrote entry+0x158. Its two players are 16 bytes apart.
    if (!table || !entry || category >= 8) return;
    const uintptr_t base = (uintptr_t)table + category * sizeof(uint16_t);
    const uintptr_t address = (uintptr_t)entry;
    if (address != base && address != base + 16) return;
    uint16_t id;
    memcpy(&id, entry + 0x158, sizeof id);
    LOG("LEGO City: costume stored player=%u id=%u category=%u",
        address == base ? 0u : 1u, (unsigned)id, category);
}

static void nt_lego_pda_post_load(void) {
    const char *opt = getenv("DM_LEGO_PDA_TOUCH");
    const char *trace = getenv("DM_LEGO_PDA_TRACE");
    if (!opt || strcmp(opt, "1")) return;
    if (strcmp(DM_GAME_ID, NT_LEGO_PS_TITLE) || strcmp(dm_main_build(), NT_LEGO_PS_BUILD)) return;
    for (int i = 0; i < g_nmod; ++i) {
        module_t *module = &g_mod[i];
        if (strcmp(module->name, "main")) continue;
        if (module->text_end < 0x765130 + 4 || module->size < 0x20b2c08 + sizeof(void *)) return;
        g_lego_thumbnail_update = (void (*)(void *, void *, float))(module->base + 0x276458);
        g_lego_shop_update = (void (*)(void *, float))(module->base + 0x2d314c);
        g_lego_player = (const uint8_t *(*)(int))(module->base + 0x296d78);
        g_lego_player_gamepad = (void *(*)(const void *))(module->base + 0x765130);
        g_lego_touch_data = (const void *(*)(const void *))(module->base + 0x35b9ac);
        g_lego_touch_update = (void (*)(void *, void *, float))(module->base + 0x2756c4);
        g_lego_pda_find_target = (void *(*)(const void *, const void *))(module->base + 0x275e60);
        g_lego_pda_card_press = (void (*)(void *, const void *))(module->base + 0x2c20d4);
        g_lego_pda_card_release = (void (*)(void *, const void *))(module->base + 0x2c21bc);
        g_lego_pda_select_press = (void (*)(void *, const void *))(module->base + 0x2e4a5c);
        g_lego_pda_select_release = (void (*)(void *, const void *))(module->base + 0x2e497c);
        g_lego_grid_release = (void (*)(void *, const void *))(module->base + 0x2d647c);
        g_lego_grid_clear_target = (void (*)(void *))(module->base + 0x2769f8);
        g_lego_wheel_update = (void (*)(void *, float))(module->base + 0x2c8398);
        g_lego_wheel_card_press = (void (*)(void *, const void *))(module->base + 0x2c2868);
        g_lego_wheel_locked = (bool (*)(const void *))(module->base + 0x2c932c);
        g_lego_map_update = (void (*)(void *, float))(module->base + 0x28f6cc);
        g_lego_map_release = (void (*)(void *, const void *))(module->base + 0x28f6b4);
        g_lego_map_adjust_zoom = (void (*)(void *, int))(module->base + 0x28e778);
        g_lego_pda_update_trigger = (void (*)(void *, void *, float))(module->base + 0x2764b0);
        g_lego_pda_set_targets = (void (*)(void *, void *))(module->base + 0x276440);
        g_lego_pda_release_target = (void (*)(void *, const void *))(module->base + 0x276928);
        g_lego_pda_level_update = (void (*)(void *, void *, float))(module->base + 0x297f30);
        g_lego_card_usable = (bool (*)(const void *))(module->base + 0x29bf18);
        g_lego_card_vtable = module->base + 0x1aa6fe8;
        g_lego_corner_button_vtable = module->base + 0x1aa54d0;
        g_lego_select_vtable = module->base + 0x1aa88c8;
        g_lego_wheel_card_vtable = module->base + 0x1aa7070;
        g_lego_modal_slot = module->base + 0x20b0d58;
        g_lego_system_slot = module->base + 0x20b2c08;
        const NtRdrHostHook hooks[] = {
            {"NTLGPDA0", (uintptr_t)nt_lego_pda_update},
            {"NTLGPDSC", (uintptr_t)nt_lego_pda_update_characters},
            {"NTLGPDT0", (uintptr_t)nt_lego_pda_touch}
        };
        uint8_t *slots[3] = {0};
        atomic_store(&g_lego_pda_bound, nt_rdr_bind(hooks, 3, slots));
        g_lego_pda_trace = nt_lego_pda_enabled() && trace && !strcmp(trace, "1");
        if (g_lego_pda_trace) {
            const NtRdrHostHook apply_hook = {"NTLGDSAV", (uintptr_t)nt_lego_costume_written};
            uint8_t *apply_slot = NULL;
            if (nt_rdr_bind(&apply_hook, 1, &apply_slot)) LOG("LEGO City: costume write trace bound");
        }
        const NtRdrHostHook wheel_hook = {"NTLGPDFW", (uintptr_t)nt_lego_pda_update_wheel};
        uint8_t *wheel_slot = NULL;
        g_lego_wheel_bound = nt_lego_pda_enabled() && nt_rdr_bind(&wheel_hook, 1, &wheel_slot);
        const NtRdrHostHook drag_hook = {"NTLGPDDG", (uintptr_t)nt_lego_pda_update_grid_touch};
        uint8_t *drag_slot = NULL;
        g_lego_grid_bound = nt_lego_pda_enabled() && nt_rdr_bind(&drag_hook, 1, &drag_slot);
        const NtRdrHostHook map_hook = {"NTLGPDMP", (uintptr_t)nt_lego_pda_update_map};
        uint8_t *map_slot = NULL;
        const bool map_bound = nt_lego_pda_enabled() && nt_rdr_bind(&map_hook, 1, &map_slot);
        const NtRdrHostHook scanner_hook = {"NTLGPDTC", (uintptr_t)nt_lego_pda_update_scanner};
        uint8_t *scanner_slot = NULL;
        const bool scanner_bound = nt_lego_pda_enabled() && nt_rdr_bind(&scanner_hook, 1, &scanner_slot);
        LOG("LEGO City: PDA coordinates %s, wheel %s, grid drag %s, map %s, scanner %s",
            nt_lego_pda_enabled() ? "enabled" : "not bound", g_lego_wheel_bound ? "enabled" : "not bound",
            g_lego_grid_bound ? "enabled" : "not bound", map_bound ? "enabled" : "not bound",
            scanner_bound ? "enabled" : "not bound");
        return;
    }
}
#else
static void nt_lego_pda_post_load(void) {}
#endif
