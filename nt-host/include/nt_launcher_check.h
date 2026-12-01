/* Pure launcher --check helpers (R50). Shared by launcher.c and unit tests. */
#pragma once
#include <string.h>

#define NT_MARIO_TITLE_ID_CHECK "010067300059A000"

/* Legacy packs may use a marker under romfs/ when romfs.img is absent. */
static inline int nt_romfs_check_ok(int img_exists, int inside_contents,
                                    int image_valid, int legacy_ok) {
    return img_exists ? inside_contents && image_valid : legacy_ok;
}

/* Legacy fallback. New packs record the profile's build-specific module list. */
static inline int nt_modules_floor_ok(const char *title_id,
                                      const char *const *names, int n) {
    int have_main = 0, have_sdk = 0, have_sub = 0;
    for (int i = 0; i < n; i++) {
        if (!names[i]) continue;
        if (!strcmp(names[i], "main")) have_main = 1;
        else if (!strcmp(names[i], "sdk")) have_sdk = 1;
        else if (!strcmp(names[i], "subsdk0")) have_sub = 1;
    }
    if (!have_main || !have_sdk) return 0;
    if (title_id && !strcmp(title_id, NT_MARIO_TITLE_ID_CHECK) && !have_sub) return 0;
    return 1;
}
