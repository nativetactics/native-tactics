/* Synthetic SWF scene. No game code, window or generated game files needed. */
#include <assert.h>
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

#define LOG(...) do { printf(__VA_ARGS__); putchar('\n'); } while (0)
#define NT_RDR_UI_MOUSE_OWNER 1
#include "nt_rdr_ui_mouse.h"

typedef struct { uintptr_t *table; uint8_t rest[0x3c - 8]; } Button;
static uintptr_t button_table[0x98 / sizeof(uintptr_t)];
static int32_t twips[] = {0, 0, 2000, 2000};
static struct { NtSwfInstance *node; int from, to; } calls[32];
static unsigned call_count;
static uint64_t time_ns = 1000000000;

static const int32_t *bounds(void *object) { return object ? twips : NULL; }
static unsigned focusable(void *object) { return object != NULL; }
static void change(void *object, NtSwfInstance *node, int from, int to, NtSwfContext *ctx) {
    assert(object == node->object && ctx != NULL && call_count < 32);
    calls[call_count++] = (typeof(calls[0])){node, from, to};
}

static void tick(NtSwfContext *ctx, bool pad) {
    time_ns += 16000000;
    nt_rdr_ui_mouse_update(ctx->root, ctx, time_ns, pad);
}

static void feed(nt_rdr_ui_mouse_event event, float x, float y) {
    nt_rdr_ui_mouse_feed(event, x, y, ++time_ns);
}

int main(void) {
    assert(nt_rdr_ui_mouse_allowed(NT_RDR_UI_TITLE, NT_RDR_UI_BUILD, "1.0.7", "1"));
    assert(!nt_rdr_ui_mouse_allowed(NT_RDR_UI_TITLE, NT_RDR_UI_BUILD, "1.0.4", "1"));
    assert(!nt_rdr_ui_mouse_allowed(NT_RDR_UI_TITLE, NT_RDR_UI_BUILD, NULL, "1"));
    assert(!nt_rdr_ui_mouse_allowed(NT_RDR_UI_TITLE, NT_RDR_UI_BUILD, "1.0.7", "10"));
    assert(!nt_rdr_ui_mouse_allowed("010067300059A000", NT_RDR_UI_BUILD, "1.0.7", "1"));
    assert(!nt_rdr_ui_mouse_allowed(NT_RDR_UI_TITLE, "bad", "1.0.7", "1"));
    assert(!nt_rdr_ui_mouse_active());

    button_table[0x38 / 8] = (uintptr_t)change;
    button_table[0x50 / 8] = (uintptr_t)focusable;
    button_table[0x90 / 8] = (uintptr_t)bounds;
    uintptr_t base = (uintptr_t)button_table - 0x20e93e0;
    nt_rdr_ui_mouse_start(base, 0x20e93e0, 0x20e93e0, 0x20e93e0 + sizeof button_table, NULL, true);

    float rotate[6] = {0, 1, -1, 0, 120, 20};
    NtSwfRect rect;
    assert(nt_swf_screen_rect(rotate, twips, &rect));
    assert(rect.x0 == 20 && rect.y0 == 20 && rect.x1 == 120 && rect.y1 == 120);
    assert(nt_swf_before((NtSwfCandidate){.hit = true, .score = 500}, (NtSwfCandidate){.score = 1}));
    assert(!nt_swf_before((NtSwfCandidate){.hit = true, .score = 500}, (NtSwfCandidate){.hit = true, .score = 1}));

    Button a = {.table = button_table}, b = {.table = button_table};
    NtSwfFile file = {.interactive = true, .width = 200, .height = 200};
    NtSwfInstance root = {.flags = NT_SWF_VISIBLE};
    uint8_t flags = NT_SWF_FOCUSABLE | NT_SWF_VISIBLE;
    NtSwfInstance first = {.object = &a, .flags = flags, .parent = &root, .world = {1, 0, 0, 1, 0, 0}};
    NtSwfInstance second = {.object = &b, .flags = flags, .parent = &root, .world = {1, 0, 0, 1, 0, 100}};
    root.child = &first;
    first.next = &second;
    NtSwfContext ctx = {.file = &file, .root = &root};
    tick(&ctx, false);
    assert(nt_rdr_ui_mouse_menu_active(time_ns)); // The first visible button is known before focus.
    ctx.focus = &first;
    time_ns += NT_RDR_UI_FRESH_NS;
    tick(&ctx, false);
    assert(nt_rdr_ui_mouse_menu_active(time_ns));

    feed(NT_RDR_UI_MOVE, .25f, .75f);
    tick(&ctx, false);
    assert(ctx.focus == &second && call_count == 2);
    assert(calls[0].node == &first && calls[0].from == 2 && calls[0].to == 1);
    assert(calls[1].node == &second && calls[1].from == 1 && calls[1].to == 2);

    feed(NT_RDR_UI_DOWN, .25f, .75f);
    feed(NT_RDR_UI_UP, .25f, .75f);
    tick(&ctx, false);
    assert(call_count == 3 && calls[2].from == 2 && calls[2].to == 3);
    tick(&ctx, false);
    assert(call_count == 4 && calls[3].from == 3 && calls[3].to == 2);

    feed(NT_RDR_UI_DOWN, .25f, .75f);
    tick(&ctx, false);
    feed(NT_RDR_UI_MOVE, .25f, .25f);
    tick(&ctx, false);
    assert(ctx.focus == &second && call_count == 5);
    feed(NT_RDR_UI_UP, .25f, .25f);
    tick(&ctx, false);
    assert(call_count == 5 && !nt_swf_guest.pressed);

    feed(NT_RDR_UI_DOWN, .25f, .75f);
    tick(&ctx, false);
    nt_rdr_ui_mouse_clear();
    assert(nt_rdr_ui_mouse_menu_active(time_ns - 1));
    assert(nt_rdr_ui_mouse_menu_active(time_ns));
    assert(!nt_rdr_ui_mouse_menu_active(time_ns + NT_RDR_UI_FRESH_NS + 1));
    feed(NT_RDR_UI_UP, .25f, .75f);
    tick(&ctx, false);
    assert(call_count == 6 && !nt_swf_guest.pressed);

    feed(NT_RDR_UI_MOVE, .25f, .25f);
    tick(&ctx, true);
    time_ns += NT_RDR_UI_FRESH_NS;
    tick(&ctx, false);
    assert(ctx.focus == &second && call_count == 6);

    ctx.focus = &first;  // Native gamepad navigation before the hook, even after a quick release.
    feed(NT_RDR_UI_MOVE, .25f, .75f);
    tick(&ctx, false);
    time_ns += NT_RDR_UI_FRESH_NS;
    tick(&ctx, false);
    assert(ctx.focus == &first && call_count == 6);

    feed(NT_RDR_UI_DOWN, .25f, .25f);
    tick(&ctx, false);
    NtSwfInstance new_root = root;
    ctx.root = &new_root;
    feed(NT_RDR_UI_UP, .25f, .25f);
    tick(&ctx, false);
    assert(!nt_swf_guest.pressed && call_count == 7);
    ctx.root = &root;

    // Read-only/protected or unsupported objects and a cyclic sibling list.
    NtSwfWalk scan = {.cursor = {50, 150}};
    void *page = mmap(NULL, getpagesize(), PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(page != MAP_FAILED && !nt_swf_node(&scan, page));
    assert(munmap(page, getpagesize()) == 0);
    assert(!nt_swf_node(&scan, (void *)0x100000003));
    second.object = &scan;
    second.next = &first;
    nt_swf_walk(&scan, &root, NULL, 0);
    assert(scan.nodes == NT_SWF_MAX_NODES && !scan.top[0].hit);

    NtSwfInstance deep[NT_SWF_MAX_DEPTH + 1] = {0};
    for (unsigned i = 0; i < NT_SWF_MAX_DEPTH; i++) {
        deep[i].flags = NT_SWF_VISIBLE;
        deep[i].child = &deep[i + 1];
        deep[i + 1].parent = &deep[i];
    }
    scan.nodes = 0;
    nt_swf_walk(&scan, &deep[0], NULL, 0);
    assert(scan.nodes == NT_SWF_MAX_DEPTH);
    puts("test_rdr_ui_mouse: PASS");
}
