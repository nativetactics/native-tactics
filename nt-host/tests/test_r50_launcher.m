/* R50 launcher check helpers + synthetic package policy.
 * clang -Wall -Wextra -Werror -I../include -o test_r50_launcher test_r50_launcher.m
 */
#include <stdio.h>
#include "nt_launcher_check.h"

static int checks, fails;
#define CHECK(c, msg) do { checks++; if (!(c)) { fails++; fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); } } while (0)

static void test_romfs_policy(void) {
    /* Existing external romfs.img: always reject, even with valid legacy. */
    CHECK(!nt_romfs_check_ok(1, 0, 0, 1), "external img + legacy → reject (R50)");
    CHECK(!nt_romfs_check_ok(1, 0, 1, 1), "external img even if 'valid' → reject");
    /* Inside Contents: image OK. */
    CHECK(nt_romfs_check_ok(1, 1, 1, 0), "inside valid image OK");
    CHECK(!nt_romfs_check_ok(1, 1, 0, 1), "inside bad image + legacy rejected");
    CHECK(!nt_romfs_check_ok(1, 1, 0, 0), "inside bad image, no legacy → fail");
    /* No romfs.img: legacy alone. */
    CHECK(nt_romfs_check_ok(0, 0, 0, 1), "no img + legacy OK");
    CHECK(!nt_romfs_check_ok(0, 0, 0, 0), "no img, no legacy → fail");
}

static void test_modules_floor(void) {
    const char *mario_full[] = {"main", "subsdk0", "sdk"};
    const char *bastion[] = {"main", "sdk"};
    const char *mario_short[] = {"main", "sdk"};
    const char *only_main[] = {"main"};
    CHECK(nt_modules_floor_ok("010067300059A000", mario_full, 3), "Mario full set OK");
    CHECK(!nt_modules_floor_ok("010067300059A000", mario_short, 2), "Mario without subsdk0 FAIL");
    CHECK(nt_modules_floor_ok("010038600B27E000", bastion, 2), "Bastion main+sdk OK");
    CHECK(nt_modules_floor_ok("010038600B27E000", mario_full, 3), "non-Mario with extras OK");
    CHECK(!nt_modules_floor_ok("010038600B27E000", only_main, 1), "missing sdk FAIL");
    CHECK(!nt_modules_floor_ok(NULL, only_main, 1), "NULL title still needs sdk");
}

int main(void) {
    test_romfs_policy();
    test_modules_floor();
    printf("test_r50_launcher: %d checks, %d failed\n", checks, fails);
    return fails != 0;
}
