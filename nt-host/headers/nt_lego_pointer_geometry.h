#ifndef NT_LEGO_POINTER_GEOMETRY_H
#define NT_LEGO_POINTER_GEOMETRY_H

#include "nt_mario_mouse.h"

/* Match the Metal present viewport (including its near-aspect full-bleed
 * rule) in drawable pixels, not in unrounded AppKit view points. Preserve
 * whole-image coordinates: the guest resolves PDA and split-screen owners. */
static inline bool nt_lego_drawable_point(double x, double y, double vw, double vh,
                                         double dw, double dh, double aspect,
                                         nt_mouse_point *hit) {
    return nt_mouse_drawable_point(x, y, vw, vh, dw, dh, aspect, hit);
}
#endif
