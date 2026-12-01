// Unified Home/PS short-press + optional hold-to-quit state machine (M4/M5a).
// Wraps home_quit.h semantics and adds short_press when released before HQ_HOLD_S.
// R44: release at/after HQ_HOLD_S between 60 Hz ticks still opens quit; after focus
// loss, Home must be released before a new hold is armed.
#pragma once
#include "home_quit.h"

typedef struct {
    home_quit hq;
    int quit_enabled; /* 0 when DM_HOME_QUIT=0: hold never opens quit */
    int short_press;  /* set for one step when a short press completes */
    int need_release; /* after cancel/focus loss: ignore Home until it goes low */
} nt_home_sm;

static inline void nt_home_sm_init(nt_home_sm *s, int quit_enabled) {
    s->hq = (home_quit){0};
    s->quit_enabled = quit_enabled ? 1 : 0;
    s->short_press = 0;
    s->need_release = 0;
}

static inline void nt_home_sm_cancel(nt_home_sm *s) {
    hq_cancel(&s->hq);
    s->short_press = 0;
    s->need_release = 1; /* require Home up before re-arming */
}

/* R46: focus loss / background Home — arm need_release even from HQ_IDLE. */
static inline void nt_home_sm_require_release(nt_home_sm *s) {
    s->need_release = 1;
    s->short_press = 0;
}

static inline hq_phase nt_home_sm_step(nt_home_sm *s, double now, int home, int a, int b) {
    s->short_press = 0;
    if (s->need_release) {
        if (home) {
            s->hq.home = home;
            return s->hq.phase;
        }
        s->need_release = 0;
    }
    int pressed = home && !s->hq.home;
    s->hq.home = home;
    switch (s->hq.phase) {
    case HQ_IDLE:
        if (pressed) { s->hq.phase = HQ_HOLDING; s->hq.since = now; }
        break;
    case HQ_HOLDING:
        if (!home) {
            /* R44: open quit on the release edge when duration >= HQ_HOLD_S even if
               no home=1 sample landed exactly on the threshold between 60 Hz ticks. */
            if (now - s->hq.since < HQ_HOLD_S) {
                s->short_press = 1;
                s->hq.phase = HQ_IDLE;
            } else if (s->quit_enabled) {
                s->hq.phase = HQ_PROMPT;
                s->hq.a_up = !a;
                s->hq.b_up = !b;
            } else {
                s->hq.phase = HQ_IDLE;
            }
        } else if (now - s->hq.since >= HQ_HOLD_S) {
            if (s->quit_enabled) {
                s->hq.phase = HQ_PROMPT;
                s->hq.a_up = !a;
                s->hq.b_up = !b;
            }
            /* else keep HOLDING until release (no short_press on long hold) */
        }
        break;
    case HQ_PROMPT:
        if (!a) s->hq.a_up = 1;
        if (!b) s->hq.b_up = 1;
        if ((b && s->hq.b_up) || pressed) s->hq.phase = HQ_SETTLE;
        else if (a && s->hq.a_up) s->hq.phase = HQ_QUIT;
        break;
    case HQ_SETTLE:
        if (!home && !a && !b) s->hq.phase = HQ_IDLE;
        break;
    case HQ_QUIT:
        break;
    }
    return s->hq.phase;
}

/* Default extensible short-press hook (front_mac logs; M6 wires ⌘⇧P). */
#ifndef NT_HOME_SHORT_PRESS_DECL
void nt_on_home_short_press(void);
#endif
