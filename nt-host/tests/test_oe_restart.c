#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* Pure C mirror of prog_plan_make's launch_param write + close check. */
static int write_launch_param(const char *path, const void *param, size_t n) {
    FILE *po = fopen(path, "wb");
    int write_ok = po && (!n || fwrite(param, n, 1, po) == 1);
    int close_ok = po && (fclose(po) == 0);
    if (!write_ok || !close_ok) {
        unlink(path);
        return 0;
    }
    return 1;
}

static int is_program_handoff(void) {
    const char *lp = getenv("DM_LAUNCH_PARAM");
    const char *rl = getenv("DM_RELAUNCH");
    return (lp && *lp) || (rl && *rl);
}

int main(void) {
    /* 1. Handoff env detection */
    unsetenv("DM_LAUNCH_PARAM");
    unsetenv("DM_RELAUNCH");
    assert(is_program_handoff() == 0);

    setenv("DM_LAUNCH_PARAM", "", 1);
    setenv("DM_RELAUNCH", "", 1);
    assert(is_program_handoff() == 0);

    setenv("DM_LAUNCH_PARAM", "/tmp/launch_param.bin", 1);
    assert(is_program_handoff() == 1);
    unsetenv("DM_LAUNCH_PARAM");
    assert(is_program_handoff() == 0);

    setenv("DM_RELAUNCH", "1", 1);
    assert(is_program_handoff() == 1);
    unsetenv("DM_RELAUNCH");
    assert(is_program_handoff() == 0);

    /* 2. Valid launch_param write (non-empty and empty) */
    char tmp[] = "/tmp/nt_oe_restart_test_XXXXXX";
    int fd = mkstemp(tmp);
    assert(fd >= 0);
    close(fd);

    const char payload[] = "UndeadNightmare";
    assert(write_launch_param(tmp, payload, sizeof(payload) - 1) == 1);
    FILE *f = fopen(tmp, "rb");
    assert(f != NULL);
    char buf[32] = {0};
    assert(fread(buf, 1, sizeof(buf), f) == sizeof(payload) - 1);
    fclose(f);
    assert(strcmp(buf, payload) == 0);

    assert(write_launch_param(tmp, NULL, 0) == 1);
    unlink(tmp);

    /* 3. Unwritable path fails closed (returns 0) */
    assert(write_launch_param("/nonexistent_nt_dir_xyz/launch_param.bin", payload, 4) == 0);

    printf("test_oe_restart: PASS\n");
    return 0;
}
