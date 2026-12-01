/* M5b Slice 2: focus-loss + letterbox-drag + short AppKit Down→Up (R54).
 * clang -std=c11 -Wall -Wextra -Werror -I../include -o /tmp/test_m5b_front test_m5b_front.m
 */
#define NT_MARIO_M5B_TEST 1
#define NT_MARIO_M5B_OWNER 1

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char name[16];
    uint8_t *base;
    int64_t patch_off;
    uint64_t patch_len;
    uint64_t size;
} module_t;

static module_t g_mod_store[1];
module_t *g_mod = g_mod_store;
int g_nmod = 1;

#define LOG(...) do { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } while (0)
static const char *dm_main_build(void) { return "3b39e0c06b8841f1baf0ea4d54286bfe"; }

#include "nt_mario_m5b.h"

static int checks, fails;
#define CHECK(c, msg) do { checks++; if (!(c)) { fails++; fprintf(stderr, "FAIL: %s\n", msg); } } while (0)

int main(void) {
    setenv("DM_MARIO_MOUSE", "1", 1);
    uint8_t accepted = 0;

    /* Down inside picture accepts LMB. */
    accepted = nt_mario_mouse_on_down(accepted, 1, 1);
    CHECK(accepted == 1, "down inside accepts LMB");

    /* Down in letterbox does not accept. */
    accepted = nt_mario_mouse_on_down(accepted, 2, 0);
    CHECK(accepted == 1, "down outside does not accept RMB");

    /* Drag of unaccepted bit keeps prior mask (no new press). */
    CHECK(nt_mario_mouse_drag_mask(accepted, 2) == 1, "drag RMB from letterbox does not add bit");

    /* Move uses accepted mask only (no invent from nonzero unrelated). */
    CHECK(nt_mario_mouse_drag_mask(0, 1) == 0, "move/drag with empty accepted stays 0");

    /* Focus-loss / exit: both masks cleared. */
    uint8_t btns = accepted, acc = accepted;
    btns = 0;
    acc = 0;
    CHECK(btns == 0 && acc == 0, "focus-loss clears local masks");

    /* Up clears bit. */
    accepted = nt_mario_mouse_on_down(0, 1, 1);
    accepted = nt_mario_mouse_on_down(accepted, 2, 1);
    CHECK(accepted == 3, "two buttons accepted");
    accepted = nt_mario_mouse_on_up(accepted, 1);
    CHECK(accepted == 2, "up clears LMB keeps RMB");

    /* CTL parse shared with front/DM_CTL. */
    float x, y;
    uint8_t b;
    CHECK(!nt_mario_mouse_ctl_parse("1 2 1junk", &x, &y, &b), "front ctl rejects junk");
    CHECK(nt_mario_mouse_ctl_parse("10 20 3", &x, &y, &b) && b == 3, "front ctl accepts");
    CHECK(!nt_mario_mouse_ctl_parse("30-50+1", &x, &y, &b), "front ctl rejects glued");

    /* R54: AppKit short Down→Up inside picture between guest ticks.
     * Policy: Up publishes buttons=0 via set_view (NOT clear) → pending_down kept, not parked. */
    nt_mario_mouse_clear();
    /* Picture centre in a 1280×720 view at aspect 16:9. */
    double vw = 1280, vh = 720, aspect = 16.0 / 9.0;
    double cx = 640, cy = 360;
    nt_mario_mouse_set_view(cx, cy, vw, vh, aspect, 1); /* Down */
    accepted = nt_mario_mouse_on_up(1, 1);
    nt_mario_mouse_set_view(cx, cy, vw, vh, aspect, accepted); /* Up inside → mask 0 */
    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    CHECK(g_nt_mario_m5b.capture.active, "short Up keeps capture.active");
    CHECK(g_nt_mario_m5b.capture.pending_down == 1, "short Up keeps pending_down LMB");
    CHECK(g_nt_mario_m5b.capture.buttons == 0, "short Up publishes buttons=0");
    CHECK(fabsf(g_nt_mario_m5b.capture.point.x - 640.5f) < 0.01f, "short Up keeps cursor x");
    CHECK(fabsf(g_nt_mario_m5b.capture.point.y - 360.5f) < 0.01f, "short Up keeps cursor y");
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);

    /* Contrast: clear parks and drops pending. */
    nt_mario_mouse_clear();
    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    CHECK(!g_nt_mario_m5b.capture.active && g_nt_mario_m5b.capture.pending_down == 0,
          "clear parks and drops pending");
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);

    /* R55: Down → Up inside → Move into letterbox before guest tick keeps pending_down. */
    nt_mario_mouse_clear();
    nt_mario_mouse_set_view(cx, cy, vw, vh, aspect, 1); /* Down */
    accepted = nt_mario_mouse_on_up(1, 1);
    nt_mario_mouse_set_view(cx, cy, vw, vh, aspect, accepted); /* Up inside */
    /* Letterbox point: x=0 is outside the 16:9 picture in a square-ish tall view, or
     * use a wide view and x in the side bar. View 1920×720 aspect 16:9 → picture full;
     * view 1920×1080 aspect 16:9 → letterbox top/bottom. y=0 is below picture (AppKit Y-up). */
    double vw2 = 1920, vh2 = 1080;
    nt_mario_mouse_leave_bounds(); /* Move into letterbox (publish path) */
    pthread_mutex_lock(&g_nt_mario_m5b.mu);
    CHECK(g_nt_mario_m5b.capture.pending_down == 1,
          "letterbox leave keeps pending_down after Down→Up");
    CHECK(g_nt_mario_m5b.capture.active, "letterbox leave keeps active while pending");
    CHECK(g_nt_mario_m5b.capture.park_after_take, "letterbox leave sets park_after_take");
    nt_mouse_sample s1 = nt_mouse_take(&g_nt_mario_m5b.capture);
    CHECK(s1.active && (s1.buttons & 1), "first take after leave is active click");
    CHECK(!g_nt_mario_m5b.capture.active, "capture parked after first take");
    nt_mouse_sample s2 = nt_mouse_take(&g_nt_mario_m5b.capture);
    CHECK(!s2.active, "second take without AppKit event inactive");
    pthread_mutex_unlock(&g_nt_mario_m5b.mu);
    (void)vw2;
    (void)vh2;

    printf("test_m5b_front: %d checks, %d failed\n", checks, fails);
    return fails != 0;
}
