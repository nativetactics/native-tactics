/* M5a viewport-fit tests against production nt_mario_vp_fit.h (same as nvn_mtl.m).
 * clang -Wall -Wextra -Werror -I../include -o test_m5a_vp test_m5a_vp.m
 */
#include <stdio.h>
#include "nt_mario_vp_fit.h"

static int checks, fails;
#define CHECK(c, msg) do { checks++; if (!(c)) { fails++; fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); } } while (0)

int main(void) {
    /* Auto: only Mario + current 2560×1440 — not cached forever on first other size. */
    CHECK(!nt_mario_vp_fit_on(-1, 1, 1920, 1080), "auto off on 1080p target");
    CHECK(nt_mario_vp_fit_on(-1, 1, 2560, 1440), "auto on Mario 1440p");
    CHECK(!nt_mario_vp_fit_on(-1, 0, 2560, 1440), "auto off for other title");
    CHECK(!nt_mario_vp_fit_on(1, 0, 1280, 720), "env=1 cannot enable fit for other titles");
    CHECK(nt_mario_vp_fit_on(1, 1, 1280, 720), "env=1 forces on for Mario");
    CHECK(!nt_mario_vp_fit_on(0, 1, 2560, 1440), "env=0 forces off");

    CHECK(nt_mario_vp_stretch_full(1, 2560, 1440, 1920, 1080, 0, 0, 1920, 1080),
          "1920x1080 vp on 2560x1440 stretches");
    CHECK(!nt_mario_vp_stretch_full(0, 2560, 1440, 1920, 1080, 0, 0, 1920, 1080),
          "fit off no stretch");
    CHECK(!nt_mario_vp_stretch_full(1, 2560, 1440, 1920, 1080, 10, 20, 800, 600),
          "partial vp not stretched");

    /* Dark intro backdrop: geom ok + dark/tiny → stretch. Lit logo: geom ok but NOT dark/tiny. */
    CHECK(nt_mario_vp_intro_geom(1, 0, 2560, 1440, 1920, 1080, 0, 0, 2560, 1440,
                                 "1053e39ee35d9816", 0, 0, 1920, 1080),
          "intro geom exact");
    CHECK(nt_mario_vp_intro_geom(1, 0, 2560, 1440, 1920, 1080, 0, 0, 2560, 1440,
                                 "1053e39ee35d9816", 0, 0, 1924, 1083),
          "intro geom +tolerance");
    CHECK(!nt_mario_vp_intro_geom(1, 0, 2560, 1440, 1920, 1080, 0, 0, 2560, 1440,
                                  "1053e39ee35d9816", 0, 0, 2000, 1080),
          "intro geom oversize rejected");
    CHECK(!nt_mario_vp_intro_geom(1, 1, 2560, 1440, 1920, 1080, 0, 0, 2560, 1440,
                                  "1053e39ee35d9816", 0, 0, 1920, 1080),
          "already fitted skips");

    CHECK(nt_mario_vp_intro_dark_or_tiny(1, 64, 64), "dark colour stretches");
    CHECK(nt_mario_vp_intro_dark_or_tiny(0, 1, 1), "1x1 tex stretches");
    CHECK(!nt_mario_vp_intro_dark_or_tiny(0, 512, 256),
          "lit logo 1053e39e NOT stretched (R46)");
    /* R48/R50: unresolved/missing (0,0) and >1×1 bright must NOT take 4/3 (logo/UI).
     * Gone registration must be passed as 0×0 by caller (tex_by_id nil), never stale 1×1. */
    CHECK(!nt_mario_vp_intro_dark_or_tiny(0, 0, 0), "bright unresolved/missing (0,0) no stretch");
    CHECK(!nt_mario_vp_intro_dark_or_tiny(0, 2, 2), "bright 2x2 no stretch");
    CHECK(nt_mario_vp_intro_dark_or_tiny(1, 0, 0), "dark + unresolved still stretches");
    CHECK(!nt_mario_vp_intro_geom(1, 0, 2560, 1440, 1920, 1080, 0, 0, 2560, 1440,
                                  "1053e39e", 0, 0, 1920, 1080),
          "short 8-char key rejected (R48 full key)");
    CHECK(nt_mario_vp_intro_geom(1, 0, 2560, 1440, 1920, 1080, 0, 0, 2560, 1440,
                                 "1053e39ee35d9816", 0, 0, 1920, 1080),
          "full 16-char key accepted");
    CHECK(nt_mario_vp_intro_geom(1, 0, 2560, 1440, 1920, 1080, 0, 0, 2560, 1440,
                                 "1053e39ee35d9816_b", 0, 0, 1920, 1080),
          "route-B _b key accepted (M6e)");
    CHECK(!nt_mario_vp_intro_geom(1, 0, 2560, 1440, 1920, 1080, 0, 0, 2560, 1440,
                                  "1053e39ee35d9816_x", 0, 0, 1920, 1080),
          "unknown suffix rejected");

    CHECK(nt_mario_vp_scissor_expand(1, 0, 0, 1920, 1080, 1920, 1080), "scissor expands");
    CHECK(!nt_mario_vp_scissor_expand(1, 0, 0, 800, 600, 1920, 1080), "partial scissor");
    CHECK(!nt_mario_vp_scissor_expand(0, 0, 0, 1920, 1080, 1920, 1080), "no fit");

    /* Production nvn patch must include the header helpers (static check via derived after apply). */
    printf("test_m5a_vp: %d checks, %d failed\n", checks, fails);
    return fails != 0;
}
