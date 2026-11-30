// TOTK: button-prompt glyph sets by last used input device; see totk_glyph_sets.h.
#include "totk_glyph_sets.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define GLOG(...) do { flockfile(stderr); fprintf(stderr, "[glyph-sets] " __VA_ARGS__); fputc('\n', stderr); funlockfile(stderr); } while (0)

/* runtime/input.c: the set the last used device wants (TOTK_GLYPH_*), -1 none yet. Absent in probes without the runtime. */
extern int runtime_input_glyph_set(void) __attribute__((weak_import));
/* runtime/gfx_bridge.c: the host is about to write guest memory (unprotects tracked pages and marks them written). */
extern void dm_guest_write_prepare(void *addr, size_t n) __attribute__((weak_import));

#define MAX_TEX 64
#define MAX_LIVE 256
static const char *const set_names[TOTK_GLYPH_SETS_N] = {"switch", "keyboard", "playstation"};
typedef struct { char stem[64]; uint64_t size; uint8_t *bytes[TOTK_GLYPH_SETS_N]; uint64_t hash[TOTK_GLYPH_SETS_N]; } glyph_tex;
typedef struct { uint8_t *mem; int tex, set; } glyph_live;   /* a texture of the game's and the set its memory holds */
static glyph_tex g_tex[MAX_TEX]; static int g_ntex;
static glyph_live g_live[MAX_LIVE]; static int g_nlive;
static uint64_t g_min, g_max;
static int g_default = TOTK_GLYPH_KEYBOARD, g_applied = -1;
static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_once_t g_once = PTHREAD_ONCE_INIT;
static int g_on;

static void write_set(uint8_t *mem, const glyph_tex *t, int set) {
    if (dm_guest_write_prepare) dm_guest_write_prepare(mem, (size_t)t->size);
    memcpy(mem, t->bytes[set], t->size);
}

static uint64_t hash64(const uint8_t *b, uint64_t n) {   /* FNV-1a over 8-byte words */
    uint64_t h = 0xcbf29ce484222325ull ^ n, i = 0;
    for (; i + 8 <= n; i += 8) { uint64_t w; memcpy(&w, b + i, 8); h = (h ^ w) * 0x100000001b3ull; h ^= h >> 29; }
    for (; i < n; i++) h = (h ^ b[i]) * 0x100000001b3ull;
    return h;
}

static uint8_t *read_file(const char *path, uint64_t *size) {
    FILE *f = fopen(path, "rb"); if (!f) return NULL;
    fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    uint8_t *b = n > 0 ? malloc((size_t)n) : NULL;
    if (b && fread(b, 1, (size_t)n, f) != (size_t)n) { free(b); b = NULL; }
    fclose(f); if (b) *size = (uint64_t)n; return b;
}

static int by_size(const void *a, const void *b) { uint64_t x = ((const glyph_tex *)a)->size, y = ((const glyph_tex *)b)->size; return x < y ? -1 : x > y; }

static int set_parse(const char *s) { for (int i = 0; i < TOTK_GLYPH_SETS_N; i++) if (s && !strcmp(s, set_names[i])) return i; return -1; }

/* <dir>/index.txt: one texture stem a line; <dir>/<set>/<stem>.bin for every set, all the same size. */
static void load(void) {
    const char *dir = getenv("TOTK_GLYPH_SETS");
    if (!dir || !*dir || !strcmp(dir, "0")) return;
    int d = set_parse(getenv("TOTK_GLYPH_DEFAULT")); if (d >= 0) g_default = d;
    char path[1024]; snprintf(path, sizeof path, "%s/index.txt", dir);
    FILE *f = fopen(path, "r"); if (!f) { GLOG("%s: missing; glyph sets off", path); return; }
    char line[128];
    while (g_ntex < MAX_TEX && fgets(line, sizeof line, f)) {
        line[strcspn(line, "\r\n")] = 0; if (!line[0] || line[0] == '#') continue;
        glyph_tex *t = &g_tex[g_ntex]; memset(t, 0, sizeof *t); strlcpy(t->stem, line, sizeof t->stem);
        int ok = 1;
        for (int s = 0; s < TOTK_GLYPH_SETS_N && ok; s++) {
            uint64_t n = 0; snprintf(path, sizeof path, "%s/%s/%s.bin", dir, set_names[s], line);
            t->bytes[s] = read_file(path, &n);
            if (!t->bytes[s] || (s && n != t->size)) { GLOG("%s: missing or of another size; texture skipped", path); ok = 0; break; }
            t->size = n; t->hash[s] = hash64(t->bytes[s], n);
        }
        if (!ok) { for (int s = 0; s < TOTK_GLYPH_SETS_N; s++) free(t->bytes[s]); continue; }
        if (!g_ntex || t->size < g_min) g_min = t->size;
        if (t->size > g_max) g_max = t->size;
        g_ntex++;
    }
    fclose(f);
    qsort(g_tex, (size_t)g_ntex, sizeof *g_tex, by_size);   /* identify() hashes each size once */
    g_on = g_ntex > 0;
    GLOG("%d textures in %d sets from %s (default %s)", g_ntex, TOTK_GLYPH_SETS_N, dir, set_names[g_default]);
}

static int wanted(void) { int s = runtime_input_glyph_set ? runtime_input_glyph_set() : -1; return s >= 0 && s < TOTK_GLYPH_SETS_N ? s : g_default; }

/* Which texture / set the memory holds (by content), or 0 with *tex = -1. */
static int identify(const uint8_t *mem, uint64_t size, int *tex) {
    *tex = -1;
    if (size < g_min) return 0;
    uint64_t hsize = 0, h = 0;   /* textures of one size share the hash */
    for (int i = 0; i < g_ntex; i++) {
        if (size < g_tex[i].size || size - g_tex[i].size >= 65536) continue;
        if (hsize != g_tex[i].size) { hsize = g_tex[i].size; h = hash64(mem, hsize); }
        for (int s = 0; s < TOTK_GLYPH_SETS_N; s++)
            if (h == g_tex[i].hash[s] && !memcmp(mem, g_tex[i].bytes[s], g_tex[i].size)) { *tex = i; return s; }
    }
    return 0;
}

void totk_glyph_upload(void *mem, uint64_t size) {
    pthread_once(&g_once, load);
    if (!g_on || !mem || size < g_min || size > g_max + 65536) return;
    int tex, set = identify(mem, size, &tex);
    if (tex < 0) return;
    pthread_mutex_lock(&g_mu);
    int known = 0;
    for (int i = 0; i < g_nlive; i++) if (g_live[i].mem == mem) { g_live[i].tex = tex; g_live[i].set = set; known = 1; }
    if (!known && g_nlive < MAX_LIVE) { g_live[g_nlive++] = (glyph_live){mem, tex, set}; GLOG("found %s (%s) at %p", g_tex[tex].stem, set_names[set], mem); }
    int want = g_applied >= 0 ? g_applied : wanted();
    { static int logged; if (known && logged < 60) { logged++; GLOG("upload again %s (holds %s, wants %s)", g_tex[tex].stem, set_names[set], set_names[want]); } }
    if (want != set) {   /* before the stamp: this upload already reads the wanted set */
        write_set(mem, &g_tex[tex], want);
        for (int i = 0; i < g_nlive; i++) if (g_live[i].mem == mem) g_live[i].set = want;
    }
    pthread_mutex_unlock(&g_mu);
}

void totk_glyph_frame(void) {
    if (!g_on) return;
    int want = wanted();
    if (want == g_applied) return;
    pthread_mutex_lock(&g_mu);
    int n = 0;
    for (int i = 0; i < g_nlive; i++) {
        glyph_live *l = &g_live[i]; glyph_tex *t = &g_tex[l->tex];
        /* Still that texture (the game may have freed and reused the memory)? Otherwise forget it. */
        if (hash64(l->mem, t->size) != t->hash[l->set] || memcmp(l->mem, t->bytes[l->set], t->size)) { g_live[i--] = g_live[--g_nlive]; continue; }
        if (l->set != want) { write_set(l->mem, t, want); l->set = want; n++; }
    }
    GLOG("set %s -> %s: %d textures rewritten, %d known", g_applied >= 0 ? set_names[g_applied] : "(none)", set_names[want], n, g_nlive);
    g_applied = want;
    pthread_mutex_unlock(&g_mu);
}
