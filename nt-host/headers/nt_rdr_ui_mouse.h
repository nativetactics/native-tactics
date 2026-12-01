/* Red Dead Redemption 1.0.7 SWF input. AppKit publishes input; only the guest
 * Update thread reads the SWF tree or calls its methods. */
#ifndef NT_RDR_UI_MOUSE_H
#define NT_RDR_UI_MOUSE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef enum { NT_RDR_UI_MOVE, NT_RDR_UI_DOWN, NT_RDR_UI_UP } nt_rdr_ui_mouse_event;

bool nt_rdr_ui_mouse_active(void);
bool nt_rdr_ui_mouse_menu_active(uint64_t now);
void nt_rdr_ui_mouse_feed(nt_rdr_ui_mouse_event event, float x, float y, uint64_t now);
/* Drop queued pointer input independently of the guest's menu observation. */
void nt_rdr_ui_mouse_clear(void);

#ifdef NT_RDR_UI_MOUSE_OWNER
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

#define NT_RDR_UI_TITLE "01007820196A6000"
#define NT_RDR_UI_BUILD "37531419da7654ec3f5b586693f7f331"
#define NT_RDR_UI_FRESH_NS UINT64_C(250000000)
enum {
    NT_SWF_VISIBLE = 1 << 5, NT_SWF_FOCUSABLE = 1 << 3,
    NT_SWF_MAX_DEPTH = 32, NT_SWF_MAX_NODES = 512,
    NT_SWF_TOP = 5, NT_SWF_REGIONS = 16, NT_SWF_EDGES = 4,
};

typedef struct {
    void *vtable, *object;
    uint8_t unused[0x10];
    float local[6], world[6];
    uint8_t unused2[0x90];
    uint8_t flags;
    uint8_t unused3[0xf];
    void *parent, *child, *next;
} NtSwfInstance;

typedef struct {
    void *vtable;
    uint8_t unused[0x31];
    uint8_t interactive;
    uint8_t unused2[6];
    float width, unused3, height;
} NtSwfFile;

typedef struct {
    uint8_t unused[0x50];
    NtSwfFile *file;
    NtSwfInstance *root, *focus;
} NtSwfContext;

_Static_assert(offsetof(NtSwfInstance, world) == 0x38 && offsetof(NtSwfInstance, flags) == 0xe0 &&
               offsetof(NtSwfInstance, parent) == 0xf0 && offsetof(NtSwfInstance, child) == 0xf8 &&
               offsetof(NtSwfInstance, next) == 0x100 && offsetof(NtSwfContext, focus) == 0x60 &&
               offsetof(NtSwfFile, width) == 0x40 && offsetof(NtSwfFile, height) == 0x48, "RDR SWF ABI");

typedef struct { float x, y; } NtSwfPoint;
typedef struct {
    nt_rdr_ui_mouse_event event;
    NtSwfPoint point;
    uint64_t time;
} NtSwfEdge;

static struct {
    NtSwfPoint point;
    NtSwfEdge edges[NT_SWF_EDGES];
    unsigned count;
    uint64_t moved, handled_move, epoch;
    bool inside, held;
} nt_swf_input;
static pthread_mutex_t nt_swf_input_lock = PTHREAD_MUTEX_INITIALIZER;
static atomic_bool nt_swf_enabled;
static _Atomic uint64_t nt_swf_last_menu;
static atomic_flag nt_swf_updating = ATOMIC_FLAG_INIT;
static uintptr_t nt_swf_text_begin, nt_swf_text_end, nt_swf_data_begin, nt_swf_data_end;
static bool nt_swf_log;

static bool nt_rdr_ui_mouse_allowed(const char *title, const char *build, const char *version,
                                    const char *enabled) {
    return enabled && !strcmp(enabled, "1") && title && !strcmp(title, NT_RDR_UI_TITLE) &&
           build && !strcmp(build, NT_RDR_UI_BUILD) && version && !strcmp(version, "1.0.7");
}

static void nt_rdr_ui_mouse_start(uintptr_t base, size_t text_end, size_t ro_off, size_t file_end,
                                  const char *verbose, bool pointer) {
    nt_swf_text_begin = base;
    nt_swf_text_end = base + text_end;
    nt_swf_data_begin = base + ro_off;
    nt_swf_data_end = base + file_end;
    nt_swf_log = verbose && !strcmp(verbose, "1");
    atomic_store(&nt_swf_enabled, pointer);
}

static bool nt_swf_recent(uint64_t now, uint64_t time) {
    return time && now >= time && now - time <= NT_RDR_UI_FRESH_NS;
}

bool nt_rdr_ui_mouse_active(void) { return atomic_load(&nt_swf_enabled); }

bool nt_rdr_ui_mouse_menu_active(uint64_t now) {
    uint64_t seen = atomic_load(&nt_swf_last_menu);
    return seen && (now <= seen || now - seen <= NT_RDR_UI_FRESH_NS);
}

static void nt_swf_clear_locked(void) {
    nt_swf_input.inside = nt_swf_input.held = false;
    nt_swf_input.count = 0;
    nt_swf_input.moved = nt_swf_input.handled_move = 0;
    nt_swf_input.epoch++;
}

void nt_rdr_ui_mouse_clear(void) {
    if (!nt_rdr_ui_mouse_active()) return;
    pthread_mutex_lock(&nt_swf_input_lock);
    nt_swf_clear_locked();
    pthread_mutex_unlock(&nt_swf_input_lock);
}

void nt_rdr_ui_mouse_feed(nt_rdr_ui_mouse_event event, float x, float y, uint64_t now) {
    if (!nt_rdr_ui_mouse_active()) return;
    pthread_mutex_lock(&nt_swf_input_lock);
    if (!(x >= 0 && x <= 1 && y >= 0 && y <= 1)) {
        if (nt_swf_input.inside) nt_swf_clear_locked();
    } else {
        bool changed = !nt_swf_input.inside || x != nt_swf_input.point.x || y != nt_swf_input.point.y;
        nt_swf_input.point = (NtSwfPoint){x, y};
        nt_swf_input.inside = true;
        if (event == NT_RDR_UI_MOVE && changed) nt_swf_input.moved = now;
        if (event != NT_RDR_UI_MOVE && nt_swf_input.held != (event == NT_RDR_UI_DOWN)) {
            if (nt_swf_input.count == NT_SWF_EDGES) nt_swf_clear_locked();
            else {
                nt_swf_input.held = event == NT_RDR_UI_DOWN;
                nt_swf_input.edges[nt_swf_input.count++] = (NtSwfEdge){event, {x, y}, now};
            }
        }
    }
    pthread_mutex_unlock(&nt_swf_input_lock);
}

typedef struct { float x0, y0, x1, y1; } NtSwfRect;
typedef struct { uintptr_t start, end; vm_prot_t protection; } NtSwfRegion;
typedef void (*NtSwfChange)(void *, NtSwfInstance *, int, int, NtSwfContext *);
typedef struct {
    NtSwfInstance *node;
    void *object;
    NtSwfChange change;
    NtSwfRect rect;
    float score;
    bool hit;
} NtSwfCandidate;
typedef struct {
    NtSwfRegion regions[NT_SWF_REGIONS];
    unsigned region_count, nodes, count;
    NtSwfPoint cursor;
    NtSwfCandidate top[NT_SWF_TOP];
} NtSwfWalk;

static bool nt_swf_mapped(NtSwfWalk *walk, const void *ptr, size_t len, size_t align, vm_prot_t need) {
    uintptr_t start = (uintptr_t)ptr;
    if (start < UINT64_C(0x100000000) || start > UINT64_C(0x7fffffffffff) ||
        (start & (align - 1)) || len > UINTPTR_MAX - start) return false;
    for (unsigned i = 0; i < walk->region_count; i++) {
        NtSwfRegion r = walk->regions[i];
        if (start >= r.start && start < r.end)
            return start + len <= r.end && (r.protection & need) == need;
    }
    mach_vm_address_t addr = start;
    mach_vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t n = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t result = mach_vm_region(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                                         (vm_region_info_t)&info, &n, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (result != KERN_SUCCESS || addr > start || size > UINTPTR_MAX - addr) return false;
    if (walk->region_count < NT_SWF_REGIONS)
        walk->regions[walk->region_count++] = (NtSwfRegion){addr, addr + size, info.protection};
    return start + len <= addr + size && (info.protection & need) == need;
}

static bool nt_swf_node(NtSwfWalk *walk, const NtSwfInstance *node) {
    return nt_swf_mapped(walk, node, sizeof *node, _Alignof(NtSwfInstance), VM_PROT_READ);
}

static bool nt_swf_member(NtSwfWalk *walk, NtSwfInstance *node, const NtSwfInstance *root) {
    for (unsigned d = 0; d < NT_SWF_MAX_DEPTH && nt_swf_node(walk, node); d++, node = node->parent) {
        if (!(node->flags & NT_SWF_VISIBLE)) return false;
        if (node == root) return true;
    }
    return false;
}

static uintptr_t nt_swf_method(const uintptr_t *table, size_t offset) {
    uintptr_t addr = table[offset / sizeof *table];
    return addr >= nt_swf_text_begin && addr < nt_swf_text_end && !(addr & 3) ? addr : 0;
}

static const uintptr_t *nt_swf_vtable(NtSwfWalk *walk, const void *object) {
    if (!nt_swf_mapped(walk, object, sizeof(uintptr_t), _Alignof(uintptr_t), VM_PROT_READ)) return NULL;
    const uintptr_t *table;
    memcpy(&table, object, sizeof table);
    uintptr_t addr = (uintptr_t)table;
    size_t size = 0x90 + sizeof *table;
    if (addr < nt_swf_data_begin || addr >= nt_swf_data_end || size > nt_swf_data_end - addr ||
        !nt_swf_mapped(walk, table, size, _Alignof(uintptr_t), VM_PROT_READ)) return NULL;
    return table;
}

static const uintptr_t *nt_swf_button(NtSwfWalk *walk, const void *object) {
    const uintptr_t *table = nt_swf_vtable(walk, object);
    // The verified menu object with actionable focus in this build is swfBUTTON.
    if ((uintptr_t)table != nt_swf_text_begin + 0x20e93e0 ||
        !nt_swf_mapped(walk, object, 0x3c, _Alignof(void *), VM_PROT_READ | VM_PROT_WRITE)) return NULL;
    const uint8_t *button = object;
    unsigned records = button[0x29], actions = button[0x2a];
    if (actions) {
        const uint8_t *list;
        memcpy(&list, button + 0x20, sizeof list);
        if (!nt_swf_mapped(walk, list, actions * 0x10, _Alignof(void *), VM_PROT_READ)) return NULL;
        for (unsigned i = 0; i < actions; i++) {
            const void *code;
            memcpy(&code, list + i * 0x10 + 8, sizeof code);
            if (!nt_swf_mapped(walk, code, 3, 1, VM_PROT_READ)) return NULL;
        }
    }
    if (records) {
        const uint8_t *list;
        memcpy(&list, button + 0x18, sizeof list);
        if (!nt_swf_mapped(walk, list, records * 0x30, _Alignof(void *), VM_PROT_READ)) return NULL;
        // Bounds calls +0x90 on each record. The verified getters return NULL or shape+0x38.
        for (unsigned i = 0; i < records; i++) {
            const void *child;
            memcpy(&child, list + i * 0x30 + 0x28, sizeof child);
            const uintptr_t *vt = nt_swf_vtable(walk, child);
            uintptr_t bounds = vt ? nt_swf_method(vt, 0x90) : 0;
            if (bounds == nt_swf_text_begin + 0x1bfbe0) continue;
            if (bounds != nt_swf_text_begin + 0x1ee2c8 ||
                !nt_swf_mapped(walk, child, 0x48, _Alignof(void *), VM_PROT_READ)) return NULL;
        }
    }
    return table;
}

static bool nt_swf_screen_rect(const float m[6], const int32_t b[4], NtSwfRect *out) {
    if (b[0] >= b[2] || b[1] >= b[3]) return false;
    *out = (NtSwfRect){INFINITY, INFINITY, -INFINITY, -INFINITY};
    for (unsigned i = 0; i < 4; ++i) {
        float x = b[(i & 1) ? 2 : 0] * 0.05f, y = b[(i & 2) ? 3 : 1] * 0.05f;
        float sx = m[0] * x + m[2] * y + m[4], sy = m[1] * x + m[3] * y + m[5];
        if (!isfinite(sx) || !isfinite(sy) || fabsf(sx) > 100000 || fabsf(sy) > 100000) return false;
        out->x0 = fminf(out->x0, sx); out->x1 = fmaxf(out->x1, sx);
        out->y0 = fminf(out->y0, sy); out->y1 = fmaxf(out->y1, sy);
    }
    return out->x0 < out->x1 && out->y0 < out->y1;
}

static bool nt_swf_before(NtSwfCandidate a, NtSwfCandidate b) {
    return a.hit != b.hit ? a.hit : a.score < b.score;
}

static void nt_swf_candidate(NtSwfWalk *walk, NtSwfInstance *node) {
    void *obj = node->object;
    const uintptr_t *table = nt_swf_button(walk, obj);
    if (!table) return;
    const int32_t *(*bounds)(void *) = (void *)nt_swf_method(table, 0x90);
    unsigned (*focusable)(void *) = (void *)nt_swf_method(table, 0x50);
    NtSwfChange change = (NtSwfChange)nt_swf_method(table, 0x38);
    if (!bounds || !focusable || !change || !(focusable(obj) & 1)) return;
    const int32_t *box = bounds(obj);
    NtSwfRect r;
    if (!nt_swf_mapped(walk, box, 4 * sizeof *box, _Alignof(int32_t), VM_PROT_READ) ||
        !nt_swf_screen_rect(node->world, box, &r)) return;
    float x = walk->cursor.x, y = walk->cursor.y;
    bool hit = x >= r.x0 && x <= r.x1 && y >= r.y0 && y <= r.y1;
    NtSwfCandidate c = {node, obj, change, r,
        fabsf(x - (r.x0 + r.x1) * 0.5f) + 100 * fabsf(y - (r.y0 + r.y1) * 0.5f), hit};
    unsigned i = 0;
    while (i < walk->count && !nt_swf_before(c, walk->top[i])) i++;
    if (i == NT_SWF_TOP) return;
    if (walk->count < NT_SWF_TOP) walk->count++;
    memmove(&walk->top[i + 1], &walk->top[i], (walk->count - i - 1) * sizeof c);
    walk->top[i] = c;
}

static void nt_swf_walk(NtSwfWalk *walk, NtSwfInstance *node, NtSwfInstance *parent, unsigned depth) {
    if (depth >= NT_SWF_MAX_DEPTH) return;
    while (node && walk->nodes < NT_SWF_MAX_NODES && nt_swf_node(walk, node)) {
        walk->nodes++;
        if (parent && node->parent != parent) break;
        if (node->flags & NT_SWF_VISIBLE) {
            if ((node->flags & NT_SWF_FOCUSABLE) && (!parent || !(parent->flags & 1)))
                nt_swf_candidate(walk, node);
            nt_swf_walk(walk, node->child, node, depth + 1);
        }
        if (!parent || node->next == node) break;
        node = node->next;
    }
}

static struct {
    NtSwfContext *ctx;
    NtSwfInstance *root, *focus, *logged, *pressed;
    NtSwfFile *file;
    void *pressed_object;
    uint64_t seen, last_pad, epoch, last_log;
    unsigned log_ticks;
} nt_swf_guest;

static void nt_swf_log_walk(NtSwfWalk *walk, NtSwfCandidate best, uint64_t now) {
    if (++nt_swf_guest.log_ticks < 30 && best.node == nt_swf_guest.logged && nt_swf_guest.last_log) return;
    if (nt_swf_guest.last_log && now - nt_swf_guest.last_log < 16000000) return;
    nt_swf_guest.last_log = now;
    nt_swf_guest.log_ticks = 0;
    nt_swf_guest.logged = best.node;
    LOG("rdr ui mouse: ctx=%p point=(%.1f,%.1f) nodes=%u candidates=%u hit=%p",
        (void *)nt_swf_guest.ctx, walk->cursor.x, walk->cursor.y, walk->nodes, walk->count, (void *)best.node);
    for (unsigned i = 0; i < walk->count; i++) {
        NtSwfCandidate c = walk->top[i];
        LOG("rdr ui mouse: #%u node=%p rect=(%.1f,%.1f)-(%.1f,%.1f) hit=%d score=%.2f",
            i + 1, (void *)c.node, c.rect.x0, c.rect.y0, c.rect.x1, c.rect.y1, c.hit, c.score);
    }
}

static bool nt_swf_unchanged(NtSwfWalk *walk, NtSwfContext *ctx, NtSwfInstance *root,
                             NtSwfInstance *focus, NtSwfCandidate best, uint64_t epoch) {
    pthread_mutex_lock(&nt_swf_input_lock);
    bool valid = epoch == nt_swf_input.epoch;
    pthread_mutex_unlock(&nt_swf_input_lock);
    return valid && nt_swf_mapped(walk, ctx, sizeof *ctx, _Alignof(NtSwfContext), VM_PROT_READ | VM_PROT_WRITE) &&
           ctx->root == root && ctx->file == nt_swf_guest.file && ctx->focus == focus &&
           nt_swf_member(walk, best.node, root) && best.node->object == best.object &&
           (best.node->flags & (NT_SWF_VISIBLE | NT_SWF_FOCUSABLE)) == (NT_SWF_VISIBLE | NT_SWF_FOCUSABLE) &&
           nt_swf_button(walk, best.object);
}

static void nt_swf_update(NtSwfInstance *root, NtSwfContext *ctx, uint64_t now, bool pad) {
    NtSwfWalk walk = {0};
    if (!nt_swf_mapped(&walk, ctx, sizeof *ctx, _Alignof(NtSwfContext), VM_PROT_READ | VM_PROT_WRITE) ||
        !nt_swf_node(&walk, root) || ctx->root != root || !(root->flags & NT_SWF_VISIBLE)) return;
    NtSwfFile *file = ctx->file;
    if (!nt_swf_mapped(&walk, file, sizeof *file, _Alignof(void *), VM_PROT_READ) || !file->interactive) return;
    float w = file->width, h = file->height;
    if (!(w >= 1 && w <= 16384 && h >= 1 && h <= 16384)) return;
    bool menu = nt_swf_member(&walk, ctx->focus, root);
    if (!menu) {
        /* Keyboard focus can be empty on the first update of an interactive movie. */
        nt_swf_walk(&walk, root, NULL, 0);
        menu = walk.count != 0;
        walk.count = walk.nodes = 0;
    }
    if (menu) atomic_store(&nt_swf_last_menu, now);
    if (!nt_rdr_ui_mouse_active()) return;

    bool same = ctx == nt_swf_guest.ctx && root == nt_swf_guest.root && file == nt_swf_guest.file &&
                nt_swf_recent(now, nt_swf_guest.seen);
    bool other_context = ctx != nt_swf_guest.ctx && nt_swf_guest.pressed &&
                         nt_swf_recent(now, nt_swf_guest.seen);
    bool native_focus = same && ctx->focus != nt_swf_guest.focus;
    if (pad || native_focus) nt_swf_guest.last_pad = now;

    pthread_mutex_lock(&nt_swf_input_lock);
    uint64_t epoch = nt_swf_input.epoch;
    if (epoch != nt_swf_guest.epoch || pad || native_focus) nt_swf_guest.pressed = NULL;
    bool yield = pad || native_focus || nt_swf_recent(now, nt_swf_guest.last_pad);
    if (yield) {
        nt_swf_input.handled_move = nt_swf_input.moved;
        nt_swf_input.count = 0;
    }
    if (other_context && nt_swf_guest.pressed) {
        pthread_mutex_unlock(&nt_swf_input_lock);
        return;
    }
    NtSwfEdge edge = {0};
    if (nt_swf_input.count) edge = nt_swf_input.edges[0];
    uint64_t moved = nt_swf_input.moved != nt_swf_input.handled_move ? nt_swf_input.moved : 0;
    bool inside = nt_swf_input.inside;
    NtSwfPoint point = nt_swf_recent(now, edge.time) ? edge.point : nt_swf_input.point;
    pthread_mutex_unlock(&nt_swf_input_lock);

    if (!same) {
        nt_swf_guest.pressed = NULL;
    }
    nt_swf_guest.ctx = ctx; nt_swf_guest.root = root; nt_swf_guest.file = file; nt_swf_guest.seen = now;
    nt_swf_guest.focus = ctx->focus; nt_swf_guest.epoch = epoch;

    bool click = nt_swf_recent(now, edge.time);
    bool hover = nt_swf_recent(now, moved);
    if (yield || !inside) return;
    NtSwfCandidate best = {0};
    if (click || hover || nt_swf_log) {
        walk.cursor = (NtSwfPoint){point.x * w, point.y * h};
        nt_swf_walk(&walk, root, NULL, 0);
        if (walk.count && walk.top[0].hit) best = walk.top[0];
        if (nt_swf_log) nt_swf_log_walk(&walk, best, now);
    }
    if (best.node || (edge.time && (!click || ctx->focus || edge.event == NT_RDR_UI_UP))) {
        pthread_mutex_lock(&nt_swf_input_lock);
        if (epoch != nt_swf_input.epoch) {
            pthread_mutex_unlock(&nt_swf_input_lock);
            return;
        }
        if (edge.time && nt_swf_input.count && edge.time == nt_swf_input.edges[0].time)
            memmove(nt_swf_input.edges, nt_swf_input.edges + 1, --nt_swf_input.count * sizeof edge);
        if (best.node && hover) nt_swf_input.handled_move = moved;
        pthread_mutex_unlock(&nt_swf_input_lock);
    }

    NtSwfInstance *old = ctx->focus;
    if (edge.event == NT_RDR_UI_UP) {
        bool release = click && best.node && best.node == old && old == nt_swf_guest.pressed &&
                       best.object == nt_swf_guest.pressed_object &&
                       nt_swf_unchanged(&walk, ctx, root, old, best, epoch);
        nt_swf_guest.pressed = NULL;
        if (release) best.change(best.object, best.node, 3, 2, ctx);
    } else if (best.node && !nt_swf_guest.pressed && (hover || click)) {
        if (old != best.node && nt_swf_unchanged(&walk, ctx, root, old, best, epoch)) {
            if (old) {
                if (!nt_swf_member(&walk, old, root)) return;
                const uintptr_t *table = nt_swf_button(&walk, old->object);
                NtSwfChange off = table ? (NtSwfChange)nt_swf_method(table, 0x38) : NULL;
                if (!off) return;
                off(old->object, old, 2, 1, ctx);
                walk.region_count = 0;
            }
            if (!nt_swf_unchanged(&walk, ctx, root, old, best, epoch)) return;
            best.change(best.object, best.node, 1, 2, ctx);
            walk.region_count = 0;
            if (!nt_swf_unchanged(&walk, ctx, root, old, best, epoch)) return;
            ctx->focus = best.node;
            nt_swf_guest.focus = best.node;
        }
        if (click && edge.event == NT_RDR_UI_DOWN &&
            nt_swf_unchanged(&walk, ctx, root, best.node, best, epoch)) {
            nt_swf_guest.pressed = best.node;
            nt_swf_guest.pressed_object = best.object;
            best.change(best.object, best.node, 2, 3, ctx);
        }
    }
}

static void nt_rdr_ui_mouse_update(NtSwfInstance *root, NtSwfContext *ctx, uint64_t now, bool pad) {
    if (atomic_flag_test_and_set(&nt_swf_updating)) return;
    nt_swf_update(root, ctx, now, pad);
    atomic_flag_clear(&nt_swf_updating);
}
#endif
#endif
