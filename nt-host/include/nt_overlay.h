/* Native Tactics M6b: in-game overlay (Cmd-Shift-P). Include after nt_achievements.h and nt_remote.h in the same TU. */
#ifndef NT_OVERLAY_H
#define NT_OVERLAY_H

#include <stdatomic.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if !defined(__OBJC__)
typedef unsigned long NSUInteger;
#endif

static _Atomic int nt_overlay_input_block;
static int nt_overlay_open;
static NSUInteger nt_overlay_eat_up;

static inline int nt_overlay_is_open(void) {
    return nt_overlay_open;
}

static inline void nt_overlay_set_input_block(int on) {
    atomic_store(&nt_overlay_input_block, on ? 1 : 0);
}

static inline int nt_overlay_input_blocked(void) {
    return atomic_load(&nt_overlay_input_block);
}

/* Full UTF-8 path (dir + '/' + name) must be < 1024 bytes — nvn shot queue silently truncates at 1023. */
static inline int nt_overlay_shot_full_ok(const char *dir, const char *name) {
    if (!dir || !*dir || !name || !*name)
        return 0;
    size_t n = strlen(dir) + 1 + strlen(name); /* bytes without NUL */
    return n < 1024;
}
static inline int nt_overlay_shot_dir(char *out, size_t n) {
    if (!out || n < 2)
        return 0;
    const char *o = getenv("STM_OVERLAY_SHOT_DIR");
    if (o && *o) {
        if (strlen(o) + 1 > n)
            return 0;
        memcpy(out, o, strlen(o) + 1);
        return 1;
    }
    const char *home = getenv("HOME");
    if (!home)
        home = "";
    const char *suffix = "Pictures/Native Tactics";
    size_t need = strlen(home) + 1 + strlen(suffix) + 1;
    if (need > n)
        return 0;
    if (home[0])
        snprintf(out, n, "%s/%s", home, suffix);
    else
        snprintf(out, n, "%s", suffix);
    return 1;
}

static inline int nt_overlay_headless(void) {
    const char *w = getenv("DM_WINDOW");
    if (!w || !*w)
        return 1;
#if defined(__OBJC__) && !defined(NT_M6B_UNIT_TEST)
    extern NSWindow *g_win;
    if (!g_win)
        return 1;
#endif
    return 0;
}

#if defined(NT_M6B_UNIT_TEST)

static inline void nt_overlay_open_fn(void) {
    if (nt_overlay_headless())
        return;
    nt_overlay_open = 1;
    nt_overlay_set_input_block(1);
    fprintf(stderr, "[nt-overlay] opened (unit test)\n");
}
static inline void nt_overlay_close_fn(void) {
    if (!nt_overlay_open)
        return;
    nt_overlay_open = 0;
    nt_overlay_set_input_block(0);
    fprintf(stderr, "[nt-overlay] closed (unit test)\n");
}
static inline void nt_overlay_toggle(void) {
    if (nt_overlay_headless())
        return;
    if (nt_overlay_open)
        nt_overlay_close_fn();
    else
        nt_overlay_open_fn();
}

#else
#if defined(__OBJC__)

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#include "nt_game_title.h"

/* g_win: front_mac.m must #include this header AFTER its static NSWindow *g_win. */
extern void dm_gfx_shot_at(long frames, const char *path);

#ifndef bootStartNS
static uint64_t bootStartNS;
__attribute__((constructor)) static void nt_ov_boot_init(void) {
    if (!bootStartNS)
        bootStartNS = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}
#endif
#ifndef textEntryOpen
static int textEntryOpen;
#endif

static inline void runtime_input_overlay_block(int on) { nt_overlay_set_input_block(on); }
static inline uint64_t runtime_now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static inline const char *front_game_name(void) { return "Native Tactics"; }

__attribute__((weak)) _Atomic int g_nt_present_fps = -1;

#ifndef dm_gfx_fps_now
static inline int dm_gfx_fps_now(int *gen) {
    if (gen)
        *gen = 0;
    return atomic_load_explicit(&g_nt_present_fps, memory_order_relaxed);
}
#endif
#ifndef shortcut_text
static inline NSString *shortcut_text(void) {
    return @"Keyboard shortcuts follow on-screen hints.";
}
#endif
#ifndef runtime_input_uses_native_keyboard
static inline int runtime_input_uses_native_keyboard(void) {
    return 0;
}
#endif

/* nt_achievements.h / nt_report_menu.h / nt_remote.h — same translation unit (include those headers first). */
@class NTRemote, NTReportTarget;
NTReportTarget *ntReportTarget;
NTRemote *nt_remote_host(void);

static BOOL nt_ov_ru(void) {
    return [NSLocale.preferredLanguages.firstObject hasPrefix:@"ru"];
}
#define OVT(ru, en) (nt_ov_ru() ? @ru : @en)

@interface NTOverlayBackdrop : NSView
@end
@implementation NTOverlayBackdrop
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
    (void)e;
    return YES;
}
- (void)mouseDown:(NSEvent *)e {
    (void)e;
}
- (void)mouseUp:(NSEvent *)e {
    (void)e;
}
- (void)mouseDragged:(NSEvent *)e {
    (void)e;
}
- (void)rightMouseDown:(NSEvent *)e {
    (void)e;
}
- (void)rightMouseUp:(NSEvent *)e {
    (void)e;
}
- (void)rightMouseDragged:(NSEvent *)e {
    (void)e;
}
- (void)otherMouseDown:(NSEvent *)e {
    (void)e;
}
- (void)otherMouseUp:(NSEvent *)e {
    (void)e;
}
- (void)otherMouseDragged:(NSEvent *)e {
    (void)e;
}
- (void)mouseMoved:(NSEvent *)e {
    (void)e;
}
- (void)scrollWheel:(NSEvent *)e {
    (void)e;
}
- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:NSCursor.arrowCursor];
}
@end

@interface NTOverlay : NSObject
@property(nonatomic, strong) NSButton *achButton;
@property(nonatomic, strong) NSView *achPage;
@property(nonatomic, strong) NSScrollView *achScroll;
@property(nonatomic, strong) NSDictionary *achRenderedState;
@property(nonatomic, strong) NSTextField *achHeader;
@property(nonatomic) NSUInteger achRenderedCount;
-(void)achievements:(id)sender;
-(void)refreshAchievements;
@property(strong) NTOverlayBackdrop *backdrop;
@property(strong) NSView *card, *mainPage, *controlsPage;
@property(strong) NSTextField *title, *stats, *help, *status;
@property(strong) NSTimer *timer, *shotTimer;
@property uint64_t openedNS;
-(void)toggle:(id)sender;
-(void)open;
-(void)close;
@property NSView *remotePage;
@property NSTextField *remoteInfo;
@property NSButton *remoteStartButton, *remoteStopButton;
-(void)invite:(id)sender;
-(void)remoteStart:(id)sender;
-(void)remoteStop:(id)sender;
@end
static NTOverlay *ntOverlay;

static NSString *nt_ov_title(void) {
    NSString *exe =
        [[NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments.firstObject ?: @""].URLByResolvingSymlinksInPath path];
    NSRange r = [exe rangeOfString:@".app/" options:NSBackwardsSearch];
    if (r.location != NSNotFound) {
        NSString *app = [exe substringToIndex:r.location + 4];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]];
        NSString *n = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"];
        if ([n isKindOfClass:NSString.class] && n.length)
            return n;
        return app.lastPathComponent.stringByDeletingPathExtension;
    }
    return @(front_game_name());
}
static NSString *nt_ov_session(void) {
    uint64_t s = bootStartNS ? (runtime_now_ns() - bootStartNS) / 1000000000ull : 0;
    return [NSString stringWithFormat:@"%llu:%02llu:%02llu", s / 3600, s / 60 % 60, s % 60];
}
static NSString *nt_ov_fps(void) {
    int gen = 0, fps = dm_gfx_fps_now(&gen);
    if (fps < 0)
        return @"--";
    return gen > 0 ? [NSString stringWithFormat:@"%d+%d", fps, gen] : [NSString stringWithFormat:@"%d", fps];
}
static NSTextField *nt_ov_label(NSString *s, CGFloat size, NSFontWeight w, CGFloat white) {
    NSTextField *t = [NSTextField wrappingLabelWithString:s];
    t.font = [NSFont systemFontOfSize:size weight:w];
    t.textColor = [NSColor colorWithCalibratedWhite:white alpha:1];
    t.selectable = NO;
    return t;
}
static NSButton *nt_ov_button(NSString *title, id target, SEL sel, NSRect f) {
    NSButton *b = [NSButton buttonWithTitle:title target:target action:sel];
    b.frame = f;
    b.bezelStyle = NSBezelStyleRounded;
    b.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    b.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    return b;
}
static NSString *nt_ov_ach_date(NSString *iso, NSString *language, NSTimeZone *zone) {
    NSISO8601DateFormatter *parser = [NSISO8601DateFormatter new];
    NSDate *date = [parser dateFromString:iso];
    if (!date) {
        parser.formatOptions |= NSISO8601DateFormatWithFractionalSeconds;
        date = [parser dateFromString:iso];
    }
    if (!date)
        return @"";
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:language];
    formatter.timeZone = zone;
    [formatter setLocalizedDateFormatFromTemplate:@"dMMMyyyy"];
    return [formatter stringFromDate:date];
}
static NSString *nt_ov_fullscreen_text(void) {
    return nt_is_kingdom_battle(DM_GAME_ID) ? OVT("⌃⌘F — полный экран", "⌃⌘F — full screen")
                                           : OVT("F11 / ⌃⌘F — полный экран", "F11 / ⌃⌘F — full screen");
}
static NSString *nt_ov_help_text(void) {
    if (g_mouse_look_enabled || !nt_is_kingdom_battle(DM_GAME_ID)) {
        NSString *hint = g_mouse_look_enabled
            ? OVT("Клик — захват мыши · Esc — отпустить\nЛКМ — ZR · ПКМ — ZL",
                  "Click — capture mouse · Esc — release\nLeft click — ZR · Right click — ZL")
            : OVT("Управление — подсказки для геймпада и клавиатуры", "Controls — gamepad and keyboard shortcuts");
        return [NSString stringWithFormat:@"%@\n%@\n%@",
                         OVT("⌘⇧P — это меню · Esc — продолжить", "⌘⇧P — this menu · Esc — resume"),
                         nt_ov_fullscreen_text(), hint];
    }
    return [NSString
        stringWithFormat:@"%@\n%@\n\n%@",
                         OVT("⌘⇧P — это меню · Esc — продолжить", "⌘⇧P — this menu · Esc — resume"),
                         OVT("⌘⇧R — сообщить о проблеме · ⌘Q — выйти (сохранение дожидается)",
                             "⌘⇧R — report a problem · ⌘Q — quit (waits for a save)"),
                         runtime_input_uses_native_keyboard() && nt_ov_ru()
                             ? @"Клавиатура (по положению клавиш, любая раскладка)\nПробел — подтвердить · C — назад\n"
                               @"WASD / стрелки — движение · R / O — X · Backspace / End — Y"
                             : shortcut_text()];
}
static NSString *nt_ov_controls_text(void) {
    if (g_mouse_look_enabled || !nt_is_kingdom_battle(DM_GAME_ID)) {
        NSString *controls = OVT(
            "Геймпад\n  Подключите контроллер и следуйте подсказкам игры.\n\n"
            "Клавиатура\n  WASD — левый стик · стрелки — крестовина\n"
            "  Shift + стрелки — правый стик · J / K / U / I — A / B / X / Y\n\n"
            "Окно\n  ⌘⇧P — это меню · Esc — продолжить",
            "Gamepad\n  Connect a controller and follow the in-game prompts.\n\n"
            "Keyboard\n  WASD — left stick · arrows — D-pad\n"
            "  Shift + arrows — right stick · J / K / U / I — A / B / X / Y\n\n"
            "Window\n  ⌘⇧P — this menu · Esc — resume");
        return [controls stringByAppendingFormat:@"\n  %@", nt_ov_fullscreen_text()];
    }
    return OVT(
        "Мышь и трекпад\n  Клик — выбрать пункт меню, идти, указать цель в бою\n  Правая кнопка + движение — камера\n  "
        "Колесо / два пальца — приблизить и отдалить\n\n"
        "Клавиатура (по положению клавиш, любая раскладка)\n  Пробел — подтвердить · C — назад\n  WASD / стрелки — "
        "движение · R / O — X · Backspace / End — Y\n  Esc — пауза игры\n\n"
        "Геймпад (DualSense, Xbox, Switch Pro)\n  Кнопки как на Switch, подсказки на экране под тип пада\n  Второй пад — "
        "игрок 2 в Versus и кооперативе\n\n"
        "Окно\n  ⌘⇧P — это меню · ⌘⇧R — сообщить о проблеме · ⌘Q — выйти",
        "Mouse and trackpad\n  Click — pick a menu item, walk, choose a target in battle\n  Right button + move — camera\n  "
        "Wheel / two fingers — zoom\n\n"
        "Keyboard (physical positions, any layout)\n  Space — confirm · C — back\n  WASD / arrows — move · R / O — X · "
        "Backspace / End — Y\n  Esc — game pause\n\n"
        "Controller (DualSense, Xbox, Switch Pro)\n  Switch button layout; on-screen prompts follow the controller type\n  A "
        "second controller is player 2 in Versus and co-op\n\n"
        "Window\n  ⌘⇧P — this menu · ⌘⇧R — report a problem · ⌘Q — quit");
}

@implementation NTOverlay
- (void)build {
    NSView *cv = g_win.contentView;
    self.backdrop = [[NTOverlayBackdrop alloc] initWithFrame:cv.bounds];
    self.backdrop.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.backdrop.wantsLayer = YES;
    self.backdrop.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0 alpha:0.55].CGColor;
    CGFloat W = 640, H = 470;
    self.card = [[NSView alloc] initWithFrame:NSMakeRect(floor((cv.bounds.size.width - W) / 2),
                                                         floor((cv.bounds.size.height - H) / 2), W, H)];
    self.card.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin | NSViewMaxYMargin;
    self.card.wantsLayer = YES;
    self.card.layer.backgroundColor = [NSColor colorWithCalibratedRed:0.07 green:0.08 blue:0.11 alpha:0.96].CGColor;
    self.card.layer.cornerRadius = 16;
    self.card.layer.borderWidth = 1;
    self.card.layer.borderColor = [NSColor colorWithCalibratedWhite:1 alpha:0.18].CGColor;
    [self.backdrop addSubview:self.card];
    self.title = nt_ov_label(nt_ov_title(), 22, NSFontWeightBold, 1);
    self.title.frame = NSMakeRect(24, H - 50, W - 48, 30);
    [self.card addSubview:self.title];
    self.stats = nt_ov_label(@"", 13, NSFontWeightRegular, 0.75);
    self.stats.frame = NSMakeRect(24, H - 76, W - 48, 20);
    [self.card addSubview:self.stats];
    self.mainPage = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, W, H - 86)];
    [self.card addSubview:self.mainPage];
    CGFloat bw = (W - 48 - 2 * 12) / 3, y1 = H - 86 - 48, y2 = y1 - 44;
    [self.mainPage addSubview:nt_ov_button(OVT("Продолжить", "Resume"), self, @selector(resume:), NSMakeRect(24, y1, bw, 34))];
    [self.mainPage addSubview:nt_ov_button(OVT("Снимок экрана", "Screenshot"), self, @selector(screenshot:),
                                            NSMakeRect(24 + bw + 12, y1, bw, 34))];
    [self.mainPage
        addSubview:nt_ov_button(OVT("Сообщить о проблеме…", "Report a Problem…"), self, @selector(report:),
                                 NSMakeRect(24 + 2 * (bw + 12), y1, bw, 34))];
    [self.mainPage addSubview:nt_ov_button(OVT("Управление", "Controls"), self, @selector(controls:), NSMakeRect(24, y2, bw, 34))];
    self.achButton = nt_ov_button(OVT("Достижения 0/0", "Achievements 0/0"), self, @selector(achievements:),
                                  NSMakeRect(24 + bw + 12, y2, bw, 34));
    self.achButton.hidden = !nt_is_kingdom_battle(DM_GAME_ID);
    [self.mainPage addSubview:self.achButton];
    NSButton *inv = nt_ov_button(OVT("Пригласить по сети", "Invite over network"), self, @selector(invite:),
                                 NSMakeRect(24 + 2 * (bw + 12), y2, bw, 34));
    inv.enabled = YES;
    [self.mainPage addSubview:inv];
    NSTextField *hh = nt_ov_label(OVT("Горячие клавиши", "Shortcuts"), 13, NSFontWeightSemibold, 0.9);
    hh.frame = NSMakeRect(24, y2 - 34, W - 48, 18);
    [self.mainPage addSubview:hh];
    self.help = nt_ov_label(@"", 12, NSFontWeightRegular, 0.82);
    self.help.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightRegular];
    self.help.frame = NSMakeRect(24, 46, W - 48, y2 - 34 - 50);
    [self.mainPage addSubview:self.help];
    self.status = nt_ov_label(OVT("Игра не получает ввод, пока открыто это меню.",
                                  "The game gets no input while this menu is open."),
                              12, NSFontWeightRegular, 0.6);
    self.status.frame = NSMakeRect(24, 16, W - 48, 20);
    self.status.maximumNumberOfLines = 1;
    self.status.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [self.mainPage addSubview:self.status];
    self.controlsPage = [[NSView alloc] initWithFrame:self.mainPage.frame];
    self.controlsPage.hidden = YES;
    [self.card addSubview:self.controlsPage];
    NSTextField *ct = nt_ov_label(nt_ov_controls_text(), 12.5, NSFontWeightRegular, 0.88);
    ct.frame = NSMakeRect(24, 60, W - 48, H - 86 - 70);
    [self.controlsPage addSubview:ct];
    [self.controlsPage addSubview:nt_ov_button(OVT("Назад", "Back"), self, @selector(back:), NSMakeRect(24, 14, 140, 34))];
    [self.controlsPage addSubview:nt_ov_button(OVT("Продолжить", "Resume"), self, @selector(resume:),
                                                NSMakeRect(W - 24 - 140, 14, 140, 34))];
}
- (void)refreshAchievements {
    NSUInteger total = [ntAchRules[@"achievements"] count], count = [ntAchState[@"unlocked"] count];
    NSString *heading = [NSString stringWithFormat:OVT("Достижения %lu/%lu", "Achievements %lu/%lu"), (unsigned long)count,
                                                     (unsigned long)total];
    self.achButton.title = heading;
    self.achButton.enabled = total > 0;
    self.achHeader.stringValue = heading;
    if (!self.achPage || self.achPage.hidden || self.achRenderedState == ntAchState)
        return;
    self.achRenderedState = ntAchState;
    NSArray *entries = ntAchRules[@"achievements"] ?: @[];
    CGFloat height = MAX(276, entries.count * 88);
    BOOL preserve = self.achScroll.documentView && self.achRenderedCount == entries.count;
    NSPoint origin = self.achScroll.documentVisibleRect.origin;
    self.achRenderedCount = entries.count;
    NSMutableArray *ordered = [NSMutableArray new];
    for (NSDictionary *a in entries)
        if (ntAchState[@"unlocked"][a[@"id"]])
            [ordered addObject:a];
    for (NSDictionary *a in entries)
        if (!ntAchState[@"unlocked"][a[@"id"]])
            [ordered addObject:a];
    NSView *doc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 570, height)];
    NSUInteger idx = 0;
    for (NSDictionary *a in ordered) {
        NSString *ident = a[@"id"], *date = ntAchState[@"unlocked"][ident];
        BOOL masked = [a[@"hidden"] boolValue] && !date;
        NSString *lang = nt_ov_ru() ? @"ru" : @"en",
                 *title = masked ? OVT("Секретное достижение", "Secret achievement") : a[@"title"][lang],
                 *desc = masked ? @"" : a[@"desc"][lang];
        CGFloat y = height - (++idx) * 88;
        NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(4, y + 40, 28, 28)];
        icon.image = [NSImage imageWithSystemSymbolName:date ? a[@"icon"] : @"lock" accessibilityDescription:nil];
        icon.contentTintColor = date ? NSColor.systemOrangeColor : NSColor.grayColor;
        [doc addSubview:icon];
        NSTextField *t = nt_ov_label(title, 14, NSFontWeightSemibold, date ? 1 : 0.62);
        t.frame = NSMakeRect(44, y + 54, 516, 22);
        [doc addSubview:t];
        NSTextField *d = nt_ov_label(desc, 12, NSFontWeightRegular, date ? 0.8 : 0.5);
        d.maximumNumberOfLines = 2;
        d.frame = NSMakeRect(44, y + 20, 516, 34);
        [doc addSubview:d];
        NSString *detail = date ? nt_ov_ach_date(date, lang, NSTimeZone.localTimeZone) : @"";
        NSDictionary *pr = ntAchState[@"progress"][ident];
        if (!date && !masked && pr)
            detail = [NSString stringWithFormat:@"%@/%@", pr[@"current"], pr[@"target"]];
        NSTextField *p = nt_ov_label(detail, 11, NSFontWeightRegular, 0.65);
        p.frame = NSMakeRect(44, y + 2, 516, 18);
        [doc addSubview:p];
    }
    self.achScroll.documentView = doc;
    [doc scrollPoint:preserve ? origin : NSMakePoint(0, MAX(0, height - self.achScroll.contentSize.height))];
}
- (void)achievements:(id)sender {
    (void)sender;
    if (!self.achPage) {
        CGFloat W = 640, H = 470;
        self.achPage = [[NSView alloc] initWithFrame:self.mainPage.frame];
        [self.card addSubview:self.achPage];
        self.achHeader = nt_ov_label(@"", 17, NSFontWeightBold, 1);
        self.achHeader.frame = NSMakeRect(24, 350, 592, 24);
        [self.achPage addSubview:self.achHeader];
        self.achScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(24, 62, 592, 276)];
        self.achScroll.hasVerticalScroller = YES;
        self.achScroll.drawsBackground = NO;
        [self.achPage addSubview:self.achScroll];
        [self.achPage addSubview:nt_ov_button(OVT("Назад", "Back"), self, @selector(back:), NSMakeRect(24, 14, 140, 34))];
        (void)W;
        (void)H;
    }
    self.mainPage.hidden = YES;
    self.controlsPage.hidden = YES;
    self.achPage.hidden = NO;
    self.achRenderedState = nil;
    [self refreshAchievements];
    nt_ach_request(NO);
    fprintf(stderr, "[nt-ach] list opened\n");
}
- (void)invite:(id)sender {
    (void)sender;
    if (!self.remotePage) {
        self.remotePage = [[NSView alloc] initWithFrame:self.mainPage.frame];
        [self.card addSubview:self.remotePage];
        self.remoteInfo = nt_ov_label(@"", 17, NSFontWeightMedium, 1);
        self.remoteInfo.frame = NSMakeRect(24, 130, 592, 230);
        [self.remotePage addSubview:self.remoteInfo];
        self.remoteStartButton = nt_ov_button(OVT("Начать", "Start"), self, @selector(remoteStart:), NSMakeRect(24, 70, 170, 34));
        [self.remotePage addSubview:self.remoteStartButton];
        self.remoteStopButton = nt_ov_button(OVT("Остановить", "Stop"), self, @selector(remoteStop:), NSMakeRect(210, 70, 170, 34));
        [self.remotePage addSubview:self.remoteStopButton];
        [self.remotePage addSubview:nt_ov_button(OVT("Назад", "Back"), self, @selector(back:), NSMakeRect(24, 14, 140, 34))];
    }
    self.mainPage.hidden = YES;
    self.controlsPage.hidden = YES;
    self.achPage.hidden = YES;
    self.remotePage.hidden = NO;
    [self refresh];
}
- (void)remoteStart:(id)sender {
    (void)sender;
    nt_remote_start();
}
- (void)remoteStop:(id)sender {
    (void)sender;
    nt_remote_stop();
}
- (void)refresh {
    [self refreshAchievements];
    if (self.remotePage && !self.remotePage.hidden) {
        NTRemote *h = nt_remote_host();
        __weak __typeof__(self) weakSelf = self;
        dispatch_async(h.queue, ^{
            NSString *info;
            BOOL running = h.listener != nil;
            if (h.listener) {
                NSString *state =
                    h.paired ? [NSString stringWithFormat:OVT("Гость: %@", "Guest: %@"), h.guest]
                             : OVT("Ожидание гостя", "Waiting for guest");
                info = [NSString
                    stringWithFormat:OVT("Игра по локальной сети\n\nКод: %@\n%@\nЗадержка %.1f мс · %.1f FPS · %.0f кбит/с\n"
                                         "Порт %u · гость управляет только P2",
                                         "Local network play\n\nCode: %@\n%@\nLatency %.1f ms · %.1f FPS · %.0f kbps\n"
                                         "Port %u · guest controls P2 only"),
                                   h.code, state, h.rtt, h.fps, h.kbps, h.port];
            } else
                info = OVT("Приглашение выключено.\n\nНачните сеанс, затем сообщите гостю код.\nДля гостя не нужны игра, "
                           "ключи или прошивка.\nОдин гость; только локальная сеть. Видео и стереозвук.",
                           "Inviting is off.\n\nStart a session, then share the code with your guest.\nThe guest needs no "
                           "game, keys or firmware.\nOne guest; local network only. Video and stereo audio.");
            dispatch_async(dispatch_get_main_queue(), ^{
                weakSelf.remoteInfo.stringValue = info;
                weakSelf.remoteStartButton.enabled = !running;
                weakSelf.remoteStopButton.enabled = running;
            });
        });
    }
    self.stats.stringValue = [NSString stringWithFormat:OVT("Сессия %@ · FPS %@ (внутренний счёт игры)",
                                                           "Session %@ · FPS %@ (game's internal count)"),
                                                 nt_ov_session(), nt_ov_fps()];
    NSString *h = nt_ov_help_text();
    if (![self.help.stringValue isEqualToString:h])
        self.help.stringValue = h;
}
- (void)open {
    if (nt_overlay_open || !g_win || nt_overlay_headless())
        return;
    nt_mouse_look_release();
    if (!self.backdrop)
        [self build];
    nt_achievements_start();
    nt_ach_request(NO);
    self.remotePage.hidden = YES;
    self.achPage.hidden = YES;
    self.backdrop.frame = g_win.contentView.bounds;
    self.mainPage.hidden = NO;
    self.controlsPage.hidden = YES;
    runtime_input_overlay_block(1);
    nt_overlay_open = 1;
    nt_overlay_eat_up = 0;
    nt_overlay_set_input_block(1);
    [g_win.contentView addSubview:self.backdrop];
    [g_win invalidateCursorRectsForView:self.backdrop];
    [NSCursor setHiddenUntilMouseMoves:NO];
    [NSCursor.arrowCursor set];
    [self refresh];
    self.openedNS = runtime_now_ns();
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        (void)t;
        [ntOverlay refresh];
    }];
    fprintf(stderr, "[nt-overlay] opened (game input blocked)\n");
}
- (void)close {
    if (!nt_overlay_open)
        return;
    [self.timer invalidate];
    self.timer = nil;
    [self.shotTimer invalidate];
    self.shotTimer = nil;
    nt_overlay_eat_up = NSEvent.pressedMouseButtons;
    [self.backdrop removeFromSuperview];
    nt_overlay_open = 0;
    runtime_input_overlay_block(0);
    nt_overlay_set_input_block(0);
    if (g_win.contentView)
        [g_win makeFirstResponder:g_win.contentView];
    fprintf(stderr, "[nt-overlay] closed after %.1f s (game input back)\n", (runtime_now_ns() - self.openedNS) / 1e9);
}
- (void)toggle:(id)sender {
    (void)sender;
    if (nt_overlay_open)
        [self close];
    else
        [self open];
}
- (void)resume:(id)sender {
    (void)sender;
    [self close];
}
- (void)controls:(id)sender {
    (void)sender;
    self.mainPage.hidden = YES;
    self.controlsPage.hidden = NO;
    fprintf(stderr, "[nt-overlay] controls page\n");
}
- (void)back:(id)sender {
    (void)sender;
    self.remotePage.hidden = YES;
    self.achPage.hidden = YES;
    self.controlsPage.hidden = YES;
    self.mainPage.hidden = NO;
}
- (void)report:(id)sender {
    (void)sender;
    [self close];
    if (ntReportTarget)
        [ntReportTarget performSelector:@selector(ntReport:) withObject:nil];
}
- (void)screenshot:(id)sender {
    (void)sender;
    NSFileManager *fm = NSFileManager.defaultManager;
    char dirBuf[1024];
    if (!nt_overlay_shot_dir(dirBuf, sizeof dirBuf))
        return;
    NSString *dir = @(dirBuf);
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil])
        dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Desktop"];
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"yyyy-MM-dd 'at' HH.mm.ss";
    NSString *name = [[NSString stringWithFormat:@"%@ %@.png", nt_ov_title(), [df stringFromDate:NSDate.date]]
        stringByReplacingOccurrencesOfString:@"/"
                                  withString:@"-"];
    NSString *path = [dir stringByAppendingPathComponent:name];
    const char *fsPath = path.fileSystemRepresentation;
    if (!fsPath || !nt_overlay_shot_full_ok(dir.fileSystemRepresentation, name.UTF8String) ||
        strlen(fsPath) >= 1024) {
        fprintf(stderr, "[nt-overlay] screenshot path too long (need <1024 UTF-8 bytes); refused\n");
        self.status.stringValue = OVT("Слишком длинный путь снимка", "Screenshot path is too long");
        return;
    }
    dm_gfx_shot_at(2, fsPath);
    fprintf(stderr, "[nt-overlay] screenshot requested -> %s\n", path.lastPathComponent.UTF8String);
    self.status.stringValue = OVT("Сохраняю снимок…", "Saving the screenshot…");
    __block int tries = 0;
    [self.shotTimer invalidate];
    __weak NTOverlay *weakSelf = self;
    self.shotTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) {
        BOOL ok = [fm fileExistsAtPath:path];
        if (!ok && ++tries < 40)
            return;
        [t invalidate];
        NTOverlay *me = weakSelf;
        if (me && me.shotTimer == t)
            me.shotTimer = nil;
        me.status.stringValue =
            ok ? [NSString stringWithFormat:OVT("Снимок сохранён: %@", "Screenshot saved: %@"),
                                           [path stringByAbbreviatingWithTildeInPath]]
               : OVT("Снимок не сохранился", "The screenshot was not saved");
        fprintf(stderr, "[nt-overlay] screenshot %s\n", ok ? "saved" : "FAILED");
    }];
}
@end

static void nt_overlay_ensure(void) {
    if (!ntOverlay)
        ntOverlay = [NTOverlay new];
}

static inline void nt_overlay_open_fn(void) {
    nt_overlay_ensure();
    [ntOverlay open];
}
static inline void nt_overlay_close_fn(void) {
    nt_overlay_ensure();
    [ntOverlay close];
}
static inline void nt_overlay_toggle(void) {
    if (nt_overlay_headless())
        return;
    nt_overlay_ensure();
    [ntOverlay toggle:nil];
}

BOOL nt_overlay_key(NSEvent *e) {
    NSEventModifierFlags m =
        e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagControl |
                           NSEventModifierFlagOption);
    if (e.type == NSEventTypeKeyDown && e.keyCode == 35 && m == (NSEventModifierFlagCommand | NSEventModifierFlagShift)) {
        if (textEntryOpen && !nt_overlay_open)
            return NO;
        if (!e.isARepeat) {
            nt_overlay_ensure();
            [ntOverlay toggle:nil];
        }
        return YES;
    }
    if (!nt_overlay_open)
        return NO;
    if (e.type == NSEventTypeFlagsChanged)
        return YES;
    if (m & NSEventModifierFlagCommand)
        return NO;
    if (e.type == NSEventTypeKeyDown && e.keyCode == 53 && !e.isARepeat)
        [ntOverlay close];
    return YES;
}

BOOL nt_overlay_eat(NSUInteger button, BOOL up) {
    NSUInteger bit = (NSUInteger)1 << button;
    if (!(nt_overlay_eat_up & bit))
        return NO;
    if (up)
        nt_overlay_eat_up &= ~bit;
    return YES;
}

void nt_overlay_menu_install(NSMenu *appMenu) {
    nt_achievements_start();
    nt_overlay_ensure();
    NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:OVT("Игровое меню…", "Game Menu…") action:@selector(toggle:)
                                         keyEquivalent:@"p"];
    it.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    it.target = ntOverlay;
    [appMenu addItem:it];
    fprintf(stderr, "[nt-overlay] menu item installed (Cmd-Shift-P)\n");
}

void runtime_front_overlay_test(const char *op, const char *arg) {
    NSString *o = @(op ? op : ""), *a = @(arg ? arg : "");
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!g_win) {
            fprintf(stderr, "[nt-overlay] test %s: no window (offscreen run)\n", o.UTF8String);
            return;
        }
        nt_overlay_ensure();
        if ([o isEqualToString:@"open"])
            [ntOverlay open];
        else if ([o isEqualToString:@"close"])
            [ntOverlay close];
        else if ([o isEqualToString:@"toggle"])
            [ntOverlay toggle:nil];
        else if ([o isEqualToString:@"chord"] || [o isEqualToString:@"esc"]) {
            BOOL chord = [o isEqualToString:@"chord"];
            NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                          location:NSZeroPoint
                                     modifierFlags:chord ? NSEventModifierFlagCommand | NSEventModifierFlagShift : 0
                                         timestamp:0
                                      windowNumber:g_win.windowNumber
                                           context:nil
                                        characters:chord ? @"P" : @"\x1b"
                         charactersIgnoringModifiers:chord ? @"p" : @"\x1b"
                                           isARepeat:NO
                                             keyCode:chord ? 35 : 53];
            BOOL used = nt_overlay_key(e);
            fprintf(stderr, "[nt-overlay] test %s consumed=%d open=%d\n", o.UTF8String, used, nt_overlay_open);
        } else
            fprintf(stderr, "[nt-overlay] test: unknown op\n");
        (void)a;
    });
}

#else /* !__OBJC__ non-unit pure C */

static inline void nt_overlay_open_fn(void) {}
static inline void nt_overlay_close_fn(void) {}
static inline void nt_overlay_toggle(void) {
    if (nt_overlay_headless())
        return;
}

#endif /* __OBJC__ */
#endif /* !NT_M6B_UNIT_TEST */

#endif /* NT_OVERLAY_H */
