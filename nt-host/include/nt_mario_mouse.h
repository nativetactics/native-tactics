/* M5b mouse data, independent of AppKit and the guest ABI.
 * The producer's update/clear and the consumer's take must share one lock.
 * Only the guest tick owns the channel history. Zero-initialize both states.
 */
#pragma once

#include <math.h>
#include <stdbool.h>
#include <stdint.h>

enum { NT_MOUSE_CHANNELS = 14, NT_MOUSE_PARKED = -4096 };
enum { NT_MOUSE_PANEL_W = 1280, NT_MOUSE_PANEL_H = 720 };
enum { NT_MOUSE_WHEEL_TICKS = 8, NT_MOUSE_WHEEL_MAX_TICKS = 48 };

typedef struct {
    float x, y;  /* panel coordinates at the centre of each logical pixel */
} nt_mouse_point;

typedef struct {
    int32_t left, top, right, bottom;
} nt_mouse_rect;

typedef struct {
    nt_mouse_point point;
    double wheel_lines;
    uint64_t epoch;
    uint8_t buttons, pending_down;
    /* R57: leave_bounds queued a click; after the first take() parks active. */
    uint8_t park_after_take;
    bool active;
} nt_mouse_capture;

typedef struct {
    nt_mouse_point point;
    uint64_t epoch;
    uint8_t buttons;
    int wheel_notches;
    bool active;
} nt_mouse_sample;

typedef struct {
    nt_mouse_point previous;
    nt_mouse_rect rect;
    uint64_t epoch;
    int wheel_ticks, wheel_direction;
    bool have_position;
} nt_mouse_history;

/* AppKit points relative to the view's bounds origin, with Y up. The view's
 * drawable scale is deliberately absent. Outside the image there is no hit.
 */
static inline bool nt_mouse_view_point(double x, double y, double width, double height,
                                      double aspect, nt_mouse_point *point) {
    if (!isfinite(x) || !isfinite(y) || !isfinite(width) || !isfinite(height) ||
        !isfinite(aspect) || width <= 0 || height <= 0 || aspect <= 0) return false;
    double w = width, h = height;
    if (w / h > aspect) w = h * aspect;
    else h = w / aspect;
    if (w <= 0 || h <= 0) return false;
    double u = (x - (width - w) * 0.5) / w;
    double v = 1.0 - (y - (height - h) * 0.5) / h;
    if (!(u >= 0 && u <= 1 && v >= 0 && v <= 1)) return false;
    point->x = (int)fmin(u * NT_MOUSE_PANEL_W, NT_MOUSE_PANEL_W - 1) + 0.5f;
    point->y = (int)fmin(v * NT_MOUSE_PANEL_H, NT_MOUSE_PANEL_H - 1) + 0.5f;
    return true;
}

static inline void nt_mouse_set(nt_mouse_capture *capture, nt_mouse_point point, uint8_t buttons) {
    capture->pending_down |= buttons & (uint8_t)~capture->buttons;
    capture->buttons = buttons;
    capture->point = point;
    capture->active = true;
    /* R59: re-enter image before first take() clears park; keep pending_down. */
    capture->park_after_take = 0;
}

static inline void nt_mouse_clear(nt_mouse_capture *capture) {
    *capture = (nt_mouse_capture){.epoch = capture->epoch + 1};
}

/* Leave the image (letterbox / chrome) without dropping a short-click pending_down.
 * R55: Move/Drag into the letterbox must not erase a Down→Up that the guest has not taken.
 * R57: first take() still yields one active click; then park so later takes do not
 * republish the old position without a new AppKit event. */
static inline void nt_mouse_leave_bounds(nt_mouse_capture *capture) {
    uint8_t pending = capture->pending_down;
    nt_mouse_point point = capture->point;
    double wheel = capture->wheel_lines;
    uint64_t epoch = capture->epoch;
    *capture = (nt_mouse_capture){
        .point = point,
        .wheel_lines = wheel,
        .epoch = epoch,
        .pending_down = pending,
        .park_after_take = pending != 0 ? 1 : 0,
        /* Stay active while a click is queued so take() still publishes it. */
        .active = pending != 0,
    };
}

static inline void nt_mouse_add_wheel(nt_mouse_capture *capture, double lines) {
    if (capture->active && isfinite(lines) && fabs(lines) <= 1000.0)
        capture->wheel_lines += lines;
}

/* Coherent copy and consume of transient input. Keep a trackpad's fractional
 * remainder and cap the number of whole notches the guest can queue.
 */
static inline nt_mouse_sample nt_mouse_take(nt_mouse_capture *capture) {
    double whole = trunc(capture->wheel_lines);
    capture->wheel_lines -= whole;
    int limit = NT_MOUSE_WHEEL_MAX_TICKS / NT_MOUSE_WHEEL_TICKS;
    nt_mouse_sample sample = {
        .point = capture->point,
        .epoch = capture->epoch,
        .buttons = capture->buttons | capture->pending_down,
        .wheel_notches = (int)fmax(-limit, fmin(limit, whole)),
        .active = capture->active,
    };
    capture->pending_down = 0;
    /* R57: after publishing a letterbox-queued click, park the cursor. */
    if (capture->park_after_take) {
        capture->park_after_take = 0;
        capture->active = false;
    }
    return sample;
}

static inline void nt_mouse_channels(nt_mouse_history *history, nt_mouse_sample sample,
                                     nt_mouse_rect rect, float out[NT_MOUSE_CHANNELS]) {
    for (unsigned i = 0; i < NT_MOUSE_CHANNELS; i++) out[i] = 0;
    out[0] = 1;
    out[12] = out[13] = NT_MOUSE_PARKED;
    if (!sample.active || history->epoch != sample.epoch)
        *history = (nt_mouse_history){.epoch = sample.epoch};
    if (!sample.active) return;

    int64_t w = (int64_t)rect.right - rect.left, h = (int64_t)rect.bottom - rect.top;
    if (w <= 0 || h <= 0 || w > 8192 || h > 8192) {
        rect = (nt_mouse_rect){0, 0, NT_MOUSE_PANEL_W, NT_MOUSE_PANEL_H};
        w = NT_MOUSE_PANEL_W;
        h = NT_MOUSE_PANEL_H;
    }
    nt_mouse_point point = {
        rect.left + sample.point.x * (float)w / NT_MOUSE_PANEL_W,
        rect.top + sample.point.y * (float)h / NT_MOUSE_PANEL_H,
    };
    for (unsigned i = 0; i < 8; i++) out[i + 1] = (sample.buttons >> i) & 1;
    nt_mouse_rect previous_rect = history->rect;
    if (history->have_position && rect.left == previous_rect.left &&
        rect.top == previous_rect.top && rect.right == previous_rect.right &&
        rect.bottom == previous_rect.bottom) {
        out[9] = point.x - history->previous.x;
        out[10] = point.y - history->previous.y;
    }
    out[12] = point.x;
    out[13] = point.y;
    history->previous = point;
    history->rect = rect;
    history->have_position = true;

    int notches = sample.wheel_notches;
    if (notches != 0) {
        int direction = notches < 0 ? -1 : 1;
        if (direction != history->wheel_direction) history->wheel_ticks = 0;
        history->wheel_direction = direction;
        int ticks = history->wheel_ticks + direction * notches * NT_MOUSE_WHEEL_TICKS;
        history->wheel_ticks = ticks > NT_MOUSE_WHEEL_MAX_TICKS ? NT_MOUSE_WHEEL_MAX_TICKS : ticks;
    }
    if (history->wheel_ticks > 0) {
        out[11] = history->wheel_direction;
        history->wheel_ticks--;
    }
}

/* Dynamic NVN present source extent -> mouse rect (falls back to 1280x720). */
static inline uint64_t nt_mario_pack_extent(unsigned w, unsigned h) {
    if (w < 64u || h < 64u || w > 8192u || h > 8192u) return 0;
    double ratio = (double)w / (double)h;
    if (ratio < 0.25 || ratio > 8.0) return 0;
    return ((uint64_t)w << 32) | (uint64_t)h;
}

static inline nt_mouse_rect nt_mario_extent_rect(uint64_t packed) {
    uint32_t w = (uint32_t)(packed >> 32);
    uint32_t h = (uint32_t)(packed & 0xffffffffu);
    if (w >= 64u && h >= 64u && w <= 8192u && h <= 8192u)
        return (nt_mouse_rect){0, 0, (int32_t)w, (int32_t)h};
    return (nt_mouse_rect){0, 0, NT_MOUSE_PANEL_W, NT_MOUSE_PANEL_H};
}

/* Trackpad scroll inertia filter + 12.0px threshold accumulator (matches XCOM 2). */
static inline double nt_mario_trackpad_scroll(double *accum, double delta_y, bool precise,
                                              bool is_momentum, bool is_began) {
    if (!accum || !isfinite(delta_y)) return 0.0;
    if (is_began) *accum = 0.0;
    if (is_momentum) return 0.0;
    if (!precise) {
        if (delta_y == 0.0) return 0.0;
        double clamped = fmax(-6.0, fmin(6.0, delta_y));
        return clamped;
    }
    if ((*accum > 0.0 && delta_y < 0.0) || (*accum < 0.0 && delta_y > 0.0)) *accum = 0.0;
    *accum += delta_y;
    const double step = 12.0;
    double notches = 0.0;
    while (*accum >= step) {
        *accum -= step;
        notches += 1.0;
    }
    while (*accum <= -step) {
        *accum += step;
        notches -= 1.0;
    }
    return fmax(-6.0, fmin(6.0, notches));
}
