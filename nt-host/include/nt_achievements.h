/* Native Tactics M6b: custom achievements (schema 1). Include before nt_overlay.h in the same translation unit. */
#ifndef NT_ACHIEVEMENTS_H
#define NT_ACHIEVEMENTS_H

#include <fcntl.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(__OBJC__)
#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#include "nt_game_title.h"

static NSString *const NTAchTitle = @NT_MARIO_TITLE_ID;

static void ach_fail(void) {
    [NSException raise:@"NTAchInvalid" format:@"invalid or changing achievement input"];
}
static NSString *ach_hash(NSData *d) {
    unsigned char h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, h);
    NSMutableString *s = [NSMutableString new];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++)
        [s appendFormat:@"%02x", h[i]];
    return s;
}
static BOOL ach_save_name(NSString *s) {
    return [s rangeOfString:@"^RKB[A-Za-z0-9_]*\\.SAVE$" options:NSRegularExpressionSearch].location != NSNotFound;
}
static NSString *ach_save_dir(NSString *root) {
    NSFileManager *fm = NSFileManager.defaultManager;
    root = root.stringByStandardizingPath;
    if ([fm fileExistsAtPath:[root stringByAppendingPathComponent:@"RKB_Profile.SAVE"]])
        return root;
    NSMutableArray *found = [NSMutableArray new];
    for (NSString *base in @[ root, [root stringByAppendingPathComponent:@"profile"] ]) {
        NSString *sd = [base stringByAppendingPathComponent:@"save"];
        for (NSString *name in [fm contentsOfDirectoryAtPath:sd error:nil]) {
            if ([name rangeOfString:@"^[a-fA-F0-9]{32}$" options:NSRegularExpressionSearch].location == NSNotFound)
                continue;
            NSString *dir = [[sd stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"user"];
            if ([fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"RKB_Profile.SAVE"]])
                [found addObject:dir];
        }
    }
    if (found.count != 1)
        ach_fail();
    return found[0];
}
static NSArray *ach_files(NSString *root) {
    NSMutableArray *ps = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil])
        if (ach_save_name(name)) {
            NSString *p = [root stringByAppendingPathComponent:name];
            struct stat s;
            if (lstat(p.fileSystemRepresentation, &s) || !S_ISREG(s.st_mode))
                ach_fail();
            [ps addObject:name];
        }
    if (![ps containsObject:@"RKB_Profile.SAVE"])
        ach_fail();
    return [ps sortedArrayUsingSelector:@selector(compare:)];
}
static NSString *ach_fingerprint(NSString *root) {
    NSMutableData *d = [NSMutableData new];
    for (NSString *name in ach_files(root)) {
        struct stat s;
        if (stat([root stringByAppendingPathComponent:name].fileSystemRepresentation, &s))
            ach_fail();
        [d appendData:[name dataUsingEncoding:NSUTF8StringEncoding]];
        char zero = 0;
        [d appendBytes:&zero length:1];
        NSString *v = [NSString stringWithFormat:@"%lld:%ld:%lld\n", (long long)s.st_mtimespec.tv_sec,
                                                                 (long)s.st_mtimespec.tv_nsec, (long long)s.st_size];
        [d appendData:[v dataUsingEncoding:NSUTF8StringEncoding]];
    }
    return ach_hash(d);
}
static NSDictionary *ach_namespace(NSString *path) {
    if (![NSFileManager.defaultManager fileExistsAtPath:path])
        return @{};
    NSData *bytes = [NSData dataWithContentsOfFile:path];
    NSDictionary *data = bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
    if (![data isKindOfClass:NSDictionary.class] || ![data[@"myElements"] isKindOfClass:NSArray.class])
        ach_fail();
    NSMutableDictionary *out = [NSMutableDictionary new];
    for (NSDictionary *e in data[@"myElements"]) {
        if (![e isKindOfClass:NSDictionary.class] || ![e[@"myNamespace"] isKindOfClass:NSString.class] ||
            ![e[@"myData"] isKindOfClass:NSDictionary.class] || out[e[@"myNamespace"]])
            ach_fail();
        out[e[@"myNamespace"]] = e[@"myData"];
    }
    return out;
}
static NSArray *ach_summary_groups(NSDictionary *profile) {
    NSDictionary *summary = profile[@"ProfileSummary"] ?: @{};
    if (![summary isKindOfClass:NSDictionary.class])
        ach_fail();
    NSArray *groups = summary[@"mySlotsInfos"] ?: @[];
    if (![groups isKindOfClass:NSArray.class])
        ach_fail();
    for (NSDictionary *g in groups) {
        if (![g isKindOfClass:NSDictionary.class])
            ach_fail();
        NSArray *ss = g[@"SlotsSummaries"] ?: @[];
        if (![ss isKindOfClass:NSArray.class])
            ach_fail();
        for (id s in ss)
            if (![s isKindOfClass:NSDictionary.class])
                ach_fail();
    }
    return groups;
}
static NSArray *ach_documents(NSString *root) {
    NSDictionary *profile = ach_namespace([root stringByAppendingPathComponent:@"RKB_Profile.SAVE"]);
    NSArray *groups = ach_summary_groups(profile);
    NSMutableArray *docs = [NSMutableArray new];
    for (int i = 1; i <= 3; i++) {
        NSString *f = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"RKB%d_Slot.SAVE", i]];
        if (![NSFileManager.defaultManager fileExistsAtPath:f])
            continue;
        NSMutableArray *summaries = [NSMutableArray new];
        for (NSDictionary *g in groups) {
            NSArray *ss = g[@"SlotsSummaries"];
            if (ss.count >= (NSUInteger)i)
                [summaries addObject:ss[i - 1]];
        }
        [docs addObject:@{
            @"slot" : ach_namespace(f),
            @"world" : ach_namespace([root stringByAppendingPathComponent:[NSString stringWithFormat:@"RKB%d_WorldProgress.SAVE", i]]),
            @"summaries" : summaries,
            @"dlc" : ach_namespace([root stringByAppendingPathComponent:[NSString stringWithFormat:@"RKB%d_DK_Slot.SAVE", i]]),
            @"dlcWorld" : ach_namespace([root stringByAppendingPathComponent:[NSString stringWithFormat:@"RKB%d_DK_WorldProgress.SAVE", i]])
        }];
    }
    return docs;
}
static BOOL ach_number(id v) {
    return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID() &&
           isfinite([v doubleValue]);
}
static NSArray *ach_values(id obj, NSArray *path) {
    NSArray *current = @[ obj ];
    for (id key in path) {
        NSMutableArray *next = [NSMutableArray new];
        for (id v in current) {
            if ([key isEqual:@"*"]) {
                if ([v isKindOfClass:NSArray.class])
                    [next addObjectsFromArray:v];
                else if ([v isKindOfClass:NSDictionary.class])
                    for (id k in [[v allKeys] sortedArrayUsingSelector:@selector(compare:)])
                        [next addObject:v[k]];
            } else if (ach_number(key) && floor([key doubleValue]) == [key doubleValue]) {
                NSInteger i = [key integerValue];
                if ([v isKindOfClass:NSArray.class] && i >= 0 && (NSUInteger)i < [v count])
                    [next addObject:v[i]];
            } else if ([v isKindOfClass:NSDictionary.class] && v[key])
                [next addObject:v[key]];
        }
        current = next;
    }
    return current;
}
static NSArray *ach_measure(id doc, NSDictionary *rule) {
    if (rule[@"all"] || rule[@"any"]) {
        BOOL all = rule[@"all"] != nil, ok = all;
        NSArray *rs = rule[all ? @"all" : @"any"];
        if (!rs.count)
            ach_fail();
        for (NSDictionary *r in rs) {
            BOOL v = [ach_measure(doc, r)[0] boolValue];
            ok = all ? (ok && v) : (ok || v);
        }
        return @[ @(ok), @(ok), @1 ];
    }
    NSString *op = rule[@"op"];
    if (![rule[@"path"] isKindOfClass:NSArray.class])
        ach_fail();
    NSArray *vs = ach_values(doc, rule[@"path"]);
    double n = 0, target = 1;
    if ([op isEqual:@"count"]) {
        for (id v in vs)
            if (!rule[@"where"] || [ach_measure(v, rule[@"where"])[0] boolValue])
                n++;
        target = [rule[@"gte"] doubleValue];
    } else if ([op isEqual:@"gte"]) {
        for (id v in vs)
            if (ach_number(v))
                n = fmax(n, [v doubleValue]);
        target = [rule[@"gte"] doubleValue];
    } else if ([op isEqual:@"exists"])
        n = vs.count > 0;
    else if ([op isEqual:@"true"]) {
        for (id v in vs)
            if ([v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID() &&
                [v boolValue])
                n = 1;
    } else
        ach_fail();
    return @[ @(n >= target), @(n), @(target) ];
}
static void ach_validate_rule(NSDictionary *r, int depth) {
    if (depth > 8 || ![r isKindOfClass:NSDictionary.class])
        ach_fail();
    if (r[@"all"] || r[@"any"]) {
        NSString *op = r[@"all"] ? @"all" : @"any";
        NSArray *rs = r[op];
        if (r.count != 1 || ![rs isKindOfClass:NSArray.class] || rs.count < 1 || rs.count > 64)
            ach_fail();
        for (NSDictionary *child in rs)
            ach_validate_rule(child, depth + 1);
        return;
    }
    NSString *op = r[@"op"];
    NSArray *path = r[@"path"];
    if (![@[ @"count", @"gte", @"exists", @"true" ] containsObject:op] || ![path isKindOfClass:NSArray.class] ||
        path.count > 32)
        ach_fail();
    for (id k in path)
        if (!([k isKindOfClass:NSString.class] && [k length] > 0 && [k length] <= 128) &&
            !(ach_number(k) && [k doubleValue] >= 0 && floor([k doubleValue]) == [k doubleValue]))
            ach_fail();
    NSMutableSet *allowed = [NSMutableSet setWithArray:@[ @"op", @"path" ]];
    if ([op isEqual:@"count"] || [op isEqual:@"gte"]) {
        [allowed addObject:@"gte"];
        if (!ach_number(r[@"gte"]) || [r[@"gte"] doubleValue] <= 0)
            ach_fail();
    }
    if ([op isEqual:@"count"])
        [allowed addObject:@"where"];
    for (id k in r)
        if (![allowed containsObject:k])
            ach_fail();
    if (r[@"where"])
        ach_validate_rule(r[@"where"], depth + 1);
}

static void ach_validate(NSDictionary *r) {
    if (![r isKindOfClass:NSDictionary.class] || !ach_number(r[@"schema"]) || [r[@"schema"] doubleValue] != 1 ||
        ![r[@"aggregation"] isEqual:@"bestSlot"] || !ach_number(r[@"rulesVersion"]) || [r[@"rulesVersion"] doubleValue] < 1)
        ach_fail();
    NSString *title = r[@"titleId"];
    if (![NTAchTitle isEqual:title])
        ach_fail();
    NSArray *as = r[@"achievements"];
    if (![as isKindOfClass:NSArray.class] || as.count < 1 || as.count > 128)
        ach_fail();
    NSMutableSet *ids = [NSMutableSet new];
    for (NSDictionary *a in as) {
        if (![a isKindOfClass:NSDictionary.class])
            ach_fail();
        NSString *ident = a[@"id"];
        if (![ident isKindOfClass:NSString.class] ||
            [ident rangeOfString:@"^[a-z][a-z0-9_]{0,63}$" options:NSRegularExpressionSearch].location == NSNotFound ||
            [ids containsObject:ident])
            ach_fail();
        [ids addObject:ident];
        ach_validate_rule(a[@"rule"], 0);
    }
}

static inline void nt_ach_validate_rules(NSDictionary *rules) {
    ach_validate(rules);
}

static NSDictionary *ach_evaluate_copy(NSString *root, NSDictionary *rules) {
    ach_validate(rules);
    NSArray *docs = ach_documents(root);
    NSMutableArray *unlocked = [NSMutableArray new];
    NSMutableDictionary *progress = [NSMutableDictionary new];
    for (NSDictionary *a in rules[@"achievements"]) {
        BOOL ok = NO;
        double current = 0, target = [ach_measure(@{}, a[@"rule"])[2] doubleValue];
        for (NSDictionary *d in docs) {
            NSArray *m = ach_measure(d, a[@"rule"]);
            ok |= [m[0] boolValue];
            current = fmax(current, [m[1] doubleValue]);
        }
        if (ok)
            [unlocked addObject:a[@"id"]];
        if ([a[@"progress"] boolValue])
            progress[a[@"id"]] = @{ @"current" : @(fmin(current, target)), @"target" : @(target) };
    }
    return @{ @"unlocked" : [unlocked sortedArrayUsingSelector:@selector(compare:)], @"progress" : progress };
}

static inline NSDictionary *nt_ach_eval_unlocked(NSString *root, NSDictionary *rules) {
    return ach_evaluate_copy(root, rules);
}

static NSDictionary *ach_evaluate(NSString *input, NSDictionary *rules, NSString **fp) {
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"nt-ach-" stringByAppendingString:
                                                                                              NSUUID.UUID.UUIDString]];
    NSFileManager *fm = NSFileManager.defaultManager;
    @try {
        NSString *root = ach_save_dir(input), *before = ach_fingerprint(root);
        if (![fm createDirectoryAtPath:tmp withIntermediateDirectories:NO attributes:@{ NSFilePosixPermissions : @0700 }
                                  error:nil])
            ach_fail();
        for (NSString *n in ach_files(root))
            if (![fm copyItemAtPath:[root stringByAppendingPathComponent:n] toPath:[tmp stringByAppendingPathComponent:n]
                              error:nil])
                ach_fail();
        if (![before isEqual:ach_fingerprint(root)] || ![before isEqual:ach_fingerprint(tmp)])
            ach_fail();
        NSDictionary *result = ach_evaluate_copy(tmp, rules);
        if (fp)
            *fp = before;
        return result;
    } @finally {
        [fm removeItemAtPath:tmp error:nil];
    }
}

static NSString *ach_support(void) {
    const char *v = getenv("STM_ACHIEVEMENTS_PROFILE");
    if (v && *v)
        return @(v);
    v = getenv("SWITCHTOMAC_SUPPORT");
    if (v && *v)
        return @(v);
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Native Tactics"];
}
static NSString *ach_state_path(NSString *title) {
    return [[ach_support() stringByAppendingPathComponent:@"achievements"]
        stringByAppendingPathComponent:[title stringByAppendingString:@".json"]];
}
static NSDictionary *ach_read_state(NSString *title) {
    NSData *d = [NSData dataWithContentsOfFile:ach_state_path(title)];
    if (!d)
        return @{};
    id x = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![x isKindOfClass:NSDictionary.class] || ![x[@"schema"] isEqual:@1] || ![x[@"titleId"] isEqual:title])
        ach_fail();
    id unlocked = x[@"unlocked"], progress = x[@"progress"];
    if ((unlocked && ![unlocked isKindOfClass:NSDictionary.class]) ||
        (progress && ![progress isKindOfClass:NSDictionary.class]))
        ach_fail();
    return x;
}
static NSDictionary *ach_merge(NSDictionary *result, NSString *fp, NSDictionary *rules) {
    NSString *title = rules[@"titleId"], *path = ach_state_path(title);
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES
                   attributes:@{ NSFilePosixPermissions : @0700 }
                        error:nil];
    int fd = open([[path stringByDeletingPathExtension] stringByAppendingPathExtension:@"lock"].fileSystemRepresentation,
                  O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
    if (fd < 0)
        ach_fail();
    @try {
        if (flock(fd, LOCK_EX))
            ach_fail();
        NSDictionary *old = ach_read_state(title);
        NSMutableDictionary *unlocked = [old[@"unlocked"] mutableCopy] ?: [NSMutableDictionary new],
                            *progress = [old[@"progress"] mutableCopy] ?: [NSMutableDictionary new];
        NSISO8601DateFormatter *df = [NSISO8601DateFormatter new];
        NSString *now = [df stringFromDate:NSDate.date];
        for (NSString *ident in result[@"unlocked"])
            if (!unlocked[ident] || [now compare:unlocked[ident]] == NSOrderedAscending)
                unlocked[ident] = now;
        for (NSString *ident in result[@"progress"]) {
            NSDictionary *p = result[@"progress"][ident];
            progress[ident] = @{
                @"current" : @(fmax([progress[ident][@"current"] doubleValue], [p[@"current"] doubleValue])),
                @"target" : p[@"target"]
            };
        }
        NSDictionary *state = @{
            @"schema" : @1,
            @"titleId" : title,
            @"rulesVersion" : rules[@"rulesVersion"],
            @"unlocked" : unlocked,
            @"progress" : progress,
            @"lastEvaluated" : now,
            @"saveFingerprint" : fp
        };
        NSData *data = [NSJSONSerialization dataWithJSONObject:state options:NSJSONWritingSortedKeys error:nil];
        NSString *tmp =
            [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                                                   [@".ach-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        @try {
            int out = open(tmp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0600);
            if (out < 0)
                ach_fail();
            BOOL ok = YES;
            const char *b = data.bytes;
            size_t left = data.length;
            while (left) {
                ssize_t n = write(out, b, left);
                if (n <= 0) {
                    ok = NO;
                    break;
                }
                left -= (size_t)n;
                b += n;
            }
            if (fsync(out))
                ok = NO;
            close(out);
            if (!ok || rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation))
                ach_fail();
        } @finally {
            [fm removeItemAtPath:tmp error:nil];
        }
        return state;
    } @finally {
        flock(fd, LOCK_UN);
        close(fd);
    }
}

/* Shared with nt_overlay.h in the same translation unit (published on main queue). */
static NSDictionary *ntAchRules, *ntAchState;
/* Worker-queue private rules reference to avoid cross-thread strong-ivar races. */
static NSDictionary *ntAchQueueRules;
static dispatch_queue_t ntAchQueue;
static dispatch_source_t ntAchTimer;
static dispatch_semaphore_t ntAchGate;
static NSString *ntAchLastFingerprint;
static NSString *ntAchPendingSave;

static void nt_ach_request(BOOL force);
static void nt_ach_exit(void);

static inline NSString *nt_ach_rules_path(void) {
    const char *e = getenv("STM_ACH_RULES");
    if (e && *e)
        return @(e);
    NSString *exe =
        [[NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments.firstObject ?: @""].URLByResolvingSymlinksInPath path];
    NSRange r = [exe rangeOfString:@".app/" options:NSBackwardsSearch];
    if (r.location == NSNotFound)
        return nil;
    NSString *res = [[exe substringToIndex:r.location + 4] stringByAppendingPathComponent:@"Contents/Resources/achievements"];
    return [res stringByAppendingPathComponent:[NTAchTitle stringByAppendingString:@".achievements.json"]];
}

static NSString *nt_ach_save_root(NSString *hint) {
    if (hint.length)
        return hint;
    const char *prof = getenv("STM_ACHIEVEMENTS_PROFILE");
    if (prof && *prof)
        return @(prof);
    const char *dm = getenv("DM_SAVE");
    return dm && *dm ? @(dm) : @"user-data";
}

#ifndef runtime_fs_save_busy
static inline int runtime_fs_save_busy(void) {
    return 0;
}
#endif

static void (*ntAchHandler)(const char *save_dir);
static _Atomic int ntAchInited;
#ifdef NT_M6B_UNIT_TEST
static _Atomic int ntAchCommitReturns; /* bumped when on_save_commit returns to caller */
static _Atomic int ntAchAsyncRan;      /* bumped after async init/eval finishes */
#endif

static char ntAchQueueKey;
static inline void nt_achievements_ensure_queue(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ntAchQueue = dispatch_queue_create("nativetactics.achievements", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(ntAchQueue, &ntAchQueueKey, (void *)&ntAchQueueKey, NULL);
        ntAchGate = dispatch_semaphore_create(1);
        atexit(nt_ach_exit);
    });
}

/* Disk I/O for rules/state — only on ntAchQueue, never under FS commit locks. */
static void nt_ach_init_from_disk(void) {
    if (atomic_load(&ntAchInited))
        return;
    NSString *path = nt_ach_rules_path();
    NSData *d = path ? [NSData dataWithContentsOfFile:path] : nil;
    NSDictionary *parsedRules = nil;
    if (d) {
        id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if ([obj isKindOfClass:NSDictionary.class])
            parsedRules = obj;
    }
    @try {
        if (parsedRules)
            ach_validate(parsedRules);
    } @catch (NSException *e) {
        (void)e;
        parsedRules = nil;
        fprintf(stderr, "[nt-ach] invalid rules; disabled\n");
    }
    NSDictionary *parsedState = @{};
    @try {
        parsedState = ach_read_state(parsedRules[@"titleId"] ?: NTAchTitle);
    } @catch (NSException *e) {
        (void)e;
        parsedState = @{};
    }
    ntAchQueueRules = parsedRules;
#ifdef NT_M6B_UNIT_TEST
    ntAchRules = parsedRules;
    ntAchState = parsedState;
#else
    dispatch_async(dispatch_get_main_queue(), ^{
        ntAchRules = parsedRules;
        ntAchState = parsedState;
    });
#endif
    if (!ntAchTimer && ntAchQueue) {
        ntAchTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, ntAchQueue);
        dispatch_source_set_timer(ntAchTimer, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC),
                                  120 * NSEC_PER_SEC, 5 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(ntAchTimer, ^{ nt_ach_request(NO); });
        dispatch_resume(ntAchTimer);
    }
    atomic_store(&ntAchInited, 1);
}

static void nt_ach_default_handler(const char *save_dir) {
    /* Never touch disk here — commit_mount_locked must return immediately. */
    nt_achievements_ensure_queue();
    NSString *copied = (save_dir && *save_dir) ? @(save_dir) : nil;
    dispatch_async(ntAchQueue, ^{
        if (copied)
            ntAchPendingSave = copied;
        nt_ach_init_from_disk();
        nt_ach_request(YES);
#ifdef NT_M6B_UNIT_TEST
        atomic_fetch_add(&ntAchAsyncRan, 1);
#endif
    });
}

static inline void nt_achievements_set_handler(void (*handler)(const char *save_dir)) {
    ntAchHandler = handler;
}

static inline void nt_achievements_start(void) {
    if (!nt_is_kingdom_battle(DM_GAME_ID))
        return;
    /* Queue only on caller thread; rules load happens on ntAchQueue. */
    nt_achievements_ensure_queue();
    dispatch_async(ntAchQueue, ^{ nt_ach_init_from_disk(); });
}

static void nt_ach_request(BOOL force) {
    if (!nt_is_kingdom_battle(DM_GAME_ID))
        return;
    nt_achievements_ensure_queue();
    /* When already on ntAchQueue (from commit handler), do work inline after init. */
    void (^body)(void) = ^{
        nt_ach_init_from_disk();
        NSDictionary *rules = ntAchQueueRules;
        if (!rules || dispatch_semaphore_wait(ntAchGate, DISPATCH_TIME_NOW))
            return;
#ifdef NT_M6B_UNIT_TEST
        (void)force;
        @autoreleasepool {
            @try {
                NSString *root = ach_save_dir(nt_ach_save_root(ntAchPendingSave)), *fp = ach_fingerprint(root);
                NSDictionary *result = ach_evaluate(root, rules, &fp);
                ach_merge(result, fp, rules);
                ntAchLastFingerprint = fp;
                ntAchPendingSave = nil;
            } @catch (NSException *e) {
                (void)e;
                fprintf(stderr, "[nt-ach] evaluation skipped: invalid or changing input\n");
            } @finally {
                dispatch_semaphore_signal(ntAchGate);
            }
        }
#else
        @autoreleasepool {
            @try {
                BOOL busy = runtime_fs_save_busy();
                if (force && busy) {
                    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 2.0;
                    while (busy) {
                        NSTimeInterval remaining = deadline - NSProcessInfo.processInfo.systemUptime;
                        if (remaining <= 0)
                            break;
                        [NSThread sleepForTimeInterval:MIN(0.02, remaining)];
                        busy = runtime_fs_save_busy();
                    }
                }
                if (force && busy) {
                    fprintf(stderr, "[nt-ach] skipped: save busy\n");
                    return;
                }
                NSString *root = ach_save_dir(nt_ach_save_root(ntAchPendingSave)), *fp = ach_fingerprint(root);
                if (!force && [fp isEqual:ntAchLastFingerprint]) {
                    NSDictionary *cached = ach_read_state(rules[@"titleId"]);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (![ntAchState isEqual:cached])
                            ntAchState = cached;
                    });
                    return;
                }
                if (!force && busy) {
                    fprintf(stderr, "[nt-ach] skipped: save busy\n");
                    return;
                }
                NSDictionary *result = ach_evaluate(root, rules, &fp);
                NSDictionary *before = ach_read_state(rules[@"titleId"]);
                NSDictionary *state = ach_merge(result, fp, rules);
                ntAchLastFingerprint = fp;
                ntAchPendingSave = nil;
                NSUInteger count = [state[@"unlocked"] count], prior = [before[@"unlocked"] count];
                fprintf(stderr, "[nt-ach] eval unlocked=%lu/%lu new=%lu\n", (unsigned long)count,
                        (unsigned long)[rules[@"achievements"] count], (unsigned long)(count - prior));
                dispatch_async(dispatch_get_main_queue(), ^{
                    ntAchState = state;
                });
            } @catch (NSException *e) {
                (void)e;
                fprintf(stderr, "[nt-ach] evaluation skipped: invalid or changing input\n");
            } @finally {
                dispatch_semaphore_signal(ntAchGate);
            }
        }
#endif
    };
    if (dispatch_get_specific(&ntAchQueueKey) == &ntAchQueueKey)
        body();
    else
        dispatch_async(ntAchQueue, body);
}

static void nt_ach_exit(void) {
    if (!ntAchGate || runtime_fs_save_busy())
        return;
    if (dispatch_semaphore_wait(ntAchGate, DISPATCH_TIME_NOW))
        return;
    dispatch_semaphore_signal(ntAchGate);
    nt_ach_request(NO);
    if (!dispatch_semaphore_wait(ntAchGate, dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC)))
        dispatch_semaphore_signal(ntAchGate);
}

/* Strong definition for the host TU (front_mac.m). hle_fs.c calls a weak stub that
   this symbol overrides when the front end is linked. */
void nt_achievements_on_save_commit(const char *save_dir) {
    if (!nt_is_kingdom_battle(DM_GAME_ID))
        return;
    if (ntAchHandler)
        ntAchHandler(save_dir);
    else
        nt_ach_default_handler(save_dir);
#ifdef NT_M6B_UNIT_TEST
    atomic_fetch_add(&ntAchCommitReturns, 1);
#endif
}

#else /* !__OBJC__ */

/* C TUs (hle_fs.c) get a weak no-op; front_mac.m provides the strong ObjC body. */
__attribute__((weak)) void nt_achievements_on_save_commit(const char *save_dir) {
    (void)save_dir;
}
static inline void nt_achievements_start(void) {}
static inline void nt_achievements_set_handler(void (*handler)(const char *save_dir)) {
    (void)handler;
}

#endif /* __OBJC__ */
#endif /* NT_ACHIEVEMENTS_H */
