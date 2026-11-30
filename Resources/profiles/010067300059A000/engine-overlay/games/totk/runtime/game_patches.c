#include "game_patches.h"
#include "aspect_patch.h"
#include "game_version.h"
#include "world_survey.h"
#include <TargetConditionals.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdatomic.h>
#include <math.h>
#include <unistd.h>
#include "mario_pc_keys.h"

/* Lab --any-game: TotK instruction sites will not match other titles. Skip those patches instead of failing. */
static int any_game_soft(void) {
    static int cached = -1;
    if (cached >= 0) return cached;
    const char *e = getenv("MACNATIVE_ANY_GAME");
    if (e && *e && strcmp(e, "0") && strcasecmp(e, "false")) return cached = 1;
    /* Launcher chdirs to Resources/totk before exec; build_app.py drops this marker when --any-game. */
    return cached = (access("experimental-any-game", F_OK) == 0);
}

/* 60 FPS.
   TOTK's adaptive present-interval controller (main+0x8f6bec, called once per frame from main+0x8f68b4) turns the main
   thread's measured frame work time (system object +0x118, written at main+0x8f6a44 just before the present) into a
   number of 60 Hz ticks, clamps it to the controller's [minimum, maximum] interval and hands the result both to
   nvnWindowSetPresentInterval and to the variable-frame-rate step (main+0x7a83e4: ratio = interval * 0.5, frame time =
   interval / 60). Shipping code uses a minimum of 2 (30 fps), so game speed follows whatever interval is chosen.
   The patch lowers the minimum to 1 (60 fps). The controller still raises the interval to 2 or 3 when a frame's work
   does not fit, with its own hysteresis, so slow scenes fall back to 30 or 20 fps at correct speed.
   Two further sites make the lowering robust: the controller now tries a lower interval when the measured work fits
   it (instead of waiting for a stored candidate that shipping code initialises to the old minimum), and the lowered
   result is floored at 1 so an interval of 0 can never reach the window or the frame-rate step.
   TOTK_FPS60=0 leaves the shipping controller untouched. */
typedef struct { uint64_t offset; uint32_t original, replacement; const char *what; } GamePatch;

static const GamePatch fps60_sites[] = {
    {GAME_ADDR(0x8f6c60), 0x6b08015f, 0x7100055f, "clamp: cmp w10, #1 (was cmp w10, w8 = minimum)"},
    {GAME_ADDR(0x8f6c64), 0x1a89b10a, 0x1a9fa52a, "clamp: csinc w10, w9, wzr, ge (desired = max(desired, 1))"},
    {GAME_ADDR(0x8f6c88), 0xb9401a8a, 0xd503201f, "lower trigger: nop the stored-candidate load (try lower when desired < current)"},
    {GAME_ADDR(0x8f6d18), 0x6b08015f, 0x7100055f, "raise path: cmp w10, #1"},
    {GAME_ADDR(0x8f6d28), 0x1a88c1ac, 0x1a9fc5ac, "raise path: csinc w12, w13, wzr, gt (next lower candidate floors at 1)"},
    {GAME_ADDR(0x8f6d7c), 0xb9400288, 0x52800028, "lower path: mov w8, #1 (minimum interval 1)"},
    {GAME_ADDR(0x8f6d98), 0x2a0a03f5, 0x1a9fa555, "lower path: csinc w21, w10, wzr, ge (result never below 1)"},
};

static int fps60_enabled(void) {
    const char *e = getenv("TOTK_FPS60");
    return !(e && !strcmp(e, "0"));
}

/* One atomic 64-bit value holds ratio (low float) and frame seconds (high
   float). The guest reads the two lanes independently; both always remain
   finite and in range, including if an update falls between the reads. */
static _Atomic uint64_t *frame_step_data;
static uint64_t last_present_ns;
static double frame_samples[5];
static unsigned frame_sample_count, frame_sample_next;

static int realtime_enabled(void) {
    const char *e = getenv("TOTK_REALTIME");
    return !(e && !strcmp(e, "0"));
}

static uint64_t frame_step_bits(float seconds) {
    float ratio = seconds * 30.0f;
    uint32_t lo, hi;
    memcpy(&lo, &ratio, 4);
    memcpy(&hi, &seconds, 4);
    return (uint64_t)lo | ((uint64_t)hi << 32);
}

/* Diagnostics (TOTK_INPUT_FILE "framestep <ms>"): pin the frame step to a fixed length, 0 back to real time. 2026-10-17
   this showed the game over "retry" waiting on a step of at least one 30 fps frame. */
static _Atomic uint32_t pinned_step_us;
void runtime_frame_step_pin(double ms) {
    uint32_t us = ms > 0 ? (uint32_t)(ms * 1000.0 + 0.5) : 0;
    atomic_store(&pinned_step_us, us);
    if (frame_step_data && us) atomic_store_explicit(frame_step_data, frame_step_bits((float)(us / 1e6)), memory_order_release);
    if (!us) fprintf(stderr, "[totk] frame step back to real time\n");
    else fprintf(stderr, "[totk] frame step pinned at %.3f ms (ratio %.3f, diagnostics)%s\n", us / 1000.0, us / 1e6 * 30.0,
                 frame_step_data ? "" : " -- but the real-time patch is off, nothing changes");
}
void runtime_frame_step_update(uint64_t now_ns) {
    if (!frame_step_data || !now_ns) return;
    if (atomic_load_explicit(&pinned_step_us, memory_order_relaxed)) { last_present_ns = now_ns; return; }
    if (!last_present_ns) { last_present_ns = now_ns; return; }
    double dt = (double)(now_ns - last_present_ns) * 1e-9;
    last_present_ns = now_ns;
    if (dt > 0.25 || dt < 0.001) { frame_sample_count = frame_sample_next = 0; return; }
    if (dt > 1.0 / 15.0) dt = 1.0 / 15.0;
    frame_samples[frame_sample_next++ % 5] = dt;
    if (frame_sample_count < 5) frame_sample_count++;
    double sum = 0;
    for (unsigned i = 0; i < frame_sample_count; i++) sum += frame_samples[i];
    atomic_store_explicit(frame_step_data, frame_step_bits((float)(sum / frame_sample_count)), memory_order_release);
}

static uint32_t adrp_reg(unsigned rd, uint64_t site, uint64_t target) {
    int64_t pages = (int64_t)(target >> 12) - (int64_t)(site >> 12);
    if (pages < -(1 << 20) || pages >= (1 << 20)) runtime_fail("real-time frame-step data outside ADRP range");
    uint32_t imm = (uint32_t)pages & 0x1fffff;
    return 0x90000000u | ((imm & 3u) << 29) | ((imm >> 2) << 5) | (rd & 31u);
}
static uint32_t adrp_x9(uint64_t site, uint64_t target) { return adrp_reg(9, site, target); }
static uint32_t branch_to(uint64_t site, uint64_t target) {   /* b <target>, both offsets in main */
    int64_t delta = (int64_t)target - (int64_t)site;
    if ((delta & 3) || delta < -(1 << 27) || delta >= (1 << 27)) runtime_fail("patch branch outside range");
    return 0x14000000u | ((uint32_t)(delta >> 2) & 0x3ffffffu);
}

/* iOS cannot write code pages at run time: tools/export (TOTK_EXPORT_IOS, runtime/loader.c) runs these same patches on the
   Mac and the patched text is embedded in the app. On the device the loader only checks that the patched words are there. */
#if TARGET_OS_IPHONE
#define CODE_PATCHED_AT_BUILD 1
#else
#define CODE_PATCHED_AT_BUILD 0
#endif

/* TOTK_ANYGAME_SKIP=all or a comma list of substrings of the patch description: those any-game patches are not written. */
static int any_game_filter_on;
static int any_game_skip(const char *what) {
    if (!any_game_filter_on || !what) return 0;
    const char *e = getenv("TOTK_ANYGAME_SKIP");
    if (!e || !*e) return 0;
    if (!strcmp(e, "all")) return 1;
    char buf[1024]; snprintf(buf, sizeof buf, "%s", e);
    for (char *t = strtok(buf, ","); t; t = strtok(NULL, ",")) if (*t && strstr(what, t)) return 1;
    return 0;
}
static void put_word(Module *m, uint64_t off, uint32_t word, const char *what) {
    if (any_game_skip(what)) { fprintf(stderr, "[totk] ANYGAME_SKIP %s main+%#llx\n", what, (unsigned long long)off); return; }
    if (!CODE_PATCHED_AT_BUILD) { memcpy(m->base + off, &word, 4); return; }
    uint32_t have;
    memcpy(&have, m->base + off, 4);
    if (have != word) {
        fprintf(stderr, "[totk] %s main+%#llx: embedded %08x, expected patched %08x\n", what, (unsigned long long)off, have, word);
        runtime_fail("embedded main text was not patched at build time (ios/tools/build_embed.sh)");
    }
}

/* Hair and cloth (PR #79 for 1.4.3, game_patches_v143.c patch_secondary_animation): the actor animation update builds a
   second clock {seconds = factor / 30, ratio = factor} every rendered frame, so above 30 FPS hair and cloth swing too fast
   (4x at 120 FPS). The ordinary animation clock already follows the real-time step. The older compiler inlines the update
   in three places and calls the shared update (1.2.1 main+0x89822c) from one more; its other caller already passes
   measured time and is left alone. Each inline place gets two veneers: at the fmul, seconds = measured seconds * factor;
   at the store of the factor into the clock's ratio slot, ratio = measured 30 Hz ratio * factor (the ratio is stored
   before the fmul in some places and after it in others). The call gets PR #79's veneer: s2 / s3 *= measured ratio.
   The veneers read the real-time page (ratio at +0, seconds at +4) and save the registers they use on the stack.
   Text padding +160 (after the bounce veneer). TOTK_CLOTH_REALTIME=0 keeps the original clock (Mac). */
/* One inline place: fmul s<r>, s<f>, s<r> (s<r> = 1/30, s<f> = the time factor) at fmul; the factor goes into the ratio
   slot at store, str s<f>, [sp, #off] or (pair) stp s<r>, s<f>, [x29, #off]. */
typedef struct { uint64_t fmul, store; unsigned r, f; int off; int pair; } ClothInline;
#if defined(TOTK_GAME_V121)
static const ClothInline cloth_inline[3] = {{0x82192c, 0x821928, 0, 8, 0x124, 0}, {0x822a64, 0x822a40, 0, 8, 0x124, 0},
                                            {0x83182c, 0x831830, 1, 0, 0x134, 0}};
static const uint64_t cloth_call = 0x8222f0, cloth_update = 0x89822c;
#elif defined(TOTK_GAME_V112)
static const ClothInline cloth_inline[3] = {{0x9d1e64, 0x9d1e74, 0, 8, 0x104, 0}, {0x9d2d34, 0x9d2d2c, 0, 8, 0x104, 0},
                                            {0x9e7648, 0x9e764c, 1, 0, 0x134, 0}};
static const uint64_t cloth_call = 0x9d2774, cloth_update = 0x88a998;
#else
static const ClothInline cloth_inline[3] = {{0x7b5988, 0x7b598c, 0, 8, -0x40, 1}, {0x7b6b28, 0x7b6b2c, 0, 8, -0x40, 1},
                                            {0x7f5ec4, 0x7f5ed0, 1, 0, 0x114, 0}};
static const uint64_t cloth_call = 0x7b6358, cloth_update = 0x82c224;
#endif
static uint32_t stp_x29(unsigned rt, unsigned rt2, int off) { return 0x2d000000u | ((uint32_t)(off / 4) & 0x7f) << 15 | rt2 << 10 | 29u << 5 | rt; }
static uint32_t str_sp(unsigned rt, unsigned off) { return 0xbd000000u | (off / 4) << 10 | 31u << 5 | rt; }
static uint64_t cloth_put(Module *m, uint64_t at, const uint32_t *code, unsigned n) {
    if (!CODE_PATCHED_AT_BUILD) for (unsigned i = 0; i < 4 * n; i++) if (m->base[at + i]) runtime_fail("cloth veneer padding not empty");
    for (unsigned i = 0; i < n; i++) put_word(m, at + 4 * i, code[i], "cloth/hair clock veneer");
    return at + 4 * n;
}
static void cloth_site(Module *m, uint64_t site, uint32_t original, uint32_t replacement) {
    if (!CODE_PATCHED_AT_BUILD) {
        uint32_t w; memcpy(&w, m->base + site, 4);
        if (w != original) {
            fprintf(stderr, "[totk] cloth/hair clock main+%#llx: found %08x expected %08x\n", (unsigned long long)site, w, original);
            runtime_fail("cloth/hair clock: original instruction mismatch");
        }
    }
    put_word(m, site, replacement, "cloth/hair clock");
}
static void patch_cloth_clock(Module *m, uint64_t data_off) {
    const char *e = getenv("TOTK_CLOTH_REALTIME");
    if (!CODE_PATCHED_AT_BUILD && e && !strcmp(e, "0")) return;
    const uint64_t base = ((m->text_end + 15) & ~15ULL) + 160, end = (m->text_end + 0xfff) & ~0xfffULL;
    const uintptr_t mb = (uintptr_t)m->base;
    uint64_t at = base;
    for (unsigned k = 0; k < 3; k++) {
        const ClothInline *c = &cloth_inline[k];
        const unsigned r = c->r, f = c->f;
        /* seconds: s<r> = measured seconds * s<f> */
        const uint32_t sec[6] = {0xf81f0fe9,                            /* str x9, [sp, #-16]! */
                                 adrp_reg(9, mb + at + 4, mb + data_off),
                                 0xbd400520u | r,                       /* ldr s<r>, [x9, #4] */
                                 0x1e200800u | r << 16 | f << 5 | r,    /* fmul s<r>, s<f>, s<r> */
                                 0xf84107e9,                            /* ldr x9, [sp], #16 */
                                 branch_to(at + 20, c->fmul + 4)};
        cloth_site(m, c->fmul, 0x1e200800u | r << 16 | f << 5 | r, branch_to(c->fmul, at));
        at = cloth_put(m, at, sec, 6);
        /* ratio: measured 30 Hz ratio * s<f> into the slot (s31 and x9 saved; sp moves by 32 for sp-relative slots) */
        const uint32_t original = c->pair ? stp_x29(r, f, c->off) : str_sp(f, (unsigned)c->off);
        const uint32_t store = c->pair ? stp_x29(r, 31, c->off) : str_sp(31, (unsigned)c->off + 32);
        const uint32_t rat[11] = {0xd10083ff,                           /* sub sp, sp, #32 */
                                  0xf90003e9,                           /* str x9, [sp] */
                                  0x3d8007ff,                           /* str q31, [sp, #16] */
                                  adrp_reg(9, mb + at + 12, mb + data_off),
                                  0xbd40013f,                           /* ldr s31, [x9] */
                                  0x1e3f0800u | f << 5 | 31u,           /* fmul s31, s<f>, s31 */
                                  store,
                                  0x3dc007ff,                           /* ldr q31, [sp, #16] */
                                  0xf94003e9,                           /* ldr x9, [sp] */
                                  0x910083ff,                           /* add sp, sp, #32 */
                                  branch_to(at + 40, c->store + 4)};
        cloth_site(m, c->store, original, branch_to(c->store, at));
        at = cloth_put(m, at, rat, 11);
    }
    /* the call: s2 = factor / 30, s3 = factor; x8 and s4 are caller-saved and not arguments of the update */
    const uint32_t call[5] = {adrp_reg(8, mb + at, mb + data_off), 0xbd400104 /* ldr s4, [x8] */,
                              0x1e240842 /* fmul s2, s2, s4 */, 0x1e240863 /* fmul s3, s3, s4 */, branch_to(at + 16, cloth_update)};
    cloth_site(m, cloth_call, branch_to(cloth_call, cloth_update) | 0x80000000u, branch_to(cloth_call, at) | 0x80000000u);
    at = cloth_put(m, at, call, 5);
    if (at > end) runtime_fail("cloth/hair clock veneers reach read-only data");
    fprintf(stderr, "[totk] %s cloth/hair clock: real-time seconds and ratio at 3 inline places and 1 call, veneers +%#llx..+%#llx\n",
            TOTK_GAME_VERSION, (unsigned long long)base, (unsigned long long)at);
}

static void patch_realtime(Module *m) {
    /* The loader reserved a writable page immediately after main's image.
       No game allocation or rewritten-code veneer can overlap this page. */
    uint64_t data_off = (m->file_size + 0x3fff) & ~0x3fffULL;
    if (data_off + 0x4000 != m->size || data_off & 0xfff) runtime_fail("real-time frame-step page layout");
    static const struct { uint64_t off; uint32_t original; } sites[] = {
        {GAME_ADDR(0x7a83f4),0x1e220020}, {GAME_ADDR(0x7a83f8),0x52a84e08}, {GAME_ADDR(0x7a83fc),0x1e270101},
        {GAME_ADDR(0x7a8400),0x1e2c1002}, {GAME_ADDR(0x7a840c),0x1e211801}, {GAME_ADDR(0x7a8410),0x1e220800},
        {GAME_ADDR(0x8f68b8),0xbd425e60}, {GAME_ADDR(0x8f68bc),0x1e2c1001},
        {GAME_ADDR(0x8f68cc),0x5e21d800}, {GAME_ADDR(0x8f68d0),0x1e210800}
    };
    for (size_t i = 0; i < sizeof sites / sizeof *sites; i++) {
        uint32_t word = 0;
        if (sites[i].off + 4 > m->text_end) runtime_fail("real-time frame-step site outside main text");
        memcpy(&word, m->base + sites[i].off, 4);
        if (CODE_PATCHED_AT_BUILD) break;   /* checked against the patched words below */
        if (word != sites[i].original) {
            fprintf(stderr,"[totk] real-time frame-step main+%#llx: found %08x expected %08x\n",
                    (unsigned long long)sites[i].off, word, sites[i].original);
            runtime_fail("real-time frame-step requires matching game-version original instructions");
        }
    }
    const uint32_t nop = 0xd503201f;
    uint32_t repl[] = {
        adrp_x9((uintptr_t)m->base + GAME_ADDR(0x7a83f4), (uintptr_t)m->base + data_off),
        0xbd400120, /* ldr s0, [x9]       : ratio = dt * 30 */
        0xbd400521, /* ldr s1, [x9, #4]   : dt in seconds  */
        nop, nop, nop,
        adrp_x9((uintptr_t)m->base + GAME_ADDR(0x8f68b8), (uintptr_t)m->base + data_off),
        0xbd400120, /* global ratio, same shared value */
        nop, nop
    };
    for (size_t i = 0; i < sizeof sites / sizeof *sites; i++)
        put_word(m, sites[i].off, repl[i], "real-time frame step");
    frame_step_data = (_Atomic uint64_t *)(void *)(m->base + data_off);
    atomic_store(frame_step_data, frame_step_bits(1.0f / 60.0f));
    patch_cloth_clock(m, data_off);
    fprintf(stderr,"[totk] real-time frame step: %zu verified instructions; initial 16.67 ms, sampled at each present\n",
            sizeof sites / sizeof *sites);
}

/* Render resolution (TOTK_RENDER_RES=<w>x<h>, e.g. 960x540).
   main+0xc63064 reads the scene render size {w, h} from the game's parameter tree (main+0xc6325c: handheld 1280x720,
   docked 1600x900), converts it to floats and stores it in the renderer at +0xcc4 / +0xcc8; every scene render target
   is sized from there (traced with TOTK_SIZE_CHAIN: the per-frame render-target requests at main+0xa2818c take their
   size from this view). The community 1008p / 1080p exefs patches change the same place. Here the size comes from the
   loader's data page after main (the real-time frame-step page, +16): three instructions,
     main+0xc630bc  scvtf s0, s8              -> adrp x9, <page>
     main+0xc630c4  str s0, [x19, #0xcc4]     -> ldp s0, s1, [x9, #16]
     main+0xc630c8  scvtf s1, s9              -> str s0, [x19, #0xcc4]
   and the store of s1 at main+0xc630d8 stays. The size read from the parameter is then not used. The host writes the
   page at load, so on the phone (code patched at build) the size is still chosen at run time: TOTK_RENDER_RES, or the
   game's handheld 1280x720 when unset / 0 (the phone always reports handheld mode). The game's final passes scale the
   scene to its output (1280x720 handheld). */
static const GamePatch render_res_sites[3] = {
    {GAME_ADDR(0xc630bc), 0x5e21d900, 0, "scvtf s0, s8 -> adrp x9, <data page>"},
    {GAME_ADDR(0xc630c4), 0xbd0cc660, 0x2d420520, "str s0, [x19, #0xcc4] -> ldp s0, s1, [x9, #16]"},
    {GAME_ADDR(0xc630c8), 0x5e21d921, 0xbd0cc660, "scvtf s1, s9 -> str s0, [x19, #0xcc4]"},
};
static int render_res(unsigned *w, unsigned *h) {
    const char *e = getenv("TOTK_RENDER_RES");
    if (!e || !*e || !strcmp(e, "0")) return 0;
    if (sscanf(e, "%ux%u", w, h) != 2 || *w < 64 || *h < 64 || *w > 4096 || *h > 4096) runtime_fail("TOTK_RENDER_RES must be <width>x<height>");
    return 1;
}
static void patch_render_res(Module *m) {
    uint64_t data_off = (m->file_size + 0x3fff) & ~0x3fffULL;
    unsigned w = 1280, h = 720; int set = render_res(&w, &h);
    if (!CODE_PATCHED_AT_BUILD && !set) return;   /* Mac: the game's own size unless asked */
    uint32_t want[3] = {adrp_x9((uintptr_t)m->base + render_res_sites[0].offset, (uintptr_t)m->base + data_off),
                        render_res_sites[1].replacement, render_res_sites[2].replacement};
    if (CODE_PATCHED_AT_BUILD) {
        uint32_t have; memcpy(&have, m->base + render_res_sites[0].offset, 4);
        if (have == render_res_sites[0].original) { fprintf(stderr, "[totk] render resolution: the game's own (not patched at build)\n"); return; }
        for (int i = 0; i < 3; i++) put_word(m, render_res_sites[i].offset, want[i], "render resolution");   /* checks */
    } else {
        for (int i = 0; i < 3; i++) {
            uint32_t word; memcpy(&word, m->base + render_res_sites[i].offset, 4);
            if (word != render_res_sites[i].original) {
                fprintf(stderr, "[totk] render resolution patch main+%#llx: found %08x, expected %08x (%s)\n",
                        (unsigned long long)render_res_sites[i].offset, word, render_res_sites[i].original, render_res_sites[i].what);
                runtime_fail("render resolution patch: main does not match the selected game version");
            }
        }
        for (int i = 0; i < 3; i++) memcpy(m->base + render_res_sites[i].offset, &want[i], 4);
    }
    float v[2] = {(float)w, (float)h};
    memcpy(m->base + data_off + 16, v, sizeof v);
    fprintf(stderr, "[totk] render resolution patch: scene render size %ux%u%s (3 instructions at main+0xc630bc, value on the data page)\n",
            w, h, set ? "" : " (the game's handheld size; TOTK_RENDER_RES not set)");
}

/* Output resolution ("true 2K", 2026-10-17; key 3 switches it while playing). Two sizes are 1920x1080 in the game:
   1. The swapchain. nnMain writes the framework's display size as a constant before creating the graphics framework
      ("NvInitializeGraphics"); the framework's system object keeps it at +0x9c / +0xa0 and creates the swapchain from it
      (main+0xe9d8c0). It is made the largest output size (2560x1440), fixed for the run:
        main+0xe996ac  mov  x8, #0x780            (1920)   -> mov  x8, #w
        main+0xe996b0  movk x8, #0x438, lsl #32   (1080)   -> movk x8, #h, lsl #32
   2. The output size of the graphics parameters (docked and handheld entries, with inheritance: +0x38 of the entry, getter
      main+0xc632b0; +0x30 is the scene render size, 1600x900 docked). main+0xc63064 reads it for the current mode and gives it
      to the window crop and to the renderer's display slot 0 (main+0xc631e0 -> main+0xc6322c, renderer +0x388); the canvas the
      game composes the frame in is that slot times the display scale (main+0x93b9c4, scale 1.0), and the final copy to the
      swapchain draws that size. It is read from the loader's data page instead (+32, {w, h}), and the renderer the routine
      works on is stored next to it (+40) so the host can ask for a new layout (the getter has no side effects):
        main+0xc630a4  mov  x0, x20               -> adrp x21, <data page>
        main+0xc630a8  bl   main+0xc632b0         -> str  x19, [x21, #40]   (x19 = the renderer)
        main+0xc630ac  ldr  x21, [x0]             -> ldr  x21, [x21, #32]   (the output size)
   Switching while playing (key 3, runtime_output_res_toggle): main+0x1185358 (called from main+0x1185310, an event handler
   the renderer registers by name hash at main+0xec86c8; also main+0xc5fd00) re-runs main+0xc63064 when the operation mode
   changed or bit 0x200 of the renderer's +0xca4 is set, then clears the bit and flags the displays for rebuilding (+0xca0
   bit 0) -- the path a Switch takes when it is docked or undocked. The host writes the other size to the data page, sets
   that bit and posts the "operation mode changed" notification (oe message 30; the mode itself stays docked) so that the
   handler runs; the game lays out its crop, canvas and UI again at the new size. At 1920x1080 the picture fills the
   swapchain's top-left (the crop says so) and the present scales it to the window (MetalFX when the window is bigger: the
   2K output). The scene keeps its render size either way; its final upscale (MetalFX on the Mac, shader a3a570eb) writes
   the canvas.
   TOTK_OUTPUT_RES: auto (the Mac default) = a 2560x1440 swapchain and heaps so that key 3 can switch at any time, starting at
   1920x1080 (the user's choice, 2026-10-17: "default 1080p"; needs the HeapDef overlay built by make romfs-patches; without
   it the game's own 1920x1080, no switching); <w>x<h> = that largest size, starting there (TOTK_OUTPUT_RES=2560x1440 starts
   in true 2K); 0 = the game's own 1920x1080, no switching. iOS and the iOS export (TOTK_EXPORT_IOS) keep the game's own size. Decided once;
   every caller sees the same answer. Mac only. */
static int output_full_at_start = 1;
static int output_res_auto(unsigned *w, unsigned *h) {
#if TARGET_OS_OSX
    if (getenv("TOTK_EXPORT_IOS")) return 0;
    const char *dir = getenv("TOTK_ROMFS_PATCHES_OUT"); char path[4096];
    snprintf(path, sizeof path, "%s/2560x1440/manifest.tsv", dir ? dir : "extracted/" TOTK_GAME_DIR "/romfs-patches-out");
    FILE *f = fopen(path, "r");
    if (!f) { fprintf(stderr, "[totk] true 2K (TOTK_OUTPUT_RES=auto): off, %s is missing (make romfs-patches)\n", path); return 0; }
    fclose(f);
    *w = 2560; *h = 1440; output_full_at_start = 0;
    fprintf(stderr, "[totk] true 2K (TOTK_OUTPUT_RES=auto): starts at 1920x1080 (the default); key 3 switches between 1920x1080 and 2560x1440\n");
    return 1;
#else
    (void)w; (void)h; return 0;
#endif
}
static int output_res(unsigned *w, unsigned *h) {
    static int decided, on; static unsigned cw, ch;
    if (!decided) {
        const char *e = getenv("TOTK_OUTPUT_RES");
        /* iOS shows 720p only (the user, 2026-10-18), auto or not; the iOS export (TOTK_EXPORT_IOS) makes the phone's
           embedded code on the Mac, so it follows the same rule. */
        if (TARGET_OS_IPHONE || getenv("TOTK_EXPORT_IOS")) {
            on = 0;
            if (e && *e && strcmp(e, "0") && strcmp(e, "auto")) fprintf(stderr, "[totk] TOTK_OUTPUT_RES=%s ignored: iOS shows 720p only\n", e);
        } else if (e && !strcmp(e, "0")) on = 0;
        else if (!e || !*e || !strcmp(e, "auto")) on = output_res_auto(&cw, &ch);
        else if (sscanf(e, "%ux%u", &cw, &ch) != 2 || cw < 640 || ch < 360 || cw > 7680 || ch > 4320) runtime_fail("TOTK_OUTPUT_RES must be <width>x<height> (640x360 .. 7680x4320), auto or 0");
        else on = 1;
        decided = 1;
    }
    if (on) { *w = cw; *h = ch; }
    return on;
}
int runtime_output_res(unsigned *w, unsigned *h) { return !CODE_PATCHED_AT_BUILD && output_res(w, h); }
/* Only 1.4.3 counts a bigger scene in its heaps (runtime_output_res_extra_bytes): no scene overlay here. */
int runtime_render_res(unsigned *w, unsigned *h) { (void)w; (void)h; return 0; }
/* The canvas-sized render targets come from agl::utl::DynamicTextureAllocator (initialised once, main+0x8e1a98): a single
   heap of the HeapDef size "DynamicTextureAllocatorMem" (113664 KiB), carved from the "Graphics" heap (201728 KiB, the heap
   of gsys::SystemTask), with no parent to grow from. At 2560x1440 the title runs out of it (the allocator main+0x798934
   then dereferences the null block, main+0x799390). The HeapDef overlay for the output size (scripts/make_output_res_overlay.py,
   loaded by runtime/romfs.c) scales DynamicTextureAllocatorMem with the output pixels, rounded up to whole MiB, and grows
   Graphics by the same amount; the application pool grows by it too (rounded up to 2 MiB), so no other heap shrinks. */
uint64_t runtime_output_res_extra_bytes(void) {
    unsigned w, h;
    if (!runtime_output_res(&w, &h)) return 0;
    double ratio = (double)w * h / (1920.0 * 1080.0);
    if (ratio <= 1.0) return 0;
    uint64_t kib = (uint64_t)ceil(113664.0 * ratio / 1024.0) * 1024 - 113664;
    return kib << 10;
}
enum { DP_OUTPUT_SIZE = 32, DP_RENDERER = 40 };   /* data page: the output size {w, h} the game reads; the renderer it stores */
static _Atomic(uint8_t *) output_page;
static unsigned output_w, output_h;   /* the largest output size (the swapchain) */
static uint64_t pack_size(unsigned w, unsigned h) { return (uint64_t)h << 32 | w; }
uint64_t runtime_output_size_current(void) {
    uint8_t *page = atomic_load(&output_page);
    return page ? atomic_load((_Atomic uint64_t *)(void *)(page + DP_OUTPUT_SIZE)) : pack_size(1920, 1080);
}
static void patch_output_res(Module *m) {
    unsigned w, h;
    if (CODE_PATCHED_AT_BUILD || !output_res(&w, &h)) return;
    uint64_t data_off = (m->file_size + 0x3fff) & ~0x3fffULL;
    if (data_off + 0x4000 != m->size || data_off & 0xfff) runtime_fail("output resolution data page layout");
    const GamePatch sites[5] = {
        {GAME_ADDR(0xe996ac), 0xd280f008, 0xd2800000u | (w << 5) | 8u, "mov x8, #0x780 (1920) -> mov x8, #w (the swapchain)"},
        {GAME_ADDR(0xe996b0), 0xf2c08708, 0xf2c00000u | (h << 5) | 8u, "movk x8, #0x438, lsl #32 (1080) -> movk x8, #h, lsl #32"},
        {GAME_ADDR(0xc630a4), 0xaa1403e0, adrp_reg(21, (uintptr_t)m->base + GAME_ADDR(0xc630a4), (uintptr_t)m->base + data_off), "mov x0, x20 -> adrp x21, <data page>"},
        {GAME_ADDR(0xc630a8), GAME_OUTPUT_CALL_WORD, 0xf90016b3, "bl main+0xc632b0 (the parameters' output size) -> str x19, [x21, #40] (the renderer)"},
        {GAME_ADDR(0xc630ac), 0xf9400015, 0xf94012b5, "ldr x21, [x0] -> ldr x21, [x21, #32] (the output size)"},
    };
    for (int i = 0; i < 5; i++) {
        uint32_t word; memcpy(&word, m->base + sites[i].offset, 4);
        if (word != sites[i].original) {
            fprintf(stderr, "[totk] output resolution patch main+%#llx: found %08x, expected %08x (%s)\n", (unsigned long long)sites[i].offset, word, sites[i].original, sites[i].what);
            runtime_fail("output resolution patch: main does not match the selected game version");
        }
    }
    uint8_t *page = m->base + data_off; output_w = w; output_h = h;
    atomic_store((_Atomic uint64_t *)(void *)(page + DP_OUTPUT_SIZE), output_full_at_start ? pack_size(w, h) : pack_size(1920, 1080));
    atomic_store((_Atomic uint64_t *)(void *)(page + DP_RENDERER), 0);
    for (int i = 0; i < 5; i++) memcpy(m->base + sites[i].offset, &sites[i].replacement, 4);
    atomic_store(&output_page, page);   /* Publish initialized state to the HUD on the main thread. */
    fprintf(stderr, "[totk] output resolution patch: swapchain %ux%u (main+0xe996ac), the game's output %s from the data page (main+0xc630a4); texture heap and Graphics +%llu KiB (HeapDef overlay)\n",
            w, h, output_full_at_start ? "at that size" : "1920x1080 for now", (unsigned long long)(runtime_output_res_extra_bytes() >> 10));
}
/* Two-state output-size helper retained for internal use: switch between the largest size and 1920x1080. The renderer
   lays out again at the next frame (see patch_output_res). */
int runtime_output_res_toggle(void) {
    if (!output_page) { fprintf(stderr, "[totk] key 3: switching the output size needs a 2K-capable start (TOTK_OUTPUT_RES auto with the HeapDef overlay, or <w>x<h>)\n"); return 0; }
    _Atomic uint64_t *size = (_Atomic uint64_t *)(void *)(output_page + DP_OUTPUT_SIZE);
    int full = atomic_load(size) != pack_size(output_w, output_h);
    atomic_store(size, full ? pack_size(output_w, output_h) : pack_size(1920, 1080));
    uint64_t renderer = atomic_load((_Atomic uint64_t *)(void *)(output_page + DP_RENDERER));
    const char *before = "";
    if (renderer) {
        uint32_t old = __atomic_fetch_or((uint32_t *)(uintptr_t)(renderer + 0xca4), 0x200u, __ATOMIC_SEQ_CST);
        before = old & 0x200u ? " (the previous switch was still pending)" : "";
        runtime_oe_push_message(30);   /* nn::oe "operation mode changed": the game runs its display handler (main+0x1185310) */
    }
    fprintf(stderr, "[totk] key 3: the game's output %ux%u (%s)%s%s\n", full ? output_w : 1920u, full ? output_h : 1080u,
            full ? "true 2K: the canvas and the UI at that size" : "the 2K output: 1080p canvas, MetalFX scales it at present",
            renderer ? " from the next layout" : "; the game has not laid out its displays yet, it takes this size when it does", before);
    return 1;
}
/* Key 3: cycle the active 2K presentation path. The normal startup is 1080p game output with the MetalFX output scaler
   enabled; native 2K switches the game's canvas/UI to 2560x1440; off returns to 1080p and disables the output scaler. */
int runtime_output_mode_cycle(void) {
    if (!output_page) {
        fprintf(stderr, "[totk] key 3: 2K mode cycling needs a 2K-capable start (TOTK_OUTPUT_RES=auto with the HeapDef overlay, or <w>x<h>)\n");
        return 0;
    }
    _Atomic uint64_t *size = (_Atomic uint64_t *)(void *)(output_page + DP_OUTPUT_SIZE);
    int full = atomic_load(size) == pack_size(output_w, output_h);
    extern int mfxup_output_enabled(void);
    extern void dm_gfx_set_flag(const char *name, int value);
    int next_full, next_mfx;
    const char *name;
    if (full) { next_full = 0; next_mfx = 0; name = "关闭 2K"; }
    else if (mfxup_output_enabled()) { next_full = 1; next_mfx = 0; name = "原生 2K"; }
    else { next_full = 0; next_mfx = 1; name = "MetalFX 2K"; }
    if (full != next_full) runtime_output_res_toggle();
    dm_gfx_set_flag("mfx_output", next_mfx);
    dm_gfx_set_flag("mfx_upscale", next_mfx);
    fprintf(stderr, "[totk] key 3: %s\n", name);
    return 1;
}

/* Mario + Rabbids (any-game): Ubiservices start-up race. The main thread creates the Ubiservices facade (the refcounted
   singleton behind GOT main+0x31a5c48, created at main+0x1167fa4) while building the online component; a job thread
   updates its listeners meanwhile, and the two lazy getters at main+0x152f3f4 / main+0x152f4b0 build a 0x5a90-byte
   client object whose constructor (main+0x152e37c -> 0x11c15a8) silently skips its setup when the facade is still null
   and then reads through the null member (SIGSEGV at main+0x11c46ac, fault 0x28). With sound on, the main thread shares
   its virtual core with the audio thread and loses the race on almost every boot (the console wins it on timing).
   The guard makes both getters return early (nothing built, 0 returned) until the facade exists; the next update builds
   the object as usual. TOTK_UBI_GUARD=0 leaves the game's code alone. */
static void patch_any_game_ubi_guard(Module *m) {
    const char *e = getenv("TOTK_UBI_GUARD");
    if (e && !strcmp(e, "0")) return;
    const uint64_t got = 0x31a5c48, a_site = 0x152f418, b_site = 0x152f4d0;
    uint32_t wa, wb, w1, w2, w3;
    memcpy(&wa, m->base + a_site, 4); memcpy(&wb, m->base + b_site, 4);
    memcpy(&w1, m->base + 0x152f4ec, 4); memcpy(&w2, m->base + 0x152f4f0, 4); memcpy(&w3, m->base + 0x152f4f8, 4);
    if (wa != 0x528b5200u || wb != wa || w1 != 0xa9427bfdu || w2 != 0xa9414ff4u || w3 != 0xf84307f5u) {
        fprintf(stderr, "[totk] Ubiservices guard: code differs (%08x %08x %08x %08x %08x), not applied\n", wa, wb, w1, w2, w3); return; }
    const uint64_t pad0 = (m->text_end + 15) & ~15ULL, sa = pad0 + 0x600, sb = pad0 + 0x630;
    if (sb + 44 > ((m->text_end + 0xfff) & ~0xfffULL)) { fprintf(stderr, "[totk] Ubiservices guard: no text padding, not applied\n"); return; }
    for (uint64_t i = sa; i < sb + 44; i++) if (m->base[i]) { fprintf(stderr, "[totk] Ubiservices guard: padding in use, not applied\n"); return; }
    #define ADRP_X8(pc) (0x90000008u | (uint32_t)(((((got & ~0xfffULL) - ((pc) & ~0xfffULL)) >> 12) & 3) << 29) \
                         | (uint32_t)((((((got & ~0xfffULL) - ((pc) & ~0xfffULL)) >> 12) >> 2) & 0x7ffff) << 5))
    const uint32_t ldr_got = 0xf9400000u | (uint32_t)(((got & 0xfff) >> 3) << 10) | (8u << 5) | 8u, ldr_x8 = 0xf9400108u, cbz_3 = 0xb4000068u;
    const uint32_t va[7] = { ADRP_X8(sa), ldr_got, ldr_x8, cbz_3, wa, branch_to(sa + 20, a_site + 4), branch_to(sa + 24, 0x152f4a0) };
    const uint32_t vb[11] = { ADRP_X8(sb), ldr_got, ldr_x8, cbz_3, wb, branch_to(sb + 20, b_site + 4),
                              0xd2800000u /* mov x0, #0 */, w1, w2, w3, 0xd65f03c0u /* ret */ };
    #undef ADRP_X8
    for (unsigned i = 0; i < 7; i++) memcpy(m->base + sa + 4 * i, &va[i], 4);
    for (unsigned i = 0; i < 11; i++) memcpy(m->base + sb + 4 * i, &vb[i], 4);
    uint32_t ja = branch_to(a_site, sa), jb = branch_to(b_site, sb);
    memcpy(m->base + a_site, &ja, 4); memcpy(m->base + b_site, &jb, 4);
    fprintf(stderr, "[totk] Ubiservices start-up guard: lazy client getters wait for the facade (veneers main+%#llx, +%#llx)\n",
            (unsigned long long)sa, (unsigned long long)sb);
}

/* Diagnostic (Mac): TOTK_WATCH_GOT=<main GOT offset> polls the pointer variable that GOT entry points at every 0.5 ms from a
   host thread and logs each change with a timestamp (who-sets-what-when for init-order races, without stopping the game). */
#include <pthread.h>
#include <time.h>
static uint8_t *watch_base; static uint64_t watch_off;
static void *watch_got_thread(void *u) {
    (void)u; uint64_t last = 0; struct timespec t0; clock_gettime(CLOCK_MONOTONIC, &t0);
    for (;;) {
        uint64_t var = *(volatile uint64_t *)(watch_base + watch_off);
        uint64_t v = var > 0x1000 ? *(volatile uint64_t *)var : 0;
        { static uint64_t lv; if (var != lv) { fprintf(stderr, "[totk] WATCH_GOT %#llx: variable at %#llx\n", (unsigned long long)watch_off, (unsigned long long)var); lv = var; } }
        if (v != last) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
            fprintf(stderr, "[totk] WATCH_GOT %#llx: %#llx -> %#llx at %.3f s\n", (unsigned long long)watch_off, (unsigned long long)last, (unsigned long long)v,
                    (double)(t.tv_sec - t0.tv_sec) + (t.tv_nsec - t0.tv_nsec) / 1e9); last = v; }
        usleep(500);
    }
    return NULL;
}
static void patch_watch_got(Module *m) {
    const char *e = getenv("TOTK_WATCH_GOT");
    if (!e || !*e) return;
    watch_base = m->base; watch_off = strtoull(e, NULL, 0);
    pthread_t th; pthread_create(&th, NULL, watch_got_thread, NULL); pthread_detach(th);
}

/* Diagnostic (Mac): TOTK_TRAP_AT=<main offset> writes brk #0 there; the crash handler (runtime/loader.c, SIGTRAP) then prints
   the registers and the call chain at that moment, plus what TOTK_CRASH_MEM / TOTK_CRASH_HEAPFIND / TOTK_CRASH_HEAPWALK ask for,
   and exits: "stop here and show me the state" without a debugger. */
static void patch_trap(Module *m) {
    const char *e = getenv("TOTK_TRAP_AT");
    if (CODE_PATCHED_AT_BUILD || !e || !*e) return;
    uint64_t off = strtoull(e, NULL, 0);
    if (off & 3 || off + 4 > m->text_end) runtime_fail("TOTK_TRAP_AT must be a 4-byte aligned offset in main's text");
    uint32_t brk = 0xd4200000, was;
    memcpy(&was, m->base + off, 4);
    memcpy(m->base + off, &brk, 4);
    fprintf(stderr, "[totk] TOTK_TRAP_AT: brk at main+%#llx (was %08x); the game stops there with a register dump\n", (unsigned long long)off, was);
}

/* Diagnostic (Mac, any-game): TOTK_ANYGAME_POKE=<off>:<expected word>:<new word>[,...] replaces single instructions in main's text,
   only where the expected word is found (for example a game's own command-line switch: main+0x1926650 "bl option(nosound)" -> mov w0,#1). */
static void patch_any_game_poke(Module *m) {
    const char *e = getenv("TOTK_ANYGAME_POKE");
    if (CODE_PATCHED_AT_BUILD || !e || !*e) return;
    char buf[1024]; snprintf(buf, sizeof buf, "%s", e);
    for (char *t = strtok(buf, ","); t; t = strtok(NULL, ",")) {
        unsigned long long off = 0; unsigned want = 0, word = 0, was = 0;
        if (sscanf(t, "%llx:%x:%x", &off, &want, &word) != 3 || off & 3 || off + 4 > m->text_end) runtime_fail("TOTK_ANYGAME_POKE=<hex off>:<hex expected>:<hex new>[,...]");
        memcpy(&was, m->base + off, 4);
        if (was != want) { fprintf(stderr, "[totk] ANYGAME_POKE main+%#llx: found %08x, expected %08x: not written\n", off, was, want); continue; }
        memcpy(m->base + off, &word, 4);
        fprintf(stderr, "[totk] ANYGAME_POKE main+%#llx: %08x -> %08x\n", off, was, word);
    }
}

static void check_site(const Module *m, const GamePatch *p) {
    if (p->offset + 4 > m->text_end) runtime_fail("60 FPS patch site outside the main text segment");
    uint32_t word;
    memcpy(&word, m->base + p->offset, sizeof word);
    if (word != p->original) {
        fprintf(stderr, "[totk] 60 FPS patch main+%#llx: found %08x, expected %08x (%s)\n",
                (unsigned long long)p->offset, word, p->original, p->what);
        runtime_fail("60 FPS patch: main does not match the selected game version");
    }
}

/* TOTK_PCHTXT=<file>: an emulator ExeFS patch for main in pchtxt form, as community mods ship them (for example
   TOTK-Ultrawide's aspect-ratio patch), for trying them here. Mac only: the phone's code is patched at build. Its
   @nsobid must be main's build id, read from the extracted ExeFS (extracted/<version>/exefs/main at 0x40); the lines
   after @enabled are "<main address> <bytes>", @disabled switches the lines that follow off again (a section the author
   keeps without applying it) and @stop ends the file. "@flag offset_shift 0x100" must come before the first patch line:
   it says the addresses leave out the NSO header only the IPS form counts, which is how they are applied here; a file
   without it, or with another shift, would land 0x100 bytes off and stops the start. "@flag print_values" (a display
   option of the patching tools) is accepted, any other flag stops the start. The same reading as the build's --mod
   (scripts/mod_exefs.py). It is applied before this runtime's own patches, whose checks of the original words then
   refuse a file that overlaps them. */
static void patch_pchtxt(Module *m) {
    const char *path = getenv("TOTK_PCHTXT");
    if (!path || !*path) return;
    FILE *f = fopen(path, "r");
    if (!f) runtime_fail("TOTK_PCHTXT: cannot open the file");
    char nso[256], want[41] = {0}; uint8_t id[20];
    snprintf(nso, sizeof nso, "extracted/%s/exefs/main", TOTK_GAME_DIR);
    FILE *n = fopen(nso, "rb");
    if (!n || fseek(n, 0x40, SEEK_SET) || fread(id, 1, sizeof id, n) != sizeof id) runtime_fail("TOTK_PCHTXT: cannot read main's build id from extracted/<version>/exefs/main");
    fclose(n);
    for (int i = 0; i < 20; i++) snprintf(want + 2 * i, 3, "%02X", id[i]);
    char line[1024]; int enabled = 0, matched = 0, shifted = 0; unsigned count = 0, bytes = 0;
    while (fgets(line, sizeof line, f)) {
        if (!strncmp(line, "@nsobid-", 8)) {
            if (strncasecmp(line + 8, want, 40)) runtime_fail("TOTK_PCHTXT is for another build of main");
            matched = 1; continue;
        }
        if (!strncmp(line, "@enabled", 8)) { enabled = 1; continue; }
        if (!strncmp(line, "@disabled", 9)) { enabled = 0; continue; }
        if (!strncmp(line, "@flag", 5)) {
            char name[64] = "", value[64] = "";
            sscanf(line + 5, "%63s %63s", name, value);
            if (!strcmp(name, "print_values")) continue;
            if (strcmp(name, "offset_shift")) runtime_fail("TOTK_PCHTXT: only @flag offset_shift 0x100 and print_values are supported");
            if (strtoull(value, NULL, 16) != 0x100) runtime_fail("TOTK_PCHTXT: @flag offset_shift must be 0x100 (the addresses are main addresses)");
            shifted = 1; continue;
        }
        if (!strncmp(line, "@stop", 5)) break;
        unsigned long long at; char hex[512];
        if (!enabled || line[0] == '@' || sscanf(line, "%llx %511s", &at, hex) != 2) continue;
        size_t len = strlen(hex);
        if (!matched) runtime_fail("TOTK_PCHTXT: patches before its @nsobid line");
        if (!shifted) runtime_fail("TOTK_PCHTXT: no @flag offset_shift 0x100 before the first patch line");
        if (len % 2 || at + len / 2 > m->file_size) runtime_fail("TOTK_PCHTXT: a patch line is malformed or outside main");
        for (size_t i = 0; i < len / 2; i++) { unsigned v; sscanf(hex + 2 * i, "%2x", &v); m->base[at + i] = (uint8_t)v; }
        count++; bytes += (unsigned)(len / 2);
    }
    fclose(f);
    if (!matched) runtime_fail("TOTK_PCHTXT has no @nsobid line");
    fprintf(stderr, "[totk] TOTK_PCHTXT %s: %u patches, %u bytes in main (build id %s)\n", path, count, bytes, want);
}

/* High frame rates (#61, sky-island trampolines): main+0xce3fec (1.0.0) compares X+0x28 with 100 and, when greater,
   scales the velocity Link takes over from the ground body by 0.1. X is the game's time object ([GOT]+0xc8; X+0x38 the
   30 Hz ratio, X+0x28 = 30 / (ratio * time scale)); at the shipping 30 Hz the check means "time slowed below 0.3", but
   above 100 FPS it fires with time running normally and the trampolines stop bouncing. A veneer in main's text padding
   (+128, after the 1.2.1 ultrawide veneers) compares X+0x28 * X+0x38 = 30 / time scale instead: the same value at 30 Hz,
   independent of the frame rate. Same code in all four versions (1.4.3: game_patches_v143.c). TOTK_HIGHFPS_FIX=0 keeps
   the original check (Mac). */
static void patch_slowmo_bounce(Module *m) {
    const char *e = getenv("TOTK_HIGHFPS_FIX");
    if (!CODE_PATCHED_AT_BUILD && e && !strcmp(e, "0")) return;
    const uint64_t site = GAME_ADDR(0xce3fec), stub = ((m->text_end + 15) & ~15ULL) + 128;
    if (stub + 20 > ((m->text_end + 15) & ~15ULL) + 0x400) runtime_fail("bounce veneer layout");
    static const uint32_t original[3] = {0xbd402900,   /* ldr s0, [x8, #0x28] */
                                         0x52a85908,   /* mov w8, #0x42c80000 (100.0) */
                                         0x1e270101};  /* fmov s1, w8 */
    if (!CODE_PATCHED_AT_BUILD) {
        for (unsigned i = 0; i < 3; i++) {
            uint32_t w; memcpy(&w, m->base + site + 4 * i, 4);
            if (w != original[i]) runtime_fail("bounce check: original instruction mismatch");
        }
        for (unsigned i = 0; i < 20; i++) if (m->base[stub + i]) runtime_fail("bounce veneer padding not empty");
    }
    const uint32_t veneer[5] = {0xbd402900,   /* ldr s0, [x8, #0x28]: X+0x28 */
                                0xbd403901,   /* ldr s1, [x8, #0x38]: the 30 Hz ratio (the next original instruction sets s1 again) */
                                0x1e210800,   /* fmul s0, s0, s1 */
                                0x52a85908,   /* mov w8, #0x42c80000: the original 100.0 */
                                branch_to(stub + 16, site + 8)};
    for (unsigned i = 0; i < 5; i++) put_word(m, stub + 4 * i, veneer[i], "bounce veneer");
    put_word(m, site, branch_to(site, stub), "bounce check");
    fprintf(stderr, "[totk] %s high-FPS fix: trampoline slow-motion check uses the time scale, veneer +%#llx\n",
            TOTK_GAME_VERSION, (unsigned long long)stub);
}

/* Mario + Rabbids (Snowdrop): null SSO / property nodes. Guard path walk; skip MC_Node copy when x2 is null. */
static void patch_any_game_mc_str_null(Module *m) {
    static const struct { uint64_t off; uint32_t want, put; const char *what; } sites[] = {
        {0xec5830, 0xb940092a, 0xb4001199, "mc_str: cbz x9 -> empty exit"},
        {0xec5834, 0x7100055f, 0xb940092a, "mc_str: ldr w10,[x9,#8]"},
        {0xec5838, 0x54000921, 0x7100055f, "mc_str: cmp w10,#1"},
        {0xec583c, 0xb4000169, 0x54000901, "mc_str: b.ne retargeted"},
    };
    unsigned applied = 0;
    for (size_t i = 0; i < sizeof sites / sizeof *sites; i++) {
        uint32_t have;
        memcpy(&have, m->base + sites[i].off, 4);
        if (have != sites[i].want) {
            fprintf(stderr, "[totk] EXPERIMENTAL: skip %s (main+%#llx have %08x want %08x)\n",
                    sites[i].what, (unsigned long long)sites[i].off, have, sites[i].want);
            continue;
        }
        put_word(m, sites[i].off, sites[i].put, sites[i].what);
        applied++;
    }
    /* Pad at text_end: MC_Node null-x2 skip, then SSO pointer check for non-0x1001 path. */
    const uint64_t pad0 = (m->text_end + 15) & ~15ULL;
    {
        const uint64_t site = 0xec510c;
        uint32_t have;
        memcpy(&have, m->base + site, 4);
        if (have == 0xaa0003e1u) {
            int pad_ok = 1;
            for (unsigned i = 0; i < 36; i++) if (m->base[pad0 + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xaa0003e1u,
                    0xb40000e2u,
                    0x120002c4u,
                    0x320003e5u,
                    0xaa1303e0u,
                    0xaa1503e3u,
                    0x94000000u | (((uint32_t)(((int64_t)0xec3a14 - (int64_t)(pad0 + 0x18)) >> 2)) & 0x3ffffffu),
                    0x14000000u | (((uint32_t)(((int64_t)0xec5124 - (int64_t)(pad0 + 0x1c)) >> 2)) & 0x3ffffffu),
                    0x14000000u | (((uint32_t)(((int64_t)0xec51e0 - (int64_t)(pad0 + 0x20)) >> 2)) & 0x3ffffffu),
                };
                for (unsigned i = 0; i < sizeof veneer / sizeof *veneer; i++)
                    put_word(m, pad0 + 4 * i, veneer[i], "mc_node null veneer");
                put_word(m, site, branch_to(site, pad0), "mc_node null site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: MC_Node null-x2 veneer at main+%#llx\n", (unsigned long long)pad0);
            }
        }
    }
    {
        uint32_t w5848;
        memcpy(&w5848, m->base + 0xec5848, 4);
        if (w5848 == 0xf94012eau) {
            const uint64_t stub = pad0 + 0x40;
            int pad_ok = 1;
            for (unsigned i = 0; i < 32; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                /* Reject non-canonical [x23+0x20] (SSO inline chars) before deref. */
                const uint32_t veneer[] = {
                    0xf94012eau, /* ldr x10, [x23, #0x20] */
                    0xd340e948u, /* lsr x8, x10, #56 */
                    0xb5000000u | (5u << 5) | 8u,  /* cbnz x8, stub+0x1c */
                    0xb4000000u | (4u << 5) | 10u, /* cbz x10, stub+0x1c */
                    0xf9400149u, /* ldr x9, [x10] */
                    0xb4000000u | (2u << 5) | 9u,  /* cbz x9, stub+0x1c */
                    branch_to(stub + 0x18, 0xec5858),
                    branch_to(stub + 0x1c, 0xec6060),
                };
                for (unsigned i = 0; i < 8; i++) put_word(m, stub + 4 * i, veneer[i], "mc_str SSO veneer");
                put_word(m, 0xec5848, branch_to(0xec5848, stub), "mc_str SSO site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: MC_Str SSO-pointer veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* main+0xebdfd0: caller passes x0=null (mov xzr); guard before ldr [x20]. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0xebdff4, 4);
        if (w == 0xf9400288u) { /* ldr x8, [x20] */
            const uint64_t stub = pad0 + 0x80;
            int pad_ok = 1;
            for (unsigned i = 0; i < 28; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb40000b4u, /* cbz x20, stub+0x14 */
                    0xf9400288u, /* ldr x8, [x20] */
                    0xb4000068u, /* cbz x8, stub+0x14 */
                    0x9101c101u, /* add x1, x8, #0x70 */
                    branch_to(stub + 0x10, 0xebe008),
                    0x910003e1u, /* mov x1, sp */
                    branch_to(stub + 0x18, 0xebe008),
                };
                for (unsigned i = 0; i < 7; i++) put_word(m, stub + 4 * i, veneer[i], "null this veneer");
                put_word(m, 0xebdff4, branch_to(0xebdff4, stub), "null this site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: null-x0 this veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* Same SSO/[+0x20] deref at main+0xec6724 (x20 base); empty -> 0xec67e8. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0xec6724, 4);
        if (w == 0xf940128au) { /* ldr x10, [x20, #0x20] */
            const uint64_t stub = pad0 + 0xc0;
            int pad_ok = 1;
            for (unsigned i = 0; i < 32; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xf940128au,
                    0xd340e948u, /* lsr x8, x10, #56 */
                    0xb5000000u | (5u << 5) | 8u,
                    0xb4000000u | (4u << 5) | 10u,
                    0xf9400149u,
                    0xb4000000u | (2u << 5) | 9u,
                    branch_to(stub + 0x18, 0xec6734),
                    branch_to(stub + 0x1c, 0xec6a58), /* function epilogue — not 0xec67e8 (strlen NULL) */
                };
                for (unsigned i = 0; i < 8; i++) put_word(m, stub + 4 * i, veneer[i], "mc_str SSO2 veneer");
                put_word(m, 0xec6724, branch_to(0xec6724, stub), "mc_str SSO2 site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: MC_Str SSO veneer #2 at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* ldr x8,[x22]; ldrb w9,[x8,#0xf] — null [x22] SEGV. Skip past following bl. */
    {
        static const struct { uint64_t ldr_site, resume, skip; } sso_tags[] = {
            {0x57842c, 0x578438, 0x578450},
            {0x57a61c, 0x57a628, 0x57a640},
            {0x57c670, 0x57c67c, 0x57c694},
            {0x57e5bc, 0x57e5c8, 0x57e5e0},
            {0x580508, 0x580514, 0x58052c},
            {0x5826f8, 0x582704, 0x58271c},
        };
        for (size_t si = 0; si < sizeof sso_tags / sizeof *sso_tags; si++) {
            uint32_t w0, w1;
            memcpy(&w0, m->base + sso_tags[si].ldr_site, 4);
            memcpy(&w1, m->base + sso_tags[si].ldr_site + 4, 4);
            if (w0 != 0xf94002c8u || w1 != 0x39403d09u) continue;
            const uint64_t stub = pad0 + 0x100 + si * 0x20;
            int pad_ok = 1;
            for (unsigned i = 0; i < 28; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (!pad_ok) continue;
            const uint32_t veneer[] = {
                0xf94002c8u,
                0xb4000000u | (4u << 5) | 8u,
                0x39403d09u,
                0xf940010au,
                branch_to(stub + 0x10, sso_tags[si].resume),
                branch_to(stub + 0x14, sso_tags[si].skip),
            };
            for (unsigned i = 0; i < 6; i++) put_word(m, stub + 4 * i, veneer[i], "sso tag veneer");
            put_word(m, sso_tags[si].ldr_site, branch_to(sso_tags[si].ldr_site, stub), "sso tag site");
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: SSO tag null veneer #%zu at main+%#llx\n", si, (unsigned long long)stub);
        }
    }
    /* AuxWorldAudio ctor: manager ptr in GOT cell is null — skip to epilogue.
       (main+0xe64214 get-or-create SEGVs with a synthetic config; needs real boot context.) */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x75c028, 4);
        if (w == 0xf9400114u) { /* ldr x20, [x8] */
            const uint64_t stub = pad0 + 0x1c0;
            int pad_ok = 1;
            for (unsigned i = 0; i < 24; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xf9400114u, /* ldr x20, [x8] */
                    0xb4000000u | (3u << 5) | 20u, /* cbz x20, stub+0x10 */
                    0xf9400288u, /* ldr x8, [x20] */
                    branch_to(stub + 0xc, 0x75c030),
                    branch_to(stub + 0x10, 0x75c090),
                };
                for (unsigned i = 0; i < 5; i++) put_word(m, stub + 4 * i, veneer[i], "aux audio veneer");
                put_word(m, 0x75c028, branch_to(0x75c028, stub), "aux audio site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: AuxWorldAudio null-manager veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* Boot path main+0x1091bcc only calls AuxWorldAudio create (0x19264e0→0xe64214) when
       config[x19+0xfc] != 0; that byte stays 0 here so manager never appears and audren stays silent.
       NOP the cbz so create runs with the real world object in x0 ([x20,#0x230]). */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x1091c58, 4);
        if (w == 0x34000148u) { /* cbz w8, +0x28 → 0x1091c80 */
            put_word(m, 0x1091c58, 0xd503201fu, "force AuxWorldAudio create"); /* nop */
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: force AuxWorldAudio create (nop gate main+0x1091c58)\n");
        }
    }
    /* MGW_GameworkNX audio boot (main+0x1098344) creates the 0x5850 singleton then often
       early-outs to 0x1098c3c before 0x1091bcc (real AuxWorld via 0x19264e0). Redirect
       those exits to 0x1098c14. Do not force the mid-function cbz at 0x109845c — jumping
       there without the following setup SEGVs. */
    {
        uint32_t w;
        static const uint64_t skip_to_aux[] = {
            0x10984d8u, 0x10984f4u, 0x109850cu, 0x1098becu, 0x1098c10u,
        };
        for (size_t i = 0; i < sizeof skip_to_aux / sizeof *skip_to_aux; i++) {
            memcpy(&w, m->base + skip_to_aux[i], 4);
            uint32_t want = branch_to(skip_to_aux[i], 0x1098c3c);
            if (w != want) continue;
            put_word(m, skip_to_aux[i], branch_to(skip_to_aux[i], 0x1098c14), "audio boot → AuxWorld");
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: audio boot early-exit → AuxWorld at main+%#llx\n",
                    (unsigned long long)skip_to_aux[i]);
        }
    }
    /* After gate 0x110daa8: tbz w0,#0 → 0x1098c3c skips the entire audio middle path and
       AuxWorld when bit0 is clear (common once the type-6 singleton exists). Jumping
       straight to AuxWorld SEGVs (regs not ready); NOP so the middle path still runs and
       the existing early-exit→AuxWorld redirects can fire with valid x19/x20. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x1098428, 4);
        if (w == 0x360040a0u) { /* tbz w0, #0, 0x1098c3c */
            put_word(m, 0x1098428, 0xd503201fu, "nop gate skip");
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: nop audio gate tbz skip at main+0x1098428\n");
        }
    }
    /* Wrapper 0x19264e0: force audio_init full TOC path, crumb ebe508/ec4bac, NOP
       fail-tbzs through create. Tag bind still fails (juice body not instantiated) — fall
       through with crumbs so deferred AuxWorld create can still arm a manager. */
    {
        uint32_t w;
        /* Overwrite mutemusic..format hole with literal `moria/audio/audio_init.juice`
           and retarget the format ADRP/ADD (was %#2250 → %s/audio/...) to mutemusic. */
        {
            static const char full[] = "moria/audio/audio_init.juice";
            const uint64_t hole = 0x26c68ca; /* mutemusic */
            const uint64_t fmt_add = 0x19266e8; /* add x1, x1, #0x8d4 → format */
            memcpy(&w, m->base + fmt_add, 4);
            /* Expected: add x1, x1, #0x8d4  (page-rel to %s/audio/audio_init.juice) */
            if (w == 0x91235021u && !any_game_skip("audio_init full-path add")) {   /* the literal overlaps the format string: write it only with the redirect */
                memcpy(m->base + hole, full, sizeof full);
                /* mutemusic is 0x8ca in page; format was 0x8d4 */
                uint32_t imm12 = (uint32_t)(hole & 0xfff);
                put_word(m, fmt_add, 0x91000021u | (imm12 << 10), "audio_init full-path add");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: audio_init path → \"%s\"\n", full);
            }
        }
        /* Keep stock ec51fc on session+0x70 (document view). w2 stays 0: w2=1 skips
           instance registration (cbnz [session+0x4f5] in the juice parser). */
        memcpy(&w, m->base + 0x1926714, 4);
        if (w == 0x360025c0u) {
            /* Crumb ebe508 + document instance-count/flags after prepare.
               session x23; document at +0x70; count at +0x68; flags at +0x18. */
            const uint64_t stub = pad0 + 0x520;
            int pad_ok = 1;
            for (unsigned i = 0; i < 0x58; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                /* session+0x60 is the vector. vector[0] is the instance. Do not follow
                   its first field — that is the class source, not the name. */
                const uint32_t veneer[] = {
                    0xb81f8320u, /* stur w0, [x25, #-8] */
                    0xb9406ae8u, /* ldr w8, [x23, #0x68] count */
                    0xb81f0328u, /* stur w8, [x25, #-16] */
                    0xf94032e8u, /* ldr x8, [x23, #0x60] vector */
                    0xb40001a8u, /* cbz x8, done */
                    0xf9400108u, /* ldr x8, [x8] elem0 */
                    0xb4000168u, /* cbz x8, done */
                    0x39405d09u, /* ldrb w9, [x8, #0x17] */
                    0xb81ec329u, /* stur w9, [x25, #-20] */
                    0xf9400109u, /* ldr x9, [x8] */
                    0xf81b8329u, /* stur x9, [x25, #-72] */
                    0xf9400509u, /* ldr x9, [x8, #8] */
                    0xf81c0329u, /* stur x9, [x25, #-64] */
                    0xf9400909u, /* ldr x9, [x8, #0x10] */
                    0xf81c8329u, /* stur x9, [x25, #-56] */
                    0xf9400d09u, /* ldr x9, [x8, #0x18] */
                    0xf81d0329u, /* stur x9, [x25, #-48] */
                    branch_to(stub + 17 * 4, 0x1926718),
                };
                for (unsigned i = 0; i < 18; i++) put_word(m, stub + 4 * i, veneer[i], "ebe508 diag veneer");
                put_word(m, 0x1926714, branch_to(0x1926714, stub), "ebe508 diag site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: ebe508 diag + inst0 name chars\n");
            } else {
                put_word(m, 0x1926714, 0xb81f8320u, "ebe508 crumb");
                applied++;
            }
        }
        memcpy(&w, m->base + 0x1926740, 4);
        if (w == 0x36002400u) {
            put_word(m, 0x1926740, 0xb81f4320u, "ec4bac crumb"); /* stur w0, [x25, #-12] */
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: ec4bac result → [mgr-12]\n");
        }
        static const struct { uint64_t at; uint32_t want; } gates[] = {
            {0x1926854u, 0x36001aa0u},
            {0x1926878u, 0x36001940u},
        };
        for (size_t i = 0; i < sizeof gates / sizeof *gates; i++) {
            memcpy(&w, m->base + gates[i].at, 4);
            if (w != gates[i].want) continue;
            put_word(m, gates[i].at, 0xd503201fu, "nop AuxWorld fail");
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: nop AuxWorld fail-tbz at main+%#llx\n",
                    (unsigned long long)gates[i].at);
        }
        /* Keep the real setup call (vtable+0x18). It parses audio_runtime.juice and is
           the path that can attach the Bink player. The following tbz stays skipped so
           a failed return still continues into the bank loop. */
        memcpy(&w, m->base + 0x1926924, 4);
        if (w == 0x36001260u) {
            put_word(m, 0x1926924, 0xd503201fu, "nop post-create tbz");
            applied++;
        }
        /* Setup joins a path whose length is 0 and then reads index -1. Skip that
           byte and append the separator so the game's own Bink/audio init continues. */
        memcpy(&w, m->base + 0xe78b34, 4);
        if (w == 0x38684928u) {
            const uint64_t stub = pad0 + 0x60; /* 32 bytes free after the 8-insn veneer at pad0+0x40 */
            int pad_ok = 1;
            for (unsigned i = 0; i < 16; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb4000060u, /* cbz w0, stub+12 */
                    0x38684928u, /* ldrb w8, [x9, w8, uxtw] */
                    branch_to(stub + 8, 0xe78b38),
                    branch_to(stub + 12, 0xe78b40),
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "empty path");
                put_word(m, 0xe78b34, branch_to(0xe78b34, stub), "empty path site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: empty path join at main+%#llx\n",
                        (unsigned long long)stub);
            }
        }
        /* The config string at sp+0xfc8+0x10 is cleared and never filled, so setup
           joins an empty path and never opens the runtime juice. Point it at the
           archive path. The bytes replaced are only an assert filename. */
        memcpy(&w, m->base + 0x19265ac, 4);
        if (w == 0x97d85a38u) {
            const uint64_t stub = pad0 + 0x70;
            const uint64_t lit = 0x26669bc;
            int pad_ok = 1;
            for (unsigned i = 0; i < 16; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                static const char path[] = "moria/sdf/nx";
                memcpy(m->base + lit, path, sizeof path);
                const uint32_t veneer[] = {
                    adrp_reg(1, (uintptr_t)m->base + stub, (uintptr_t)m->base + lit),
                    0x9126f021u, /* add x1, x1, #0x9bc */
                    branch_to(stub + 8, 0xf3d0b8) | 0x80000000u, /* bl string assign */
                    branch_to(stub + 12, 0x19265b0),
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "runtime juice path");
                put_word(m, 0x19265ac, branch_to(0x19265ac, stub) | 0x80000000u, "runtime juice site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: audio runtime path → \"%s\"\n", path);
            }
        }
        /* The short manager never stores a player. The full one does, at main+0xe69938,
           and it now receives the archive path above instead of an empty string. */
        memcpy(&w, m->base + 0x1926664, 4);
        if (w == 0x39028308u) {
            put_word(m, 0x1926664, 0x3902831fu, "full audio manager");
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: full audio manager (creates the player)\n");
        }
        /* The player is created only when this allocator says "just initialised" (1).
           The Wwise thread initialises it first and the same call then returns 2,
           which the game treats as failure and leaves the player empty. 1 and 2
           both mean the pool exists. */
        memcpy(&w, m->base + 0xe696b0, 4);
        if (w == 0x7100041fu) {
            uint32_t br;
            memcpy(&br, m->base + 0xe696b4, 4);
            if (br == 0x540025a1u) {
                put_word(m, 0xe696b0, 0x7100081fu, "player gate cmp");
                put_word(m, 0xe696b4, 0x540025a8u, "player gate branch");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: player init accepts an already-ready allocator\n");
            }
        }
        /* The built path is "moria//NX/". The image's only directory is moria/sdf/nx.
           This tail replaces the path instead of appending "NX/". */
        memcpy(&w, m->base + 0xe78cbc, 4);
        if (w == 0x91236508u) {
            uint32_t br;
            memcpy(&br, m->base + 0xe78cc8, 4);
            if (br == 0x140312a1u) {
                put_word(m, 0xe78cbc, 0x9126f108u, "sdf path add");
                put_word(m, 0xe78cc8, 0x140310fcu, "sdf path assign");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: sound path → \"moria/sdf/nx\"\n");
            }
        }
    }
    /* Startup deref: caller passes a null object and the callee loads [obj+0x28].
       Return before the push when x0 is null so boot can continue. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x11c1fbc, 4);
        if (w == 0xa9bf7bfdu) {
            const uint64_t stub = pad0 + 0x568;
            int pad_ok = 1;
            for (unsigned i = 0; i < 16; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb4000060u, /* cbz x0, stub+12 */
                    0xa9bf7bfdu, /* stp x29, x30, [sp, #-0x10]! */
                    branch_to(stub + 8, 0x11c1fc0),
                    0xd65f03c0u, /* ret */
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "null obj+0x28");
                put_word(m, 0x11c1fbc, branch_to(0x11c1fbc, stub), "null obj+0x28 site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: null object +0x28 at main+%#llx\n",
                        (unsigned long long)stub);
            }
        }
    }
    /* Same startup pattern one function later: 0x152e528 calls 0x11cc1ec with a
       null lookup, and the prologue loads [x0,#0x38]. Write a null result and return. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x11cc1ec, 4);
        if (w == 0xa9bf7bfdu) {
            const uint64_t stub = pad0 + 0x59c; /* 20 bytes; next veneer starts at pad0+0x5c0 */
            int pad_ok = 1;
            for (unsigned i = 0; i < 20; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                /* x8 is the caller's result slot. A bare ret leaves it uninitialized and the
                   caller then refcounts whatever bits were on the stack. */
                const uint32_t veneer[] = {
                    0xb4000060u, /* cbz x0, stub+12 */
                    0xa9bf7bfdu, /* stp x29, x30, [sp, #-0x10]! */
                    branch_to(stub + 8, 0x11cc1f0),
                    0xf900011fu, /* str xzr, [x8] */
                    0xd65f03c0u, /* ret */
                };
                for (unsigned i = 0; i < 5; i++) put_word(m, stub + 4 * i, veneer[i], "null obj+0x38");
                put_word(m, 0x11cc1ec, branch_to(0x11cc1ec, stub), "null obj+0x38 site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: null object +0x38 at main+%#llx\n",
                        (unsigned long long)stub);
            }
        }
    }
    /* The refcount slot at 0x152de58 is sometimes still null. The function's own
       empty-result path is at 0x152de94. The follow-up then calls 0x11576d0 with
       a null object and adds 0x50; return before that push. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x152de5c, 4);
        if (w == 0xf9400909u) {
            const uint64_t stub = pad0 + 0x5b0;
            int pad_ok = 1;
            for (unsigned i = 0; i < 16; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb4000068u, /* cbz x8, stub+12 */
                    0xf9400909u, /* ldr x9, [x8, #0x10] */
                    branch_to(stub + 8, 0x152de60),
                    branch_to(stub + 12, 0x152de94),
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "null ref");
                put_word(m, 0x152de5c, branch_to(0x152de5c, stub), "null ref site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: null refcount slot at main+%#llx\n",
                        (unsigned long long)stub);
            }
        }
        memcpy(&w, m->base + 0x11576d0, 4);
        if (w == 0xa9bf7bfdu) {
            const uint64_t stub = pad0 + 0x9c; /* 16 bytes after the 28-byte veneer at pad0+0x80 */
            int pad_ok = 1;
            for (unsigned i = 0; i < 16; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb4000060u, /* cbz x0, stub+12 */
                    0xa9bf7bfdu, /* stp x29, x30, [sp, #-0x10]! */
                    branch_to(stub + 8, 0x11576d4),
                    0xd65f03c0u, /* ret */
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "null +0x50");
                put_word(m, 0x11576d0, branch_to(0x11576d0, stub), "null +0x50 site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: null object +0x50 at main+%#llx\n",
                        (unsigned long long)stub);
            }
        }
        memcpy(&w, m->base + 0x11f7c8c, 4);
        if (w == 0xa9bf7bfdu) {
            const uint64_t stub = pad0 + 0xac; /* 16 bytes between the +0x50 veneer and pad0+0xc0 */
            int pad_ok = 1;
            for (unsigned i = 0; i < 16; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb4000060u, /* cbz x0, stub+12 */
                    0xa9bf7bfdu,
                    branch_to(stub + 8, 0x11f7c90),
                    0xd65f03c0u,
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "null +0x48");
                put_word(m, 0x11f7c8c, branch_to(0x11f7c8c, stub), "null +0x48 site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: null object +0x48 at main+%#llx\n",
                        (unsigned long long)stub);
            }
        }
    }
    /* Core_GameActionEnum: [x20+0x48] is null and the index is 0x7fffffff.
       A zero flag skips the follow-up call and returns. */
    {
        uint32_t a, b, c;
        memcpy(&a, m->base + 0x760208, 4);
        memcpy(&b, m->base + 0x76020c, 4);
        memcpy(&c, m->base + 0x760210, 4);
        if (a == 0xf9402688u && b == 0xb98013e9u && c == 0x38696915u) {
            const uint64_t stub = pad0 + 0x580;
            int pad_ok = 1;
            for (unsigned i = 0; i < 28; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xf9402688u, /* ldr x8, [x20, #0x48] */
                    0xb4000088u, /* cbz x8, zero */
                    0xb98013e9u, /* ldrsw x9, [sp, #0x10] */
                    0x38696915u, /* ldrb w21, [x8, x9] */
                    branch_to(stub + 16, 0x760214),
                    0x52800015u, /* mov w21, wzr */
                    branch_to(stub + 24, 0x760214),
                };
                for (unsigned i = 0; i < 7; i++) put_word(m, stub + 4 * i, veneer[i], "gameaction null");
                put_word(m, 0x760208, branch_to(0x760208, stub), "gameaction site");
                applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: Core_GameActionEnum null base at main+%#llx\n",
                    (unsigned long long)stub);
            }
        }
    }
    /* Juice "Unknown type %s" (bl at 0xebf9d0, x3 = type name). The old stub sat at
       pad0+0x700, past the zero cave, so it never installed and the counter stayed 0.
       Four instructions fit in the 16 bytes after the UI-apply veneers (pad0+0x6c4):
       store the type-name pointer at main+0x330df28, then tail-call the logger.
       x25 is a parser local on this path, so the address is absolute. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0xebf9d0, 4);
        if ((w & 0xfc000000u) == 0x94000000u) {
            const uint64_t stub = pad0 + 0x6c4;
            int pad_ok = 1;
            for (unsigned i = 0; i < 16; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                /* x25 is a parser local here, not the AuxWorld cell. Park the name at a fixed BSS slot. */
                const uint32_t veneer[] = {
                    adrp_reg(16, (uintptr_t)m->base + stub, (uintptr_t)m->base + 0x330df28),
                    0x913ca210u, /* add x16, x16, #0xf28 */
                    0xf9000203u, /* str x3, [x16] */
                    branch_to(stub + 12, 0xf3d8b4),
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "unknown-type veneer");
                put_word(m, 0xebf9d0, branch_to(0xebf9d0, stub) | 0x80000000u, "unknown-type site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: juice unknown-type name at main+%#llx\n", (unsigned long long)stub);
            } else {
                fprintf(stderr, "[totk] EXPERIMENTAL: juice unknown-type pad busy at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* UI Mask→alpha ctor: null Mask — free the fresh alloc and store null (not a raw object). */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x40c050, 4);
        if (w == 0x940002feu) { /* bl 0x40cc48 */
            const uint64_t stub = pad0 + 0x1e0;
            int pad_ok = 1;
            for (unsigned i = 0; i < 32; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb4000000u | (3u << 5) | 20u, /* cbz x20, stub+0xc */
                    branch_to(stub + 4, 0x40cc48) | 0x80000000u, /* bl 0x40cc48 */
                    branch_to(stub + 8, 0x40c054),
                    0xaa1703e0u, /* mov x0, x23 */
                    branch_to(stub + 0x10, 0xf0ecc4) | 0x80000000u, /* bl free */
                    0xaa1f03f7u, /* mov x23, xzr */
                    branch_to(stub + 0x18, 0x40c054),
                };
                for (unsigned i = 0; i < 7; i++) put_word(m, stub + 4 * i, veneer[i], "ui mask veneer");
                put_word(m, 0x40c050, branch_to(0x40c050, stub), "ui mask site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: UI Mask null veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* Post-ssl UI path: [x19,#40] member null → skip copy/replace. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x48d9e4, 4);
        if (w == 0xf9401668u) { /* ldr x8, [x19, #40] */
            const uint64_t stub = pad0 + 0x200;
            int pad_ok = 1;
            for (unsigned i = 0; i < 28; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xf9401668u, /* ldr x8, [x19, #40] */
                    0xb4000000u | (4u << 5) | 8u, /* cbz x8, stub+0x14 */
                    0xf9403e60u, /* ldr x0, [x19, #120] */
                    0xf9400114u, /* ldr x20, [x8] */
                    branch_to(stub + 0x10, 0x48d9f0),
                    0xaa1f03f4u, /* mov x20, xzr */
                    branch_to(stub + 0x18, 0x48da28),
                };
                for (unsigned i = 0; i < 7; i++) put_word(m, stub + 4 * i, veneer[i], "post-ssl null veneer");
                put_word(m, 0x48d9e4, branch_to(0x48d9e4, stub), "post-ssl null site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: post-ssl null-member veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* BootStrap/MainMenu: GOT singleton null — skip str w8,[x9,#0x178]. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x483a6c, 4);
        if (w == 0xf9400129u) { /* ldr x9, [x9] */
            const uint64_t stub = pad0 + 0x220;
            int pad_ok = 1;
            for (unsigned i = 0; i < 28; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xf9400129u,
                    0xb4000000u | (3u << 5) | 9u,
                    0x52800500u,
                    0xb9017928u,
                    branch_to(stub + 0x10, 0x483a78),
                    0x52800500u,
                    branch_to(stub + 0x18, 0x483a78),
                };
                for (unsigned i = 0; i < 7; i++) put_word(m, stub + 4 * i, veneer[i], "bootstrap null veneer");
                put_word(m, 0x483a6c, branch_to(0x483a6c, stub), "bootstrap null site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: BootStrap null-singleton veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* UI float path: x19 null — skip whole body to epilogue (loads #0xbc/#0xc0). */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x40c21c, 4);
        if (w == 0x3942f268u) { /* ldrb w8, [x19, #0xbc] */
            const uint64_t stub = pad0 + 0x640;
            int pad_ok = 1;
            for (unsigned i = 0; i < 20; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb4000000u | (3u << 5) | 19u, /* cbz x19, stub+0xc */
                    0x3942f268u,
                    branch_to(stub + 8, 0x40c220),
                    branch_to(stub + 0xc, 0x40c420), /* epilogue */
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "ui bc null veneer");
                put_word(m, 0x40c21c, branch_to(0x40c21c, stub), "ui bc null site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: UI #0xbc null veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* scene/UI apply siblings: ldr x0,[x0]; b+4 — null this or [this] → ret. */
    {
        static const uint64_t apply_sites[] = { 0x40c524, 0x40c65c, 0x40c764, 0x40c888, 0x40cac4 };
        uint64_t stub = pad0 + 0x660;
        unsigned n = 0;
        for (size_t si = 0; si < sizeof apply_sites / sizeof *apply_sites; si++) {
            const uint64_t site = apply_sites[si];
            uint32_t w0, w1;
            memcpy(&w0, m->base + site, 4);
            memcpy(&w1, m->base + site + 4, 4);
            if (w0 != 0xf9400000u || w1 != 0x14000001u) continue;
            int pad_ok = 1;
            for (unsigned i = 0; i < 20; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (!pad_ok) break;
            const uint32_t veneer[] = {
                0xb4000000u | (4u << 5) | 0u,
                0xf9400000u,
                0xb4000000u | (2u << 5) | 0u,
                branch_to(stub + 0xc, site + 8),
                0xd65f03c0u,
            };
            for (unsigned i = 0; i < 5; i++) put_word(m, stub + 4 * i, veneer[i], "ui apply null veneer");
            put_word(m, site, branch_to(site, stub), "ui apply null site");
            stub += 0x14;
            n++;
            applied++;
        }
        if (n)
            fprintf(stderr, "[totk] EXPERIMENTAL: UI apply null veneers x%u\n", n);
    }
    /* Char lookup: ldr x8,[xN,#72] … ldrb wT,[x8,x9] with null base + index 0x7fffffff. */
    {
        uint64_t stub = pad0 + 0x2a0;
        unsigned n = 0;
        for (uint64_t a = 0; a + 32 < m->text_end; a += 4) {
            uint32_t w;
            memcpy(&w, m->base + a, 4);
            if (((w >> 22) & 0x3ff) != 0x3e5 || (w & 0x1f) != 8 || ((w >> 10) & 0xfff) != 9)
                continue; /* not ldr x8, [xN, #72] */
            for (unsigned k = 1; k < 8; k++) {
                uint32_t w2;
                memcpy(&w2, m->base + a + 4 * k, 4);
                if ((w2 & 0xffe00c00u) != 0x38600800u || ((w2 >> 5) & 0x1f) != 8 || ((w2 >> 16) & 0x1f) != 9)
                    continue;
                const uint64_t ldrb = a + 4 * k;
                const unsigned wt = w2 & 0x1f;
                int pad_ok = 1;
                for (unsigned i = 0; i < 20; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
                if (!pad_ok) break;
                const uint32_t veneer[] = {
                    0xb4000000u | (3u << 5) | 8u,
                    w2,
                    branch_to(stub + 8, ldrb + 4),
                    0x2a1f03e0u | wt, /* mov wT, wzr */
                    branch_to(stub + 0x10, ldrb + 4),
                };
                for (unsigned i = 0; i < 5; i++) put_word(m, stub + 4 * i, veneer[i], "strbase veneer");
                put_word(m, ldrb, branch_to(ldrb, stub), "strbase site");
                stub += 0x14;
                n++;
                applied++;
                break;
            }
            if (n >= 40) break; /* leave pad0+0x5c0..0x610 for post-bl + GOT#808 */
        }
        if (n)
            fprintf(stderr, "[totk] EXPERIMENTAL: null string-base veneers x%u (pad through main+%#llx)\n",
                    n, (unsigned long long)stub);
    }
    /* After bl 0x48dd44: x0 null → skip stp/vcall that SEGV. */
    {
        /* skip = epilogue (ldp/add sp), not bare ret — bare ret corrupts SP and soft-locks. */
        static const struct { uint64_t site, resume, skip; uint32_t expect; } g[] = {
            { 0x486a20, 0x486a24, 0x487620, 0xad478400u }, /* same fn as GOT#808 sib — full epi */
            { 0x776c18, 0x776c1c, 0x776c58, 0xf9400008u }, /* ldp; ldr x19,[sp],#0x20; ret */
            { 0x77785c, 0x777860, 0x77789c, 0xf9400008u }, /* same pattern, sibling of 0x776c18 */
        };
        uint64_t stub = pad0 + 0x5c0;
        for (size_t i = 0; i < sizeof g / sizeof *g; i++) {
            uint32_t w;
            memcpy(&w, m->base + g[i].site, 4);
            if (w != g[i].expect) continue;
            int pad_ok = 1;
            for (unsigned j = 0; j < 16; j++) if (m->base[stub + j]) { pad_ok = 0; break; }
            if (!pad_ok) break;
            const uint32_t veneer[] = {
                0xb4000000u | (3u << 5) | 0u, /* cbz x0, stub+0xc */
                g[i].expect,
                branch_to(stub + 8, g[i].resume),
                branch_to(stub + 0xc, g[i].skip),
            };
            for (unsigned j = 0; j < 4; j++) put_word(m, stub + 4 * j, veneer[j], "post-bl null veneer");
            put_word(m, g[i].site, branch_to(g[i].site, stub), "post-bl null site");
            stub += 0x10;
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: post-bl null-x0 veneer site main+%#llx\n",
                    (unsigned long long)g[i].site);
        }
    }
    /* GOT#808 sibling: ldr x20,[x21] then ldr x8,[x20] — skip to epilogue if x20 null. */
    {
        /* skip = full epilogue at 0x487620 (ldp×2, add sp, ret), not ret-only 0x48762c. */
        const uint64_t site = 0x487534, resume = 0x487538, skip = 0x487620;
        const uint32_t expect = 0xf94002b4u; /* ldr x20,[x21] */
        uint64_t stub = pad0 + 0x5f0; /* after 3× post-bl @0x5c0 */
        uint32_t w;
        memcpy(&w, m->base + site, 4);
        if (w == expect) {
            int pad_ok = 1;
            for (unsigned j = 0; j < 16; j++) if (m->base[stub + j]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    expect,
                    0xb4000000u | (2u << 5) | 20u, /* cbz x20, stub+0xc (from stub+4) */
                    branch_to(stub + 8, resume),
                    branch_to(stub + 0xc, skip),
                };
                for (unsigned j = 0; j < 4; j++) put_word(m, stub + 4 * j, veneer[j], "GOT808-sib veneer");
                put_word(m, site, branch_to(site, stub), "GOT808-sib site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: GOT#808 sibling null veneer site main+%#llx\n",
                        (unsigned long long)site);
            }
        }
    }
    /* Soft mesh helper: x1/x21 null — skip body (ldr [x21,#32] at entry). */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x6d6544, 4);
        if (w == 0xf94012a8u) { /* ldr x8, [x21, #32] */
            const uint64_t stub = pad0 + 0x610; /* hole before mergedmeshes @0x620 */
            int pad_ok = 1;
            for (unsigned i = 0; i < 16; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb4000000u | (3u << 5) | 21u, /* cbz x21, stub+0xc */
                    0xf94012a8u,
                    branch_to(stub + 8, 0x6d6548),
                    branch_to(stub + 0xc, 0x6d6798),
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "mesh x21 veneer");
                put_word(m, 0x6d6544, branch_to(0x6d6544, stub), "mesh x21 site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: null-x21 mesh veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* mergedmeshes: [x19,#736] null — skip to epilogue (continue still hits [x22]->+32 at 0x6d4cdc). */
    {
        uint32_t w;
        memcpy(&w, m->base + 0x6d4c4c, 4);
        if (w == 0xf9417268u) {
            const uint64_t stub = pad0 + 0x620;
            int pad_ok = 1;
            for (unsigned i = 0; i < 24; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xf9417268u,
                    0xb4000000u | (3u << 5) | 8u,
                    0xf9401117u,
                    branch_to(stub + 0xc, 0x6d4c54),
                    0xaa1f03f7u,
                    branch_to(stub + 0x14, 0x6d4d1c),
                };
                for (unsigned i = 0; i < 6; i++) put_word(m, stub + 4 * i, veneer[i], "mergedmeshes veneer");
                put_word(m, 0x6d4c4c, branch_to(0x6d4c4c, stub), "mergedmeshes site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: mergedmeshes null veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* GOT#808: null singleton → skip to safe path (two hot sites). */
    {
        static const struct { uint64_t site, nonnull_resume, null_skip; } got808[] = {
            { 0x77a4a8, 0x77a4b0, 0x77a734 },
            { 0x94b258, 0x94b260, 0x94b3f4 },
        };
        uint64_t stub = pad0 + 0x240; /* hole left after moving UI-apply veneers */
        for (size_t i = 0; i < sizeof got808 / sizeof *got808; i++) {
            uint32_t w;
            memcpy(&w, m->base + got808[i].site, 4);
            if (w != 0xf9400114u) continue; /* ldr x20, [x8] */
            int pad_ok = 1;
            for (unsigned j = 0; j < 20; j++) if (m->base[stub + j]) { pad_ok = 0; break; }
            if (!pad_ok) break;
            const uint32_t veneer[] = {
                0xf9400114u, /* ldr x20, [x8] */
                0xb4000000u | (3u << 5) | 20u,
                0xf9400288u, /* ldr x8, [x20] */
                branch_to(stub + 0xc, got808[i].nonnull_resume),
                branch_to(stub + 0x10, got808[i].null_skip),
            };
            for (unsigned j = 0; j < 5; j++) put_word(m, stub + 4 * j, veneer[j], "got808 null veneer");
            put_word(m, got808[i].site, branch_to(got808[i].site, stub), "got808 null site");
            stub += 0x14;
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: GOT#808 null veneer site main+%#llx\n",
                    (unsigned long long)got808[i].site);
        }
    }
    /* MC_Str tag on x1: non-pointer (e.g. 0x10) → return x19 via inlined epilogue. */
    {
        uint32_t w;
        memcpy(&w, m->base + 0xf3cecc, 4);
        if (w == 0x39403c28u) { /* ldrb w8, [x1, #0xf] */
            const uint64_t stub = pad0 + 0x268; /* through 0x28c; mergedmeshes slot sacrificed */
            int pad_ok = 1;
            for (unsigned i = 0; i < 40; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xf13ffc3fu, /* cmp x1, #0xfff */
                    0x54000089u, /* b.ls stub+0x10 */
                    0x39403c28u, /* ldrb w8, [x1, #0xf] */
                    branch_to(stub + 0xc, 0xf3ced0),
                    0xaa1303e0u, /* mov x0, x19 */
                    0xa9427bfdu, /* ldp x29, x30, [sp, #0x20] */
                    0xa9414ff4u, /* ldp x20, x19, [sp, #0x10] */
                    0xf84307f5u, /* ldr x21, [sp], #0x30 */
                    0xd65f03c0u, /* ret */
                };
                for (unsigned i = 0; i < 9; i++) put_word(m, stub + 4 * i, veneer[i], "mcstr x1 veneer");
                put_word(m, 0xf3cecc, branch_to(0xf3cecc, stub), "mcstr x1 site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: MC_Str x1-tag veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* Scene path: x24 from [x23,#64]/[x26,#16] null — skip to epilogue (sibling b @0xd673d8). */
    {
        uint32_t w;
        memcpy(&w, m->base + 0xd67404, 4);
        if (w == 0xf9401308u) { /* ldr x8, [x24, #32] */
            const uint64_t stub = pad0 + 0x28c; /* hole between MC_Str x1 and string-base veneers */
            int pad_ok = 1;
            for (unsigned i = 0; i < 16; i++) if (m->base[stub + i]) { pad_ok = 0; break; }
            if (pad_ok) {
                const uint32_t veneer[] = {
                    0xb4000000u | (3u << 5) | 24u, /* cbz x24, stub+0xc */
                    0xf9401308u,
                    branch_to(stub + 8, 0xd67408),
                    branch_to(stub + 0xc, 0xd67544),
                };
                for (unsigned i = 0; i < 4; i++) put_word(m, stub + 4 * i, veneer[i], "x24 null veneer");
                put_word(m, 0xd67404, branch_to(0xd67404, stub), "x24 null site");
                applied++;
                fprintf(stderr, "[totk] EXPERIMENTAL: null-x24 veneer at main+%#llx\n", (unsigned long long)stub);
            }
        }
    }
    /* strb into guest RO alias @0x200000000 — nop (SIGBUS). */
    {
        uint32_t w;
        memcpy(&w, m->base + 0xea25b8, 4);
        if (w == 0x38286ab3u) { /* strb w19, [x21, x8] */
            put_word(m, 0xea25b8, 0xd503201fu, "ro strb nop");
            applied++;
            fprintf(stderr, "[totk] EXPERIMENTAL: nop RO strb at main+0xea25b8\n");
        }
    }
    fprintf(stderr, "[totk] EXPERIMENTAL: patched %u Snowdrop null guards (Mario)\n", applied);
}

/* Experimental native mouse backend for Mario 1.9.0. Feed Snowdrop's existing
   UI pointer state before its own widget hit test; never press Npad buttons. */
static uint8_t *mario_mouse_base;
static int mario_mouse_device_enabled;
static int mario_pc_keyboard_enabled;
static uint8_t *mario_native_keyboard,*mario_native_mouse;
static RuntimePointerState mario_mouse_frame;
typedef struct MarioInputDelivery {
 uint8_t *event;int delivered;struct MarioInputDelivery *previous;
} MarioInputDelivery;
static _Thread_local MarioInputDelivery *mario_input_delivery;
static int mario_pc_route_enabled;
static void mario_keyboard_event_trace(uint8_t *manager,uint8_t *event){
 static unsigned calls;
 uint32_t type=*(uint32_t *)(event+0xc);
 MarioInputDelivery delivery={event,0,mario_input_delivery};mario_input_delivery=&delivery;
 uint8_t *target=*(uint8_t **)(manager+0x350);
 if(calls++<100)fprintf(stderr,"[mario-input] native event %x key/channel=%u modifiers=%u focus mouse=%p keyboard=%p/%p gamepad=%p\n",type,*(uint32_t *)(event+0x30),*(uint32_t *)(event+0x18),*(void **)(manager+0x320),*(void **)(manager+0x340),*(void **)(manager+0x348),target);
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0xfdd30c))(manager,event);
 /* Opt-in routing experiment: deliver the original keyboard event to the
    game's focused input receiver when the console keyboard path omits it.
    Preserve its own dispatch and bindings; never manufacture Npad presses. */
 target=*(uint8_t **)(manager+0x350);
 int result=*(int32_t *)(event+0x14);
 if(mario_pc_route_enabled&&target&&!result&&!delivery.delivered){
  fprintf(stderr,"[mario-input] route native event %x to focused game receiver\n",type);
  ((int(*)(uint8_t *,uint8_t *))(mario_mouse_base+0xfee4a0))(event,target);
 }
 mario_input_delivery=delivery.previous;
}
static void mario_pc_binding_parse(uint8_t *binding,uint8_t *node){
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0x2b9b8))(binding,node);
 if(!*(uint32_t *)(binding+0x18)&&!*(uint32_t *)(binding+0x20)){
  int scan=((int(*)(uint8_t *,const char *))(mario_mouse_base+0xec817c))(node,"myKeyScanCode");
  if(scan>0&&scan<240){
   memcpy(binding+0x24,&scan,4);
   fprintf(stderr,"[mario-input] restored PC binding scan %d\n",scan);
  }
 }
}
static void mario_keyboard_mapper_trace(uint8_t *mapper,uint8_t *event,int consumed){
 static unsigned calls;static int dumped;
 uint32_t type=*(uint32_t *)(event+0xc);
 for(MarioInputDelivery *d=mario_input_delivery;d;d=d->previous)if(d->event==event)d->delivered=1;
 if(type>=0xea9b&&type<=0xeabb&&calls++<100)fprintf(stderr,"[mario-input] mapper event %x key=%u consumed=%d configurations=%u\n",type,*(uint32_t *)(event+0x30),consumed,*(uint32_t *)(mapper+0xc8));
 if(type==0xeaa6&&!dumped++){
  uint32_t count=*(uint32_t *)(mapper+0xc8);uint8_t *config=*(uint8_t **)(mapper+0xc0);
  if(count<=16&&config)for(unsigned i=0;i<count;i++){
   uint8_t *c=config+0x48*i,*bindings=*(uint8_t **)(c+0x20);uint32_t n=*(uint32_t *)(c+0x28);
   fprintf(stderr,"[mario-input] configuration %u binding records=%u\n",i,n);
   if(bindings&&n<=500)for(unsigned j=0;j<n;j++){
    uint8_t *b=bindings+0x98*j;
    fprintf(stderr,"[mario-input] binding key=%08x action=%.128s\n",*(uint32_t *)b,b+8);
   }
  }
 }
 ((void(*)(uint8_t *,uint8_t *,int))(mario_mouse_base+0x25a1c))(mapper,event,consumed);
}
static uint8_t *mario_register_device(uint8_t *input,int type){
 uint8_t *device=((uint8_t *(*)(size_t))(mario_mouse_base+0x1d4))(type?0x58:0x50);
 if(!device)runtime_fail("Mario native input device allocation");
 ((void(*)(uint8_t *,int))(mario_mouse_base+(type?0xf78f90:0xf7944c)))(device,0);
 if(!((int(*)(uint8_t *,uint8_t *))(mario_mouse_base+0xf79e50))(input,device))runtime_fail("Mario native input device registration");
 fprintf(stderr,"[mario-input] registered native %s (device count %u)\n",type?"mouse":"keyboard",*(uint32_t *)(input+0x78+8*type));
 return device;
}
static void mario_mouse_condition_trace(uint8_t *node,uint8_t *frame,uint64_t original,const char *name){
 uint8_t *execution=*(uint8_t **)(frame+0x828);unsigned before=execution?execution[0x38]:0;
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+original))(node,frame);
 unsigned after=execution?execution[0x38]:0;
 if(mario_mouse_frame.active&&((!(before&8)&&(after&8))||frame[0x824])){
  unsigned n=*(uint16_t *)(frame+0x822);
  fprintf(stderr,"[mario-mouse] %s failure node=%p flags=%x->%x pins=%u frame-failure=%u",name,node,before,after,n,frame[0x824]);
  for(unsigned i=0;i<n&&i<5;i++){uint8_t *v=*(uint8_t **)(frame+0x20+8*i);if(v)fprintf(stderr," pin%u=%x/data%x",i,*(uint32_t *)(v+0x1c),*(uint32_t *)v);}
  fputc('\n',stderr);
 }
}
static void mario_mouse_conditional_execute(uint8_t *node,uint8_t *frame){mario_mouse_condition_trace(node,frame,0x19e3a68,"ConditionalExecution");}
static void mario_mouse_select_bool_execute(uint8_t *node,uint8_t *frame){mario_mouse_condition_trace(node,frame,0x19f4dec,"SelectBool");}
static void mario_mouse_variable_initialize(uint8_t *node,uint8_t *frame){
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0xefe608))(node,frame);
 uint8_t *execution=*(uint8_t **)(frame+0x828);
 if(mario_mouse_frame.active&&(frame[0x824]||(execution&&(execution[0x38]&8))))
  fprintf(stderr,"[mario-mouse] variable init failed node=%p access=%u pins=%u table=%u cache=%p exec=%x ref=%llx/%llx\n",node,node[0x4c],*(uint16_t *)(frame+0x822),*(uint32_t *)(node+0x20),*(void **)(frame+0x840),execution?execution[0x38]:0,(unsigned long long)*(uint64_t *)(node+0x28),(unsigned long long)*(uint64_t *)(node+0x30));
}
static void mario_mouse_variable_execute(uint8_t *node,uint8_t *frame){
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0xefd5f4))(node,frame);
 static uint64_t serial;static unsigned logged;
 if(serial!=mario_mouse_frame.serial){serial=mario_mouse_frame.serial;logged=0;}
 if(logged>=40||node[0x4c]!=1||*(uint16_t *)(frame+0x822)<2)return;
 uint8_t *value=*(uint8_t **)(frame+0x28);
 if(!value)return;
 if(value[0x1f]&1)value=*(uint8_t **)value;
 if(!value)return;
 int number;memcpy(&number,value,4);
 if(number>=3&&number<=8){fprintf(stderr,"[mario-mouse] variable set node=%p access=%u value=%d cache=%p\n",node,node[0x4c],number,*(void **)(frame+0x840));logged++;}
}
static void mario_mouse_event_execute(uint8_t *node,uint8_t *frame){
 static unsigned calls;
 if(calls++<8)fprintf(stderr,"[mario-mouse] widget event execute type=%u button=%u pins=%u\n",*(uint32_t *)(node+0x28),*(uint32_t *)(node+0x2c),*(uint16_t *)(frame+0x822));
 static uint64_t serial;static unsigned logged;
 if(serial!=mario_mouse_frame.serial){serial=mario_mouse_frame.serial;logged=0;}
 int click=0;uint8_t *execution=*(uint8_t **)(frame+0x828);
 if(mario_mouse_frame.active){
  unsigned thread=((unsigned(*)(void))(mario_mouse_base+0xf85620))();
  uint8_t **contexts=*(uint8_t ***)(mario_mouse_base+0x3171998);
  uint8_t *context=contexts&&thread<256?contexts[thread]:NULL;
  uint8_t *widget=context?*(uint8_t **)(context+0x60):NULL;
  if(widget)click=((int(*)(uint8_t *,unsigned))(mario_mouse_base+0xc35bbc))(widget,*(uint32_t *)(node+0x2c)+1);
 }
 if(click&&*(uint32_t *)(node+0x28)==7){
  uint8_t *action=*(uint8_t **)(frame+0x38);
  if(action&&(action[0x1f]&1))action=*(uint8_t **)action;
  fprintf(stderr,"[mario-mouse] native MouseClick fires node=%p action=%d exec=%p flags=%x\n",node,action?*(int16_t *)action:-1,execution,execution?execution[0x38]:0);
 }
 if(mario_mouse_frame.active&&logged<30){
  unsigned thread=((unsigned(*)(void))(mario_mouse_base+0xf85620))();
  uint8_t **contexts=*(uint8_t ***)(mario_mouse_base+0x3171998);
  uint8_t *context=contexts&&thread<256?contexts[thread]:NULL;
  /* d561e8's widget wrapper reads +60. +70 holds event context data. */
  uint8_t *widget=context?*(uint8_t **)(context+0x60):NULL;
  if(widget){
   float *matrix=((float *(*)(uint8_t *))(mario_mouse_base+0xc35208))(widget);
   fprintf(stderr,"[mario-mouse] event hit widget=%p vtable=+%llx flags=%x enabled=%u/%u transform %.1f,%.1f scale %.3f,%.3f point %.1f,%.1f buttons=%u\n",widget,(unsigned long long)(*(uintptr_t *)widget-(uintptr_t)mario_mouse_base),*(uint32_t *)(widget+0x188),widget[0x181],widget[0x182],matrix[12],matrix[13],matrix[0],matrix[5],mario_mouse_frame.x,mario_mouse_frame.y,mario_mouse_frame.buttons);logged++;
   uint8_t *ui=*(uint8_t **)(widget+0x158);
   if(ui){
    float x=*(float *)(ui+0x5d8),y=*(float *)(ui+0x5dc);
    fprintf(stderr,"[mario-mouse] hit detail UI %.1f,%.1f local %.1f,%.1f size %.1f,%.1f rectangles=%u",x,y,matrix[0]*x+matrix[4]*y+matrix[12],matrix[1]*x+matrix[5]*y+matrix[13],*(float *)(widget+0x10),*(float *)(widget+0x14),*(uint32_t *)(widget+0x120));
    uint8_t *rect=*(uint8_t **)(widget+0x110);
    if(rect&&*(uint32_t *)(widget+0x120))fprintf(stderr," first %.1f,%.1f..%.1f,%.1f",*(float *)(rect+0x10),*(float *)(rect+0x14),*(float *)(rect+0x18),*(float *)(rect+0x1c));
    fputc('\n',stderr);
   }
  }
 }
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0xd55104))(node,frame);
 if(click&&*(uint32_t *)(node+0x28)==7)fprintf(stderr,"[mario-mouse] MouseClick returned exec flags=%x frame-failure=%u\n",execution?execution[0x38]:0,frame[0x824]);
}
/* Diagnostic only: report cache existence for our own new button names.
   No game state, input mapping or original cache behavior is changed. */
static void mario_mouse_cached_exists_trace(uint8_t *node,uint8_t *frame){
 uint8_t *name=((uint8_t *(*)(uint8_t *))(mario_mouse_base+0x1eca8))(frame);
 const char *text=name?(name[0xf]?*(const char **)name:(const char *)name):NULL;
 char own_name[64]={0};
 if(text&&!strncmp(text,"MacPause",8))snprintf(own_name,sizeof own_name,"%s",text);
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0xd4e80c))(node,frame);
 if(!own_name[0])return;
 uint8_t *value=*(uint8_t **)(frame+0x20);
 if(value&&(value[0x1f]&1))value=*(uint8_t **)value;
 unsigned exists=value?!!*value:0;
 static struct {char name[64];int last;uint64_t serial;} seen[8];
 for(unsigned i=0;i<8;i++)if(!seen[i].name[0]||!strcmp(seen[i].name,own_name)){
  if(!seen[i].name[0]||seen[i].last!=(int)exists||seen[i].serial!=mario_mouse_frame.serial){
   fprintf(stderr,"[mario-cache] name=%s exists=%u variant=%x frame-failure=%u\n",own_name,exists,value?*(uint32_t *)(value+0x1c):0,frame[0x824]);
   snprintf(seen[i].name,sizeof seen[i].name,"%s",own_name);seen[i].last=(int)exists;seen[i].serial=mario_mouse_frame.serial;
  }
  break;
 }
}
static void *mario_mouse_pin_trace(uint8_t *node,unsigned pin,unsigned force){
 uintptr_t *v=*(uintptr_t **)node;
 if(!*(uint32_t *)(node+0x20)){
  uintptr_t *rtti=(uintptr_t *)v[-1];
  fprintf(stderr,"[mario-mouse] empty node pin table: class=%s pin=%u vtable=+%llx\n",(char *)rtti[1],pin,(unsigned long long)((uint8_t *)v-mario_mouse_base));
 }
 return ((void *(*)(uint8_t *,unsigned,unsigned))v[52])(node,pin,force);
}
static void mario_mouse_device(uint8_t *input,const RuntimePointerState *p){
 float values[14]={1};
 float width=1280,height=720,left=0,top=0;
 uint8_t *application=*(uint8_t **)(mario_mouse_base+0x34132b0);
 uint8_t *native_window=application?*(uint8_t **)(application+0x318):NULL;
 if(native_window){
  int32_t *r=(int32_t *)(native_window+0x30);
  if(r[2]>r[0]&&r[3]>r[1]&&r[2]-r[0]<=8192&&r[3]-r[1]<=8192){left=r[0];top=r[1];width=r[2]-r[0];height=r[3]-r[1];}
 }
 float x=left+p->x*width/1280.f,y=top+p->y*height/720.f;
 static float last_x,last_y;static int positioned;
 if(!positioned&&native_window){last_x=left+width/2;last_y=top+height/2;positioned=1;fprintf(stderr,"[mario-mouse] native window %.0fx%.0f at %.0f,%.0f\n",width,height,left,top);}
 static uint64_t last_serial;static uint32_t last_buttons;
 /* MOUSE_WHEEL: each notch is reported for 8 frames (~0.13 s at 60 Hz) as +1 / -1, so a HoldDown binding (the menu
    zoom) moves one visible step per notch instead of one frame; the opposite direction cancels the rest. */
 static int wheel_frames;static float wheel_sign;
 float notches=runtime_hid_wheel_take();
 if(notches!=0.f){float sign=notches>0?1.f:-1.f;if(sign!=wheel_sign)wheel_frames=0;wheel_sign=sign;wheel_frames+=8*(int)fabsf(notches);if(wheel_frames>48)wheel_frames=48;}
 float wheel=wheel_frames>0?wheel_sign:0.f;if(wheel_frames>0)wheel_frames--;
 int changed=p->serial!=last_serial||p->buttons!=last_buttons||wheel!=0.f;
 if(mario_pc_keyboard_enabled&&changed&&p->active){uint32_t device=1;memcpy(input+0x64,&device,4);}
 last_serial=p->serial;last_buttons=p->buttons;
 for(unsigned i=0;i<8;i++)values[i+1]=(p->active&&!!(p->buttons&(1u<<i)))?1.f:0.f;
 if(p->active){values[9]=x-last_x;values[10]=y-last_y;last_x=x;last_y=y;}
 values[11]=wheel;if(notches!=0.f)fprintf(stderr,"[mario-mouse] wheel %+.0f notch(es) -> MOUSE_WHEEL %+.0f for %d frames\n",notches,wheel,wheel_frames+1);
 values[12]=x;values[13]=y;
 uint8_t *devices[]={*(uint8_t **)(input+0xf8),mario_native_mouse};
 for(unsigned d=0;d<2;d++){
  uint8_t *mouse=devices[d];if(!mouse)continue;
  if(!*(uint32_t *)(mouse+0xc))((void(*)(uint8_t *,int))(mario_mouse_base+0xf79594))(mouse,14);
  if(*(uint32_t *)(mouse+0xc)!=14)continue;
  uint8_t *channels=*(uint8_t **)(mouse+0x10);mouse[8]=(uint8_t)changed;
  for(unsigned i=0;i<14;i++){
   uint8_t *c=channels+32*i;memcpy(c+12,c+8,4);
   ((void(*)(uint8_t *,float,float))(mario_mouse_base+0xf797f8))(c,values[i],1.f/60.f);
  }
 }
}
static void mario_keyboard_device(uint8_t *input){
 unsigned char keys[128];runtime_input_read_keyboard(keys);
 float values[256]={1};
 for(unsigned i=0;i<128;i++)if(keys[i]&&mario_pc_scan[i])values[mario_pc_scan[i]]=1;
 /* Modifier channels as the game reads them (main+0xfcda98: bit0 Ctrl=0xf2, bit1 Shift=0xf0, bit2 Alt=0xf1;
    binding enum Shift=2, Alt=4): Mac Shift 56/60, Option 58/61, Control 59/62. */
 values[0xf0]=keys[56]||keys[60];values[0xf1]=keys[58]||keys[61];values[0xf2]=keys[59]||keys[62];
 {static unsigned last;unsigned held=mario_pc_apply_aliases(keys,values);
  if(held!=last&&getenv("TOTK_INPUT_LOG"))for(unsigned i=0;i<sizeof mario_pc_alias/sizeof *mario_pc_alias;i++)if((held^last)&1u<<i)
   fprintf(stderr,"[mario-input] alias %s %s\n",mario_pc_alias[i].name,held&1u<<i?"down":"up");
  last=held;}
 int changed=0;uint8_t *devices[]={*(uint8_t **)(input+0xf0),mario_native_keyboard};
 for(unsigned d=0;d<2;d++){
  uint8_t *keyboard=devices[d];if(!keyboard)continue;
  if(!*(uint32_t *)(keyboard+0xc))((void(*)(uint8_t *,int))(mario_mouse_base+0xf79594))(keyboard,256);
  if(*(uint32_t *)(keyboard+0xc)!=256)continue;
  uint8_t *channels=*(uint8_t **)(keyboard+0x10);int device_changed=0;
  for(unsigned i=0;i<256;i++){
  uint8_t *c=channels+32*i;float previous;memcpy(&previous,c+8,4);if(previous!=values[i]){
   device_changed=1;static unsigned logged;
   if(!d&&i&&getenv("TOTK_INPUT_LOG")&&logged++<500)fprintf(stderr,"[mario-input] keyboard scan %u %s\n",i,values[i]?"down":"up");
  }
  memcpy(c+12,c+8,4);((void(*)(uint8_t *,float,float))(mario_mouse_base+0xf797f8))(c,values[i],1.f/60.f);
  }
  keyboard[8]=(uint8_t)device_changed;changed|=device_changed;
 }
 if(changed){uint32_t device=0;memcpy(input+0x64,&device,4);}
}
static void mario_input_register(uint8_t *input){
 if(!mario_native_keyboard){
  mario_native_keyboard=mario_register_device(input,0);
  mario_native_mouse=mario_register_device(input,1);
 }
}
/* The input manager's current device (+0x64: 0 keyboard, 1 mouse, 2 controller; the controller device's
   "is current" test main+0xf7940c compares it with 2). Nothing in the Switch build moves it back to 2 once our
   keyboard / mouse feeders set 0 / 1, so the controller's bindings (A_CROSS = Button_A ...) stopped firing.
   A real controller press or stick push makes the controller current again, before the devices are updated. */
static void mario_pad_current(uint8_t *input){
 static unsigned seen;unsigned n=runtime_gamepad_activity(NULL);
 if(n==seen)return;seen=n;
 uint32_t device=2,was;memcpy(&was,input+0x64,4);
 if(was!=2){memcpy(input+0x64,&device,4);static unsigned logged;if(logged++<20)fprintf(stderr,"[mario-input] controller used: current device %u -> 2 (controller)\n",was);}
}
static void mario_mouse_input_update(uint8_t *input){
 if(mario_pc_keyboard_enabled)mario_pad_current(input);
 ((void(*)(uint8_t *))(mario_mouse_base+0xf7a1a0))(input);
 if(mario_pc_keyboard_enabled)mario_input_register(input);
 runtime_hid_pointer_read(&mario_mouse_frame);
 mario_mouse_device(input,&mario_mouse_frame);
 if(mario_pc_keyboard_enabled)mario_keyboard_device(input);
}
static void mario_mouse_ui_update(uint8_t *ui){
 RuntimePointerState p;
 if(mario_mouse_device_enabled)p=mario_mouse_frame;else runtime_hid_pointer_read(&p);
 static uint64_t serial;
 if(!mario_mouse_device_enabled&&!runtime_mouse_enabled()){
  uint32_t buttons=p.active?p.buttons<<1:0;
  memcpy(ui+0x5c8,&buttons,4);
  if(p.active){
   memcpy(ui+0x5d0,&p.x,4); memcpy(ui+0x5d4,&p.y,4);
  }
 }
 ((void(*)(uint8_t *))(mario_mouse_base+0x9f8d90))(ui);
 if(p.serial!=serial){
  serial=p.serial;
  fprintf(stderr,"[mario-mouse] point %.1f,%.1f buttons=%u layers=%u target=%p\n",p.x,p.y,p.buttons,*(uint32_t *)(ui+0x48),*(void **)(ui+0xb0));
  fprintf(stderr,"[mario-mouse] game UI position %.1f,%.1f buttons=%u\n",*(float *)(ui+0x5d8),*(float *)(ui+0x5dc),*(uint32_t *)(ui+0x5ec));
  if(p.buttons){
   uint8_t **layers=*(uint8_t ***)(ui+0x40);uint32_t n=*(uint32_t *)(ui+0x48),logged=0;
   for(uint32_t i=0;i<n&&logged<12;i++){
    uint8_t *layer=layers[i];if(!*(uint32_t *)(layer+0x120))continue;
    float *matrix=((float *(*)(uint8_t *))(mario_mouse_base+0xc35208))(layer);
    fprintf(stderr,"[mario-mouse] layer %u depth=%d items=%u matrix %g,%g,%g,%g translation %g,%g,%g,%g\n",i,*(int32_t *)(layer+0x174),*(uint32_t *)(layer+0x120),matrix[0],matrix[5],matrix[10],matrix[15],matrix[12],matrix[13],matrix[14],matrix[3]);logged++;
   }
  }
 }
}
#include "mario_point_input.h"
static void patch_mario_mouse(Module *m){
 const char *e=getenv("TOTK_MARIO_MOUSE");
 if(!e||(strcmp(e,"1")&&strcmp(e,"2")))return;
 mario_mouse_device_enabled=!strcmp(e,"2");
 if(strcmp(m->digest,"27663317d91c6717e9ace98e1b2d9af3e1e077f7ec853b8bc4387c2c2d3b1b43")){
  fprintf(stderr,"[mario-mouse] unsupported main digest, not applied\n");return;
 }
 const char *pc=getenv("TOTK_MARIO_PC_INPUT");mario_pc_keyboard_enabled=pc&&atoi(pc)&&mario_mouse_device_enabled;
 const uint64_t site=mario_pc_keyboard_enabled?0x8a86f8:0x9f8d24,stub=((m->text_end+15)&~15ULL)+0x680;
 uint32_t have;memcpy(&have,m->base+site,4);
 uint32_t link=mario_pc_keyboard_enabled?0:0x80000000u;
 if(have!=(branch_to(site,mario_pc_keyboard_enabled?0x25a1c:0x9f8d90)|link)||stub+16>((m->text_end+0xfff)&~0xfffULL))runtime_fail("Mario mouse hook signature/range mismatch");
 for(unsigned i=0;i<16;i++)if(m->base[stub+i])runtime_fail("Mario mouse hook padding in use");
 mario_mouse_base=m->base;
 if(mario_pc_keyboard_enabled){
  runtime_input_keyboard_takeover(1);fprintf(stderr,"[mario-input] experimental native keyboard + mouse enabled; game PC bindings\n");
  /* Our native devices have no Switch OS driver: leave polling to the host.
     The original manager still owns device registration, channel state and
     the controller devices. Skip only a missing platform driver. */
  const uint64_t poll_site=0xf7a26c,poll_stub=stub+0x40;
  memcpy(&have,m->base+poll_site,4);
  if(have!=0xb9400f08||poll_stub+16>((m->text_end+0xfff)&~0xfffULL))runtime_fail("Mario native input poll signature/range mismatch");
  for(unsigned i=0;i<16;i++)if(m->base[poll_stub+i])runtime_fail("Mario native input poll padding in use");
  const uint32_t poll_code[]={0xb5000040,branch_to(poll_stub+4,0xf7a2d0),0xb9400f08,branch_to(poll_stub+12,0xf7a270)};
  memcpy(m->base+poll_stub,poll_code,sizeof poll_code);put_word(m,poll_site,branch_to(poll_site,poll_stub),"Mario host input devices skip absent Switch driver");
  mario_pc_route_enabled=getenv("TOTK_MARIO_PC_ROUTE")&&atoi(getenv("TOTK_MARIO_PC_ROUTE"));
  if(getenv("TOTK_MARIO_PC_TRACE")||mario_pc_route_enabled){
   int bindings=getenv("TOTK_MARIO_PC_BINDINGS")&&atoi(getenv("TOTK_MARIO_PC_BINDINGS"));
   const uint64_t sites[]={0xfcdf60,0x2bbd4},targets[]={0xfdd30c,0x2b9b8};
   void *functions[]={(void *)mario_keyboard_event_trace,(void *)mario_pc_binding_parse};
   const char *names[]={"Mario::Input::NativeEventDispatch","Mario::Input::RestorePCBindingScan"};
   for(unsigned n=0;n<(bindings?2u:1u);n++){
    uint64_t trace_stub=stub+0x10+n*0x20;memcpy(&have,m->base+sites[n],4);
    if(have!=(branch_to(sites[n],targets[n])|0x80000000u))runtime_fail("Mario keyboard trace signature mismatch");
    for(unsigned i=0;i<16;i++)if(m->base[trace_stub+i])runtime_fail("Mario keyboard trace padding in use");
    uintptr_t trace_fn=(uintptr_t)runtime_hle_wrap_named(functions[n],names[n]);
    const uint32_t trace_code[]={0x58000050,0xd61f0200};
    memcpy(m->base+trace_stub,trace_code,8);memcpy(m->base+trace_stub+8,&trace_fn,8);
    put_word(m,sites[n],branch_to(sites[n],trace_stub)|0x80000000u,"Mario keyboard diagnostic or PC binding parser");
   }
   if(bindings){
    /* Binding hints (title "PRESS [A_CROSS] TO START") fall back to the text of
       the device-key name when no glyph exists; for keyboard keys that is the
       internal MIN name ("KEY_SPACE"). Make the keyboard branch of the key-name
       string builder (0xf7aec8, only caller 0x28498) use the game's own readable
       formatter 0xfd0008 (strips "KEY_", "(Key %i)" fallback) instead. Gamepad
       tables are kept; the branch block is only re-laid out to make room. */
    const uint64_t at=0xf7aee8;
    static const uint32_t want[21]={0x34000155,0x710006bf,0x540001a0,0x71000abf,0x54000221,0x7100569f,0x54000562,0xd00102e8,0x912f8108,0x1400000a,0x2a1403e1,0x97fffe39,0xaa0003e1,0xaa1303e0,0x14000057,0x71003a9f,0x54000722,0xd00102e8,0x91324108,0xf874d915,0x1400004f};
    static const uint32_t code[21]={0x340001f5,0xd00102e8,0x710006bf,0x540000e0,0x71000abf,0x54000201,0x7100569f,0x54000542,0x912f8108,0x14000004,0x71003a9f,0x540007c2,0x91324108,0xf874d915,0x14000055,0x3900027f,0x39003e7f,0x2a1403e0,0xaa1303e1,0x94015435,0x17ffef7d};
    if(memcmp(m->base+at,want,sizeof want))runtime_fail("Mario key-name builder signature mismatch");
    for(unsigned i=0;i<21;i++)put_word(m,at+i*4,code[i],"Mario readable PC key names");
    fprintf(stderr,"[mario-input] readable PC key names for binding hints (native formatter)\n");
   }
   if(mario_pc_route_enabled){
    const uint64_t mouse_sites[]={0xfcdc5c,0xfcdd30,0xfcddb0,0xfcde44};
    for(unsigned i=0;i<sizeof mouse_sites/sizeof *mouse_sites;i++){
     memcpy(&have,m->base+mouse_sites[i],4);
     if(have!=(branch_to(mouse_sites[i],0xfdd30c)|0x80000000u))runtime_fail("Mario native mouse dispatch signature mismatch");
     put_word(m,mouse_sites[i],branch_to(mouse_sites[i],stub+0x10)|0x80000000u,"Mario native mouse event dispatch");
    }
   }
  }
 }
 if(getenv("TOTK_MARIO_EVENT_TRACE")){
  uintptr_t *slot=(uintptr_t *)(m->base+0x2faf4a8+15*8);
  if(*slot!=(uintptr_t)(m->base+0xd55104))runtime_fail("Mario UI event vtable mismatch");
  *slot=(uintptr_t)runtime_hle_wrap_named(mario_mouse_event_execute,"Mario::UI::MouseEventTrace");
  slot=(uintptr_t *)(m->base+0x2fd2940+15*8);
  if(*slot!=(uintptr_t)(m->base+0xefd5f4))runtime_fail("Mario UI variable diagnostic vtable mismatch");
  *slot=(uintptr_t)runtime_hle_wrap_named(mario_mouse_variable_execute,"Mario::UI::VariableTrace");
  slot=(uintptr_t *)(m->base+0x2fd2940+14*8);
  if(*slot!=(uintptr_t)(m->base+0xefe608))runtime_fail("Mario UI variable initializer vtable mismatch");
  *slot=(uintptr_t)runtime_hle_wrap_named(mario_mouse_variable_initialize,"Mario::UI::VariableInitTrace");
  slot=(uintptr_t *)(m->base+0x312eea8+15*8);
  if(*slot!=(uintptr_t)(m->base+0x19e3a68))runtime_fail("Mario conditional diagnostic vtable mismatch");
  *slot=(uintptr_t)runtime_hle_wrap_named(mario_mouse_conditional_execute,"Mario::UI::ConditionalTrace");
  slot=(uintptr_t *)(m->base+0x3138b48+15*8);
  if(*slot!=(uintptr_t)(m->base+0x19f4dec))runtime_fail("Mario bool-select diagnostic vtable mismatch");
  *slot=(uintptr_t)runtime_hle_wrap_named(mario_mouse_select_bool_execute,"Mario::UI::SelectBoolTrace");
  slot=(uintptr_t *)(m->base+0x2f676e8+15*8);
  if(*slot!=(uintptr_t)(m->base+0xd4e80c))runtime_fail("Mario cache diagnostic vtable mismatch");
  *slot=(uintptr_t)runtime_hle_wrap_named(mario_mouse_cached_exists_trace,"Mario::UI::CachedExistsTrace");
  if(!mario_pc_keyboard_enabled){
  const uint64_t trace_site=0xeeb7cc,trace_stub=stub+0x40;
  memcpy(&have,m->base+trace_site,4);
  if(have!=0xd63f0100||trace_stub+16>((m->text_end+0xfff)&~0xfffULL))runtime_fail("Mario graph diagnostic signature/range mismatch");
  for(unsigned i=0;i<16;i++)if(m->base[trace_stub+i])runtime_fail("Mario graph diagnostic padding in use");
  uintptr_t trace_fn=(uintptr_t)runtime_hle_wrap_named(mario_mouse_pin_trace,"Mario::UI::PinTrace");
  const uint32_t trace_code[]={0x58000050,0xd61f0200};
  memcpy(m->base+trace_stub,trace_code,8);memcpy(m->base+trace_stub+8,&trace_fn,8);
  put_word(m,trace_site,branch_to(trace_site,trace_stub)|0x80000000u,"Mario graph diagnostic");
  }
 }
 uintptr_t fn=(uintptr_t)runtime_hle_wrap_named(mario_pc_keyboard_enabled?(void *)mario_keyboard_mapper_trace:(void *)mario_mouse_ui_update,mario_pc_keyboard_enabled?"Mario::Input::ActionMapperTrace":"Mario::UI::PointerUpdate");
 uint32_t code[]={0x58000050,0xd61f0200}; /* ldr x16, .+8; br x16 */
 memcpy(m->base+stub,code,8);memcpy(m->base+stub+8,&fn,8);
 put_word(m,site,branch_to(site,stub)|link,"Mario input action delivery or UI pointer");
 if(mario_mouse_device_enabled){
  const uint64_t input_site=0xfcda70,input_stub=stub+0x20;
  memcpy(&have,m->base+input_site,4);
  if(have!=(branch_to(input_site,0xf7a1a0)|0x80000000u)||input_stub+16>((m->text_end+0xfff)&~0xfffULL))runtime_fail("Mario mouse input hook signature/range mismatch");
  for(unsigned i=0;i<16;i++)if(m->base[input_stub+i])runtime_fail("Mario mouse input hook padding in use");
  fn=(uintptr_t)runtime_hle_wrap_named(mario_mouse_input_update,"Mario::Input::MouseUpdate");
  memcpy(m->base+input_stub,code,8);memcpy(m->base+input_stub+8,&fn,8);
  put_word(m,input_site,branch_to(input_site,input_stub)|0x80000000u,"Mario native mouse device");
 }
 fprintf(stderr,"[mario-mouse] native UI pointer backend installed\n");
 mario_install_point_input(m);
}

void runtime_game_patches(Module *m) {
    runtime_survey_init(m);
    const size_t n = sizeof fps60_sites / sizeof fps60_sites[0];
    if (strcmp(m->name, "main")) runtime_fail("game patches expect the main module");
    if (any_game_soft()) {
        fprintf(stderr, "[totk] EXPERIMENTAL MACNATIVE_ANY_GAME: skipping TotK main instruction patches "
                        "(real-time frame step, 60 FPS, bounce, resolution)\n");
        any_game_filter_on = 1;
        patch_any_game_mc_str_null(m);
        any_game_filter_on = 0;
        patch_any_game_poke(m);
        if (!CODE_PATCHED_AT_BUILD) patch_any_game_ubi_guard(m);
        patch_trap(m);   /* TOTK_TRAP_AT works in any-game mode too */
        patch_watch_got(m);
        patch_mario_mouse(m);
        return;
    }
    if (CODE_PATCHED_AT_BUILD) {
        /* Embedded variant: the code was patched at build time (ios/tools/build_app.sh exports with the real-time frame
           step and the 60 FPS patch), so the phone is not held at the shipping 30 fps; here we only verify the words. */
        patch_realtime(m);
        patch_render_res(m);
        patch_slowmo_bounce(m);
        for (size_t i = 0; i < n; i++) {
            uint32_t word;
            memcpy(&word, m->base + fps60_sites[i].offset, sizeof word);
            if (word != fps60_sites[i].replacement) {
                fprintf(stderr, "[totk] 60 FPS patch main+%#llx: found %08x, expected the patched %08x (%s)\n",
                        (unsigned long long)fps60_sites[i].offset, word, fps60_sites[i].replacement, fps60_sites[i].what);
                runtime_fail("60 FPS patch: embedded main was not exported with TOTK_FPS60 on");
            }
        }
        fprintf(stderr, "[totk] embedded main: real-time frame step and 60 FPS patch (%zu instructions) applied at build time\n", n);
        return;
    }
    patch_pchtxt(m);   /* first: the runtime's own patches check the original words they replace */
    if (realtime_enabled()) patch_realtime(m);
    else fprintf(stderr,"[totk] real-time frame step off (TOTK_REALTIME=0)\n");
    patch_render_res(m);
    patch_output_res(m);
    patch_slowmo_bounce(m);
    patch_trap(m);
#if defined(TOTK_GAME_V121)
    { static const uint64_t sites[] = {0xcb4b10, 0x12521cc, 0x19b36f0, 0x1ecdf68};   /* camera x2, viewport x2 (aspect_patch.h) */
      aspect_install(m, "1.2.1", sites, 4, 2, (m->text_end + 15) & ~15ULL, 0,   /* no free padding for Vert+ stubs */
                     (m->file_size + 0x3fff) & ~0x3fffULL); }
#else
    if (aspect_requested()) runtime_fail("TOTK_ASPECT: only 1.2.1 and 1.4.3 so far");
#endif
    if (!fps60_enabled()) {
        fprintf(stderr, "[totk] 60 FPS patch off (TOTK_FPS60=0): shipping present interval range 2..3\n");
        return;
    }
    for (size_t i = 0; i < n; i++) check_site(m, &fps60_sites[i]);   /* verify all before writing any */
    for (size_t i = 0; i < n; i++) memcpy(m->base + fps60_sites[i].offset, &fps60_sites[i].replacement, 4);
    fprintf(stderr, "[totk] %s 60 FPS patch: %zu instructions (interval range 1..3)\n", TOTK_GAME_VERSION, n);
}
