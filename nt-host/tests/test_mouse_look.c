#include <assert.h>
#include "nt_mouse_look.h"

static void test_mode_gate(void) {
    const char *rdr = "01007820196A6000";
    assert(!nt_mouse_look_allowed(rdr, NULL, NULL, 0));
    assert(!nt_mouse_look_allowed(rdr, "0", NULL, 0));
    assert(!nt_mouse_look_allowed(rdr, "10", NULL, 0));
    assert(nt_mouse_look_allowed(rdr, "1", NULL, 0));
    assert(nt_mouse_look_allowed(rdr, "1", "1", 0));
    assert(nt_mouse_look_allowed("0100000000000000", "1", NULL, 0));

    assert(!nt_mouse_look_allowed(NT_MARIO_TITLE_ID, "1", "1", 1));
    assert(!nt_mouse_look_allowed(NT_MARIO_TITLE_ID, "1", "1", 0));
    assert(nt_mouse_look_allowed(NT_MARIO_TITLE_ID, "1", "0", 0));
    assert(!nt_mouse_look_allowed(NT_SPARKS_TITLE_ID, "1", "1", 0));
    assert(!nt_mouse_look_allowed(NT_SPARKS_TITLE_ID, "1", "1", 1));
    const int sparks_default = nt_sparks_mouse_allowed(NT_SPARKS_TITLE_ID, NT_SPARKS_MAIN_BUILD, NULL);
    assert(sparks_default && !nt_mouse_look_allowed(NT_SPARKS_TITLE_ID, "1", NULL, sparks_default));
    assert(nt_mouse_look_allowed(NT_SPARKS_TITLE_ID, "1", "0", 0));
    assert(nt_mouse_look_allowed(NT_SPARKS_TITLE_ID, "1", NULL, 0));
}

static void test_config(void) {
    nt_mouse_look_config config = nt_mouse_look_read_config(NULL, NULL);
    assert(config.sensitivity == 1.0 && config.deadzone == 0.12);
    config = nt_mouse_look_read_config("2.5", "0.25");
    assert(config.sensitivity == 2.5 && config.deadzone == 0.25);
    config = nt_mouse_look_read_config("0.5", "0");
    assert(config.sensitivity == 0.5 && config.deadzone == 0.0);

    const char *invalid[] = {"", " ", "bad", "nan", "inf", "-0.5", "1.5x"};
    for (size_t i = 0; i < sizeof invalid / sizeof *invalid; ++i) {
        config = nt_mouse_look_read_config(invalid[i], invalid[i]);
        assert(config.sensitivity == 1.0 && config.deadzone == 0.12);
    }
    config = nt_mouse_look_read_config("0", "1");
    assert(config.sensitivity == 1.0 && config.deadzone == 0.12);
}

static void test_stick(void) {
    const nt_mouse_look_config config = nt_mouse_look_read_config(NULL, NULL);
    nt_mouse_look_vector motion = nt_mouse_look_delta(config, 0, 0);
    assert(motion.x == 0 && motion.y == 0);
    motion = nt_mouse_look_delta(config, NAN, INFINITY);
    assert(motion.x == 0 && motion.y == 0);

    int32_t rx, ry;
    motion = nt_mouse_look_delta(config, 0.25, 0);
    nt_mouse_look_sample(motion, 0, &rx, &ry);
    assert(rx > 0.12 * 32767 && ry == 0);  /* Even a small motion clears the dead zone. */
    motion = nt_mouse_look_delta(config, 3, 4);
    const double magnitude = hypot(motion.x, motion.y) / 32767.0;
    assert(fabs((magnitude - 0.12) / 0.88 - 5.0 / 16.0) < 1e-9);
    assert(motion.x > 0 && motion.y < 0 && fabs(motion.x / motion.y + 0.75) < 1e-9);
    motion = nt_mouse_look_delta(config, -3, -4);
    assert(motion.x < 0 && motion.y > 0);

    motion = nt_mouse_look_delta(nt_mouse_look_read_config("2", "0"), 4, 0);
    assert(motion.x == 32767.0 / 2 && motion.y == 0);
    motion = nt_mouse_look_delta(nt_mouse_look_read_config("1", "0.25"), 8, 0);
    assert(motion.x == 32767.0 * 0.625 && motion.y == 0);
    motion = nt_mouse_look_delta(config, 40, -40);
    nt_mouse_look_sample(motion, 0, &rx, &ry);
    assert(rx == ry && hypot(rx, ry) <= 32767 && hypot(rx, ry) >= 32765);

    motion = nt_mouse_look_delta(config, 16, 0);
    nt_mouse_look_sample(motion, 0, &rx, &ry);
    assert(rx == 32767 && ry == 0);
    for (int ms = 5; ms <= 40; ms += 5) {
        int32_t prev = rx;
        nt_mouse_look_sample(motion, ms / 1000.0, &rx, &ry);
        assert(rx < prev && rx > 0 && ry == 0);
    }
    nt_mouse_look_sample(motion, 0.0225, &rx, &ry);
    assert(rx == 16383 && ry == 0);
    nt_mouse_look_sample(motion, 0.045, &rx, &ry);
    assert(rx == 0 && ry == 0);
    nt_mouse_look_sample(motion, 0.100, &rx, &ry);
    assert(rx == 0 && ry == 0);
}

int main(void) {
    test_mode_gate();
    test_config();
    test_stick();
    return 0;
}
