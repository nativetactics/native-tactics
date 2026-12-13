/* Native Tactics — XCOM 2 Collection (p1 & p2 WotC) native PC mouse & keyboard bridge.
 * Pure C11 helpers + event queue + UE3 UnrealScript VM guards.
 * Shared between front_mac.m (producer), nvn_mtl.m (native texture extent),
 * loader.c (game-thread consumer & host-bound callbacks), and unit tests.
 */
#ifndef NT_XCOM_MOUSE_H
#define NT_XCOM_MOUSE_H

#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

static inline bool nt_xcom_is_title(const char *tid) {
    return tid && (!strcmp(tid, "0100D0B00FB74000") ||
                   !strcmp(tid, "0100D0B00FB74001") ||
                   !strcmp(tid, "0100D0B00FB74002"));
}

/* Event kinds delivered from AppKit (front_mac.m) to the game thread (loader.c). */
typedef enum {
    NT_XCOM_EV_MOVE = 0,
    NT_XCOM_EV_LMB_DOWN,
    NT_XCOM_EV_LMB_UP,
    NT_XCOM_EV_RMB_DOWN,
    NT_XCOM_EV_RMB_UP,
    NT_XCOM_EV_MMB_DOWN,
    NT_XCOM_EV_MMB_UP,
    NT_XCOM_EV_WHEEL_UP,
    NT_XCOM_EV_WHEEL_DOWN,
    NT_XCOM_EV_KEY_DOWN,
    NT_XCOM_EV_KEY_UP,
    NT_XCOM_EV_RESET,
} NtXcomEventKind;

static inline bool nt_xcom_is_mouse_up(NtXcomEventKind kind) {
    return kind == NT_XCOM_EV_LMB_UP || kind == NT_XCOM_EV_RMB_UP || kind == NT_XCOM_EV_MMB_UP;
}

static inline bool nt_xcom_unmatched_mouse_up(NtXcomEventKind kind, bool left, bool right, bool middle) {
    return (kind == NT_XCOM_EV_LMB_UP && !left) || (kind == NT_XCOM_EV_RMB_UP && !right) ||
           (kind == NT_XCOM_EV_MMB_UP && !middle);
}

/* Native UE3 PC key identifiers (resolved via FName::Init on the game thread). */
typedef enum {
    NT_XCOM_KEY_NONE = 0,
    NT_XCOM_KEY_W,
    NT_XCOM_KEY_A,
    NT_XCOM_KEY_S,
    NT_XCOM_KEY_D,
    NT_XCOM_KEY_Q,
    NT_XCOM_KEY_E,
    NT_XCOM_KEY_R,
    NT_XCOM_KEY_T,
    NT_XCOM_KEY_F,
    NT_XCOM_KEY_G,
    NT_XCOM_KEY_C,
    NT_XCOM_KEY_Z,
    NT_XCOM_KEY_X,
    NT_XCOM_KEY_Y,
    NT_XCOM_KEY_V,
    NT_XCOM_KEY_B,
    NT_XCOM_KEY_TAB,
    NT_XCOM_KEY_LSHIFT,
    NT_XCOM_KEY_SPACE,
    NT_XCOM_KEY_ENTER,
    NT_XCOM_KEY_ESCAPE,
    NT_XCOM_KEY_BACKSPACE,
    NT_XCOM_KEY_1,
    NT_XCOM_KEY_2,
    NT_XCOM_KEY_3,
    NT_XCOM_KEY_4,
    NT_XCOM_KEY_5,
    NT_XCOM_KEY_6,
    NT_XCOM_KEY_7,
    NT_XCOM_KEY_8,
    NT_XCOM_KEY_9,
    NT_XCOM_KEY_0,
    NT_XCOM_KEY_UP,
    NT_XCOM_KEY_DOWN,
    NT_XCOM_KEY_LEFT,
    NT_XCOM_KEY_RIGHT,
    NT_XCOM_KEY_COUNT
} NtXcomKeyId;

_Static_assert(NT_XCOM_KEY_COUNT <= 64, "NtXcomKeyId exceeds 64-bit mask");

/* UE3 FName ASCII string for each NtXcomKeyId (must match UE3 Engine.Input key names). */
static inline const char *nt_xcom_key_ue_name(NtXcomKeyId id) {
    switch (id) {
        case NT_XCOM_KEY_W:         return "W";
        case NT_XCOM_KEY_A:         return "A";
        case NT_XCOM_KEY_S:         return "S";
        case NT_XCOM_KEY_D:         return "D";
        case NT_XCOM_KEY_Q:         return "Q";
        case NT_XCOM_KEY_E:         return "E";
        case NT_XCOM_KEY_R:         return "R";
        case NT_XCOM_KEY_T:         return "T";
        case NT_XCOM_KEY_F:         return "F";
        case NT_XCOM_KEY_G:         return "G";
        case NT_XCOM_KEY_C:         return "C";
        case NT_XCOM_KEY_Z:         return "Z";
        case NT_XCOM_KEY_X:         return "X";
        case NT_XCOM_KEY_Y:         return "Y";
        case NT_XCOM_KEY_V:         return "V";
        case NT_XCOM_KEY_B:         return "B";
        case NT_XCOM_KEY_TAB:       return "Tab";
        case NT_XCOM_KEY_LSHIFT:    return "LeftShift";
        case NT_XCOM_KEY_SPACE:     return "SpaceBar";
        case NT_XCOM_KEY_ENTER:     return "Enter";
        case NT_XCOM_KEY_ESCAPE:    return "Escape";
        case NT_XCOM_KEY_BACKSPACE: return "BackSpace";
        case NT_XCOM_KEY_1:         return "One";
        case NT_XCOM_KEY_2:         return "Two";
        case NT_XCOM_KEY_3:         return "Three";
        case NT_XCOM_KEY_4:         return "Four";
        case NT_XCOM_KEY_5:         return "Five";
        case NT_XCOM_KEY_6:         return "Six";
        case NT_XCOM_KEY_7:         return "Seven";
        case NT_XCOM_KEY_8:         return "Eight";
        case NT_XCOM_KEY_9:         return "Nine";
        case NT_XCOM_KEY_0:         return "Zero";
        case NT_XCOM_KEY_UP:        return "Up";
        case NT_XCOM_KEY_DOWN:      return "Down";
        case NT_XCOM_KEY_LEFT:      return "Left";
        case NT_XCOM_KEY_RIGHT:     return "Right";
        default:                    return NULL;
    }
}

/* Map physical macOS virtual keyCode (HID/Carbon kVK_*) to NtXcomKeyId.
 * Layout-independent (works identically under EN and RU keyboard layouts). */
static inline NtXcomKeyId nt_xcom_keycode_to_key(unsigned short keyCode) {
    switch (keyCode) {
        case 13:  return NT_XCOM_KEY_W;
        case 0:   return NT_XCOM_KEY_A;
        case 1:   return NT_XCOM_KEY_S;
        case 2:   return NT_XCOM_KEY_D;
        case 12:  return NT_XCOM_KEY_Q;
        case 14:  return NT_XCOM_KEY_E;
        case 15:  return NT_XCOM_KEY_R;
        case 17:  return NT_XCOM_KEY_T;
        case 3:   return NT_XCOM_KEY_F;
        case 5:   return NT_XCOM_KEY_G;
        case 8:   return NT_XCOM_KEY_C;
        case 6:   return NT_XCOM_KEY_Z;
        case 7:   return NT_XCOM_KEY_X;
        case 16:  return NT_XCOM_KEY_Y;
        case 9:   return NT_XCOM_KEY_V;
        case 11:  return NT_XCOM_KEY_B;
        case 48:  return NT_XCOM_KEY_TAB;
        case 56:  return NT_XCOM_KEY_LSHIFT;
        case 49:  return NT_XCOM_KEY_SPACE;
        case 36:  return NT_XCOM_KEY_ENTER;
        case 76:  return NT_XCOM_KEY_ENTER;  /* Numpad Enter */
        case 53:  return NT_XCOM_KEY_ESCAPE;
        case 51:  return NT_XCOM_KEY_BACKSPACE;
        case 18:  return NT_XCOM_KEY_1;
        case 19:  return NT_XCOM_KEY_2;
        case 20:  return NT_XCOM_KEY_3;
        case 21:  return NT_XCOM_KEY_4;
        case 23:  return NT_XCOM_KEY_5;
        case 22:  return NT_XCOM_KEY_6;
        case 26:  return NT_XCOM_KEY_7;
        case 28:  return NT_XCOM_KEY_8;
        case 25:  return NT_XCOM_KEY_9;
        case 29:  return NT_XCOM_KEY_0;
        case 126: return NT_XCOM_KEY_UP;
        case 125: return NT_XCOM_KEY_DOWN;
        case 123: return NT_XCOM_KEY_LEFT;
        case 124: return NT_XCOM_KEY_RIGHT;
        default:  return NT_XCOM_KEY_NONE;
    }
}

/* Per-program verified ARM64 offsets (p1 = XCOM 2 base, p2 = War of the Chosen). */
typedef struct {
    uint64_t program_id;
    const char *build_id;
    uintptr_t viewport_vtable;      /* UXComGameViewportClient vtable */
    uintptr_t input_key_thunk;      /* vtable[0x2b8/8] */
    uintptr_t input_axis_thunk;     /* vtable[0x2c0/8] */
    uintptr_t text_end;             /* upper bound for ProcessEvent check */
    uintptr_t find_function;        /* UObject::FindFunction */
    uintptr_t fname_init;           /* FName::Init */
    uintptr_t fname_names_ptr;      /* FName::Names.Data */
    uintptr_t fname_names_num;      /* FName::Names.ArrayNum */
    uintptr_t fname_get2dmovie;     /* FName("Get2DMovie") global */
    uintptr_t key_mouse_x;          /* KEY_MouseX global */
    uintptr_t key_lmb;              /* KEY_LeftMouseButton global */
    uintptr_t key_rmb;              /* KEY_RightMouseButton global */
    uintptr_t key_mmb;              /* KEY_MiddleMouseButton global */
    uintptr_t lit_mouse_y;          /* UTF-16LE "MouseY" literal */
    uintptr_t ggfx_engine;          /* GGFxEngine (FGFxEngine* global) */
    uintptr_t gfx_handle_event;     /* GFxMovieView::HandleEvent */
    uintptr_t gfx_set_cursor_count; /* GFxMovieView::SetMouseCursorCount */
} NtXcomProgramSpec;

typedef struct {
    uint32_t Type;        /* +0x00: 1=MouseMove, 2=MouseDown, 3=MouseUp, 4=MouseWheel */
    float    x;           /* +0x04: viewport pixel X */
    float    y;           /* +0x08: viewport pixel Y */
    float    ScrollDelta; /* +0x0c: wheel delta (Type==4) */
    uint32_t Button;      /* +0x10: 0=LMB, 1=RMB, 2=MMB */
    uint32_t MouseIndex;  /* +0x14: 0 */
} NtGfxMouseEvent;
_Static_assert(sizeof(NtGfxMouseEvent) == 0x18, "GFxMouseEvent must be 0x18 bytes");

static inline const NtXcomProgramSpec *nt_xcom_program_spec(uint64_t program_id, const char *build_id) {
    static const NtXcomProgramSpec k_specs[] = {
        {
            /* p1: XCOM 2 Collection: XCOM 2 (1.0.3) */
            .program_id           = UINT64_C(0x0100D0B00FB74001),
            .build_id             = "d76a84b068f61c7000c38799759c5f36",
            .viewport_vtable      = 0x2372710,
            .input_key_thunk      = 0x0e6c110,
            .input_axis_thunk     = 0x0e6c130,
            .text_end             = 0x166ed90,
            .find_function        = 0x0214f00,
            .fname_init           = 0x02145e0,
            .fname_names_ptr      = 0x2435ab8,
            .fname_names_num      = 0x2435ac0,
            .fname_get2dmovie     = 0x2b825d8,
            .key_mouse_x          = 0x2528a78,
            .key_lmb              = 0x2528a80,
            .key_rmb              = 0x2528a88,
            .key_mmb              = 0x2528a90,
            .lit_mouse_y          = 0x1e8c6a6,
            .ggfx_engine          = 0x2551970,
            .gfx_handle_event     = 0x1532c40,
            .gfx_set_cursor_count = 0x1533b70,
        },
        {
            /* p2: XCOM 2 Collection: War of the Chosen (1.0.1) */
            .program_id           = UINT64_C(0x0100D0B00FB74002),
            .build_id             = "2aa620f5acda97547bac99de9bfb8f03",
            .viewport_vtable      = 0x2938e80,
            .input_key_thunk      = 0x0ff21f0,
            .input_axis_thunk     = 0x0ff2210,
            .text_end             = 0x1a8a310,
            .find_function        = 0x026b950,
            .fname_init           = 0x026b040,
            .fname_names_ptr      = 0x2a25ae8,
            .fname_names_num      = 0x2a25af0,
            .fname_get2dmovie     = 0x318af98,
            .key_mouse_x          = 0x2b30310,
            .key_lmb              = 0x2b30318,
            .key_rmb              = 0x2b30320,
            .key_mmb              = 0x2b30328,
            .lit_mouse_y          = 0x23c6368,
            .ggfx_engine          = 0x2b5a300,
            .gfx_handle_event     = 0x1931810,
            .gfx_set_cursor_count = 0x1932740,
        },
    };
    if (!build_id) return NULL;
    for (size_t i = 0; i < sizeof(k_specs) / sizeof(k_specs[0]); ++i) {
        if ((k_specs[i].program_id == program_id || program_id == UINT64_C(0x0100D0B00FB74000)) &&
            !strcmp(k_specs[i].build_id, build_id))
            return &k_specs[i];
    }
    return NULL;
}

/* 1. Dynamic NVN source texture extent validation (1704x960 inside 1920x1080 layer). */
static inline uint64_t nt_xcom_extent(float w, float h) {
    if (!isfinite(w) || !isfinite(h) || w < 64.f || h < 64.f || w > 16384.f || h > 16384.f)
        return 0;
    uint32_t iw = (uint32_t)w, ih = (uint32_t)h;
    if ((float)iw != w || (float)ih != h || w / h < 0.25f || w / h > 8.0f)
        return 0;
    return ((uint64_t)iw << 32) | ih;
}

static inline uint64_t nt_xcom_choose_extent(uint64_t scene, uint64_t present) {
    return scene ? scene : present;
}

/* 2. Tactical 3D raycast guard: bypass missing visual cursor early-out in CalculateCameraVectors. */
static inline unsigned nt_xcom_ray_decide(bool enabled, bool pointer, bool exact,
                                          unsigned jump, unsigned original) {
    return (enabled && pointer && exact && jump == 0x9fu && original) ? 0u : original;
}

/* 3. Camera follow-cursor guard: keep camera steady when hovering tiles with the mouse. */
enum { NT_XCOM_CAMERA_JUMP = 0xc5, NT_XCOM_CAMERA_ASSIGN = 40, NT_XCOM_CAMERA_FIRST = 0x9d };

static inline bool nt_xcom_camera_guard(bool enabled, bool valid, bool follow, bool update,
                                        unsigned jump, unsigned predicate, size_t pc, size_t len) {
    return enabled && valid && follow && update && predicate && jump == NT_XCOM_CAMERA_JUMP &&
           pc == NT_XCOM_CAMERA_FIRST && len == 0xf0u &&
           NT_XCOM_CAMERA_FIRST + 2 * NT_XCOM_CAMERA_ASSIGN < len;
}

static inline uintptr_t nt_xcom_read_word(const unsigned char *p) {
    uintptr_t x;
    memcpy(&x, p, sizeof x);
    return x;
}

static inline bool nt_xcom_camera_expr(const unsigned char *insn) {
    return insn[0] == 0x0f && insn[1] == 0x01 &&
           insn[10] == 0x19 && insn[11] == 0x00 &&
           insn[20] == 9 && insn[21] == 0 && insn[30] == 0 && insn[31] == 0x01;
}

static inline bool nt_xcom_camera_shape(const unsigned char *insn) {
    const unsigned char *next = insn + NT_XCOM_CAMERA_ASSIGN;
    return nt_xcom_camera_expr(insn) && nt_xcom_camera_expr(next) &&
           nt_xcom_read_word(insn + 2) != nt_xcom_read_word(next + 2) &&
           !memcmp(insn + 10, next + 10, 30) &&
           nt_xcom_read_word(insn + 12) != 0 &&
           nt_xcom_read_word(insn + 22) != 0 &&
           nt_xcom_read_word(insn + 22) == nt_xcom_read_word(insn + 32) &&
           next[NT_XCOM_CAMERA_ASSIGN] == 0x04;
}

/* 4. Focus-loss release guard: suppress spurious tactical click when LMB is released by RESET. */
enum { NT_XCOM_FOCUS_CODE = 0x57, NT_XCOM_FOCUS_LEN = 0x6a, NT_XCOM_FOCUS_ARGS = 16 };

static inline bool nt_xcom_focus_gate(bool enabled, bool reset, bool statement, bool caller,
                                      bool callee, size_t pc, size_t len) {
    return enabled && reset && statement && caller && callee &&
           pc == NT_XCOM_FOCUS_CODE && len == NT_XCOM_FOCUS_LEN;
}

static inline bool nt_xcom_focus_shape(const unsigned char *code) {
    static const unsigned char expected[] = {0x1d, 0x86, 0x01, 0, 0, 0x2c, 32, 0x16, 0x04, 0x0b};
    return !memcmp(code + 8, expected, sizeof expected);
}

/* Pure queue sample & helpers (testable without threads/host globals). */
typedef struct {
    NtXcomEventKind kind;
    NtXcomKeyId key;
    float x, y, dx, dy;
    uint64_t focus_epoch;
} NtXcomSample;

enum { NT_XCOM_QUEUE_CAP = 64 };

typedef struct {
    NtXcomSample items[NT_XCOM_QUEUE_CAP];
    size_t count;
    uint64_t focus_epoch;
} NtXcomQueue;

static inline bool nt_xcom_sample_valid_coords(NtXcomEventKind kind, float x, float y, float dx, float dy) {
    if (kind == NT_XCOM_EV_RESET || kind == NT_XCOM_EV_KEY_DOWN || kind == NT_XCOM_EV_KEY_UP ||
        kind == NT_XCOM_EV_WHEEL_UP || kind == NT_XCOM_EV_WHEEL_DOWN)
        return true;
    return isfinite(x) && isfinite(y) && isfinite(dx) && isfinite(dy) &&
           x >= 0.f && x <= 1.f && y >= 0.f && y <= 1.f;
}

static inline bool nt_xcom_queue_push(NtXcomQueue *q, NtXcomEventKind kind, NtXcomKeyId key,
                                      float x, float y, float dx, float dy) {
    if (!q || !nt_xcom_sample_valid_coords(kind, x, y, dx, dy)) return false;
    if ((kind == NT_XCOM_EV_KEY_DOWN || kind == NT_XCOM_EV_KEY_UP) &&
        (key <= NT_XCOM_KEY_NONE || key >= NT_XCOM_KEY_COUNT))
        return false;
    NtXcomSample *prev = q->count ? &q->items[q->count - 1] : NULL;
    if (kind == NT_XCOM_EV_RESET || q->count == NT_XCOM_QUEUE_CAP) {
        q->focus_epoch++;
        q->items[0] = (NtXcomSample){
            .kind = NT_XCOM_EV_RESET,
            .key = NT_XCOM_KEY_NONE,
            .focus_epoch = q->focus_epoch,
        };
        q->count = 1;
        return true;
    }
    if (kind == NT_XCOM_EV_MOVE && prev && prev->kind == NT_XCOM_EV_MOVE) {
        prev->x = x;
        prev->y = y;
        prev->dx += dx;
        prev->dy += dy;
        return true;
    }
    q->items[q->count++] = (NtXcomSample){
        .kind = kind,
        .key = key,
        .x = x,
        .y = y,
        .dx = dx,
        .dy = dy,
        .focus_epoch = q->focus_epoch,
    };
    return true;
}

/* Host API exposed from loader.c to front_mac.m and nvn_mtl.m. */
enum { NT_XCOM_UI_OWNER_NONE = 0, NT_XCOM_UI_OWNER_PRES = 1, NT_XCOM_UI_OWNER_MOVIE = 2 };
typedef struct { const char *name; int kind; } NtXcomUiOwner;
static const NtXcomUiOwner k_nt_xcom_ui_owners[] = {
    {"xcompresentationlayerbase", NT_XCOM_UI_OWNER_PRES},
    {"xcomshellpresentationlayer", NT_XCOM_UI_OWNER_PRES},
    {"xcompresentationlayer", NT_XCOM_UI_OWNER_PRES},
    {"xcomhqpresentationlayer", NT_XCOM_UI_OWNER_PRES},
    {"uimovie", NT_XCOM_UI_OWNER_MOVIE},
    {"uimovie_2d", NT_XCOM_UI_OWNER_MOVIE},
    {"uimovie_3d", NT_XCOM_UI_OWNER_MOVIE},
};
#define NT_XCOM_UI_OWNER_COUNT ((int)(sizeof k_nt_xcom_ui_owners / sizeof k_nt_xcom_ui_owners[0]))

static inline int nt_xcom_ui_owner_kind(const char *lower) {
    if (!lower) return NT_XCOM_UI_OWNER_NONE;
    for (int i = 0; i < NT_XCOM_UI_OWNER_COUNT; ++i)
        if (!strcmp(lower, k_nt_xcom_ui_owners[i].name)) return k_nt_xcom_ui_owners[i].kind;
    return NT_XCOM_UI_OWNER_NONE;
}

#define NT_XCOM_EULA_OVERLAY_VERSION 1
int nt_input_held(void);

bool nt_xcom_mouse_enabled(void);
void nt_xcom_mouse_shape(int width, int height);
void nt_xcom_mouse_feed(NtXcomEventKind kind, float x, float y, float dx, float dy);
void nt_xcom_mouse_feed_key(NtXcomKeyId key, bool down);
void nt_xcom_present_source(unsigned w, unsigned h, bool full);

#endif /* NT_XCOM_MOUSE_H */
