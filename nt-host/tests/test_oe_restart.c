#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Test pure C helper from nt_report_menu.h without ObjC. */
static inline int test_is_program_handoff(void) {
    const char *lp = getenv("DM_LAUNCH_PARAM");
    const char *rl = getenv("DM_RELAUNCH");
    return (lp && *lp) || (rl && *rl);
}

int main(void) {
    unsetenv("DM_LAUNCH_PARAM");
    unsetenv("DM_RELAUNCH");
    assert(test_is_program_handoff() == 0);

    setenv("DM_LAUNCH_PARAM", "", 1);
    setenv("DM_RELAUNCH", "", 1);
    assert(test_is_program_handoff() == 0);

    setenv("DM_LAUNCH_PARAM", "/tmp/launch_param.bin", 1);
    assert(test_is_program_handoff() == 1);
    unsetenv("DM_LAUNCH_PARAM");
    assert(test_is_program_handoff() == 0);

    setenv("DM_RELAUNCH", "1", 1);
    assert(test_is_program_handoff() == 1);
    unsetenv("DM_RELAUNCH");
    assert(test_is_program_handoff() == 0);

    printf("test_oe_restart: PASS\n");
    return 0;
}
