/* Game keys are physical Mac key codes. Run before AppKit's menu/IME dispatch;
   text entry and system shortcuts keep their normal event path. */
#ifndef TOTK_FRONTEND_KEYS_H
#define TOTK_FRONTEND_KEYS_H
#import <Cocoa/Cocoa.h>
#include <IOKit/hidsystem/IOLLEvent.h>

static BOOL front_game_key_event(NSEvent *event, BOOL text_entry, void (*key)(unsigned, int)) {
    if (text_entry) return NO;
    unsigned code = event.keyCode;
    NSEventModifierFlags flags = event.modifierFlags;
    if (event.type == NSEventTypeKeyUp) {
        key(code, 0); /* A release with Cmd/Ctrl held must still clear a game key. */
        return YES;
    }
    if (event.type == NSEventTypeFlagsChanged) {
        if (code == 56 || code == 60) {
            unsigned sides = NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK;
            key(code, (flags & sides) ? !!(flags & (code == 56 ? NX_DEVICELSHIFTKEYMASK : NX_DEVICERSHIFTKEYMASK)) : !!(flags & NSEventModifierFlagShift));
        } else if (code == 58 || code == 61) {
            unsigned sides = NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK;
            key(code, (flags & sides) ? !!(flags & (code == 58 ? NX_DEVICELALTKEYMASK : NX_DEVICERALTKEYMASK)) : !!(flags & NSEventModifierFlagOption));
        }
        else return NO;
        return YES;
    }
    if (event.type != NSEventTypeKeyDown) return NO;
    if (flags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) return NO;
    if (!event.isARepeat) key(code, 1);
    return YES;
}
#endif
