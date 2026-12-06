/* Native Tactics — XCOM 2 Collection (p1 & p2 WotC) host-side native mouse & keyboard engine.
 * Included by dm/host/loader.c. All guest callbacks run strictly on the guest game thread.
 */
#include "nt_xcom_mouse.h"

#if TARGET_OS_OSX

static _Atomic bool g_xcom_mouse_on;
static _Atomic uint64_t g_xcom_present_extent;
static _Atomic uint64_t g_xcom_source_extent;
static _Atomic uint64_t g_xcom_focus_epoch;
static pthread_mutex_t g_xcom_queue_lock = PTHREAD_MUTEX_INITIALIZER;
static NtXcomQueue g_xcom_queue;

static uintptr_t g_xcom_main_base;
static size_t g_xcom_main_size;
static const NtXcomProgramSpec *g_xcom_spec;
static bool g_xcom_ray_bound;
static bool g_xcom_focus_bound;

static _Thread_local const uintptr_t *g_xcom_client;
static _Thread_local const void *g_xcom_viewport;
static _Thread_local float g_xcom_px, g_xcom_py;
static _Thread_local bool g_xcom_valid;
static _Thread_local bool g_xcom_lmb_down, g_xcom_rmb_down, g_xcom_mmb_down;
static _Thread_local uint64_t g_xcom_keys_down_mask;
static _Thread_local bool g_xcom_dispatching;
static _Thread_local bool g_xcom_reset_release;
static _Thread_local uint64_t g_xcom_last_tick_ns;
static _Thread_local uint64_t g_xcom_event_serial;
static _Thread_local uint64_t g_xcom_mouse_y_name;
static _Thread_local uint64_t g_xcom_wheel_up_name;
static _Thread_local uint64_t g_xcom_wheel_down_name;
static _Thread_local uint64_t g_xcom_key_names[NT_XCOM_KEY_COUNT];

typedef unsigned (*NtXcomAxisFn)(const uintptr_t *, const void *, unsigned, uint64_t,
                                 float, float, unsigned);
typedef unsigned (*NtXcomKeyFn)(const uintptr_t *, const void *, unsigned, uint64_t,
                                unsigned, float, unsigned);
typedef void (*NtXcomNameInitFn)(uint64_t *, const uint16_t *, unsigned, unsigned, unsigned);
typedef const void *(*NtXcomFindFn)(const void *, uint64_t, unsigned);
typedef void (*NtXcomProcessEventFn)(const void *, const void *, void *, void *);

bool nt_xcom_mouse_enabled(void) {
    return atomic_load_explicit(&g_xcom_mouse_on, memory_order_acquire);
}

void nt_xcom_mouse_shape(int width, int height) {
    if (width > 0 && height > 0) {
        uint64_t ext = ((uint64_t)(unsigned)width << 32) | (unsigned)height;
        atomic_store_explicit(&g_xcom_present_extent, ext, memory_order_relaxed);
    }
}

void nt_xcom_present_source(unsigned w, unsigned h, bool full) {
    if (!nt_xcom_mouse_enabled()) return;
    const uint64_t next = full ? nt_xcom_extent((float)w, (float)h) : 0;
    if (atomic_load_explicit(&g_xcom_source_extent, memory_order_relaxed) != next) {
        atomic_store_explicit(&g_xcom_source_extent, next, memory_order_relaxed);
        LOG("xcom mouse: native viewport source %ux%u (selected=%u)", w, h, (unsigned)(next != 0));
    }
}

void nt_xcom_mouse_feed(NtXcomEventKind kind, float x, float y, float dx, float dy) {
    if (!nt_xcom_mouse_enabled()) return;
    pthread_mutex_lock(&g_xcom_queue_lock);
    nt_xcom_queue_push(&g_xcom_queue, kind, NT_XCOM_KEY_NONE, x, y, dx, dy);
    atomic_store_explicit(&g_xcom_focus_epoch, g_xcom_queue.focus_epoch, memory_order_release);
    pthread_mutex_unlock(&g_xcom_queue_lock);
}

void nt_xcom_mouse_feed_key(NtXcomKeyId key, bool down) {
    if (!nt_xcom_mouse_enabled()) return;
    pthread_mutex_lock(&g_xcom_queue_lock);
    nt_xcom_queue_push(&g_xcom_queue, down ? NT_XCOM_EV_KEY_DOWN : NT_XCOM_EV_KEY_UP,
                       key, 0.f, 0.f, 0.f, 0.f);
    atomic_store_explicit(&g_xcom_focus_epoch, g_xcom_queue.focus_epoch, memory_order_release);
    pthread_mutex_unlock(&g_xcom_queue_lock);
}

static uintptr_t nt_xcom_client_vtable_off(const uintptr_t *client) {
    if (!client || !g_xcom_main_base) return 0;
    uintptr_t vt = *client;
    if (vt < g_xcom_main_base || vt - g_xcom_main_base >= g_xcom_main_size) return 0;
    return vt - g_xcom_main_base;
}

static uint64_t nt_xcom_read_global_name(uintptr_t offset) {
    if (!g_xcom_main_base || offset + sizeof(uint64_t) > g_xcom_main_size) return 0;
    uint64_t name = 0;
    memcpy(&name, (const void *)(g_xcom_main_base + offset), sizeof name);
    return name;
}

static uint64_t nt_xcom_find_ascii_name(const char *ascii) {
    if (!ascii || !g_xcom_spec || !g_xcom_main_base) return 0;
    uint16_t buf[32];
    size_t i = 0;
    for (; ascii[i] && i + 1 < sizeof(buf) / sizeof(buf[0]); ++i)
        buf[i] = (unsigned char)ascii[i];
    buf[i] = 0;
    uint64_t out = 0;
    NtXcomNameInitFn make_name = (NtXcomNameInitFn)(g_xcom_main_base + g_xcom_spec->fname_init);
    make_name(&out, buf, 0, 0, 0);
    return out;
}

static uint64_t nt_xcom_resolve_key_name(NtXcomKeyId id) {
    if (id <= NT_XCOM_KEY_NONE || id >= NT_XCOM_KEY_COUNT) return 0;
    if (!g_xcom_key_names[id]) {
        const char *ascii = nt_xcom_key_ue_name(id);
        if (ascii) g_xcom_key_names[id] = nt_xcom_find_ascii_name(ascii);
    }
    return g_xcom_key_names[id];
}

static bool nt_xcom_node_is(uintptr_t node, const char *expected) {
    if (!node || !g_xcom_spec || g_xcom_main_size < g_xcom_spec->fname_names_num + 4) return false;
    uint64_t name = 0;
    memcpy(&name, (const void *)(node + 0x48), sizeof name);
    const uint32_t index = (uint32_t)name;
    const uint32_t size = *(const uint32_t *)(g_xcom_main_base + g_xcom_spec->fname_names_num);
    const uintptr_t *entries = *(const uintptr_t *const *)(g_xcom_main_base + g_xcom_spec->fname_names_ptr);
    if (!entries || index >= size || (name >> 32) || !entries[index]) return false;
    const unsigned char *entry = (const unsigned char *)entries[index];
    for (size_t j = 0;; ++j) {
        unsigned c = (entry[8] & 1) ? ((const uint16_t *)(entry + 24))[j] : entry[24 + j];
        if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
        if (c != (unsigned char)expected[j]) return false;
        if (!c) break;
    }
    return true;
}

static uint64_t nt_xcom_active_extent(void) {
    return nt_xcom_choose_extent(
        atomic_load_explicit(&g_xcom_source_extent, memory_order_relaxed),
        atomic_load_explicit(&g_xcom_present_extent, memory_order_relaxed));
}

static void nt_xcom_viewport_xy(float out[2]) {
    uint64_t ext = nt_xcom_active_extent();
    out[0] = g_xcom_valid ? g_xcom_px * (float)(ext >> 32) : 0.f;
    out[1] = g_xcom_valid ? g_xcom_py * (float)(uint32_t)ext : 0.f;
}

static bool nt_xcom_call_movie_script(const void *object, uint64_t name, uintptr_t params[4]) {
    if (!object || !name || !g_xcom_spec || g_xcom_main_size < 0x230) return false;
    uintptr_t vtable = *(const uintptr_t *)object;
    if (vtable < g_xcom_main_base || vtable - g_xcom_main_base > g_xcom_main_size - 0x230)
        return false;
    uintptr_t process = ((const uintptr_t *)vtable)[0x228 / 8];
    if (process < g_xcom_main_base || process - g_xcom_main_base >= g_xcom_spec->text_end)
        return false;
    NtXcomFindFn find = (NtXcomFindFn)(g_xcom_main_base + g_xcom_spec->find_function);
    const void *fn = find(object, name, 0);
    if (!fn) return false;
    ((NtXcomProcessEventFn)process)(object, fn, params, NULL);
    return true;
}

static void nt_xcom_sync_tactical_movie(const void *input) {
    static _Thread_local uint64_t last_event, activate_name, deactivate_name;
    static _Thread_local bool active, updating;
    static _Thread_local const void *last_movie;
    if (updating || !g_xcom_spec) return;
    bool want_mouse = g_xcom_valid;
    if (!want_mouse && !active) return;
    if (want_mouse && active && last_event == g_xcom_event_serial) return;
    last_event = g_xcom_event_serial;
    updating = true;
    uintptr_t params[4] = {0};
    uint64_t get_movie = nt_xcom_read_global_name(g_xcom_spec->fname_get2dmovie);
    if (nt_xcom_call_movie_script(input, get_movie, params) && params[0]) {
        const void *movie = (const void *)params[0];
        if (movie != last_movie) active = false;
        last_movie = movie;
        if (want_mouse || active) {
            uint64_t *nm = want_mouse ? &activate_name : &deactivate_name;
            if (!*nm) *nm = nt_xcom_find_ascii_name(want_mouse ? "ActivateMouse" : "DeactivateMouse");
            memset(params, 0, sizeof params);
            if (*nm && nt_xcom_call_movie_script(movie, *nm, params))
                active = want_mouse;
        }
    } else {
        active = false;
        last_movie = NULL;
    }
    updating = false;
}

static bool nt_xcom_tactical_coords(const void *input, float *out) {
    nt_xcom_sync_tactical_movie(input);
    const uint64_t ext = nt_xcom_active_extent();
    if (!g_xcom_valid || !(ext >> 32) || !(uint32_t)ext || !out) return false;
    nt_xcom_viewport_xy(out);
    return true;
}

static void nt_xcom_on_gamepad_key(const uintptr_t *client, const void *viewport,
                                   unsigned controller, uint64_t key, unsigned event,
                                   unsigned gamepad, float amount) {
    (void)client; (void)viewport; (void)controller; (void)key; (void)amount;
    if (gamepad && event == 0) g_xcom_valid = false;
}

static void nt_xcom_on_gamepad_axis(const void *client, const void *viewport, unsigned controller,
                                    uint64_t key, unsigned gamepad, float delta, float dt) {
    (void)client; (void)viewport; (void)controller; (void)key; (void)dt;
    if (gamepad && delta != 0.f && g_xcom_valid) g_xcom_valid = false;
}

static bool nt_xcom_follow_guard(uintptr_t frame, uintptr_t node, unsigned original, unsigned jump) {
    if (!g_xcom_valid || !node || !original || jump != NT_XCOM_CAMERA_JUMP) return false;
    unsigned char *script = NULL, *code = NULL;
    unsigned len = 0;
    memcpy(&script, (void *)(node + 0x80), sizeof script);
    memcpy(&len, (void *)(node + 0x88), sizeof len);
    memcpy(&code, (void *)(frame + 0x28), sizeof code);
    if (!script || (uintptr_t)code < (uintptr_t)script || len > 0x10000) return false;
    const size_t pc = (uintptr_t)code - (uintptr_t)script;
    if (pc >= len || !nt_xcom_node_is(node, "updatecamera")) return false;
    const uintptr_t outer = nt_xcom_read_word((const unsigned char *)(node + 0x40));
    if (!outer || (outer & 7) || !nt_xcom_node_is(outer, "x2camera_followcursor")) return false;
    if (!nt_xcom_camera_guard(true, true, true, true, jump, original, pc, len)) return false;
    if (!nt_xcom_camera_shape(code)) return false;
    if (!nt_xcom_node_is(nt_xcom_read_word(code + 2), "lookat")) return false;
    if (!nt_xcom_node_is(nt_xcom_read_word(code + NT_XCOM_CAMERA_ASSIGN + 2), "prevcursorlocation")) return false;
    if (!nt_xcom_node_is(nt_xcom_read_word(code + 22), "location")) return false;
    return true;
}

static unsigned nt_xcom_ray_guard(uintptr_t frame, unsigned original, unsigned jump) {
    if (!g_xcom_ray_bound || !frame) return original;
    uintptr_t node = nt_xcom_read_word((const unsigned char *)(frame + 0x18));
    if (jump == NT_XCOM_CAMERA_JUMP)
        return nt_xcom_follow_guard(frame, node, original, jump) ? 0u : original;
    if (!g_xcom_valid || jump != 0x9fu || !original) return original;
    return nt_xcom_ray_decide(true, true, nt_xcom_node_is(node, "calculatecameravectors"), jump, original);
}

static unsigned nt_xcom_focus_release_guard(uintptr_t frame, uintptr_t result) {
    (void)result;
    if (!g_xcom_focus_bound || !g_xcom_reset_release || !frame) return 0;
    const uintptr_t node = nt_xcom_read_word((const unsigned char *)(frame + 0x18));
    if (!nt_xcom_node_is(node, "left_mouse_button_release")) return 0;
    const uintptr_t owner = nt_xcom_read_word((const unsigned char *)(node + 0x40));
    if (!nt_xcom_node_is(owner, "xcomplayercontroller")) return 0;
    const unsigned char *script = (const unsigned char *)nt_xcom_read_word((const unsigned char *)(node + 0x80));
    const unsigned char *code = (const unsigned char *)nt_xcom_read_word((const unsigned char *)(frame + 0x28));
    unsigned len = 0;
    memcpy(&len, (const void *)(node + 0x88), sizeof len);
    if (!script || (uintptr_t)code < (uintptr_t)script) return 0;
    const size_t pc = (uintptr_t)code - (uintptr_t)script;
    if (!nt_xcom_focus_gate(true, true, true, true, true, pc, len)) return 0;
    if (!nt_xcom_focus_shape(code)) return 0;
    const uintptr_t fn = nt_xcom_read_word(code);
    if (!nt_xcom_node_is(fn, "inputevent") ||
        !nt_xcom_node_is(nt_xcom_read_word((const unsigned char *)(fn + 0x40)), "xcominputbase"))
        return 0;
    const unsigned char *after = code + NT_XCOM_FOCUS_ARGS;
    memcpy((void *)(frame + 0x28), &after, sizeof after);
    return 1;
}

static void nt_xcom_release_all(NtXcomKeyFn send_key, const uintptr_t *client, const void *viewport,
                                uint64_t lmb, uint64_t rmb, uint64_t mmb) {
    if (g_xcom_lmb_down && lmb) {
        g_xcom_reset_release = g_xcom_focus_bound;
        send_key(client, viewport, 0, lmb, 1, 0.f, 0);
        g_xcom_reset_release = false;
        g_xcom_lmb_down = false;
    }
    if (g_xcom_rmb_down && rmb) {
        send_key(client, viewport, 0, rmb, 1, 0.f, 0);
        g_xcom_rmb_down = false;
    }
    if (g_xcom_mmb_down && mmb) {
        send_key(client, viewport, 0, mmb, 1, 0.f, 0);
        g_xcom_mmb_down = false;
    }
    if (g_xcom_keys_down_mask) {
        for (int k = NT_XCOM_KEY_NONE + 1; k < NT_XCOM_KEY_COUNT; ++k) {
            uint64_t bit = UINT64_C(1) << (unsigned)k;
            if (g_xcom_keys_down_mask & bit) {
                uint64_t kn = nt_xcom_resolve_key_name((NtXcomKeyId)k);
                if (kn) send_key(client, viewport, 0, kn, 1, 0.f, 0);
                g_xcom_keys_down_mask &= ~bit;
            }
        }
    }
    g_xcom_valid = false;
}

static void nt_xcom_viewport_tick(const uintptr_t *client, const void *viewport) {
    if (!nt_xcom_mouse_enabled() || g_xcom_dispatching || !viewport || !g_xcom_spec) return;
    if (nt_xcom_client_vtable_off(client) != g_xcom_spec->viewport_vtable) return;
    const uintptr_t *table = (const uintptr_t *)*client;
    if (table[0x2b8 / 8] != g_xcom_main_base + g_xcom_spec->input_key_thunk ||
        table[0x2c0 / 8] != g_xcom_main_base + g_xcom_spec->input_axis_thunk)
        return;

    const uint64_t now = now_ns();
    const uint64_t elapsed = now - g_xcom_last_tick_ns;
    const float dt = (g_xcom_last_tick_ns && elapsed > 0 && elapsed < 250000000ULL)
        ? (float)elapsed * 1.0e-9f : (1.f / 60.f);
    g_xcom_last_tick_ns = now;

    const uint64_t mouse_x = nt_xcom_read_global_name(g_xcom_spec->key_mouse_x);
    const uint64_t lmb = nt_xcom_read_global_name(g_xcom_spec->key_lmb);
    const uint64_t rmb = nt_xcom_read_global_name(g_xcom_spec->key_rmb);
    const uint64_t mmb = nt_xcom_read_global_name(g_xcom_spec->key_mmb);
    if (!mouse_x || !lmb) return;

    NtXcomSample pending[NT_XCOM_QUEUE_CAP];
    size_t count = 0;
    pthread_mutex_lock(&g_xcom_queue_lock);
    count = g_xcom_queue.count;
    if (count) {
        memcpy(pending, g_xcom_queue.items, count * sizeof(*pending));
        g_xcom_queue.count = 0;
    }
    pthread_mutex_unlock(&g_xcom_queue_lock);
    if (!count) return;

    if (client != g_xcom_client || viewport != g_xcom_viewport) {
        g_xcom_client = client;
        g_xcom_viewport = viewport;
        g_xcom_valid = false;
        g_xcom_lmb_down = g_xcom_rmb_down = g_xcom_mmb_down = false;
        g_xcom_keys_down_mask = 0;
    }

    NtXcomKeyFn send_key = (NtXcomKeyFn)table[0x2b8 / 8];
    NtXcomAxisFn send_axis = (NtXcomAxisFn)table[0x2c0 / 8];
    g_xcom_dispatching = true;

    for (size_t i = 0; i < count; ++i) {
        const NtXcomSample s = pending[i];
        if (atomic_load_explicit(&g_xcom_focus_epoch, memory_order_acquire) != s.focus_epoch) {
            nt_xcom_release_all(send_key, client, viewport, lmb, rmb, mmb);
            break;
        }

        if (s.kind == NT_XCOM_EV_RESET) {
            nt_xcom_release_all(send_key, client, viewport, lmb, rmb, mmb);
            continue;
        }

        if (s.kind == NT_XCOM_EV_MOVE || s.kind == NT_XCOM_EV_LMB_DOWN || s.kind == NT_XCOM_EV_LMB_UP ||
            s.kind == NT_XCOM_EV_RMB_DOWN || s.kind == NT_XCOM_EV_RMB_UP ||
            s.kind == NT_XCOM_EV_MMB_DOWN || s.kind == NT_XCOM_EV_MMB_UP) {
            ++g_xcom_event_serial;
            g_xcom_px = s.x;
            g_xcom_py = s.y;
            g_xcom_valid = true;
        }

        if (s.kind == NT_XCOM_EV_MOVE) {
            if (s.dx != 0.f) send_axis(client, viewport, 0, mouse_x, s.dx, dt, 0);
            if (s.dy != 0.f) {
                if (!g_xcom_mouse_y_name) {
                    NtXcomNameInitFn make_name = (NtXcomNameInitFn)(g_xcom_main_base + g_xcom_spec->fname_init);
                    make_name(&g_xcom_mouse_y_name, (const uint16_t *)(g_xcom_main_base + g_xcom_spec->lit_mouse_y), 0, 0, 0);
                }
                if (g_xcom_mouse_y_name)
                    send_axis(client, viewport, 0, g_xcom_mouse_y_name, s.dy, dt, 0);
            }
        } else if (s.kind == NT_XCOM_EV_LMB_DOWN || s.kind == NT_XCOM_EV_LMB_UP) {
            bool down = (s.kind == NT_XCOM_EV_LMB_DOWN);
            if (down != g_xcom_lmb_down) {
                send_key(client, viewport, 0, lmb, down ? 0 : 1, down ? 1.f : 0.f, 0);
                g_xcom_lmb_down = down;
            }
        } else if (s.kind == NT_XCOM_EV_RMB_DOWN || s.kind == NT_XCOM_EV_RMB_UP) {
            bool down = (s.kind == NT_XCOM_EV_RMB_DOWN);
            if (rmb && down != g_xcom_rmb_down) {
                send_key(client, viewport, 0, rmb, down ? 0 : 1, down ? 1.f : 0.f, 0);
                g_xcom_rmb_down = down;
            }
        } else if (s.kind == NT_XCOM_EV_MMB_DOWN || s.kind == NT_XCOM_EV_MMB_UP) {
            bool down = (s.kind == NT_XCOM_EV_MMB_DOWN);
            if (mmb && down != g_xcom_mmb_down) {
                send_key(client, viewport, 0, mmb, down ? 0 : 1, down ? 1.f : 0.f, 0);
                g_xcom_mmb_down = down;
            }
        } else if (s.kind == NT_XCOM_EV_WHEEL_UP || s.kind == NT_XCOM_EV_WHEEL_DOWN) {
            uint64_t *wn = (s.kind == NT_XCOM_EV_WHEEL_UP) ? &g_xcom_wheel_up_name : &g_xcom_wheel_down_name;
            if (!*wn) *wn = nt_xcom_find_ascii_name(s.kind == NT_XCOM_EV_WHEEL_UP ? "MouseScrollUp" : "MouseScrollDown");
            if (*wn) {
                send_key(client, viewport, 0, *wn, 0, 1.f, 0);
                send_key(client, viewport, 0, *wn, 1, 0.f, 0);
            }
        } else if (s.kind == NT_XCOM_EV_KEY_DOWN || s.kind == NT_XCOM_EV_KEY_UP) {
            if (s.key <= NT_XCOM_KEY_NONE || s.key >= NT_XCOM_KEY_COUNT) continue;
            bool down = (s.kind == NT_XCOM_EV_KEY_DOWN);
            uint64_t bit = UINT64_C(1) << (unsigned)s.key;
            bool was_down = (g_xcom_keys_down_mask & bit) != 0;
            if (down != was_down) {
                uint64_t kn = nt_xcom_resolve_key_name(s.key);
                if (kn) {
                    send_key(client, viewport, 0, kn, down ? 0 : 1, down ? 1.f : 0.f, 0);
                    if (down) g_xcom_keys_down_mask |= bit;
                    else      g_xcom_keys_down_mask &= ~bit;
                }
            }
        }
    }

    g_xcom_dispatching = false;
}

static void nt_xcom_mouse_post_load(void) {
    const char *env = getenv("DM_XCOM_MOUSE");
    if (env && !strcmp(env, "0")) return;
    const NtXcomProgramSpec *spec = nt_xcom_program_spec(DM_GAME_PROGRAM_ID, dm_main_build());
    if (!spec) return;
    for (int i = 0; i < g_nmod; ++i) {
        if (strcmp(g_mod[i].name, "main")) continue;
        g_xcom_main_base = (uintptr_t)g_mod[i].base;
        g_xcom_main_size = g_mod[i].size;
        g_xcom_spec = spec;
        const NtRdrHostHook core[] = {
            {"NTXCKEYT", (uintptr_t)nt_xcom_on_gamepad_key},
            {"NTXCVPTH", (uintptr_t)nt_xcom_viewport_tick},
            {"NTXCMXY0", (uintptr_t)nt_xcom_viewport_xy},
            {"NTXCABXY", (uintptr_t)nt_xcom_tactical_coords},
            {"NTXCAXMD", (uintptr_t)nt_xcom_on_gamepad_axis},
        };
        uint8_t *slots[5] = {0};
        if (!nt_rdr_bind(core, 5, slots)) {
            LOG("xcom mouse: core slots unavailable, keeping gamepad-only mode");
            g_xcom_spec = NULL;
            return;
        }
        const NtRdrHostHook ray_h = {"NTXCRAY0", (uintptr_t)nt_xcom_ray_guard};
        uint8_t *ray_slot = NULL;
        g_xcom_ray_bound = nt_rdr_bind(&ray_h, 1, &ray_slot);
        const NtRdrHostHook foc_h = {"NTXCFOC0", (uintptr_t)nt_xcom_focus_release_guard};
        uint8_t *foc_slot = NULL;
        g_xcom_focus_bound = nt_rdr_bind(&foc_h, 1, &foc_slot);
        atomic_store_explicit(&g_xcom_mouse_on, true, memory_order_release);
        LOG("xcom mouse: enabled for %016llx (ray=%d focus=%d)",
            (unsigned long long)spec->program_id, (int)g_xcom_ray_bound, (int)g_xcom_focus_bound);
        return;
    }
}

#else /* !TARGET_OS_OSX */

bool nt_xcom_mouse_enabled(void) { return false; }
void nt_xcom_mouse_shape(int width, int height) { (void)width; (void)height; }
void nt_xcom_present_source(unsigned w, unsigned h, bool full) { (void)w; (void)h; (void)full; }
void nt_xcom_mouse_feed(NtXcomEventKind kind, float x, float y, float dx, float dy) {
    (void)kind; (void)x; (void)y; (void)dx; (void)dy;
}
void nt_xcom_mouse_feed_key(NtXcomKeyId key, bool down) { (void)key; (void)down; }
static inline void nt_xcom_mouse_post_load(void) {}

#endif /* TARGET_OS_OSX */
