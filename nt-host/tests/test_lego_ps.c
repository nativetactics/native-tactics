#include "nt_lego_ps.h"
#include "nt_lego_timing.h"
#include <stdio.h>
#include <stdlib.h>

static void check(bool passed, const char *description) {
    if (!passed) {
        fprintf(stderr, "%s\n", description);
        exit(EXIT_FAILURE);
    }
}

static void stock(uint8_t *raw, const uint8_t *reference, size_t size, const char *game,
                  const char *module, const char *build, const char *mode, enum NtLegoPsResult expected) {
    check(nt_lego_ps_apply(raw, size, game, module, build, mode) == expected, "unexpected opt-in result");
    check(memcmp(raw, reference, size) == 0, "rejected patch modified the baseline");
}

static void check_pc_flags(bool expected) {
    const char *const flags[] = {
        "DM_LEGO_PDA_TOUCH", "DM_LEGO_CAMERA_MOUSE", "DM_LEGO_PC_KEYS",
        "DM_LEGO_KBM_PROMPTS", "DM_LEGO_SHELL_MOUSE",
    };
    for (size_t i = 0; i < sizeof flags / sizeof flags[0]; ++i) {
        const char *v = getenv(flags[i]);
        check(expected ? v && !strcmp(v, "1") : !v, "unexpected LEGO PC input flag");
    }
}

static uint32_t pda_word(const uint8_t *image, size_t offset) {
    uint32_t word;
    memcpy(&word, image + offset, sizeof word);
    return word;
}

static void test_pda_patch(const uint8_t *raw, size_t size) {
    const size_t image_end = 0x2618000, wheel_code = 0x2617f80;
    uint8_t *image = calloc(1, image_end);
    check(image && size < wheel_code, "could not allocate the original module layout");
    memcpy(image, raw, size);

    check(!nt_lego_ps_pda_apply(image, size, image_end - 4), "PDA accepted an unexpected mapped size");
    check(!nt_lego_ps_pda_apply(image, wheel_code + 4, image_end), "PDA overwrote the end of the input file");
    image[wheel_code] = 1;
    check(!nt_lego_ps_pda_apply(image, size, image_end), "PDA overwrote a nonempty code tail");
    image[wheel_code] = 0;
    image[0x2bd89c] ^= 1;
    check(!nt_lego_ps_pda_apply(image, size, image_end), "PDA accepted a changed input instruction");
    image[0x2bd89c] ^= 1;
    check(!memcmp(image, raw, size) && !pda_word(image, wheel_code), "rejected PDA patch modified the image");

    check(nt_lego_ps_pda_apply(image, size, image_end), "valid PlayStation PDA image was rejected");
    check(pda_word(image, 0x2bd5d8) == 0xd000eee9 && pda_word(image, 0x2bd5e4) == 0xf9431d29,
          "wheel Select did not take the Cross action ID");
    check(pda_word(image, 0x2bcdf4) == 0x948d6c63 && pda_word(image, wheel_code + 24) == 0xd61f0100 &&
          pda_word(image, wheel_code + 20) == 0xb9400201,
          "wheel Back did not preserve the native action call with its new ID");
    check(pda_word(image, 0x2bcd20) == 0x148d6c9f && pda_word(image, wheel_code + 40) == 0x12130108 &&
          pda_word(image, wheel_code + 48) == 0x0a160108 &&
          pda_word(image, 0x2bd4b4) == pda_word(raw, 0x2bd4b4),
          "wheel direct Cancel or its stock fallback has the wrong mask");
    check(pda_word(image, 0x2bdbe4) == 0xd000eee9 && pda_word(image, 0x2bdbf0) == 0xf9431d29 &&
          pda_word(image, 0x2bd8b8) == 0x9000ef09 && pda_word(image, 0x2bd8c4) == 0xf945d529 &&
          pda_word(image, 0x2bd89c) == 0x12130108 &&
          pda_word(image, 0x2bdbcc) == pda_word(raw, 0x2bdbcc),
          "grid and colour panel did not receive the paired action and pad changes");
    check(pda_word(image, 0x2bd1c0) == pda_word(raw, 0x2bd1c0), "PDA patch changed the unrelated Back handler");
    free(image);
    puts("PlayStation PDA: event IDs, direct masks, stock fallback and mapping guards passed");
}

static void test_packed_modes(const char *path) {
    FILE *f = fopen(path, "rb");
    check(f && fseek(f, 0, SEEK_END) == 0, "could not open packed module");
    const long length = ftell(f);
    check(length > 256 && (unsigned long)length <= UINT32_MAX && fseek(f, 0, SEEK_SET) == 0,
          "unexpected packed module size");
    const size_t size = (size_t)length;
    uint8_t *raw = malloc(size);
    check(raw && fread(raw, 1, size, f) == size, "could not read packed module");
    fclose(f);

    check(nt_lego_pc_input_select(raw, size, NT_LEGO_PS_TITLE, "main", NT_LEGO_PS_BUILD, "pc") == NT_LEGO_PC_OK,
          "verified PC module was rejected");
    check_pc_flags(true);
    check(nt_lego_pc_input_select(raw, size, NT_LEGO_PS_TITLE, "main", NT_LEGO_PS_BUILD, "stock") == NT_LEGO_PC_OFF,
          "Original should use stock input");
    check_pc_flags(false);
    check(nt_lego_pc_input_select(raw, size, NT_LEGO_PS_TITLE, "main", NT_LEGO_PS_BUILD, "pc") == NT_LEGO_PC_OK,
          "could not re-enable PC input");
    raw[256] ^= 1;
    check(nt_lego_pc_input_select(raw, size, NT_LEGO_PS_TITLE, "main", NT_LEGO_PS_BUILD, "pc") == NT_LEGO_PC_MISMATCH,
          "unverified PC module was accepted");
    check_pc_flags(false);
    check(nt_lego_ps_apply(raw, size, NT_LEGO_PS_TITLE, "main", NT_LEGO_PS_BUILD, "ps") == NT_LEGO_PS_MISMATCH,
          "unverified PlayStation module was accepted");
    raw[256] ^= 1;
    check(nt_lego_pc_input_select(raw, size, NT_LEGO_PS_TITLE, "main", NT_LEGO_PS_BUILD, "ps") == NT_LEGO_PC_OFF,
          "PlayStation should leave the PC slots inactive");
    check_pc_flags(false);
    check(nt_lego_ps_apply(raw, size, NT_LEGO_PS_TITLE, "main", NT_LEGO_PS_BUILD, "ps") == NT_LEGO_PS_OK,
          "verified packed module lost PlayStation compatibility");
    test_pda_patch(raw, size);
    free(raw);
    puts("packed module: Original, PlayStation, PC and mismatch checks passed");
}

int main(int argc, char **argv) {
    check(nt_lego_display_pacing(NT_LEGO_PS_TITLE, "60", NULL), "LEGO 60 should use display pacing");
    check(!nt_lego_display_pacing(NT_LEGO_PS_TITLE, "30", NULL), "original LEGO pacing must be preserved");
    check(!nt_lego_display_pacing(NT_LEGO_PS_TITLE, "120", NULL), "LEGO 120 is not eligible");
    check(!nt_lego_display_pacing(NT_LEGO_PS_TITLE, "60", "game"), "an explicit pacing override must win");
    check(!nt_lego_display_pacing("0100000000000001", "60", NULL), "other game profiles must be preserved");
    check(nt_lego_120_requested(NT_LEGO_PS_TITLE, NT_LEGO_PS_BUILD, "60", "1"), "matched 120 test was rejected");
    check(!nt_lego_120_requested(NT_LEGO_PS_TITLE, NT_LEGO_PS_BUILD, "60", NULL), "120 test needs explicit opt-in");
    check(!nt_lego_120_requested(NT_LEGO_PS_TITLE, NT_LEGO_PS_BUILD, "30", "1"), "120 test altered original timing");
    check(!nt_lego_120_requested(NT_LEGO_PS_TITLE, "other", "60", "1"), "120 test accepted another build");
    check(!nt_lego_120_requested("other", NT_LEGO_PS_BUILD, "60", "1"), "120 test accepted another title");
    check(nt_lego_host_presentation_rate(true, 0) == 120, "fast gameplay host cadence");
    check(nt_lego_host_presentation_rate(false, 0) == 60, "capped gameplay host cadence");
    check(nt_lego_host_presentation_rate(true, 30) == 30, "movie cadence");
    check(nt_lego_host_presentation_rate(true, 60) == 60, "high-frame-rate movie cadence");
    check(argc == 2 || argc == 3, "usage: ps4-opt-in-self-test <baseline module> [packed module]");
    FILE *f = fopen(argv[1], "rb");
    check(f != NULL, "could not open baseline module");
    check(fseek(f, 0, SEEK_END) == 0, "could not seek to baseline end");
    const long length = ftell(f);
    check(length > 256 && (unsigned long)length <= UINT32_MAX, "unexpected baseline size");
    check(fseek(f, 0, SEEK_SET) == 0, "could not rewind baseline");
    const size_t n = (size_t)length;
    uint8_t *ref = malloc(n), *raw = malloc(n);
    check(ref && raw, "could not allocate baseline copies");
    check(fread(ref, 1, n, f) == n, "could not read baseline module");
    fclose(f);
    memcpy(raw, ref, n);
    stock(raw,ref,n,NT_LEGO_PS_TITLE,"main",NT_LEGO_PS_BUILD,"stock",NT_LEGO_PS_OFF);
    stock(raw,ref,n,NT_LEGO_PS_TITLE,"main",NT_LEGO_PS_BUILD,NULL,NT_LEGO_PS_OFF);
    stock(raw,ref,n,"other","main",NT_LEGO_PS_BUILD,"ps",NT_LEGO_PS_OFF);
    stock(raw,ref,n,NT_LEGO_PS_TITLE,"sdk",NT_LEGO_PS_BUILD,"ps",NT_LEGO_PS_OFF);
    stock(raw,ref,n,NT_LEGO_PS_TITLE,"main","other","ps",NT_LEGO_PS_MISMATCH);
    stock(raw,ref,16,NT_LEGO_PS_TITLE,"main",NT_LEGO_PS_BUILD,"ps",NT_LEGO_PS_MISMATCH);
    raw[256]^=1; ref[256]^=1;
    stock(raw,ref,n,NT_LEGO_PS_TITLE,"main",NT_LEGO_PS_BUILD,"ps",NT_LEGO_PS_MISMATCH);
    raw[256]^=1; ref[256]^=1;
    check(nt_lego_ps_apply(raw,n,NT_LEGO_PS_TITLE,"main",NT_LEGO_PS_BUILD,"ps")==NT_LEGO_PS_OK,
          "expected baseline was rejected");
    uint8_t digest[32]; CC_SHA256(raw,(CC_LONG)n,digest);
    const char expected[]="a97bf6e784fc553e8e04bd0d623ef8d2d7c91cd938276d8463ea2fcb4a00603f";
    char hex[65]; for (size_t i=0;i<32;i++) snprintf(hex+i*2,3,"%02x",(unsigned)digest[i]);
    check(strcmp(hex, expected) == 0, "patched module hash differs from tested v3");
    test_pda_patch(raw, n);
    check(nt_lego_pc_input_select(ref, n, NT_LEGO_PS_TITLE, "main", NT_LEGO_PS_BUILD, "pc") == NT_LEGO_PC_MISMATCH,
          "legacy module without PC callbacks enabled PC input");
    check_pc_flags(false);
    puts("8/8 opt-in checks passed; exact v3 SHA-256");
    free(raw);free(ref);
    if (argc == 3) test_packed_modes(argv[2]);
}
