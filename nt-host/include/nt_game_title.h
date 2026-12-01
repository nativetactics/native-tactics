/* Use DM_GAME_ID from the build profile for host decisions. */
#pragma once
#include <string.h>

#define NT_MARIO_TITLE_ID "010067300059A000"
#define NT_SPARKS_TITLE_ID "0100317013770000"
#define NT_SPARKS_MAIN_BUILD "5b76a43b231e0640521ac66203f7c178"

static inline int nt_is_kingdom_battle(const char *title_id) {
    return title_id && !strcmp(title_id, NT_MARIO_TITLE_ID);
}

static inline int nt_sparks_mouse_allowed(const char *title_id, const char *build_id,
                                         const char *mouse_env) {
    return title_id && !strcmp(title_id, NT_SPARKS_TITLE_ID) &&
           build_id && !strcmp(build_id, NT_SPARKS_MAIN_BUILD) &&
           (!mouse_env || !strcmp(mouse_env, "1"));
}
