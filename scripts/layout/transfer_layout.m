// Build against the same patched host checkout used by the launcher.
// clang -fobjc-arc -framework Foundation -I "$NX/dm/host" transfer_layout.m -o transfer_layout
// --games takes two standard bundle IDs, --profiles takes two existing nxnative GameProfile JSON files.
// The controls are the only data transferred. No save archives, environment files or games are opened.
#import <Foundation/Foundation.h>
#include "input_map.h"
#include <sys/stat.h>

static int fail(const char *text) { fprintf(stderr, "%s\n", text); return 1; }
static BOOL title(NSString *s) {
    return [s isKindOfClass:NSString.class] && s.length == 16 &&
        [s rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location == NSNotFound;
}
static BOOL game(NSString *s) {
    return [s hasPrefix:@"org.nxnative."] && title([s substringFromIndex:@"org.nxnative.".length]) && [s isEqual:s.lowercaseString];
}
static NSData *regular(NSString *path) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || st.st_nlink != 1) return nil;
    return [NSData dataWithContentsOfFile:path];
}
static NSMutableDictionary *profile(NSData *bytes) {
    if (!bytes) return nil;
    NSMutableDictionary *p = [NSJSONSerialization JSONObjectWithData:bytes options:NSJSONReadingMutableContainers error:NULL];
    if (![p isKindOfClass:NSMutableDictionary.class] || ![p[@"engine"] isEqual:@"nxnative"] ||
        !title(p[@"title_id"]) || ![p[@"name"] isKindOfClass:NSString.class]) return nil;
    if (!p[@"system"]) p[@"system"] = [NSMutableDictionary dictionary];
    if (![p[@"system"] isKindOfClass:NSMutableDictionary.class]) return nil;
    if (!p[@"system"][@"game_env"]) p[@"system"][@"game_env"] = [NSMutableDictionary dictionary];
    return [p[@"system"][@"game_env"] isKindOfClass:NSMutableDictionary.class] ? p : nil;
}
static NSDictionary *readPrefs(NSString *domain, NSArray *keys) {
    CFStringRef app = (__bridge CFStringRef)domain;
    if (!CFPreferencesAppSynchronize(app)) return nil;
    NSDictionary *saved = CFBridgingRelease(CFPreferencesCopyMultiple((__bridge CFArrayRef)keys, app,
                                      kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    if (!saved) return nil;
    for (NSString *key in keys) {
        CFStringRef k = (__bridge CFStringRef)key;
        id effective = CFBridgingRelease(CFPreferencesCopyAppValue(k, app));
        if (CFPreferencesAppValueIsForced(k, app) || (effective != saved[key] && ![effective isEqual:saved[key]])) return nil;
    }
    return saved;
}
static BOOL storePrefs(NSString *domain, NSDictionary *set, NSArray *remove) {
    CFStringRef app = (__bridge CFStringRef)domain;
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)set, (__bridge CFArrayRef)remove, app,
                             kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    return CFPreferencesAppSynchronize(app);
}

int main(int argc, const char **argv) { @autoreleasepool {
    const char *usage = "transfer_layout (--games org.nxnative.<id> org.nxnative.<id> | --profiles FROM.json TO.json) [--keyboard | --pad] [--apply [--replace]]\n"
        "Close both games first. Preview by default. Only DM_KEYMAP and DM_PAD_MAP are copied.\n"
        "Saved choices can be disabled or overridden by the environment and env.txt. Profiles take effect on rebuild.";
    if (argc < 4) return fail(usage);
    BOOL json = !strcmp(argv[1], "--profiles"), apply = NO, replace = NO, keyboard = NO, pad = NO;
    if (!json && strcmp(argv[1], "--games")) return fail(usage);
    for (int i = 4; i < argc; i++) {
        if (!strcmp(argv[i], "--apply")) apply = YES;
        else if (!strcmp(argv[i], "--replace")) replace = YES;
        else if (!strcmp(argv[i], "--keyboard")) keyboard = YES;
        else if (!strcmp(argv[i], "--pad")) pad = YES;
        else return fail(usage);
    }
    if ((keyboard && pad) || (replace && !apply)) return fail(usage);
    NSString *src = [NSString stringWithUTF8String:argv[2]], *dst = [NSString stringWithUTF8String:argv[3]];
    if (!src || !dst || [src isEqual:dst]) return fail("Choose two different games.");
    NSMutableArray *keys = [NSMutableArray array];
    if (!pad) [keys addObject:json ? @"DM_KEYMAP" : @"launcher.DM_KEYMAP"];
    if (!keyboard) [keys addObject:json ? @"DM_PAD_MAP" : @"launcher.DM_PAD_MAP"];
    NSDictionary *from, *to;
    NSMutableDictionary *out = nil;
    NSData *original = nil;
    if (json) {
        original = regular(dst);
        NSMutableDictionary *in = profile(regular(src)); out = profile(original);
        if (!in || !out || [in[@"title_id"] caseInsensitiveCompare:out[@"title_id"]] == NSOrderedSame)
            return fail("Expected separate regular nxnative profiles for two different title IDs.");
        from = in[@"system"][@"game_env"]; to = out[@"system"][@"game_env"];
    } else {
        if (!game(src) || !game(dst)) return fail("Expected standard lowercase org.nxnative.<16 hex digits> game bundle IDs.");
        from = readPrefs(src, keys); to = readPrefs(dst, keys);
        if (!from || !to) return fail("Cannot verify preferences, or a setting is managed or inherited.");
    }
    BOOL conflict = NO, found = NO;
    NSMutableDictionary *changes = [NSMutableDictionary dictionary], *previous = [NSMutableDictionary dictionary];
    NSMutableArray *added = [NSMutableArray array];
    for (NSString *key in keys) {
        NSString *s = from[key];
        if (!s) continue;
        found = YES;
        if (![s isKindOfClass:NSString.class] || !s.UTF8String ||
            strlen(s.UTF8String) != [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding] ||
            strlen(s.UTF8String) >= 1024 || !input_map_valid(s.UTF8String, [key hasSuffix:@"DM_PAD_MAP"]))
            return fail("Invalid source layout. No settings changed.");
        if ([s isEqual:to[key]]) continue;
        changes[key] = s;
        if (to[key]) { previous[key] = to[key]; conflict = YES; }
        else [added addObject:key];
    }
    if (!found) return fail("Source contains no selected layout.");
    if (!changes.count) { puts("Already identical. No changes."); return 0; }
    printf("Target %s\n", dst.UTF8String);
    for (NSString *k in keys) if (changes[k]) printf("%s %s\n", to[k] ? "Replace" : "Add", k.UTF8String);
    if (!apply) { puts(conflict ? "Preview only. To replace, use --apply --replace." : "Preview only. To transfer, use --apply."); return 0; }
    if (conflict && !replace) return fail("Local layout differs. Explicit --replace required. No settings changed.");
    NSMutableDictionary *merged = [to mutableCopy]; [merged addEntriesFromDictionary:changes];
    if (json) {
        if (merged.count > 256) return fail("Too many profile environment variables.");
        out[@"system"][@"game_env"] = merged;
        NSData *bytes = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:NULL];
        if (!bytes || ![profile(bytes) isEqual:out] || ![regular(dst) isEqual:original])
            return fail("Profile cannot be preserved or changed since it was read.");
        if (![bytes writeToFile:dst options:NSDataWritingAtomic error:NULL] || ![regular(dst) isEqual:bytes])
            return fail("Cannot write or verify target profile.");
        puts("Transferred. Rebuild the target game to apply the profile.");
    } else {
        if (![readPrefs(dst, keys) isEqual:to]) return fail("Local settings changed. Run a fresh preview.");
        if (!storePrefs(dst, changes, @[]) || ![readPrefs(dst, keys) isEqual:merged]) {
            if (!storePrefs(dst, previous, added) || ![readPrefs(dst, keys) isEqual:to])
                return fail("Write failed and rollback could not be verified. Check the target layout.");
            return fail("Write failed. Previous layout restored.");
        }
        puts("Transferred. Explicit environment values and env.txt take precedence. DM_SAVED_CHOICES=0 disables saved choices.");
    }
    return 0;
} }
