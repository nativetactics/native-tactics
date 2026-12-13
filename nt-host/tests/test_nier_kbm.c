#include "nt_nier_kbm.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    assert(nt_nier_kbm_parse_env(NULL, NT_NIER_TITLE_ID));
    assert(nt_nier_kbm_parse_env("1", NT_NIER_TITLE_ID));
    assert(!nt_nier_kbm_parse_env("0", NT_NIER_TITLE_ID));
    assert(!nt_nier_kbm_parse_env("1", "010067300059A000"));

    assert(nt_nier_pc_key(49) == DM_BTN_B);     /* Space -> Jump */
    assert(nt_nier_pc_key(56) == DM_BTN_ZR);    /* LShift -> Evade */
    assert(nt_nier_pc_key(12) == DM_BTN_R);     /* Q -> Pod Fire */
    assert(nt_nier_pc_key(15) == DM_BTN_L);     /* R -> Pod Program */
    assert(nt_nier_pc_key(14) == DM_BTN_A);     /* E -> Interact */
    assert(nt_nier_pc_key(48) == DM_BTN_MINUS); /* Tab -> Map/Quick Menu */
    assert(nt_nier_pc_key(53) == DM_BTN_PLUS);  /* Esc -> Pause */
    assert(nt_nier_pc_key(13) == 0);            /* W -> handled by WASD stick */

    nt_key_buttons keys = {0};
    nt_nier_shift_keys(&keys, true, false);
    assert(nt_key_mask(&keys) == DM_BTN_ZR);
    nt_nier_shift_keys(&keys, true, true);
    assert(nt_key_mask(&keys) == DM_BTN_ZR);
    nt_nier_shift_keys(&keys, false, true);
    assert(keys.held[56] == 0 && nt_key_mask(&keys) == DM_BTN_ZR);
    nt_nier_shift_keys(&keys, false, false);
    assert(nt_key_mask(&keys) == 0);
    nt_nier_shift_keys(&keys, false, true);
    nt_nier_shift_keys(&keys, true, true);
    nt_nier_shift_keys(&keys, true, false);
    assert(keys.held[60] == 0 && nt_key_mask(&keys) == DM_BTN_ZR);
    nt_nier_shift_keys(&keys, false, false);
    assert(nt_key_mask(&keys) == 0);

    puts("test_nier_kbm: PASS");
    return 0;
}
