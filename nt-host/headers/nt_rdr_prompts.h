/* RDR 1.0.7 prompt font selection. The guest owns the font references. */
#pragma once

#include "nt_rdr_mouse.h"
#include <stdbool.h>
#include <strings.h>

typedef enum { NT_RDR_PROMPTS_AUTO, NT_RDR_PROMPTS_PS4, NT_RDR_PROMPTS_SWITCH, NT_RDR_PROMPTS_KBM } NtRdrPromptMode;

static inline bool nt_rdr_107(const char *title, const char *build, const char *version) {
    return title && !strcmp(title, NT_RDR_TITLE_ID) && build && !strcmp(build, NT_RDR_MAIN_BUILD) &&
           version && !strcmp(version, "1.0.7");
}

static inline NtRdrPromptMode nt_rdr_prompt_mode(const char *value) {
    if (value && !strcmp(value, "ps4")) return NT_RDR_PROMPTS_PS4;
    if (value && !strcmp(value, "switch")) return NT_RDR_PROMPTS_SWITCH;
    if (value && !strcmp(value, "kbm")) return NT_RDR_PROMPTS_KBM;
    return NT_RDR_PROMPTS_AUTO;
}

static inline bool nt_rdr_prompt_sony(const char *name) {
    return name && (!strncasecmp(name, "DualSense", 9) || !strncasecmp(name, "DualShock", 9) ||
                    !strcasecmp(name, "PlayStation") || !strcasecmp(name, "Sony Interactive Entertainment"));
}

static inline NtRdrPromptMode nt_rdr_prompt_mode_for_hid_vendor(int vendor_id) {
    if (vendor_id == 0x054C) return NT_RDR_PROMPTS_PS4;
    if (vendor_id == 0x057E) return NT_RDR_PROMPTS_SWITCH;
    return NT_RDR_PROMPTS_KBM;
}

bool nt_rdr_prompts_auto(void);
NtRdrPromptMode nt_rdr_prompts_current(void);
void nt_rdr_prompts_device(bool sony);
void nt_rdr_prompts_set_kbm(void);

#ifdef NT_RDR_PROMPTS_OWNER
__attribute__((weak)) int nt_rdr_prompts_detect_hid_vendor(void) { return 0; }
static atomic_bool g_nt_rdr_prompts_auto;
static _Atomic NtRdrPromptMode g_nt_rdr_prompts_active;
static _Atomic uintptr_t g_nt_rdr_ps4_font, g_nt_rdr_kbm_font;

static void nt_rdr_prompts_start(NtRdrPromptMode mode) {
    atomic_store(&g_nt_rdr_prompts_auto, mode == NT_RDR_PROMPTS_AUTO);
    NtRdrPromptMode initial = mode == NT_RDR_PROMPTS_AUTO
        ? nt_rdr_prompt_mode_for_hid_vendor(nt_rdr_prompts_detect_hid_vendor())
        : mode;
    atomic_store(&g_nt_rdr_prompts_active, initial);
}

bool nt_rdr_prompts_auto(void) { return atomic_load(&g_nt_rdr_prompts_auto); }
NtRdrPromptMode nt_rdr_prompts_current(void) { return atomic_load(&g_nt_rdr_prompts_active); }

void nt_rdr_prompts_device(bool sony) {
    if (nt_rdr_prompts_auto())
        atomic_store(&g_nt_rdr_prompts_active, sony ? NT_RDR_PROMPTS_PS4 : NT_RDR_PROMPTS_SWITCH);
}

void nt_rdr_prompts_set_kbm(void) {
    if (nt_rdr_prompts_auto())
        atomic_store(&g_nt_rdr_prompts_active, NT_RDR_PROMPTS_KBM);
}

/* Guest stubs exchange owning references during load/teardown (op=1 PS4, op=2 KBM) and read them during draw (op=0). */
static uintptr_t nt_rdr_prompt_font(uintptr_t font, unsigned op) {
    if (op == 1) return atomic_exchange(&g_nt_rdr_ps4_font, font);
    if (op == 2) return atomic_exchange(&g_nt_rdr_kbm_font, font);
    if (!font) return font;
    const NtRdrPromptMode active = atomic_load(&g_nt_rdr_prompts_active);
    if (active == NT_RDR_PROMPTS_KBM) {
        const uintptr_t kbm = atomic_load(&g_nt_rdr_kbm_font);
        return kbm ? kbm : font;
    }
    if (active == NT_RDR_PROMPTS_PS4) {
        const uintptr_t ps4 = atomic_load(&g_nt_rdr_ps4_font);
        return ps4 ? ps4 : font;
    }
    return font;
}
#endif
