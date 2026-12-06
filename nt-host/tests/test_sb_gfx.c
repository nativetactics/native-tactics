#include <assert.h>
#include <math.h>
#include <stdio.h>
#include "nt_sb_gfx.h"

int main(void) {
    assert(nt_sb_parse_quality(NULL) == NT_SB_QUAL_HIGH);
    assert(nt_sb_parse_quality("") == NT_SB_QUAL_HIGH);
    assert(nt_sb_parse_quality("high") == NT_SB_QUAL_HIGH);
    assert(nt_sb_parse_quality("ultra") == NT_SB_QUAL_ULTRA);
    assert(nt_sb_parse_quality("stock") == NT_SB_QUAL_STOCK);
    assert(nt_sb_parse_quality("0") == NT_SB_QUAL_STOCK);
    assert(nt_sb_parse_quality("unknown") == NT_SB_QUAL_HIGH);

    assert(nt_sb_match(NT_SB_TITLE_ID, NT_SB_BUILD_ID));
    assert(!nt_sb_match("01007820196A6000", NT_SB_BUILD_ID));
    assert(!nt_sb_match(NT_SB_TITLE_ID, "deadbeef"));
    assert(!nt_sb_match(NULL, NT_SB_BUILD_ID));

    const NtSbCvarSpec *sp = NULL;
    assert(nt_sb_cvar_specs(NT_SB_QUAL_STOCK, &sp) == 0 && sp == NULL);

    size_t nh = nt_sb_cvar_specs(NT_SB_QUAL_HIGH, &sp);
    assert(nh >= 10 && sp != NULL);
    for (size_t i = 0; i < nh; i++) {
        assert(sp[i].name && sp[i].obj_off > 0x1000000ull);
        if (sp[i].is_float) assert(isfinite(sp[i].fval) && sp[i].fval > 0.f);
    }

    size_t nu = nt_sb_cvar_specs(NT_SB_QUAL_ULTRA, &sp);
    assert(nu >= nh && sp != NULL);
    puts("test_sb_gfx: ALL PASS");
    return 0;
}
