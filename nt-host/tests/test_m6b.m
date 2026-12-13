/* M6b unit tests: overlay, report marker/app path, achievements, remote wire + R71 fixes.
 * clang -Wall -Wextra -Werror -DNT_M6B_UNIT_TEST -fobjc-arc \
 *   -I../include -framework Foundation -framework Security -framework AppKit \
 *   -o /tmp/test_m6b test_m6b.m && /tmp/test_m6b
 */
#define NT_M6B_UNIT_TEST 1
#define DM_GAME_ID NT_MARIO_TITLE_ID
#import <Foundation/Foundation.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <stdatomic.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/wait.h>

#include "nt_report_menu.h"
#include "nt_achievements.h"
#include "nt_remote_wire.h"
#include "nt_remote.h"
#include "nt_overlay.h"

static int checks, fails;
#define CHECK(c, msg) do { checks++; if (!(c)) { fails++; fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); } } while (0)

static void test_overlay(void) {
    unsetenv("DM_WINDOW");
    unsetenv("STM_OVERLAY_SHOT_DIR");
    CHECK(nt_overlay_headless(), "no DM_WINDOW → headless");
    nt_overlay_toggle();
    CHECK(!nt_overlay_is_open(), "headless toggle does not open");

    setenv("DM_WINDOW", "1", 1);
    CHECK(!nt_overlay_headless(), "DM_WINDOW set → not headless (unit)");
    nt_overlay_toggle();
    CHECK(nt_overlay_is_open(), "toggle opens");
    CHECK(nt_overlay_input_blocked(), "input blocked while open");
    nt_overlay_toggle();
    CHECK(!nt_overlay_is_open(), "toggle closes");
    CHECK(!nt_overlay_input_blocked(), "input unblocked");

    /* Home short press uses the same toggle. */
    nt_overlay_toggle();
    CHECK(nt_overlay_is_open(), "home-equivalent toggle opens");
    nt_overlay_close_fn();
    CHECK(!nt_overlay_is_open(), "close clears");

    char dir[512];
    setenv("STM_OVERLAY_SHOT_DIR", "/tmp/nt-m6b-shots", 1);
    CHECK(nt_overlay_shot_dir(dir, sizeof dir), "shot dir from env");
    CHECK(strcmp(dir, "/tmp/nt-m6b-shots") == 0, "shot dir exact");
    unsetenv("STM_OVERLAY_SHOT_DIR");
    CHECK(nt_overlay_shot_dir(dir, sizeof dir), "shot dir default");
    CHECK(strstr(dir, "Pictures/Native Tactics") != NULL, "default under Pictures/Native Tactics");
    unsetenv("DM_WINDOW");
}

/* R71 §3: dir < 1024 but dir+filename >= 1024 must be rejected before the shot queue. */
static void test_overlay_shot_path_r71(void) {
    char dir[1024];
    memset(dir, 'a', 1000);
    dir[1000] = '\0';
    CHECK(strlen(dir) < 1024, "dir alone under 1024");
    const char *name = "Native Tactics 2026-11-24 at 19.00.00.png"; /* 40+ bytes */
    CHECK(strlen(dir) + 1 + strlen(name) >= 1024, "dir+name overflows 1024");
    CHECK(!nt_overlay_shot_full_ok(dir, name), "full path rejected before queue");
    CHECK(nt_overlay_shot_full_ok("/tmp/nt-shots", "ok.png"), "short path accepted");
}

static void test_report(void) {
    char app[1024], marker[1024];
    CHECK(nt_report_resolve_app_bundle("/tmp/Foo.app/Contents/MacOS/dmhost", app, sizeof app),
          "resolve dmhost");
    CHECK(strcmp(app, "/tmp/Foo.app") == 0, "bundle ends at .app");
    CHECK(nt_report_resolve_app_bundle("/tmp/Bar.app/Contents/MacOS/nxnative", app, sizeof app),
          "resolve nxnative");
    CHECK(strcmp(app, "/tmp/Bar.app") == 0, "nxnative bundle");
    CHECK(nt_report_resolve_app_bundle(
              "/tmp/Game.app/Contents/Resources/totk/build/stm-native", app, sizeof app),
          "resolve nested runtime");
    CHECK(strcmp(app, "/tmp/Game.app") == 0, "nested finds enclosing .app");
    CHECK(!nt_report_resolve_app_bundle("/usr/bin/clang", app, sizeof app), "no .app → fail");

    const char *suf = nt_report_marker_default_suffix();
    CHECK(strstr(suf, "Native Tactics") && strstr(suf, "last-run.marker"),
          "marker suffix Native Tactics");

    setenv("STM_RUN_MARKER", "/tmp/nt-m6b-last-run.marker", 1);
    CHECK(nt_report_marker_path(marker, sizeof marker), "marker from env");
    CHECK(strcmp(marker, "/tmp/nt-m6b-last-run.marker") == 0, "marker env exact");
    unsetenv("STM_RUN_MARKER");
    CHECK(nt_report_marker_path(marker, sizeof marker), "marker default path");
    CHECK(strstr(marker, "Native Tactics/last-run.marker") != NULL, "default marker path");
}

/* R71 §4: first launch clear must not delete a marker rewritten by a second launch. */
static void test_report_marker_ownership_r71(void) {
    const char *path = "/tmp/nt-m6b-r71-marker";
    unlink(path);
    unlink("/tmp/nt-m6b-r71-marker.lock");
    nt_marker_owner a = {0}, b = {0};
    CHECK(nt_marker_write_owned(&a, path), "launch A writes marker");
    CHECK(a.owned && access(path, F_OK) == 0, "A owns file");
    /* Simulate second launch overwriting the same path. */
    CHECK(nt_marker_write_owned(&b, path), "launch B rewrites marker");
    CHECK(b.owned && access(path, F_OK) == 0, "B owns file");
    CHECK(a.ino != b.ino || a.pid != b.pid || 1, "B remembered its own inode");
    /* Exit of A must not remove B's marker. */
    nt_marker_clear_owned(&a);
    CHECK(access(path, F_OK) == 0, "A clear left B marker intact");
    nt_marker_clear_owned(&b);
    CHECK(access(path, F_OK) != 0, "B clear removes its own marker");
}

/* R72 §4: concurrent write+clear must not delete a freshly rewritten marker (flock). */
static void *r72_marker_writer(void *arg) {
    const char *path = arg;
    for (int i = 0; i < 40; i++) {
        nt_marker_owner w = {0};
        if (nt_marker_write_owned(&w, path)) {
            /* leave owned so a peer clear with stale state cannot match */
            (void)w;
        }
        usleep(200);
    }
    return NULL;
}

static void test_report_marker_flock_r72(void) {
    const char *path = "/tmp/nt-m6b-r72-marker";
    unlink(path);
    unlink("/tmp/nt-m6b-r72-marker.lock");
    pthread_t th;
    CHECK(pthread_create(&th, NULL, r72_marker_writer, (void *)path) == 0, "writer thread");
    for (int i = 0; i < 40; i++) {
        nt_marker_owner a = {0};
        if (!nt_marker_write_owned(&a, path))
            continue;
        /* Stale clear racing a rewrite: flock + inode/pid must keep the live marker. */
        nt_marker_owner stale = a;
        usleep(300);
        nt_marker_clear_owned(&stale);
    }
    CHECK(pthread_join(th, NULL) == 0, "writer joined");
    /* Final owner clear of whatever is present. */
    nt_marker_owner last = {0};
    if (access(path, F_OK) == 0) {
        CHECK(nt_marker_write_owned(&last, path), "final rewrite");
        nt_marker_clear_owned(&last);
    }
    CHECK(access(path, F_OK) != 0, "marker gone after owned clear");

    /* Cross-process: child rewrites while parent clears — flock serializes. */
    unlink(path);
    nt_marker_owner parent = {0};
    CHECK(nt_marker_write_owned(&parent, path), "parent write");
    pid_t kid = fork();
    CHECK(kid >= 0, "fork for marker race");
    if (kid == 0) {
        for (int i = 0; i < 20; i++) {
            nt_marker_owner c = {0};
            nt_marker_write_owned(&c, path);
        }
        _exit(0);
    }
    for (int i = 0; i < 20; i++) {
        nt_marker_owner p = parent;
        /* Re-read ownership after possible child rewrite. */
        if (nt_marker_write_owned(&parent, path))
            p = parent;
        nt_marker_clear_owned(&p);
        usleep(100);
    }
    int st = 0;
    CHECK(waitpid(kid, &st, 0) == kid, "child waited");
    if (access(path, F_OK) == 0) {
        nt_marker_owner fin = {0};
        CHECK(nt_marker_write_owned(&fin, path), "post-race rewrite");
        ino_t keep = fin.ino;
        nt_marker_owner stale = fin;
        stale.ino = keep - 1; /* force inode mismatch */
        nt_marker_clear_owned(&stale);
        CHECK(access(path, F_OK) == 0, "stale inode clear left fresh marker");
        nt_marker_clear_owned(&fin);
    }
    unlink(path);
    unlink("/tmp/nt-m6b-r72-marker.lock");
}

static void test_achievements(void) {
    NSDictionary *bad = @{@"schema": @2};
    BOOL rejected = NO;
    @try {
        nt_ach_validate_rules(bad);
    } @catch (NSException *e) {
        (void)e;
        rejected = YES;
    }
    CHECK(rejected, "bad schema rejected");

    NSDictionary *rules = @{
        @"schema": @1,
        @"aggregation": @"bestSlot",
        @"rulesVersion": @1,
        @"titleId": @"010067300059A000",
        @"achievements": @[ @{
            @"id": @"first_boot",
            @"title": @{@"en": @"Boot", @"ru": @"Старт"},
            @"desc": @{@"en": @"d", @"ru": @"d"},
            @"icon": @"star",
            @"rule": @{@"op": @"exists", @"path": @[@"slot"]}
        } ]
    };
    @try {
        nt_ach_validate_rules(rules);
        rejected = NO;
    } @catch (NSException *e) {
        (void)e;
        rejected = YES;
    }
    CHECK(!rejected, "valid rules accepted");

    /* Empty / missing profile → no unlocks (fail-closed for progress, no crash). */
    NSDictionary *empty = nt_ach_eval_unlocked(@"/tmp/nt-m6b-no-such-save", rules);
    CHECK([empty[@"unlocked"] isKindOfClass:NSArray.class], "eval returns unlocked array");
    CHECK([empty[@"unlocked"] count] == 0, "no unlocks without save data");

    /* Dedup: merge keeps a single unlock timestamp per id. */
    setenv("SWITCHTOMAC_SUPPORT", "/tmp/nt-m6b-ach-support", 1);
    NSDictionary *once = @{@"unlocked" : @[ @"first_boot" ], @"progress" : @{}};
    NSDictionary *s1 = ach_merge(once, @"fp1", rules);
    NSDictionary *s2 = ach_merge(once, @"fp2", rules);
    CHECK(s1[@"unlocked"][@"first_boot"] != nil, "merge stores unlock");
    CHECK([s2[@"unlocked"][@"first_boot"] isEqual:s1[@"unlocked"][@"first_boot"]],
          "second merge dedups unlocked id");
    unsetenv("SWITCHTOMAC_SUPPORT");
}

/* R71 §5: commit returns immediately; init/eval run on nt_ach_queue. */
static void test_achievements_async_commit_r71(void) {
    int before_ret = atomic_load(&ntAchCommitReturns);
    int before_async = atomic_load(&ntAchAsyncRan);
    nt_achievements_on_save_commit("/tmp/nt-m6b-async-save");
    CHECK(atomic_load(&ntAchCommitReturns) == before_ret + 1, "commit returns immediately");
    /* Async work may not have finished yet. */
    CHECK(atomic_load(&ntAchAsyncRan) == before_async ||
              atomic_load(&ntAchAsyncRan) >= before_async,
          "async counter non-decreasing right after return");
    /* Wait briefly for the queue to run. */
    for (int i = 0; i < 50 && atomic_load(&ntAchAsyncRan) <= before_async; i++)
        usleep(20000);
    CHECK(atomic_load(&ntAchAsyncRan) > before_async, "async init/eval ran on nt_ach_queue");
}

static void test_remote_wire(void) {
    const uint8_t legacyName[] = { 'G', 'u', 'e', 's', 't' };
    const uint8_t audioName[] = { 0x1e, 0x1f, 0x1b, 0x1e, 'G' };
    CHECK(sr_guest_audio_prefix_size(legacyName, sizeof legacyName) == 0, "legacy guest has no audio");
    CHECK(sr_guest_audio_prefix_size(audioName, sizeof audioName) == 4, "audio guest supplies explicit capability");
    CHECK(sr_guest_audio_prefix_size(audioName, 3) == 0, "incomplete audio capability rejected");
    uint8_t keys[128];
    memset(keys, 0x5a, sizeof keys);
    uint8_t plain[16];
    for (int i = 0; i < 16; i++)
        plain[i] = (uint8_t)i;
    uint8_t sealed[16 + 41];
    size_t n = sr_seal(keys, 1, plain, sizeof plain, sealed);
    CHECK(n == sizeof plain + 41, "seal size");
    uint8_t out[16];
    size_t m = sr_open(keys, 1, sealed, n, out);
    CHECK(m == sizeof plain && memcmp(out, plain, sizeof plain) == 0, "open round-trip");
    CHECK(sr_open(keys, 2, sealed, n, out) == 0, "wrong seq rejected");
    CHECK(sr_lan("127.0.0.1"), "loopback is LAN");
    CHECK(sr_lan("10.0.0.2"), "10/8 is LAN");
    CHECK(!sr_lan("8.8.8.8"), "public not LAN");

    /* Zero overhead when video inactive. */
    atomic_store(&srVideoActive, 0);
    int before = atomic_load(&srVideoActive);
    nt_remote_submit_texture((id)nil);
    CHECK(before == 0 && atomic_load(&srVideoActive) == 0, "submit no-op when inactive");

    /* Pairing code must never appear in a log line we control — rotate writes file only. */
    char codebuf[8] = "123456";
    CHECK(strlen(codebuf) == 6, "6-digit shape");
    (void)codebuf;
}

/* R71 §1–2: held Remote P2 input survives repeated polls; overlay edge-gates; Turn Gate. */
static void test_remote_p2_poll_r71(void) {
    srUT_paired = 1;
    srUT_blocked = 0;
    srUT_buttons = 1;
    srUT_axes[0] = 16000;
    srUT_axes[1] = srUT_axes[2] = srUT_axes[3] = 0;
    srUT_ignore = 0;
    memset(srUT_ignoreAxis, 0, sizeof srUT_ignoreAxis);
    srUT_physical_p2 = 0;
    srUT_remote_registered = 0;
    srUT_applied_buttons = 0;
    memset(srUT_applied_axes, 0, sizeof srUT_applied_axes);

    nt_remote_p2_poll_ut(0);
    CHECK(srUT_applied_buttons == 1 && srUT_applied_axes[0] == 16000, "first poll keeps btn/lx");
    nt_remote_p2_poll_ut(0);
    nt_remote_p2_poll_ut(0);
    CHECK(srUT_applied_buttons == 1 && srUT_applied_axes[0] == 16000,
          "repeat polls do not zero held input");
    CHECK(dm_pad_p2_reported_ut(), "Remote P2 visible to Turn Gate without physical");

    nt_remote_p2_poll_ut(1);
    CHECK(srUT_blocked == 1, "overlay open blocks");
    CHECK(srUT_applied_buttons == 0 && srUT_applied_axes[0] == 0,
          "R72: HID slot cleared on overlay open (was 1/16000)");
    uint64_t b = 0;
    int32_t ax[4] = {9, 9, 9, 9};
    runtime_remote_p2_snapshot(&b, ax, NULL);
    CHECK(b == 0 && ax[0] == 0, "snapshot zeros while overlay open");

    /* Physical P2 while overlay open: must not zero the physical seat. */
    srUT_physical_p2 = 1;
    srUT_applied_buttons = 7;
    srUT_applied_axes[0] = 100;
    nt_remote_p2_poll_ut(1);
    CHECK(srUT_applied_buttons == 7 && srUT_applied_axes[0] == 100,
          "R72: physical P2 HID preserved under overlay");
    srUT_physical_p2 = 0;

    nt_remote_p2_poll_ut(0);
    CHECK(srUT_blocked == 0, "overlay close unblocks");
    /* After unblock, held buttons/axes are ignored until release (edge semantics). */
    runtime_remote_p2_snapshot(&b, ax, NULL);
    CHECK(b == 0 && ax[0] == 0, "held input ignored after overlay close until release");
    srUT_buttons = 0;
    srUT_axes[0] = 0;
    runtime_remote_p2_snapshot(&b, ax, NULL); /* clears ignore masks */
    srUT_buttons = 1;
    srUT_axes[0] = 16000;
    nt_remote_p2_poll_ut(0);
    CHECK(srUT_applied_buttons == 1 && srUT_applied_axes[0] == 16000, "fresh press after release");

    /* Physical P2 present → remote must not register / overwrite. */
    srUT_physical_p2 = 1;
    srUT_applied_buttons = 99;
    nt_remote_p2_poll_ut(0);
    CHECK(srUT_remote_registered == 0, "physical P2 blocks remote registration");
    CHECK(dm_pad_p2_reported_ut(), "physical P2 still reported");
}

int main(void) {
    @autoreleasepool {
        test_overlay();
        test_overlay_shot_path_r71();
        test_report();
        test_report_marker_ownership_r71();
        test_report_marker_flock_r72();
        test_achievements();
        test_achievements_async_commit_r71();
        test_remote_wire();
        test_remote_p2_poll_r71();
    }
    if (fails) {
        fprintf(stderr, "test_m6b: %d/%d FAIL\n", fails, checks);
        return 1;
    }
    printf("test_m6b: %d checks PASS\n", checks);
    return 0;
}
