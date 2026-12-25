/* Included by loader.c after nt_rdr_bind and before the guest starts. */
#if TARGET_OS_OSX
#include "nt_lego_camera.h"
#include "nt_lego_kbm_prompts.h"
#include "nt_lego_pc_keys.h"
#include <math.h>
#include <stdatomic.h>
#include <time.h>

static const uint8_t *g_lego_camera_main;
static const uint8_t *(*g_lego_camera_player)(int index);
static const void *(*g_lego_camera_gamepad)(const void *character);
static bool (*g_lego_camera_stopping)(const void *cutscenes, void **instance);
static bool (*g_lego_camera_busy_pda)(const void *system);
static bool (*g_lego_camera_invert_y)(int index);
static void (*g_lego_scanner_use_pad_axes)(const void *input);
static const void *(*g_lego_screen_manager)(const void *split_screen);
static const void *(*g_lego_screen_character[NT_LEGO_LOCAL_PLAYERS])(void);
static bool (*g_lego_screen_split)(const void *manager);
static bool (*g_lego_screen_splitting)(const void *manager);
static bool (*g_lego_screen_mini_cut)(const void *split_state);
static int (*g_lego_screen_full_player)(const void *layout, const void *manager);
static bool (*g_lego_screen_contains)(const void *manager, const void *character,
                                      int coordinate_system, const float point[4]);
static bool (*g_lego_scanner_button_hit)(const void *button, const void *touch);
static _Atomic bool g_lego_camera_bound;
static _Atomic bool g_lego_scanner_scroll_bound;
static bool g_lego_camera_vehicle_bound;
static bool g_lego_pc_context_bound;
static bool g_lego_pc_altitude_bound;
static _Atomic bool g_lego_pc_brake_bound;
static _Atomic bool g_lego_pc_handbrake_bound;
static _Atomic(const void *) g_lego_pc_handbrake_car[NT_LEGO_LOCAL_PLAYERS];
static _Atomic uint64_t g_lego_pc_road_ns[NT_LEGO_LOCAL_PLAYERS];
static bool g_lego_route_probe;
static pthread_mutex_t g_lego_camera_lock = PTHREAD_MUTEX_INITIALIZER;
static NtLegoCameraMotion g_lego_camera_motion;
typedef struct {
    const void *controller, *input, *mode, *pad;
    uint64_t frame_ns, scroll_ns;
    float notches;
    bool neutral;
} NtLegoScannerScroll;
static NtLegoCameraMotion g_lego_scanner_motions[NT_LEGO_LOCAL_PLAYERS];
static NtLegoScannerScroll g_lego_scanner_scrolls[NT_LEGO_LOCAL_PLAYERS];
static const void *g_lego_scanner_pads[NT_LEGO_LOCAL_PLAYERS];
typedef struct { float x, y; } NtLegoPointerPoint;
enum { NT_LEGO_DRAG_NONE = 0, NT_LEGO_DRAG_WORLD, NT_LEGO_DRAG_SCANNER_1, NT_LEGO_DRAG_SCANNER_2 };
static uint64_t g_lego_pointer_generation;
typedef struct {
    const void *pda, *split_screen, *maps[NT_LEGO_LOCAL_PLAYERS];
    const void *scanner[NT_LEGO_LOCAL_PLAYERS], *input[NT_LEGO_LOCAL_PLAYERS], *pad[NT_LEGO_LOCAL_PLAYERS];
    uint32_t mode[NT_LEGO_LOCAL_PLAYERS];
    uint8_t layout[0x20], map_state[NT_LEGO_LOCAL_PLAYERS][2];
} NtLegoPointerScene;
static NtLegoPointerScene g_lego_pointer_scene;
static struct {
    NtLegoPointerPoint point;
    NtLegoCameraMotion owner;
    const void *pad;
    uint64_t began_ns, motion_ns, generation;
    float dx, dy;
    int route;
    bool down, waiting;
} g_lego_pointer_drag;
typedef struct { NtLegoPointerPoint point; uint64_t time, generation; double notches; } NtLegoPointerWheel;
static NtLegoPointerWheel g_lego_pointer_wheels[16];
static size_t g_lego_pointer_wheel_count;
typedef struct { float axis, elapsed; } NtLegoScannerZoom;
typedef struct {
    const void *walking, *driver, *vehicle;
    uint64_t walk_ns, drive_ns;
} NtLegoPlayerObservation;
static NtLegoPlayerObservation g_lego_observed[NT_LEGO_LOCAL_PLAYERS];
static struct {
    const void *camera, *vehicle;
    uint64_t ns;
    uint8_t target[0xb0];
} g_lego_camera_vehicle_target;
static uint64_t g_lego_camera_cancel_epoch;
static _Thread_local NtLegoPcMode g_lego_pc_mode;
static _Thread_local int g_lego_pc_player = -1;
static _Thread_local struct {
    const void *state, *frame;
    uint64_t epoch;
    float angle;
} g_lego_camera_pitch_pending;

bool nt_lego_camera_mouse_enabled(void) {
    return atomic_load(&g_lego_camera_bound);
}

void nt_lego_camera_mouse_delta(double dx, double dy) {
    if (!nt_lego_camera_mouse_enabled()) return;
    pthread_mutex_lock(&g_lego_camera_lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NtLegoCameraMotion *scanner = &g_lego_scanner_motions[0];
    NtLegoCameraMotion *motion = scanner->frame_ns > g_lego_camera_motion.frame_ns ?
                                 scanner : &g_lego_camera_motion;
    nt_lego_camera_motion_add(motion, now, dx, dy);
    pthread_mutex_unlock(&g_lego_camera_lock);
}

static bool nt_lego_scanner_queue_scroll(NtLegoScannerScroll *scroll, uint64_t now, double notches) {
    const bool active = scroll->neutral && nt_lego_camera_recent(now, scroll->frame_ns);
    if (active) {
        if (!nt_lego_camera_recent(now, scroll->scroll_ns)) scroll->notches = 0.0f;
        const double bounded = fmin(3.0, fmax(-3.0, notches));
        scroll->notches = (float)fmin(3.0, fmax(-3.0, scroll->notches + bounded));
        scroll->scroll_ns = now;
    }
    return active;
}

bool nt_lego_scanner_scroll(double notches) {
    if (!atomic_load(&g_lego_scanner_scroll_bound) || !isfinite(notches) || notches == 0.0) return false;
    pthread_mutex_lock(&g_lego_camera_lock);
    const bool active = nt_lego_scanner_queue_scroll(&g_lego_scanner_scrolls[0],
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW), notches);
    pthread_mutex_unlock(&g_lego_camera_lock);
    return active;
}

static void nt_lego_pointer_clear_drag(void) {
    memset(&g_lego_pointer_drag, 0, sizeof g_lego_pointer_drag);
}

static bool nt_lego_pointer_point_valid(float x, float y) {
    return x >= 0.0f && x <= 1.0f && y >= 0.0f && y <= 1.0f;
}

bool nt_lego_camera_mouse_begin(float x, float y) {
    if (!nt_lego_camera_mouse_enabled() || !nt_lego_pointer_point_valid(x, y)) return false;
    pthread_mutex_lock(&g_lego_camera_lock);
    nt_lego_pointer_clear_drag();
    g_lego_pointer_drag.point = (NtLegoPointerPoint){x, y};
    g_lego_pointer_drag.began_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    g_lego_pointer_drag.generation = g_lego_pointer_generation;
    g_lego_pointer_drag.down = g_lego_pointer_drag.waiting = true;
    pthread_mutex_unlock(&g_lego_camera_lock);
    return true;
}

void nt_lego_camera_mouse_drag(double dx, double dy) {
    pthread_mutex_lock(&g_lego_camera_lock);
    if (g_lego_pointer_drag.down && (g_lego_pointer_drag.waiting || g_lego_pointer_drag.route)) {
        const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (!nt_lego_camera_recent(now, g_lego_pointer_drag.motion_ns))
            g_lego_pointer_drag.dx = g_lego_pointer_drag.dy = 0.0f;
        if (isfinite(dx)) g_lego_pointer_drag.dx = nt_lego_camera_motion_accumulate(g_lego_pointer_drag.dx, dx);
        if (isfinite(dy)) g_lego_pointer_drag.dy = nt_lego_camera_motion_accumulate(g_lego_pointer_drag.dy, dy);
        g_lego_pointer_drag.motion_ns = now;
    }
    pthread_mutex_unlock(&g_lego_camera_lock);
}

void nt_lego_camera_mouse_end(void) {
    pthread_mutex_lock(&g_lego_camera_lock);
    g_lego_pointer_drag.down = false;
    pthread_mutex_unlock(&g_lego_camera_lock);
}

bool nt_lego_scanner_scroll_at(float x, float y, double notches) {
    if (!atomic_load(&g_lego_scanner_scroll_bound) || !nt_lego_pointer_point_valid(x, y) ||
        !isfinite(notches) || !notches) return false;
    pthread_mutex_lock(&g_lego_camera_lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    bool scanner = false;
    for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
        const NtLegoScannerScroll *scroll = &g_lego_scanner_scrolls[i];
        scanner |= scroll->controller && nt_lego_camera_recent(now, scroll->frame_ns);
    }
    if (scanner) {
        const size_t capacity = sizeof g_lego_pointer_wheels / sizeof g_lego_pointer_wheels[0];
        NtLegoPointerWheel *last = g_lego_pointer_wheel_count ?
            &g_lego_pointer_wheels[g_lego_pointer_wheel_count - 1] : NULL;
        if (last && last->point.x == x && last->point.y == y && last->generation == g_lego_pointer_generation &&
            nt_lego_camera_recent(now, last->time) && signbit(notches) == signbit(last->notches)) {
            last->notches = fmin(3.0, fmax(-3.0, last->notches + notches));
            last->time = now;
        } else {
            // Keep the most recent location on a burst. Never spill a scanner event into the map.
            if (g_lego_pointer_wheel_count == capacity) --g_lego_pointer_wheel_count;
            g_lego_pointer_wheels[g_lego_pointer_wheel_count++] = (NtLegoPointerWheel){
                {x, y}, now, g_lego_pointer_generation, notches};
        }
    }
    pthread_mutex_unlock(&g_lego_camera_lock);
    return scanner;
}

void nt_lego_camera_mouse_cancel(void) {
    if (!nt_lego_camera_mouse_enabled()) return;
    pthread_mutex_lock(&g_lego_camera_lock);
    nt_lego_camera_motion_clear(&g_lego_camera_motion);
    memset(g_lego_scanner_motions, 0, sizeof g_lego_scanner_motions);
    memset(g_lego_scanner_scrolls, 0, sizeof g_lego_scanner_scrolls);
    memset(g_lego_scanner_pads, 0, sizeof g_lego_scanner_pads);
    nt_lego_pointer_clear_drag();
    g_lego_pointer_wheel_count = 0;
    ++g_lego_pointer_generation;
    g_lego_observed[0] = (NtLegoPlayerObservation){0};
    g_lego_camera_vehicle_target.vehicle = NULL;
    ++g_lego_camera_cancel_epoch;
    pthread_mutex_unlock(&g_lego_camera_lock);
}

static const uint8_t *nt_lego_camera_pointer(const void *object, size_t offset) {
    const uint8_t *value = NULL;
    if (object) memcpy(&value, (const uint8_t *)object + offset, sizeof value);
    return value;
}

static const uint8_t *nt_lego_camera_global(size_t got_offset) {
    return nt_lego_camera_pointer(nt_lego_camera_pointer(g_lego_camera_main, got_offset), 0);
}

static uint32_t nt_lego_camera_word(const uint8_t *object, size_t offset) {
    uint32_t value;
    memcpy(&value, object + offset, sizeof value);
    return value;
}

static const uint8_t *nt_lego_pc_local_character(int index) {
    if (index < 0 || index >= NT_LEGO_LOCAL_PLAYERS) return NULL;
    // The guest's character-table accessor does not bounds-check the local slot.
    const uint8_t *players = nt_lego_camera_pointer(g_lego_camera_main, 0x20a09b0);
    if (!players || (uint32_t)index >= nt_lego_camera_word(players, 0)) return NULL;
    const uint8_t *character = g_lego_camera_player(index);
    if (!character || !character[0x3b1] || character[0x8dc]) return NULL;
    return nt_lego_camera_pointer(g_lego_camera_gamepad(character), 0) ? character : NULL;
}

static int nt_lego_observed_player(const uint8_t *character) {
    if (!character || !character[0x3b1]) return -1;
    if (character == g_lego_camera_player(0)) return 0;
    if (g_lego_pc_context_bound && character == nt_lego_pc_local_character(1)) return 1;
    return -1;
}

static void nt_lego_camera_walk(const uint8_t *character, unsigned suppressed, const void *pad) {
    const int index = nt_lego_observed_player(character);
    if (index < 0) return;
    pthread_mutex_lock(&g_lego_camera_lock);
    NtLegoPlayerObservation *seen = &g_lego_observed[index];
    seen->walking = suppressed || !nt_lego_camera_pointer(pad, 0) ? NULL : character;
    seen->walk_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (index == 0 && !seen->walking && !g_lego_camera_motion.vehicle) {
        nt_lego_camera_motion_clear(&g_lego_camera_motion);
        ++g_lego_camera_cancel_epoch;
    }
    pthread_mutex_unlock(&g_lego_camera_lock);
}

static const uint8_t *nt_lego_camera_vehicle_ride(const void *character) {
    const uint8_t *ride = nt_lego_camera_pointer(character, 0x310);
    return nt_lego_camera_pointer(ride, 0) == g_lego_camera_main + 0x1bbc308 ? ride : NULL;
}

static const void *nt_lego_camera_driven_vehicle(const uint8_t *ride) {
    if (!ride || nt_lego_camera_word(ride, 0xa0) != 1 || nt_lego_camera_word(ride, 0xd0) != 4)
        return NULL;
    return nt_lego_camera_pointer(ride, 0xc8);
}

static void nt_lego_camera_drive(const uint8_t *character, const uint8_t *userdata) {
    const int index = nt_lego_observed_player(character);
    if (index < 0) return;
    const void *vehicle = nt_lego_camera_driven_vehicle(nt_lego_camera_vehicle_ride(character));
    if (!vehicle || !userdata || userdata[0x465] || nt_lego_camera_pointer(userdata, 0x38) != vehicle ||
        !nt_lego_camera_pointer(g_lego_camera_gamepad(character), 0))
        vehicle = NULL;
    pthread_mutex_lock(&g_lego_camera_lock);
    NtLegoPlayerObservation *seen = &g_lego_observed[index];
    seen->driver = character;
    seen->vehicle = vehicle;
    seen->drive_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (index == 0 && !vehicle && g_lego_camera_motion.vehicle) {
        nt_lego_camera_motion_clear(&g_lego_camera_motion);
        ++g_lego_camera_cancel_epoch;
    }
    pthread_mutex_unlock(&g_lego_camera_lock);
}

static void nt_lego_camera_record_target(const void *camera, const void *target, const void *vehicle, int index) {
    if (index != 0 || !camera || !target || !vehicle ||
        camera != nt_lego_camera_pointer(g_lego_camera_main, 0x20b4f40)) return;
    pthread_mutex_lock(&g_lego_camera_lock);
    g_lego_camera_vehicle_target.camera = camera;
    g_lego_camera_vehicle_target.vehicle = vehicle;
    g_lego_camera_vehicle_target.ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    // setTargetInfo copies the three contiguous parts to ChaseCamera+0x3220.
    memcpy(g_lego_camera_vehicle_target.target, target, sizeof g_lego_camera_vehicle_target.target);
    pthread_mutex_unlock(&g_lego_camera_lock);
}

static void nt_lego_camera_target(const void *camera, const void *target, const void *mech_vehicle, int index) {
    nt_lego_camera_record_target(camera, target, nt_lego_camera_pointer(mech_vehicle, 0x38), index);
}

static bool nt_lego_input_not_interrupted(void) {
    const uint8_t *framework = nt_lego_camera_global(0x20acb78);
    const uint8_t *pause = nt_lego_camera_pointer(g_lego_camera_main, 0x20ab468);
    if (!framework || !pause || nt_lego_camera_word(framework, 0x24ec) || nt_lego_camera_word(pause, 0))
        return false;

    const uint8_t *cutscenes = nt_lego_camera_global(0x20affe8);
    return cutscenes && !nt_lego_camera_global(0x20a9d18) && !g_lego_camera_stopping(cutscenes, NULL);
}

static bool nt_lego_pc_other_pda_open(const uint8_t *player_manager) {
    // Map open/closing flags and the character shop's active byte.
    const uint8_t *shop = nt_lego_camera_pointer(player_manager, 0x15e8);
    return player_manager[0xf5c] || player_manager[0xf5d] || (shop && shop[0xc]);
}

static bool nt_lego_camera_world_ready(int index) {
    const uint8_t *hud = nt_lego_camera_global(0x209c748);
    const uint8_t *hud_enabled = nt_lego_camera_pointer(g_lego_camera_main, 0x20aeb68);
    if (!hud || !hud_enabled || !(hud[0xd8] & 1) || !*hud_enabled || !nt_lego_input_not_interrupted())
        return false;

    const uint8_t *system = nt_lego_camera_global(0x20b2c08);
    const uint8_t *manager = nt_lego_camera_pointer(system, 0x138);
    if (!manager || (int32_t)nt_lego_camera_word(manager, 0x1964) > 0 || g_lego_camera_busy_pda(system))
        return false;

    const uint8_t *player_manager = nt_lego_camera_pointer(manager, 0x1728 + sizeof(void *) * index);
    if (!player_manager || nt_lego_pc_other_pda_open(player_manager)) return false;
    const uint8_t *scanner = nt_lego_camera_pointer(player_manager, 0x15e0);
    if (scanner && nt_lego_camera_word(scanner, 0x8e4)) return false;
    const uint8_t *countdown = nt_lego_camera_pointer(g_lego_camera_main, 0x20b0d58);
    return countdown && !nt_lego_camera_word(countdown, 8);
}

static const uint8_t *nt_lego_pc_pda_player(int index) {
    if (!g_lego_camera_main || index < 0 || index >= NT_LEGO_LOCAL_PLAYERS) return NULL;
    const uint8_t *system = nt_lego_camera_global(0x20b2c08);
    const uint8_t *manager = nt_lego_camera_pointer(system, 0x138);
    return nt_lego_camera_pointer(manager, 0x1728 + sizeof(void *) * index);
}

static const uint8_t *nt_lego_mission_manager(int player) {
    if (player < 0 || player >= NT_LEGO_LOCAL_PLAYERS) return NULL;
    // UI_ShowMissionPrompt selects the per-player manager with stride 0xe0.
    const uint8_t *managers = nt_lego_camera_pointer(g_lego_camera_main, 0x209c910);
    if (!managers) return NULL;
    const uint8_t *manager = managers + player * 0xe0;
    return nt_lego_camera_word(manager, 0x28) == (uint32_t)player ? manager : NULL;
}

static const char *nt_lego_mission_start_key(const uint8_t *hud, int player) {
    if (!hud || !g_lego_camera_main || nt_lego_camera_pointer(hud, 0) != g_lego_camera_main + 0x1aa25f0 ||
        nt_lego_camera_word(hud, 0x78) != (uint32_t)player) return NULL;
    const uint8_t *request = nt_lego_camera_pointer(hud, 0x68);
    return (const char *)nt_lego_camera_pointer(request, 8);
}

static bool nt_lego_mission_failure_hud(const uint8_t *manager, const uint8_t *hud, int player) {
    if (!manager || !hud || !g_lego_camera_main || manager[0xa0] ||
        (manager[0x2e] != 8 && manager[0x2e] != 9) || nt_lego_camera_pointer(manager, 0xc0) != hud ||
        nt_lego_camera_pointer(hud, 0) != g_lego_camera_main + 0x1aa2f40 ||
        nt_lego_camera_pointer(hud, 0x68) != manager + 0x50 || nt_lego_camera_word(hud, 0x70) != (uint32_t)player)
        return false;
    const char *result = (const char *)nt_lego_camera_pointer(manager, 0x50);
    return result && (!strcmp(result, "MISSION_FAIL_TIMEOUT") || !strcmp(result, "MISSION_GENERIC_ABANDONED") ||
                      !strcmp(result, "MISSION_20_FAIL"));
}

NtLegoMissionContext nt_lego_pc_mission_context(int player) {
    if (player < 0 || player >= NT_LEGO_LOCAL_PLAYERS || player != g_lego_pc_player ||
        g_lego_pc_mode == NT_LEGO_PC_UNSCOPED || g_lego_pc_mode == NT_LEGO_PC_SCANNER ||
        !g_lego_pc_context_bound || !nt_lego_pc_local_character(player) || !nt_lego_input_not_interrupted())
        return NT_LEGO_MISSION_NONE;
    const uint8_t *pda = nt_lego_pc_pda_player(player);
    if (!pda || nt_lego_pc_other_pda_open(pda)) return NT_LEGO_MISSION_NONE;
    const uint8_t *manager = nt_lego_mission_manager(player);
    if (!manager) return NT_LEGO_MISSION_NONE;
    if (manager[0x2e] == 4) {
        const uint8_t *hud = nt_lego_camera_pointer(manager, 0xb0);
        const char *key = nt_lego_mission_start_key(hud, player);
        if (key && hud[0x19] && !strcmp(key, "MISSION_PROMPT")) return NT_LEGO_MISSION_START;
    }
    if (manager[0x2e] == 9 && manager[0x18]) {
        const uint8_t *hud = nt_lego_camera_pointer(manager, 0xc0);
        if (nt_lego_mission_failure_hud(manager, hud, player) && hud[0x19] && (hud[0x20] & 1)) {
            const uint8_t *state = nt_lego_camera_pointer(hud, 0x58);
            if (nt_lego_camera_pointer(state, 0) == g_lego_camera_main + 0x1aa3028)
                return NT_LEGO_MISSION_FAILURE;
        }
    }
    return NT_LEGO_MISSION_NONE;
}

static int nt_lego_pc_communicator_player(NtLegoCommunicatorHint hint) {
    if (hint == NT_LEGO_COMMUNICATOR_NONE) return -1;
    if (hint == NT_LEGO_COMMUNICATOR_MISSED) {
        const uint8_t *missed = nt_lego_camera_pointer(g_lego_camera_main, 0x20b5ee0);
        if (!missed || !missed[8]) return -1;
    }
    const bool photo = hint == NT_LEGO_COMMUNICATOR_PHOTO;
    int owner = -1;
    for (int index = 0; index < NT_LEGO_LOCAL_PLAYERS; ++index) {
        if (!nt_lego_pc_local_character(index)) continue;
        const uint8_t *player = nt_lego_pc_pda_player(index);
        if (!player) continue;
        const uint8_t *communicator = player + 0x1150;
        const uint8_t *video = communicator + 0x20;
        if (nt_lego_camera_word(communicator, 0x488) != (uint32_t)index ||
            nt_lego_camera_word(video, 0x404) != (uint32_t)index) continue;
        const uint8_t *hub = nt_lego_camera_pointer(video, 0x28);
        if (!hub || nt_lego_camera_word(hub, 0x964) != (uint32_t)index) continue;
        if (photo) {
            if (!nt_lego_camera_word(hub, 0x238)) continue;
        } else {
            const uint8_t *job = nt_lego_camera_pointer(communicator, 0x470);
            if (!job || !(job[0x32] & 4) || nt_lego_camera_word(communicator, 0x484)) continue;
            // BeginCall uses the phone's manager. SetActiveSequence also checks the PDA mutex.
            const uint8_t *manager = nt_lego_camera_pointer(communicator, 0x18);
            const uint8_t *sequencer = nt_lego_camera_pointer(manager, 0x1740);
            if (!sequencer || nt_lego_camera_pointer(sequencer, 0x48)) continue;
            const uint8_t *mutex = nt_lego_camera_pointer(sequencer, 0x18);
            const uint8_t *holder = nt_lego_camera_pointer(mutex, sizeof(void *));
            if (!mutex || (holder && holder != sequencer + 0x18)) continue;
        }
        const uint8_t *button = hub + (photo ? 0x70 : 0x260);
        if (nt_lego_camera_pointer(button, 0) != g_lego_camera_main + 0x1aa54d0 ||
            !button[0x1bc] || !button[0x1bd] || button[0x1be]) continue;
        // The global hint has no player argument. Only label a unique ready owner.
        if (owner >= 0) return -1;
        owner = index;
    }
    return owner;
}

static const uint8_t *nt_lego_scanner_phase2(int index) {
    const uint8_t *player = nt_lego_pc_pda_player(index);
    const uint8_t *scanner = nt_lego_camera_pointer(player, 0x15e0);
    // A scanner sets its own PDA busy state. Its action buttons are live in phase 2.
    return scanner && nt_lego_camera_word(scanner, 0x8e4) == 2 &&
        !nt_lego_pc_other_pda_open(player) ? scanner : NULL;
}

static bool nt_lego_pc_scanner_ready(int index) {
    if (!nt_lego_scanner_phase2(index) || !nt_lego_input_not_interrupted()) return false;

    const uint8_t *modal = nt_lego_camera_pointer(g_lego_camera_main, 0x20a2e28);
    bool (*blocked)(void) = (bool (*)(void))nt_lego_camera_pointer(modal, 8);
    // Scanner::Update checks this same global flag and optional modal callback.
    return modal && !modal[0x14d5] && (!blocked || !blocked());
}

static const void *nt_lego_scanner_pad(int index) {
    const uint8_t *character = g_lego_screen_character[index]();
    return character && character[0x3b1] && !character[0x8dc] ?
        nt_lego_camera_pointer(g_lego_camera_gamepad(character), 0) : NULL;
}

static const void *nt_lego_scanner_input_mode(int index, const uint8_t *input, const void *controller) {
    const uint8_t *scanner = nt_lego_scanner_phase2(index);
    if (!scanner || input != nt_lego_camera_pointer(scanner, 0xa00) || controller != scanner + 0x430)
        return NULL;
    // Modes 0–3 use the live scanner view. Album and snapshot preview have
    // separate UI, and the stock state still calls the controller while closing.
    const uint32_t mode = nt_lego_camera_word(scanner, 0x8e0);
    return mode <= 3 ? nt_lego_camera_pointer(scanner, 0x8a8 + sizeof(void *) * mode) : NULL;
}

static void nt_lego_pointer_observe_scene(void) {
    NtLegoPointerScene scene = {0};
    const uint8_t *system = nt_lego_camera_global(0x20b2c08);
    const uint8_t *manager = nt_lego_camera_pointer(system, 0x138);
    scene.pda = manager;
    scene.split_screen = nt_lego_camera_global(0x20aecf0);
    if (manager) memcpy(scene.layout, manager + 0x1968, sizeof scene.layout);
    for (int i = 0; i < NT_LEGO_LOCAL_PLAYERS; ++i) {
        const uint8_t *player = nt_lego_pc_pda_player(i);
        if (player) {
            scene.maps[i] = nt_lego_camera_pointer(player, 0x370);
            memcpy(scene.map_state[i], player + 0xf5c, sizeof scene.map_state[i]);
        }
        const uint8_t *scanner = nt_lego_scanner_phase2(i);
        scene.scanner[i] = scanner;
        if (!scanner) continue;
        scene.input[i] = nt_lego_camera_pointer(scanner, 0xa00);
        scene.pad[i] = nt_lego_scanner_pad(i);
        scene.mode[i] = nt_lego_camera_word(scanner, 0x8e0);
    }
    const NtLegoPointerScene *old = &g_lego_pointer_scene;
    if (scene.pda != old->pda || scene.split_screen != old->split_screen ||
        memcmp(scene.maps, old->maps, sizeof scene.maps) ||
        memcmp(scene.layout, old->layout, sizeof scene.layout) ||
        memcmp(scene.map_state, old->map_state, sizeof scene.map_state) ||
        memcmp(scene.scanner, old->scanner, sizeof scene.scanner) ||
        memcmp(scene.input, old->input, sizeof scene.input) || memcmp(scene.pad, old->pad, sizeof scene.pad) ||
        memcmp(scene.mode, old->mode, sizeof scene.mode)) {
        g_lego_pointer_scene = scene;
        ++g_lego_pointer_generation;
    }
}

static int nt_lego_pointer_route(NtLegoPointerPoint point, bool wheel) {
    const uint8_t *scanners[] = {nt_lego_scanner_phase2(0), nt_lego_scanner_phase2(1)};
    const void *split_screen = nt_lego_camera_global(0x20aecf0);
    const uint8_t *manager = split_screen ? g_lego_screen_manager(split_screen) : NULL;
    const uint8_t *split_state = nt_lego_camera_pointer(manager, 0xd8);
    if (!split_state) return scanners[0] || scanners[1] ? NT_LEGO_DRAG_NONE : NT_LEGO_DRAG_WORLD;

    // Same view mode and coordinate system used by LayoutCalculator::UpdateLayouts.
    const bool split = g_lego_screen_mini_cut(split_state) ?
        nt_lego_camera_word(split_state, 0x14d4) == 1 && split_state[0x10e8] :
        g_lego_screen_split(manager) || g_lego_screen_splitting(manager);
    int player;
    if (split) {
        const _Alignas(16) float normalized[] = {point.x, point.y, 0.0f, 0.0f};
        const void *p1 = g_lego_screen_character[0](), *p2 = g_lego_screen_character[1]();
        const bool first = p1 && g_lego_screen_contains(manager, p1, 1, normalized);
        const bool second = p2 && p2 != p1 && g_lego_screen_contains(manager, p2, 1, normalized);
        if (first == second) return NT_LEGO_DRAG_NONE;
        player = second ? 1 : 0;
    } else {
        const uint8_t *system = nt_lego_camera_global(0x20b2c08);
        const uint8_t *pda = nt_lego_camera_pointer(system, 0x138);
        if (!pda) return NT_LEGO_DRAG_NONE;
        player = g_lego_screen_full_player(pda + 0x1968, manager);
        if (player < 0 || player >= NT_LEGO_LOCAL_PLAYERS) return NT_LEGO_DRAG_NONE;
    }
    const uint8_t *scanner = scanners[player];
    if (!scanner) return player == 0 || wheel ? NT_LEGO_DRAG_WORLD : NT_LEGO_DRAG_NONE;

    const struct { uint8_t prefix[0x18]; float x, y; } touch = {{0}, point.x, point.y};
    const uint8_t *hud = scanner + 0x5a0;
    if (g_lego_scanner_button_hit(hud + 0x190, &touch) || g_lego_scanner_button_hit(hud + 0x208, &touch))
        return NT_LEGO_DRAG_NONE;
    return NT_LEGO_DRAG_SCANNER_1 + player;
}

// AppKit only queues values. The native viewport and PAD queries run in the guest's frame callbacks.
static void nt_lego_pointer_dispatch(void) {
    NtLegoPointerWheel map_wheels[sizeof g_lego_pointer_wheels / sizeof g_lego_pointer_wheels[0]];
    size_t map_count = 0;
    pthread_mutex_lock(&g_lego_camera_lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    nt_lego_pointer_observe_scene();
    if (g_lego_pointer_drag.waiting) {
        if (g_lego_pointer_drag.generation == g_lego_pointer_generation &&
            nt_lego_camera_recent(now, g_lego_pointer_drag.began_ns))
            g_lego_pointer_drag.route = nt_lego_pointer_route(g_lego_pointer_drag.point, false);
        const int index = g_lego_pointer_drag.route - NT_LEGO_DRAG_SCANNER_1;
        if (index >= 0) {
            g_lego_pointer_drag.owner = g_lego_scanner_motions[index];
            g_lego_pointer_drag.pad = g_lego_scanner_pads[index];
        } else if (g_lego_pointer_drag.route == NT_LEGO_DRAG_WORLD) {
            g_lego_pointer_drag.owner = g_lego_camera_motion;
        }
        g_lego_pointer_drag.waiting = false;
    }
    if (g_lego_pointer_drag.route) {
        const int index = g_lego_pointer_drag.route - NT_LEGO_DRAG_SCANNER_1;
        NtLegoCameraMotion *motion = index >= 0 ? &g_lego_scanner_motions[index] : &g_lego_camera_motion;
        const NtLegoCameraMotion *owner = &g_lego_pointer_drag.owner;
        const bool same_pad = index < 0 || (g_lego_pointer_drag.pad &&
            g_lego_pointer_drag.pad == nt_lego_scanner_pad(index));
        if (same_pad && owner->camera == motion->camera && owner->character == motion->character &&
            owner->vehicle == motion->vehicle && motion->armed && nt_lego_camera_recent(now, motion->frame_ns)) {
            if (nt_lego_camera_recent(now, g_lego_pointer_drag.motion_ns))
                nt_lego_camera_motion_add(motion, now, g_lego_pointer_drag.dx, g_lego_pointer_drag.dy);
        } else {
            g_lego_pointer_drag.route = NT_LEGO_DRAG_NONE;
        }
        g_lego_pointer_drag.dx = g_lego_pointer_drag.dy = 0;
    }
    if (!g_lego_pointer_drag.down) nt_lego_pointer_clear_drag();

    for (size_t i = 0; i < g_lego_pointer_wheel_count; ++i) {
        const NtLegoPointerWheel wheel = g_lego_pointer_wheels[i];
        if (wheel.generation != g_lego_pointer_generation || !nt_lego_camera_recent(now, wheel.time)) continue;
        const int route = nt_lego_pointer_route(wheel.point, true);
        if (route >= NT_LEGO_DRAG_SCANNER_1) {
            const int index = route - NT_LEGO_DRAG_SCANNER_1;
            NtLegoScannerScroll *scroll = &g_lego_scanner_scrolls[index];
            if (scroll->pad && scroll->pad == nt_lego_scanner_pad(index) &&
                scroll->mode == nt_lego_scanner_input_mode(index, scroll->input, scroll->controller))
                nt_lego_scanner_queue_scroll(scroll, now, wheel.notches);
        } else if (route == NT_LEGO_DRAG_WORLD) {
            map_wheels[map_count++] = wheel;
        }
    }
    g_lego_pointer_wheel_count = 0;
    pthread_mutex_unlock(&g_lego_camera_lock);
    for (size_t i = 0; i < map_count; ++i)
        nt_lego_map_scroll_at(map_wheels[i].point.x, map_wheels[i].point.y, map_wheels[i].notches);
}

static NtLegoCameraAngles nt_lego_scanner_camera(const uint8_t *input, const void *controller,
                                                  float yaw, float vertical) {
    const NtLegoCameraAngles stock = {yaw, vertical};
    const unsigned index = input ? nt_lego_camera_word(input, 0xc) : NT_LEGO_LOCAL_PLAYERS;
    if (index >= NT_LEGO_LOCAL_PLAYERS) return stock;
    const void *mode = nt_lego_pc_scanner_ready(index) ? nt_lego_scanner_input_mode(index, input, controller) : NULL;
    const void *pad = mode ? nt_lego_scanner_pad(index) : NULL;
    const bool pad_idle = yaw == 0.0f && vertical == 0.0f;
    nt_lego_pointer_dispatch();
    pthread_mutex_lock(&g_lego_camera_lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NtLegoCameraMotion *motion = &g_lego_scanner_motions[index];
    if (motion->camera && (motion->camera != controller || motion->character != input) && !mode) {
        pthread_mutex_unlock(&g_lego_camera_lock);
        return stock;
    }
    if (index == 0 && mode) nt_lego_camera_motion_clear(&g_lego_camera_motion);
    if (pad != g_lego_scanner_pads[index]) nt_lego_camera_motion_clear(motion);
    g_lego_scanner_pads[index] = pad;
    const NtLegoCameraAngles step = nt_lego_camera_motion_frame(
        motion, now, controller, input, mode, mode && pad && pad_idle);
    if ((!motion->armed || !pad_idle) && g_lego_pointer_drag.route == NT_LEGO_DRAG_SCANNER_1 + (int)index)
        g_lego_pointer_drag.route = NT_LEGO_DRAG_NONE;
    pthread_mutex_unlock(&g_lego_camera_lock);

    if (step.yaw || step.pitch) nt_lego_prompts_player_input((int)index, true);
    // The guest adds yaw and subtracts the vertical step before its pitch clamp.
    return (NtLegoCameraAngles){
        step.yaw ? yaw + step.yaw : yaw,
        step.pitch ? vertical + step.pitch : vertical
    };
}

static NtLegoScannerZoom nt_lego_scanner_zoom(const void *controller, const uint8_t *input,
                                               float axis, float elapsed) {
    const NtLegoScannerZoom stock = {axis, elapsed};
    const unsigned index = input ? nt_lego_camera_word(input, 0xc) : NT_LEGO_LOCAL_PLAYERS;
    if (index >= NT_LEGO_LOCAL_PLAYERS) return stock;
    const void *mode = nt_lego_pc_scanner_ready(index) ? nt_lego_scanner_input_mode(index, input, controller) : NULL;
    const void *pad = mode ? nt_lego_scanner_pad(index) : NULL;
    const bool ready = pad && axis == 0.0f && isfinite(elapsed) && elapsed > 0.0f;

    nt_lego_pointer_dispatch();
    pthread_mutex_lock(&g_lego_camera_lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NtLegoScannerScroll *scroll = &g_lego_scanner_scrolls[index];
    if (scroll->controller && (scroll->controller != controller || scroll->input != input) && !mode) {
        pthread_mutex_unlock(&g_lego_camera_lock);
        return stock;
    }
    const bool current = ready && scroll->controller == controller && scroll->input == input &&
                         scroll->mode == mode && scroll->pad == pad && nt_lego_camera_recent(now, scroll->frame_ns) &&
                         nt_lego_camera_recent(now, scroll->scroll_ns);
    const float notches = current ? scroll->notches : 0.0f;
    *scroll = pad ? (NtLegoScannerScroll){.controller = controller, .input = input, .mode = mode, .pad = pad,
                                        .frame_ns = now, .neutral = ready} : (NtLegoScannerScroll){0};
    if (notches != 0.0f) g_lego_scanner_use_pad_axes(input);
    pthread_mutex_unlock(&g_lego_camera_lock);

    if (notches == 0.0f) return stock;
    nt_lego_prompts_player_input((int)index, true);
    // The guest multiplies a normalized axis by this elapsed value and
    // its configured speed. One notch represents 0.10s of full-axis input.
    return (NtLegoScannerZoom){copysignf(1.0f, notches), 0.1f * fabsf(notches)};
}

static float nt_lego_pc_vehicle_altitude(const uint8_t *character, const uint8_t *userdata, float original) {
    if (original != 0.0f || !userdata || userdata[0x465]) return original;
    const int player = nt_lego_observed_player(character);
    const uint64_t held = nt_lego_pc_held_direct(player) & NT_LEGO_PC_ALTITUDE_MASK;
    if (!held || nt_lego_pc_local_character(player) != character) return original;

    const uint8_t *state = nt_lego_camera_pointer(character, 0xa78);
    const void *vehicle = nt_lego_camera_driven_vehicle(nt_lego_camera_vehicle_ride(character));
    if (!state || nt_lego_camera_word(state, 0x76c) || !vehicle ||
        nt_lego_camera_pointer(userdata, 0x38) != vehicle || !nt_lego_camera_world_ready(player))
        return original;
    return nt_lego_pc_altitude(original, held);
}

bool nt_lego_pc_brake_context(int player) {
    if (player < 0 || player >= NT_LEGO_LOCAL_PLAYERS || !atomic_load(&g_lego_pc_brake_bound)) return false;
    const uint64_t road_ns = atomic_load(&g_lego_pc_road_ns[player]);
    return road_ns && nt_lego_camera_recent(clock_gettime_nsec_np(CLOCK_UPTIME_RAW), road_ns);
}

static const void *nt_lego_pc_road_car(const uint8_t *character, const uint8_t *userdata, int player) {
    if (!userdata || userdata[0x465] || nt_lego_pc_local_character(player) != character) return NULL;
    const uint8_t *state = nt_lego_camera_pointer(character, 0xa78);
    const void *vehicle = nt_lego_camera_driven_vehicle(nt_lego_camera_vehicle_ride(character));
    if (!state || nt_lego_camera_word(state, 0x76c) || !vehicle ||
        nt_lego_camera_word(vehicle, 0x308) != 1 || nt_lego_camera_pointer(userdata, 0x38) != vehicle ||
        !nt_lego_camera_world_ready(player)) return NULL;
    return vehicle;
}

static float nt_lego_pc_vehicle_brake(const uint8_t *character, const uint8_t *userdata, float original) {
    const int player = nt_lego_observed_player(character);
    if (!(nt_lego_pc_held_direct(player) & NT_LEGO_PC_BRAKE) || !nt_lego_pc_brake_context(player))
        return original;
    return nt_lego_pc_road_car(character, userdata, player) ? 1.0f : original;
}

bool nt_lego_pc_handbrake_enabled(void) {
    return atomic_load(&g_lego_pc_handbrake_bound);
}

static float nt_lego_pc_vehicle_handbrake(const uint8_t *character, const uint8_t *userdata, float original) {
    if (!nt_lego_pc_handbrake_enabled()) return original;
    const int player = nt_lego_observed_player(character);
    if (player < 0 || player >= NT_LEGO_LOCAL_PLAYERS || !nt_lego_pc_handbrake_requested(player)) return original;
    const void *vehicle = nt_lego_pc_road_car(character, userdata, player);
    return vehicle && vehicle == atomic_load(&g_lego_pc_handbrake_car[player]) ? 1.0f : original;
}

NtLegoPcMode nt_lego_pc_poll_mode(int index) {
    if (g_lego_pc_mode == NT_LEGO_PC_REPEAT) return g_lego_pc_mode;
    if (g_lego_pc_player < 0) return NT_LEGO_PC_UNSCOPED;
    return g_lego_pc_player == index ? g_lego_pc_mode : NT_LEGO_PC_REPEAT;
}

static NtLegoPcMode nt_lego_pc_world_mode(int index) {
    const uint8_t *character = nt_lego_pc_local_character(index);
    if (!character) return NT_LEGO_PC_MENU;
    if (nt_lego_pc_scanner_ready(index)) return NT_LEGO_PC_SCANNER;
    const uint8_t *player = nt_lego_camera_pointer(character, 0xa78);
    if (!player || nt_lego_camera_word(player, 0x76c) || !nt_lego_camera_world_ready(index))
        return NT_LEGO_PC_MENU;

    const uint8_t *ride = nt_lego_camera_vehicle_ride(character);
    const void *vehicle = nt_lego_camera_driven_vehicle(ride);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NtLegoPcMode mode = NT_LEGO_PC_MENU;
    pthread_mutex_lock(&g_lego_camera_lock);
    const NtLegoPlayerObservation *seen = &g_lego_observed[index];
    if (vehicle && seen->driver == character && seen->vehicle == vehicle && nt_lego_camera_recent(now, seen->drive_ns)) {
        // ApiVehicle::CastCar checks this type. Bikes, boats and aircraft retain their vertical axis.
        mode = nt_lego_camera_word(vehicle, 0x308) == 1 ? NT_LEGO_PC_ROAD : NT_LEGO_PC_DRIVE;
    }
    if (!ride && seen->walking == character && nt_lego_camera_recent(now, seen->walk_ns))
        mode = NT_LEGO_PC_WALK;
    pthread_mutex_unlock(&g_lego_camera_lock);
    return mode;
}

static void nt_lego_route_observe(NtLegoPcMode mode) {
    static NtLegoPcMode previous_mode;
    static uint64_t previous_time;
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (mode == previous_mode && now - previous_time < UINT64_C(750000000)) return;
    if (mode != NT_LEGO_PC_WALK && !nt_lego_pc_is_driver(mode)) {
        if (previous_mode == NT_LEGO_PC_WALK || nt_lego_pc_is_driver(previous_mode))
            LOG("LEGO route: no active world input");
        previous_mode = mode;
        return;
    }

    const uint8_t *character = nt_lego_pc_local_character(0);
    if (!character) return;
    _Alignas(16) float vehicle_position[4] = {NAN, NAN, NAN, NAN};
    const float *position;
    if (nt_lego_pc_is_driver(mode)) {
        const void *vehicle = nt_lego_camera_driven_vehicle(nt_lego_camera_vehicle_ride(character));
        if (!nt_lego_camera_pointer(vehicle, 0x310)) return;
        void (*get_position)(const void *, float *) =
            (void (*)(const void *, float *))(g_lego_camera_main + 0x55fbfc);
        get_position(vehicle, vehicle_position);
        position = vehicle_position;
    } else {
        const float *(*get_position)(const void *) =
            (const float *(*)(const void *))(g_lego_camera_main + 0x7690b4);
        position = get_position(character);
    }
    if (!position || !isfinite(position[0]) || !isfinite(position[1]) || !isfinite(position[2])) return;
    previous_mode = mode;
    previous_time = now;
    LOG("LEGO route: %s ms=%llu x=%.3f y=%.3f z=%.3f",
        nt_lego_pc_is_driver(mode) ? "drive" : "walk",
        (unsigned long long)(now / UINT64_C(1000000)), position[0], position[1], position[2]);
}

static void nt_lego_pc_update_brake_mode(int index, NtLegoPcMode mode) {
    if (index < 0 || index >= NT_LEGO_LOCAL_PLAYERS || !atomic_load(&g_lego_pc_brake_bound)) return;
    if (mode == NT_LEGO_PC_ROAD) {
        atomic_store(&g_lego_pc_road_ns[index], clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    } else if (atomic_exchange(&g_lego_pc_road_ns[index], 0)) {
        nt_lego_pc_end_brake(index);
    }
}

static int nt_lego_pc_read_pad(void *world, int index) {
    int (*read_pad)(void *, int) = (int (*)(void *, int))(g_lego_camera_main + 0x92cad4);
    const NtLegoPcMode saved = g_lego_pc_mode;
    const int saved_player = g_lego_pc_player;
    g_lego_pc_player = index;
    g_lego_pc_mode = world ? nt_lego_pc_world_mode(index) : NT_LEGO_PC_UNSCOPED;
    nt_lego_pc_update_brake_mode(index, g_lego_pc_mode);
    if (nt_lego_pc_handbrake_enabled() && index >= 0 && index < NT_LEGO_LOCAL_PLAYERS) {
        const uint8_t *character = g_lego_pc_mode == NT_LEGO_PC_ROAD ? nt_lego_pc_local_character(index) : NULL;
        const void *vehicle = character ? nt_lego_camera_driven_vehicle(nt_lego_camera_vehicle_ride(character)) : NULL;
        atomic_store(&g_lego_pc_handbrake_car[index], vehicle);
    }
    const int result = read_pad(world, index);
    if (g_lego_route_probe && index == 0) nt_lego_route_observe(g_lego_pc_mode);
    g_lego_pc_mode = saved;
    g_lego_pc_player = saved_player;
    return result;
}

static void nt_lego_pc_start_poll(void *world) {
    void (*read_pads)(void *) = (void (*)(void *))(g_lego_camera_main + 0x92ce60);
    const NtLegoPcMode saved = g_lego_pc_mode;
    g_lego_pc_mode = NT_LEGO_PC_REPEAT;
    read_pads(world);
    g_lego_pc_mode = saved;
}

static float nt_lego_camera_yaw(const uint8_t *state, int index, const void *frame, const uint8_t *camera,
                                float original, float pad_x, float pad_y) {
    g_lego_camera_pitch_pending.angle = 0;
    const uint8_t *character = NULL;
    const void *vehicle = NULL;
    bool standard_vehicle = false;
    bool ready = false;
    // The guest uses a 0.05 threshold on its decoded right-stick axes.
    if (index == 0 && fabsf(pad_x) <= 0.05f && fabsf(pad_y) <= 0.05f && isfinite(original) &&
        state) {
        const void *profile = nt_lego_camera_pointer(state, 0xe8);
        const bool foot_profile = !state[0x46] && profile == g_lego_camera_main + 0x2553f80;
        const bool vehicle_camera = g_lego_camera_vehicle_bound && camera && profile &&
                                    camera == nt_lego_camera_pointer(g_lego_camera_main, 0x20b4f40);
        if (foot_profile || vehicle_camera) {
            character = g_lego_camera_player(0);
            const uint8_t *player = nt_lego_camera_pointer(character, 0xa78);
            const uint8_t *ride = nt_lego_camera_vehicle_ride(character);
            if (vehicle_camera) {
                vehicle = nt_lego_camera_driven_vehicle(ride);
                standard_vehicle = vehicle && state[0x49] && profile == g_lego_camera_main + 0x2554010 &&
                                   nt_lego_camera_pointer(camera, 0x31e0) == character;
            }
            ready = character && character[0x3b1] && player && !nt_lego_camera_word(player, 0x76c) &&
                    ((foot_profile && !ride) || vehicle) && nt_lego_camera_world_ready(0);
        }
    }

    nt_lego_pointer_dispatch();
    pthread_mutex_lock(&g_lego_camera_lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const NtLegoPlayerObservation *seen = &g_lego_observed[0];
    const bool current = vehicle
        ? seen->driver == character && seen->vehicle == vehicle &&
          nt_lego_camera_recent(now, seen->drive_ns) &&
          (standard_vehicle || (camera[0x32d0] && g_lego_camera_vehicle_target.camera == camera &&
                                g_lego_camera_vehicle_target.vehicle == vehicle &&
                                nt_lego_camera_recent(now, g_lego_camera_vehicle_target.ns) &&
                                !memcmp(camera + 0x3220, g_lego_camera_vehicle_target.target,
                                        sizeof g_lego_camera_vehicle_target.target)))
        : seen->walking == character && nt_lego_camera_recent(now, seen->walk_ns);
    const NtLegoCameraAngles delta = nt_lego_camera_motion_frame(
        &g_lego_camera_motion, now, state, character, vehicle, ready && current);
    if (ready && current) {
        nt_lego_camera_motion_clear(&g_lego_scanner_motions[0]);
        g_lego_scanner_scrolls[0] = (NtLegoScannerScroll){0};
    }
    if (!g_lego_camera_motion.armed && g_lego_pointer_drag.route == NT_LEGO_DRAG_WORLD)
        g_lego_pointer_drag.route = NT_LEGO_DRAG_NONE;
    const uint64_t epoch = g_lego_camera_cancel_epoch;
    pthread_mutex_unlock(&g_lego_camera_lock);

    if (delta.pitch && frame) {
        g_lego_camera_pitch_pending.state = state;
        g_lego_camera_pitch_pending.frame = frame;
        g_lego_camera_pitch_pending.epoch = epoch;
        // The pad adapter negates native Y, so positive AppKit down matches
        // positive guest pitch before the game's user-selected inversion.
        g_lego_camera_pitch_pending.angle = g_lego_camera_invert_y(index) ? -delta.pitch : delta.pitch;
    }
    if (delta.yaw) nt_lego_prompts_player_input(index, true);
    return delta.yaw ? original + delta.yaw : original;
}

static float nt_lego_camera_pitch(const void *state, const void *frame, float original) {
    const float angle = g_lego_camera_pitch_pending.angle;
    g_lego_camera_pitch_pending.angle = 0;
    if (!angle || !isfinite(original) ||
        g_lego_camera_pitch_pending.state != state || g_lego_camera_pitch_pending.frame != frame)
        return original;
    pthread_mutex_lock(&g_lego_camera_lock);
    const bool current = g_lego_camera_pitch_pending.epoch == g_lego_camera_cancel_epoch;
    pthread_mutex_unlock(&g_lego_camera_lock);
    if (current) nt_lego_prompts_player_input(0, true);
    return current ? original + angle : original;
}

static void nt_lego_camera_post_load(void) {
    const char *opt = getenv("DM_LEGO_CAMERA_MOUSE");
    const char *route = getenv("DM_LEGO_ROUTE_PROBE");
    const bool mouse = opt && !strcmp(opt, "1");
    const bool keyboard = nt_lego_pc_keys_enabled(DM_GAME_ID, getenv("DM_LEGO_PC_KEYS"));
    if ((!mouse && !keyboard)) return;
    if (strcmp(DM_GAME_ID, NT_LEGO_PS_TITLE) || strcmp(dm_main_build(), NT_LEGO_PS_BUILD)) return;
    for (int i = 0; i < g_nmod; ++i) {
        const module_t *module = &g_mod[i];
        if (strcmp(module->name, "main")) continue;
        if (module->text_end < 0xb64fc4 || module->size < 0x2554010 + 1) return;
        g_lego_camera_main = module->base;
        g_lego_camera_player = (const uint8_t *(*)(int))(module->base + 0x296d78);
        g_lego_camera_gamepad = (const void *(*)(const void *))(module->base + 0x765130);
        g_lego_camera_stopping = (bool (*)(const void *, void **))(module->base + 0x8f7cc4);
        g_lego_camera_busy_pda = (bool (*)(const void *))(module->base + 0x298bbc);
        g_lego_camera_invert_y = (bool (*)(int))(module->base + 0xa69630);
        g_lego_scanner_use_pad_axes = (void (*)(const void *))(module->base + 0x2f20c0);
        g_lego_screen_manager = (const void *(*)(const void *))(module->base + 0xa53c80);
        g_lego_screen_character[0] = (const void *(*)(void))(module->base + 0xb17250);
        g_lego_screen_character[1] = (const void *(*)(void))(module->base + 0xb17260);
        g_lego_screen_split = (bool (*)(const void *))(module->base + 0xa579cc);
        g_lego_screen_splitting = (bool (*)(const void *))(module->base + 0xa531bc);
        g_lego_screen_mini_cut = (bool (*)(const void *))(module->base + 0x725a2c);
        g_lego_screen_full_player = (int (*)(const void *, const void *))(module->base + 0x29ddc8);
        g_lego_screen_contains = (bool (*)(const void *, const void *, int, const float *))(module->base + 0xa573f8);
        g_lego_scanner_button_hit = (bool (*)(const void *, const void *))(module->base + 0x2f690c);
        const NtRdrHostHook walk = {"NTLGCWAK", (uintptr_t)nt_lego_camera_walk};
        const NtRdrHostHook driver = {"NTLGCDRV", (uintptr_t)nt_lego_camera_drive};
        uint8_t *walk_slot = NULL, *driver_slot = NULL;
        const bool walk_bound = nt_rdr_bind(&walk, 1, &walk_slot);
        const bool driver_bound = nt_rdr_bind(&driver, 1, &driver_slot);
        if (keyboard && walk_bound && driver_bound) {
            const NtRdrHostHook polls[] = {
                {"NTLGCPKY", (uintptr_t)nt_lego_pc_read_pad},
                {"NTLGCSTR", (uintptr_t)nt_lego_pc_start_poll},
            };
            uint8_t *poll_slots[sizeof polls / sizeof polls[0]] = {0};
            g_lego_pc_context_bound = nt_rdr_bind(polls, sizeof poll_slots / sizeof poll_slots[0], poll_slots);
            if (g_lego_pc_context_bound) {
                g_lego_route_probe = route && !strcmp(route, "1");
                LOG("LEGO City: contextual PC keys enabled");
                const NtRdrHostHook altitude = {"NTLGCALT", (uintptr_t)nt_lego_pc_vehicle_altitude};
                uint8_t *altitude_slot = NULL;
                g_lego_pc_altitude_bound = nt_rdr_bind(&altitude, 1, &altitude_slot);
                if (g_lego_pc_altitude_bound) LOG("LEGO City: PC altitude enabled");
                const NtRdrHostHook brake = {"NTLGCBRK", (uintptr_t)nt_lego_pc_vehicle_brake};
                uint8_t *brake_slot = NULL;
                atomic_store(&g_lego_pc_brake_bound, nt_rdr_bind(&brake, 1, &brake_slot));
                if (atomic_load(&g_lego_pc_brake_bound)) LOG("LEGO City: PC brake enabled");
                const NtRdrHostHook handbrake = {"NTLGCHBK", (uintptr_t)nt_lego_pc_vehicle_handbrake};
                uint8_t *handbrake_slot = NULL;
                atomic_store(&g_lego_pc_handbrake_bound, nt_rdr_bind(&handbrake, 1, &handbrake_slot));
                if (nt_lego_pc_handbrake_enabled()) LOG("LEGO City: PC handbrake enabled");
            } else {
                LOG("LEGO City: contextual PC keys not bound");
            }
        }
        if (!mouse || !walk_bound) return;
        const NtRdrHostHook hooks[] = {
            {"NTLGCYAW", (uintptr_t)nt_lego_camera_yaw},
            {"NTLGCPIT", (uintptr_t)nt_lego_camera_pitch},
        };
        uint8_t *slots[sizeof hooks / sizeof hooks[0]] = {0};
        atomic_store(&g_lego_camera_bound, nt_rdr_bind(hooks, sizeof slots / sizeof slots[0], slots));
        const NtRdrHostHook scanner = {"NTLGSCAM", (uintptr_t)nt_lego_scanner_camera};
        uint8_t *scanner_slot = NULL;
        const bool scanner_bound = nt_lego_camera_mouse_enabled() && nt_rdr_bind(&scanner, 1, &scanner_slot);
        const NtRdrHostHook scroll = {"NTLGSZOM", (uintptr_t)nt_lego_scanner_zoom};
        uint8_t *scroll_slot = NULL;
        atomic_store(&g_lego_scanner_scroll_bound, nt_lego_camera_mouse_enabled() && nt_rdr_bind(&scroll, 1, &scroll_slot));
        const NtRdrHostHook target = {"NTLGCTGT", (uintptr_t)nt_lego_camera_target};
        uint8_t *target_slot = NULL;
        g_lego_camera_vehicle_bound =
            nt_lego_camera_mouse_enabled() && driver_bound && nt_rdr_bind(&target, 1, &target_slot);
        if (g_lego_camera_vehicle_bound) {
            const NtRdrHostHook moving_target = {"NTLGCVDT", (uintptr_t)nt_lego_camera_record_target};
            uint8_t *moving_target_slot = NULL;
            if (nt_rdr_bind(&moving_target, 1, &moving_target_slot))
                LOG("LEGO City: moving vehicle camera target enabled");
        }
        LOG("LEGO City: relative camera mouse %s, driver %s, scanner %s, zoom %s",
            nt_lego_camera_mouse_enabled() ? "enabled" : "not bound",
            g_lego_camera_vehicle_bound ? "enabled" : "not bound",
            scanner_bound ? "enabled" : "not bound",
            atomic_load(&g_lego_scanner_scroll_bound) ? "enabled" : "not bound");
        return;
    }
}
#else
static void nt_lego_camera_post_load(void) {}
#endif
