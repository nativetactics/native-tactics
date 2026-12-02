#define NT_RDR_PROMPTS_OWNER
#include "nt_rdr_prompts.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    const uintptr_t switch_font = 0x100, ps4_font = 0x200, replacement = 0x300;
    assert(nt_rdr_107(NT_RDR_TITLE_ID, NT_RDR_MAIN_BUILD, "1.0.7"));
    assert(!nt_rdr_107(NT_RDR_TITLE_ID, NT_RDR_MAIN_BUILD, "1.0.4"));
    assert(!nt_rdr_107("010067300059A000", NT_RDR_MAIN_BUILD, "1.0.7"));
    assert(!nt_rdr_107(NT_RDR_TITLE_ID, "37531419da7654ec3f5b586693f7f330", "1.0.7"));
    assert(!nt_rdr_107(NULL, NULL, NULL));

    assert(nt_rdr_prompt_mode(NULL) == NT_RDR_PROMPTS_AUTO);
    assert(nt_rdr_prompt_mode("auto") == NT_RDR_PROMPTS_AUTO);
    assert(nt_rdr_prompt_mode("unknown") == NT_RDR_PROMPTS_AUTO);
    assert(nt_rdr_prompt_mode("ps4") == NT_RDR_PROMPTS_PS4);
    assert(nt_rdr_prompt_mode("switch") == NT_RDR_PROMPTS_SWITCH);
    assert(nt_rdr_prompt_mode("kbm") == NT_RDR_PROMPTS_KBM);
    assert(nt_rdr_prompt_sony("DualSense Wireless Controller"));
    assert(nt_rdr_prompt_sony("dualsense Edge"));
    assert(nt_rdr_prompt_sony("DUALSHOCK 4 Wireless Controller"));
    assert(nt_rdr_prompt_sony("Sony Interactive Entertainment"));
    assert(!nt_rdr_prompt_sony(NULL));
    assert(!nt_rdr_prompt_sony("Switch Pro Controller"));
    assert(!nt_rdr_prompt_sony("Joy-Con (L)"));

    // Synchronous HID vendor ID detection at startup (0x054C Sony, 0x057E Nintendo, 0/other KBM)
    assert(nt_rdr_prompt_mode_for_hid_vendor(0x054C) == NT_RDR_PROMPTS_PS4);
    assert(nt_rdr_prompt_mode_for_hid_vendor(0x057E) == NT_RDR_PROMPTS_SWITCH);
    assert(nt_rdr_prompt_mode_for_hid_vendor(0x045E) == NT_RDR_PROMPTS_KBM);
    assert(nt_rdr_prompt_mode_for_hid_vendor(0) == NT_RDR_PROMPTS_KBM);

    assert(!nt_rdr_prompts_auto());
    nt_rdr_prompts_start(NT_RDR_PROMPTS_AUTO);
    assert(nt_rdr_prompts_auto());
    assert(nt_rdr_prompt_font(switch_font, 0) == switch_font);
    nt_rdr_prompts_device(true);
    assert(nt_rdr_prompt_font(switch_font, 0) == switch_font); // PS4 font failed or is pending.
    assert(nt_rdr_prompt_font(ps4_font, 1) == 0);
    assert(nt_rdr_prompt_font(0, 0) == 0);
    assert(nt_rdr_prompt_font(switch_font, 0) == ps4_font);
    nt_rdr_prompts_device(false);
    assert(nt_rdr_prompt_font(switch_font, 0) == switch_font);
    nt_rdr_prompts_device(true);
    assert(nt_rdr_prompt_font(replacement, 1) == ps4_font);
    assert(nt_rdr_prompt_font(switch_font, 0) == replacement);
    assert(nt_rdr_prompt_font(0, 1) == replacement);
    assert(nt_rdr_prompt_font(switch_font, 0) == switch_font);

    assert(nt_rdr_prompt_font(ps4_font, 1) == 0);
    nt_rdr_prompts_start(NT_RDR_PROMPTS_PS4);
    nt_rdr_prompts_device(false);
    assert(!nt_rdr_prompts_auto() && nt_rdr_prompt_font(switch_font, 0) == ps4_font);
    nt_rdr_prompts_start(NT_RDR_PROMPTS_SWITCH);
    nt_rdr_prompts_device(true);
    assert(!nt_rdr_prompts_auto() && nt_rdr_prompt_font(switch_font, 0) == switch_font);

    // 3-way KBM / PS4 / Switch switching & op=2 ownership
    const uintptr_t kbm_font = 0x400;
    nt_rdr_prompts_start(NT_RDR_PROMPTS_AUTO);
    assert(nt_rdr_prompt_font(kbm_font, 2) == 0);
    assert(nt_rdr_prompt_font(switch_font, 0) == kbm_font); // AUTO starts in KBM when KBM font loaded
    nt_rdr_prompts_device(true);
    assert(nt_rdr_prompt_font(switch_font, 0) == ps4_font);
    nt_rdr_prompts_device(false);
    assert(nt_rdr_prompt_font(switch_font, 0) == switch_font);
    nt_rdr_prompts_set_kbm();
    assert(nt_rdr_prompt_font(switch_font, 0) == kbm_font);
    assert(nt_rdr_prompt_font(0, 2) == kbm_font);
    assert(nt_rdr_prompt_font(switch_font, 0) == switch_font); // Fallback when KBM released
    assert(nt_rdr_prompt_font(kbm_font, 2) == 0);
    nt_rdr_prompts_start(NT_RDR_PROMPTS_KBM);
    nt_rdr_prompts_device(true);
    assert(!nt_rdr_prompts_auto() && nt_rdr_prompt_font(switch_font, 0) == kbm_font);
    puts("test_rdr_prompts: PASS (version, GameController names, 3-way KBM/PS4/Switch hot switching, fallback and ownership)");
}
