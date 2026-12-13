#ifndef NT_LEGO_CAMERA_H
#define NT_LEGO_CAMERA_H

#include <math.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    float yaw, pitch;
} NtLegoCameraAngles;

typedef struct {
    const void *camera, *character, *vehicle;
    uint64_t frame_ns, motion_ns;
    float pending_x, pending_y;
    bool armed;
} NtLegoCameraMotion;

static inline bool nt_lego_camera_recent(uint64_t now, uint64_t then) {
    // Two normal 30 FPS frames fit. Do not retain motion through a long stall.
    return now >= then && now - then <= UINT64_C(80000000);
}

static inline void nt_lego_camera_motion_clear(NtLegoCameraMotion *m) {
    *m = (NtLegoCameraMotion){0};
}

static inline float nt_lego_camera_motion_accumulate(float pending, double next) {
    const double limit = 120.0;
    const double bounded = fmin(limit, fmax(-limit, next));
    return (float)fmin(limit, fmax(-limit, pending + bounded));
}

static inline void nt_lego_camera_motion_add(NtLegoCameraMotion *m, uint64_t now, double dx, double dy) {
    if (!m->armed || !nt_lego_camera_recent(now, m->frame_ns)) return;
    if (!isfinite(dx)) dx = 0;
    if (!isfinite(dy)) dy = 0;
    if (!dx && !dy) return;
    if (!nt_lego_camera_recent(now, m->motion_ns)) m->pending_x = m->pending_y = 0;
    m->pending_x = nt_lego_camera_motion_accumulate(m->pending_x, dx);
    m->pending_y = nt_lego_camera_motion_accumulate(m->pending_y, dy);
    m->motion_ns = now;
}

static inline NtLegoCameraAngles nt_lego_camera_motion_frame(NtLegoCameraMotion *m, uint64_t now,
                                                             const void *camera, const void *character,
                                                             const void *vehicle, bool eligible) {
    if (!eligible || !camera || !character) {
        nt_lego_camera_motion_clear(m);
        return (NtLegoCameraAngles){0};
    }

    const bool continuous = m->camera == camera && m->character == character && m->vehicle == vehicle &&
                            nt_lego_camera_recent(now, m->frame_ns);
    NtLegoCameraAngles angles = {0};
    if (m->armed && continuous && nt_lego_camera_recent(now, m->motion_ns)) {
        // The game applies its own ramp and pitch limits to these frame angles.
        angles.yaw = m->pending_x * 0.0015f;
        angles.pitch = m->pending_y * 0.0015f;
    }
    *m = (NtLegoCameraMotion){
        .camera = camera, .character = character, .vehicle = vehicle, .frame_ns = now, .armed = continuous
    };
    return angles;
}

#endif
