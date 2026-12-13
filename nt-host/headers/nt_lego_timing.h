#ifndef NT_LEGO_TIMING_H
#define NT_LEGO_TIMING_H

#include <stdbool.h>
#include <string.h>

static inline bool nt_lego_display_pacing(const char *title, const char *target, const char *present_mode) {
    return title && !strcmp(title, "010085500130A000") && target && !strcmp(target, "60") && !present_mode;
}

static inline bool nt_lego_120_requested(const char *title, const char *build,
                                        const char *target, const char *opt_in) {
    return opt_in && !strcmp(opt_in, "1") && nt_lego_display_pacing(title, target, NULL) &&
           build && !strcmp(build, "32c590b06495654696eb5f2bdfadddd0");
}

static inline int nt_lego_host_presentation_rate(bool fast_display, int movie_hz) {
    if (movie_hz > 0) return movie_hz < 60 ? movie_hz : 60;
    return fast_display ? 120 : 60;
}

#endif
