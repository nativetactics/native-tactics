/* TouchScreen HID: front end pushes normalized points (runtime_touch_set); the game reads
   nn::hid::GetTouchScreenState(s). Ported from nxnative dm/host/hle_touch.c — short-press latch
   so a click between two reads is still reported once as Start then End. Panel is 1280×720. */
#include "runtime.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { F_EMPTY, F_DOWN, F_LIFTED };
static struct { int st, reported, again; float x, y, ax, ay; } g_f[16];
static pthread_mutex_t g_tl = PTHREAD_MUTEX_INITIALIZER;
static int64_t g_tsamp; static uint64_t g_tlast_ns;

void runtime_touch_set(const RuntimeTouch *t, int n) {
    pthread_mutex_lock(&g_tl);
    int seen[16] = {0};
    for (int i = 0; i < n; i++) {
        uint32_t id = t[i].id; if (id >= 16) continue;
        seen[id] = 1;
        if (g_f[id].st == F_LIFTED && g_f[id].reported) { g_f[id].again = 1; g_f[id].ax = t[i].x; g_f[id].ay = t[i].y; continue; }
        if (g_f[id].st == F_EMPTY) { g_f[id].st = F_DOWN; g_f[id].reported = 0; }
        else if (g_f[id].st == F_LIFTED) g_f[id].st = F_DOWN;
        g_f[id].x = t[i].x; g_f[id].y = t[i].y;
    }
    for (int id = 0; id < 16; id++) {
        if (!seen[id] && g_f[id].st == F_DOWN) g_f[id].st = F_LIFTED;
        if (!seen[id] && g_f[id].again) g_f[id].again = 0;
    }
    pthread_mutex_unlock(&g_tl);
}

void runtime_touch_clear(void) { runtime_touch_set(NULL, 0); }

static int32_t clampi(float v, int hi) {
    int32_t r = (int32_t)(v * (float)(hi + 1));
    return r < 0 ? 0 : r > hi ? hi : r;
}

static int touch_fill_n(void *out, int max, uint64_t now_ns) {
    if (max < 1) max = 1; else if (max > 16) max = 16;
    uint8_t *o = out; memset(o, 0, 0x10 + 0x28 * (size_t)max);
    pthread_mutex_lock(&g_tl);
    int64_t samp = ++g_tsamp; int64_t dt = g_tlast_ns ? (int64_t)(now_ns - g_tlast_ns) : 0; g_tlast_ns = now_ns;
    int k = 0;
    for (int id = 0; id < 16 && k < max; id++) {
        if (g_f[id].st == F_EMPTY) continue;
        uint32_t attr = 0;
        if (!g_f[id].reported) { attr |= 1; g_f[id].reported = 1; }
        else if (g_f[id].st == F_LIFTED) attr |= 2;
        uint8_t *s = o + 0x10 + 0x28 * k++;
        int32_t x = clampi(g_f[id].x, 1279), y = clampi(g_f[id].y, 719), d = 30, zero = 0, fid = id;
        memcpy(s + 0x00, &dt, 8); memcpy(s + 0x08, &attr, 4); memcpy(s + 0x0c, &fid, 4);
        memcpy(s + 0x10, &x, 4); memcpy(s + 0x14, &y, 4); memcpy(s + 0x18, &d, 4); memcpy(s + 0x1c, &d, 4); memcpy(s + 0x20, &zero, 4);
        if (attr & 2) {
            if (g_f[id].again) { g_f[id].st = F_DOWN; g_f[id].reported = 0; g_f[id].again = 0; g_f[id].x = g_f[id].ax; g_f[id].y = g_f[id].ay; }
            else g_f[id].st = F_EMPTY;
        }
    }
    pthread_mutex_unlock(&g_tl);
    int32_t cnt = k; memcpy(o + 0, &samp, 8); memcpy(o + 8, &cnt, 4);
    static int lg = -1, nl;
    if (lg < 0) lg = getenv("TOTK_TOUCH_LOG") != NULL;
    if (lg && k && nl < 500) {
        char b[256]; int m = (int)snprintf(b, sizeof b, "[touch] sample %lld points %d", (long long)samp, k);
        for (int i = 0; i < k && m < (int)sizeof b - 40; i++) {
            int32_t v[4]; memcpy(v, o + 0x10 + 0x28 * i + 0x08, 16);
            m += snprintf(b + m, sizeof b - m, " | #%d (%d,%d) attr %d", v[1], v[2], v[3], v[0]);
        }
        fprintf(stderr, "%s\n", b); if (++nl == 500) fprintf(stderr, "[touch] TOTK_TOUCH_LOG capped at 500 lines\n");
    }
    return k;
}

int runtime_touch_fill_at(void *out, int max, uint64_t now_ns) { return touch_fill_n(out, max, now_ns); }

static void initialize_touch(void) { fprintf(stderr, "[totk] touch screen initialized (mouse clicks = finger 0)\n"); }
static void initialize_touch2(int a, int b) { (void)a; (void)b; initialize_touch(); }
static void touch_poll_log(void) {
    static unsigned long long polls;
    polls++;
    if (polls == 1) fprintf(stderr, "[totk] touch screen read (mouse click = finger 0 on 1280x720 panel)\n");
    else if (polls == 100 || polls == 1000 || (polls % 10000) == 0)
        fprintf(stderr, "[totk] touch screen polls=%llu (game is reading GetTouchScreenState)\n", polls);
}
static void get_touch_state_n(void *s, int n) {
    touch_poll_log();
    if (s) touch_fill_n(s, n, runtime_now_ns());
}
static int get_touch_states_n(void *s, int max_n, int count) {
    touch_poll_log();
    (void)count; if (!s || max_n <= 0) return 0; touch_fill_n(s, max_n, runtime_now_ns()); return 1;
}
static uint32_t get_touch_state_result(void *s, int n) { get_touch_state_n(s, n); return 0; }
static uint32_t get_touch_states_result(int *out_count, void *s, int max_n, int count) {
    int n = get_touch_states_n(s, max_n, count); if (out_count) *out_count = n; return 0;
}

#define TOUCH1(N) static void touch1_##N(void *s) { get_touch_state_n(s, N); }
#define TOUCHN(N) static int touchn_##N(void *s, int c) { return get_touch_states_n(s, N, c); }
#define DTOUCH1(N) static uint32_t dtouch1_##N(void *s) { return get_touch_state_result(s, N); }
#define DTOUCHN(N) static uint32_t dtouchn_##N(int *oc, void *s, int c) { return get_touch_states_result(oc, s, N, c); }
TOUCH1(1) TOUCH1(2) TOUCH1(3) TOUCH1(4) TOUCH1(5) TOUCH1(6) TOUCH1(7) TOUCH1(8)
TOUCH1(9) TOUCH1(10) TOUCH1(11) TOUCH1(12) TOUCH1(13) TOUCH1(14) TOUCH1(15) TOUCH1(16)
TOUCHN(1) TOUCHN(2) TOUCHN(3) TOUCHN(4) TOUCHN(5) TOUCHN(6) TOUCHN(7) TOUCHN(8)
TOUCHN(9) TOUCHN(10) TOUCHN(11) TOUCHN(12) TOUCHN(13) TOUCHN(14) TOUCHN(15) TOUCHN(16)
DTOUCH1(1) DTOUCH1(2) DTOUCH1(3) DTOUCH1(4) DTOUCH1(5) DTOUCH1(6) DTOUCH1(7) DTOUCH1(8)
DTOUCH1(9) DTOUCH1(10) DTOUCH1(11) DTOUCH1(12) DTOUCH1(13) DTOUCH1(14) DTOUCH1(15) DTOUCH1(16)
DTOUCHN(1) DTOUCHN(2) DTOUCHN(3) DTOUCHN(4) DTOUCHN(5) DTOUCHN(6) DTOUCHN(7) DTOUCHN(8)
DTOUCHN(9) DTOUCHN(10) DTOUCHN(11) DTOUCHN(12) DTOUCHN(13) DTOUCHN(14) DTOUCHN(15) DTOUCHN(16)

void *runtime_touch_override(const char *name) {
    static const struct { const char *name; void *fn; } entries[] = {
        {"_ZN2nn3hid21InitializeTouchScreenEv", initialize_touch},
        {"_ZN2nn3hid21InitializeTouchScreenEii", initialize_touch2},
        {"_ZN2nn3hid6detail21InitializeTouchScreenEv", initialize_touch},
#define E1(N) {"_ZN2nn3hid19GetTouchScreenStateILm" #N "EEEvPNS0_16TouchScreenStateIXT_EEE", touch1_##N},
#define EN(N) {"_ZN2nn3hid20GetTouchScreenStatesILm" #N "EEEiPNS0_16TouchScreenStateIXT_EEEi", touchn_##N},
#define D1(N) {"_ZN2nn3hid6detail19GetTouchScreenStateILm" #N "EEENS_6ResultEPNS0_16TouchScreenStateIXT_EEE", dtouch1_##N},
#define DN(N) {"_ZN2nn3hid6detail20GetTouchScreenStatesILm" #N "EEENS_6ResultEPiPNS0_16TouchScreenStateIXT_EEEi", dtouchn_##N},
        E1(1) E1(2) E1(3) E1(4) E1(5) E1(6) E1(7) E1(8) E1(9) E1(10) E1(11) E1(12) E1(13) E1(14) E1(15) E1(16)
        EN(1) EN(2) EN(3) EN(4) EN(5) EN(6) EN(7) EN(8) EN(9) EN(10) EN(11) EN(12) EN(13) EN(14) EN(15) EN(16)
        D1(1) D1(2) D1(3) D1(4) D1(5) D1(6) D1(7) D1(8) D1(9) D1(10) D1(11) D1(12) D1(13) D1(14) D1(15) D1(16)
        DN(1) DN(2) DN(3) DN(4) DN(5) DN(6) DN(7) DN(8) DN(9) DN(10) DN(11) DN(12) DN(13) DN(14) DN(15) DN(16)
#undef E1
#undef EN
#undef D1
#undef DN
    };
    for (unsigned i = 0; i < sizeof entries / sizeof *entries; i++)
        if (!strcmp(name, entries[i].name)) return entries[i].fn;
    return NULL;
}
