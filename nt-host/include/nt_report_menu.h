/* Native Tactics M6b: Report a problem (Cmd-Shift-R), run marker, crash offer, input ring. */
#ifndef NT_REPORT_MENU_H
#define NT_REPORT_MENU_H

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

/* Atomic run-marker helpers (shared by production ObjC path and unit tests). */
typedef struct {
    char path[1024];
    pid_t pid;
    ino_t ino;
    int owned; /* 1 only after a successful write that we may clear */
} nt_marker_owner;

/* R72/R73: inter-process serialize write/clear via flock on <path>.lock; retry EINTR, never proceed unlocked. */
static inline int nt_marker_lock_fd(const char *path) {
    char lock[1100];
    if (!path || !*path)
        return -1;
    if (snprintf(lock, sizeof lock, "%s.lock", path) >= (int)sizeof lock)
        return -1;
    return open(lock, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0600);
}

static inline int nt_marker_lock_acquire(const char *path) {
    int lock_fd = nt_marker_lock_fd(path);
    if (lock_fd < 0)
        return -1;
    while (flock(lock_fd, LOCK_EX) != 0) {
        if (errno == EINTR)
            continue;
        close(lock_fd);
        return -1;
    }
    return lock_fd;
}

static inline int nt_marker_write_owned(nt_marker_owner *st, const char *path) {
    if (!st || !path || !*path)
        return 0;
    char tmp[1100];
    if (snprintf(tmp, sizeof tmp, "%s.tmp.%d", path, (int)getpid()) >= (int)sizeof tmp)
        return 0;
    char body[128];
    int blen = snprintf(body, sizeof body, "pid %d\n", (int)getpid());
    if (blen <= 0 || blen >= (int)sizeof body)
        return 0;
    int lock_fd = nt_marker_lock_acquire(path);
    if (lock_fd < 0)
        return 0;
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) {
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        return 0;
    }
    ssize_t w = write(fd, body, (size_t)blen);
    int ok = (w == blen) && (fsync(fd) == 0);
    close(fd);
    if (!ok || rename(tmp, path) != 0) {
        unlink(tmp);
        fprintf(stderr, "[nt-report] run marker write FAILED errno=%d\n", errno);
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        st->owned = 0;
        st->path[0] = 0;
        return 0;
    }
    struct stat sb;
    if (stat(path, &sb) != 0) {
        fprintf(stderr, "[nt-report] run marker stat FAILED after write\n");
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        st->owned = 0;
        st->path[0] = 0;
        return 0;
    }
    snprintf(st->path, sizeof st->path, "%s", path);
    st->pid = getpid();
    st->ino = sb.st_ino;
    st->owned = 1;
    flock(lock_fd, LOCK_UN);
    close(lock_fd);
    return 1;
}

/* Clear only if this instance still owns the file (pid + inode); R73: require flock(LOCK_EX) before lstat/unlink. */
static inline void nt_marker_clear_owned(nt_marker_owner *st) {
    if (!st || !st->owned || !st->path[0])
        return;
    int lock_fd = nt_marker_lock_acquire(st->path);
    if (lock_fd < 0) {
        fprintf(stderr, "[nt-report] run marker clear skipped (lock unavailable errno=%d)\n", errno);
        return;
    }
    struct stat sb;
    if (lstat(st->path, &sb) == 0) {
        if (sb.st_ino == st->ino) {
            /* Confirm pid line still matches (second launch rewrote content + inode usually). */
            char buf[128] = {0};
            int fd = open(st->path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
            if (fd >= 0) {
                ssize_t n = read(fd, buf, sizeof buf - 1);
                close(fd);
                if (n > 0) {
                    int file_pid = 0;
                    if (sscanf(buf, "pid %d", &file_pid) == 1 && file_pid == (int)st->pid)
                        unlink(st->path);
                    else
                        fprintf(stderr, "[nt-report] run marker clear skipped (pid mismatch)\n");
                }
            }
        } else {
            fprintf(stderr, "[nt-report] run marker clear skipped (inode mismatch; another run owns it)\n");
        }
    }
    flock(lock_fd, LOCK_UN);
    close(lock_fd);
    st->owned = 0;
    st->path[0] = 0;
    st->pid = 0;
    st->ino = 0;
}

static inline int nt_report_resolve_app_bundle(const char *exe, char *out, size_t n) {
    if (!exe || !out || n < 5)
        return 0;
    const char *slash = strstr(exe, ".app/");
    size_t len;
    if (slash) {
        len = (size_t)(slash - exe) + 4;
    } else {
        const char *end = strstr(exe, ".app");
        if (!end)
            return 0;
        len = (size_t)(end - exe) + 4;
        if (exe[len] != '\0' && exe[len] != '/')
            return 0;
    }
    if (len + 1 > n)
        return 0;
    memcpy(out, exe, len);
    out[len] = '\0';
    return 1;
}

static inline int nt_report_is_program_handoff(void) {
    const char *lp = getenv("DM_LAUNCH_PARAM");
    const char *rl = getenv("DM_RELAUNCH");
    return (lp && *lp) || (rl && *rl);
}

static inline const char *nt_report_marker_default_suffix(void) {
    return "Library/Application Support/Native Tactics/last-run.marker";
}

static inline int nt_report_marker_path(char *out, size_t n) {
    if (!out || n < 2)
        return 0;
    const char *o = getenv("STM_RUN_MARKER");
    if (o && *o) {
        if (strlen(o) + 1 > n)
            return 0;
        memcpy(out, o, strlen(o) + 1);
        return 1;
    }
    const char *home = getenv("HOME");
    if (!home)
        home = "";
    const char *suffix = nt_report_marker_default_suffix();
    size_t need = strlen(home) + 1 + strlen(suffix) + 1;
    if (need > n)
        return 0;
    if (home[0]) {
        snprintf(out, n, "%s/%s", home, suffix);
    } else {
        snprintf(out, n, "%s", suffix);
    }
    return 1;
}

#if !defined(NT_M6B_UNIT_TEST) && defined(__OBJC__)

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

/* g_win: front_mac.m must #include this header AFTER its static NSWindow *g_win. */

static void nt_input_ring_install(void);
static void nt_input_ring_dump(const char *why);

static NSString *nt_report_app_path(void) {
    const char *o = getenv("STM_REPORT_APP");
    if (o && *o)
        return @(o);
    NSString *exe = [[NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments.firstObject ?: @""]
        .URLByResolvingSymlinksInPath path];
    NSRange r = [exe rangeOfString:@".app/" options:NSBackwardsSearch];
    if (r.location == NSNotFound)
        return nil;
    NSString *app = [exe substringToIndex:r.location + 4],
             *name = @"Сообщить о проблеме.app";
    NSString *in = [[app stringByAppendingPathComponent:@"Contents/Resources/report"] stringByAppendingPathComponent:name];
    NSString *next = [[app stringByDeletingLastPathComponent] stringByAppendingPathComponent:name];
    NSString *nt = [@"/Applications/Native Tactics.app/Contents/Resources/report" stringByAppendingPathComponent:name];
    NSFileManager *fm = NSFileManager.defaultManager;
    return [fm fileExistsAtPath:in] ? in : [fm fileExistsAtPath:next] ? next : [fm fileExistsAtPath:nt] ? nt : nil;
}

@interface NTReportTarget : NSObject
- (void)ntReport:(id)sender;
@end
@implementation NTReportTarget
- (void)ntReport:(id)sender {
    (void)sender;
    NSString *p = nt_report_app_path();
    nt_input_ring_dump("report requested");
    fprintf(stderr, "[nt-report] menu Cmd-Shift-R: %s\n", p ? "opening the report app" : "report app not found");
    if (!p) {
        NSAlert *a = [NSAlert new];
        BOOL ru = [NSLocale.preferredLanguages.firstObject hasPrefix:@"ru"];
        a.messageText = ru ? @"Не найдено приложение «Сообщить о проблеме»"
                           : @"The \"Report a problem\" app was not found";
        a.informativeText =
            ru ? @"Оно должно лежать рядом с игрой или внутри неё (Contents/Resources/report)."
               : @"It should be next to the game or inside it (Contents/Resources/report).";
        [a runModal];
        return;
    }
    [NSWorkspace.sharedWorkspace
        openApplicationAtURL:[NSURL fileURLWithPath:p]
             configuration:[NSWorkspaceOpenConfiguration configuration]
         completionHandler:^(NSRunningApplication *app, NSError *e) {
             (void)app;
             fprintf(stderr, "[nt-report] open %s\n", e ? "failed" : "ok");
         }];
}
@end
NTReportTarget *ntReportTarget;

#define NT_INPUT_RING 200
typedef struct {
    double t;
    unsigned short type, code;
    float x, y;
    unsigned long flags;
} NtEv;
static NtEv ntRing[NT_INPUT_RING];
static unsigned ntRingN;

static void nt_input_ring_install(void) {
    NSEventMask m = NSEventMaskKeyDown | NSEventMaskKeyUp | NSEventMaskFlagsChanged | NSEventMaskLeftMouseDown |
                    NSEventMaskLeftMouseUp | NSEventMaskRightMouseDown | NSEventMaskRightMouseUp |
                    NSEventMaskOtherMouseDown | NSEventMaskScrollWheel;
    [NSEvent
        addLocalMonitorForEventsMatchingMask:m
                                     handler:^NSEvent *(NSEvent *e) {
                                         NtEv *r = &ntRing[ntRingN++ % NT_INPUT_RING];
                                         r->t = e.timestamp;
                                         r->type = (unsigned short)e.type;
                                         r->flags = (unsigned long)e.modifierFlags;
                                         r->code = (e.type == NSEventTypeKeyDown || e.type == NSEventTypeKeyUp ||
                                                    e.type == NSEventTypeFlagsChanged)
                                                       ? e.keyCode
                                                       : (unsigned short)e.buttonNumber;
                                         NSPoint p = e.locationInWindow;
                                         NSRect b = g_win ? g_win.contentView.bounds : NSMakeRect(0, 0, 1, 1);
                                         r->x = (float)(p.x / (b.size.width ? b.size.width : 1));
                                         r->y = (float)(1.0 - p.y / (b.size.height ? b.size.height : 1));
                                         return e;
                                     }];
    fprintf(stderr, "[nt-report] input ring installed (%d events, keyboard/mouse only)\n", NT_INPUT_RING);
}

static void nt_input_ring_dump(const char *why) {
    unsigned n = ntRingN < NT_INPUT_RING ? ntRingN : NT_INPUT_RING;
    double now = NSProcessInfo.processInfo.systemUptime;
    fprintf(stderr,
            "[nt-input] dump (%s): last %u of %u events, newest last; t = seconds before now; x,y = window fraction "
            "(top-left)\n",
            why, n, ntRingN);
    for (unsigned i = 0; i < n; i++) {
        NtEv *r = &ntRing[(ntRingN - n + i) % NT_INPUT_RING];
        fprintf(stderr, "[nt-input] -%.2fs type=%u code=%u x=%.3f y=%.3f mods=0x%lx\n", now - r->t, r->type, r->code,
                r->x, r->y, r->flags & 0xffff0000UL);
    }
}

static nt_marker_owner ntMarker;
static _Atomic int ntMarkerCleared;
static void nt_marker_clear(void) {
    if (atomic_exchange(&ntMarkerCleared, 1))
        return;
    if (ntMarker.owned) {
        nt_marker_clear_owned(&ntMarker);
        fprintf(stderr, "[nt-report] run marker cleared (normal exit)\n");
    }
}
/* Strong override for hle_lifecycle.c's weak stub so graceful _exit(0) paths
 * (svcExitProcess after clicking window X / LockExit, SIGTERM) also clear the run marker. */
void nt_report_clear_marker_on_shutdown(void) {
    nt_marker_clear();
}

static void nt_crash_offer_check(void) {
    char pathBuf[1024];
    if (!nt_report_marker_path(pathBuf, sizeof pathBuf))
        return;
    NSString *path = @(pathBuf);
    [NSFileManager.defaultManager createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    BOOL handoff = nt_report_is_program_handoff() != 0;
    BOOL previous = !handoff && [NSFileManager.defaultManager fileExistsAtPath:path];
    if (!nt_marker_write_owned(&ntMarker, path.fileSystemRepresentation)) {
        fprintf(stderr, "[nt-report] run marker NOT remembered (write failed)\n");
        return;
    }
    atomic_store(&ntMarkerCleared, 0);
    atexit(nt_marker_clear);
    [NSNotificationCenter.defaultCenter
        addObserverForName:NSApplicationWillTerminateNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *n) {
                    (void)n;
                    nt_marker_clear();
                }];
    if (g_win) {
        [NSNotificationCenter.defaultCenter
            addObserverForName:NSWindowWillCloseNotification
                        object:g_win
                         queue:nil
                    usingBlock:^(NSNotification *n) {
                        (void)n;
                        nt_marker_clear();
                    }];
    }
    fprintf(stderr, "[nt-report] run marker set; previous run %s\n",
            previous ? "ended abnormally -> offering a report" : "ended normally");
    if (!previous)
        return;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BOOL ru = [NSLocale.preferredLanguages.firstObject hasPrefix:@"ru"];
            NSAlert *a = [NSAlert new];
            a.messageText = ru ? @"Прошлый запуск игры завершился с ошибкой"
                               : @"The game did not close normally last time";
            a.informativeText =
                ru ? @"Собрать отчёт о проблеме? Он поможет найти причину. Сохранения и ключи в отчёт не попадают."
                   : @"Collect a problem report? It helps find the cause. Saves and keys are never included.";
            [a addButtonWithTitle:ru ? @"Собрать отчёт" : @"Collect report"];
            [a addButtonWithTitle:ru ? @"Не сейчас" : @"Not now"];
            const char *auto_ = getenv("STM_CRASH_OFFER_AUTO");
            void (^answer)(NSModalResponse) = ^(NSModalResponse r) {
                BOOL yes = r == NSAlertFirstButtonReturn;
                fprintf(stderr, "[nt-report] crash offer answered: %s\n", yes ? "collect" : "not now");
                if (yes)
                    [ntReportTarget ntReport:nil];
            };
            if (g_win) {
                [a beginSheetModalForWindow:g_win completionHandler:answer];
                if (auto_ && *auto_)
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                                       [g_win endSheet:a.window
                                            returnCode:strcmp(auto_, "open") == 0 ? NSAlertFirstButtonReturn
                                                                                  : NSAlertSecondButtonReturn];
                                   });
            } else
                answer([a runModal]);
        });
}

static inline void nt_report_menu_install(NSMenu *appMenu) {
    BOOL ru = [NSLocale.preferredLanguages.firstObject hasPrefix:@"ru"];
    ntReportTarget = [NTReportTarget new];
    NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:ru ? @"Сообщить о проблеме…" : @"Report a Problem…"
                                                action:@selector(ntReport:)
                                         keyEquivalent:@"r"];
    it.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    it.target = ntReportTarget;
    [appMenu addItem:it];
    [appMenu addItem:[NSMenuItem separatorItem]];
    fprintf(stderr, "[nt-report] menu item installed (Cmd-Shift-R)\n");
    nt_input_ring_install();
    nt_crash_offer_check();
    const char *c = getenv("STM_REPORT_SELFTEST_CLOSE");
    double cs = c ? atof(c) : 0;
    if (cs > 0 && g_win)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(cs * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            fprintf(stderr, "[nt-report] selftest: performClose like Cmd-Q\n");
            [g_win performClose:nil];
        });
    const char *t = getenv("STM_REPORT_SELFTEST");
    double sec = t ? atof(t) : 0;
    if (sec > 0 && g_win)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSEvent *ev = [NSEvent
                keyEventWithType:NSEventTypeKeyDown
                        location:NSZeroPoint
                   modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagShift
                       timestamp:0
                    windowNumber:0
                         context:nil
                      characters:@"R"
       charactersIgnoringModifiers:@"r"
                         isARepeat:NO
                           keyCode:15];
            [NSApp postEvent:[NSEvent
                                 keyEventWithType:NSEventTypeKeyDown
                                         location:NSZeroPoint
                                    modifierFlags:0
                                        timestamp:NSProcessInfo.processInfo.systemUptime
                                     windowNumber:g_win.windowNumber
                                          context:nil
                                       characters:@"a"
                        charactersIgnoringModifiers:@"a"
                                          isARepeat:NO
                                            keyCode:0]
                   atStart:NO];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC / 2)), dispatch_get_main_queue(), ^{
                BOOL handled = [NSApp.mainMenu performKeyEquivalent:ev];
                fprintf(stderr, "[nt-report] selftest Cmd-Shift-R handled by menu: %d\n", handled);
            });
        });
}

#endif /* !NT_M6B_UNIT_TEST && __OBJC__ */
#endif /* NT_REPORT_MENU_H */