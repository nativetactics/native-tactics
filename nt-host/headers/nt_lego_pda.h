#ifndef NT_LEGO_PDA_H
#define NT_LEGO_PDA_H

#include <stdbool.h>
#include <stdint.h>

/* The Switch PDA reads a count followed by two normalized coordinates. */
typedef struct {
    uint32_t count;
    float x, y;
    uint8_t reserved[0xa4 - 12];
} NtLegoPdaSample;

typedef struct {
    const void *thumbnail;
    uint64_t observed_ns;
    NtLegoPdaSample pointer, press, unread_motion, motion_end;
    float delivered_x, delivered_y, motion_distance2;
    bool pending, held_in_game, cancel_release, click_only, moved, keep_motion;
} NtLegoPdaInput;

/* Mouse events are accepted only while the matching game UI is polling. */
static inline bool nt_lego_pda_fresh(uint64_t now, uint64_t observed) {
    return now >= observed && now - observed <= UINT64_C(120000000);
}

static inline bool nt_lego_pda_recent(const NtLegoPdaInput *pda, uint64_t now) {
    return pda->thumbnail && nt_lego_pda_fresh(now, pda->observed_ns);
}

static inline void nt_lego_pda_clear(NtLegoPdaInput *pda) {
    *pda = (NtLegoPdaInput){0};
}

static inline void nt_lego_pda_abort(NtLegoPdaInput *pda) {
    pda->cancel_release |= pda->held_in_game && !pda->click_only;
    pda->pending = false;
    pda->pointer = (NtLegoPdaSample){0};
    pda->unread_motion.count = 0;
    pda->motion_end.count = 0;
    pda->motion_distance2 = 0.0f;
}

static inline void nt_lego_pda_input(NtLegoPdaInput *pda, uint64_t now,
                                    bool down, float x, float y) {
    if (!nt_lego_pda_recent(pda, now)) return;
    if (pda->click_only && (pda->pending || pda->held_in_game)) return;
    if (!down) {
        if (pda->click_only && pda->pointer.count && !pda->moved)
            pda->pending = true;
        if (pda->pointer.count && pda->unread_motion.count &&
            (pda->pointer.x != pda->unread_motion.x || pda->pointer.y != pda->unread_motion.y))
            pda->motion_end = pda->pointer;
        pda->pointer = (NtLegoPdaSample){0};
        return;
    }
    if (!(x >= 0.0f && x < 1.0f && y >= 0.0f && y < 1.0f)) {
        nt_lego_pda_abort(pda);
        return;
    }
    // The guest rejects exactly zero; keep clicks at the centre of the first pixel.
    NtLegoPdaSample next = {
        .count = 1, .x = x > 0.0f ? x : 0.5f / 1280.0f, .y = y > 0.0f ? y : 0.5f / 720.0f
    };
    if (!pda->pointer.count && !pda->pending) {
        pda->press = next;
        pda->pending = !pda->click_only;
        pda->moved = false;
        pda->delivered_x = next.x;
        pda->delivered_y = next.y;
    } else if (pda->click_only && !pda->pending) {
        const float dx = (next.x - pda->press.x) * 1280.0f;
        const float dy = (next.y - pda->press.y) * 720.0f;
        pda->moved |= dx * dx + dy * dy > 64.0f;
    }
    if (pda->keep_motion) {
        const float dx = (next.x - pda->delivered_x) * 1280.0f;
        const float dy = (next.y - pda->delivered_y) * 720.0f;
        const float distance2 = dx * dx + dy * dy;
        // Keep the excursion if the whole gesture ends before the game polls.
        if (distance2 > pda->motion_distance2) {
            pda->unread_motion = next;
            pda->motion_distance2 = distance2;
        }
    }
    pda->pointer = next;
}

static inline NtLegoPdaSample nt_lego_pda_read(NtLegoPdaInput *pda,
                                             const void *thumbnail, uint64_t now,
                                             bool click_only, bool *cancel_release) {
    if (pda->thumbnail != thumbnail || pda->click_only != click_only)
        nt_lego_pda_clear(pda);
    else if (!nt_lego_pda_recent(pda, now))
        nt_lego_pda_abort(pda);
    pda->thumbnail = thumbnail;
    pda->click_only = click_only;
    pda->observed_ns = now;
    *cancel_release = pda->cancel_release;
    if (pda->cancel_release) {
        pda->cancel_release = false;
        pda->held_in_game = false;
        return (NtLegoPdaSample){0};
    }
    NtLegoPdaSample next = {0};
    if (pda->pending) {
        next = pda->press;
        pda->pending = false;
    } else if (!pda->click_only) {
        if (pda->pointer.count) {
            next = pda->pointer;
        } else if (pda->unread_motion.count) {
            next = pda->unread_motion;
        } else if (pda->motion_end.count) {
            next = pda->motion_end;
            pda->motion_end.count = 0;
        }
        if (next.count) {
            pda->delivered_x = next.x;
            pda->delivered_y = next.y;
        }
        pda->unread_motion.count = 0;
        pda->motion_distance2 = 0.0f;
    }
    pda->held_in_game = next.count != 0;
    return next;
}

static inline NtLegoPdaSample nt_lego_pda_sample(NtLegoPdaInput *pda, const void *thumbnail,
                                               uint64_t now, bool *cancel_release) {
    return nt_lego_pda_read(pda, thumbnail, now, false, cancel_release);
}

#endif
