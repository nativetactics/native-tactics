#include "nt_lego_pda.h"

#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

_Static_assert(sizeof(NtLegoPdaSample) == 0xa4, "Switch PDA sample size");
_Static_assert(offsetof(NtLegoPdaSample, x) == 4 && offsetof(NtLegoPdaSample, y) == 8,
               "Switch PDA coordinates");

static void check(bool valid, const char *description) {
    if (!valid) {
        fprintf(stderr, "LEGO PDA: %s\n", description);
        exit(1);
    }
}

int main(void) {
    NtLegoPdaInput pda = {0};
    int thumbnail = 0, replacement = 0;
    bool cancel;
    nt_lego_pda_input(&pda, 1, true, 0.1f, 0.2f);
    check(!nt_lego_pda_sample(&pda, &thumbnail, 2, &cancel).count && !cancel, "inactive input ignored");

    nt_lego_pda_input(&pda, 3, true, 0.25f, 0.75f);
    nt_lego_pda_input(&pda, 4, false, 0, 0);
    const NtLegoPdaSample click = nt_lego_pda_sample(&pda, &thumbnail, 5, &cancel);
    check(click.count == 1 && click.x == 0.25f && click.y == 0.75f && !cancel, "quick click delivered once at its coordinates");
    check(!nt_lego_pda_sample(&pda, &thumbnail, 6, &cancel).count && !cancel, "normal release follows");

    nt_lego_pda_input(&pda, 7, true, 0, 0);
    const NtLegoPdaSample edge = nt_lego_pda_sample(&pda, &thumbnail, 8, &cancel);
    check(edge.count == 1 && edge.x > 0 && edge.y > 0, "valid edge appears in first pixel");
    nt_lego_pda_input(&pda, 9, true, 0.4f, 0.5f);
    const NtLegoPdaSample drag = nt_lego_pda_sample(&pda, &thumbnail, 10, &cancel);
    check(drag.count == 1 && drag.x == 0.4f && drag.y == 0.5f && !cancel, "held drag updates coordinates");
    nt_lego_pda_abort(&pda);
    nt_lego_pda_input(&pda, 11, false, 0, 0);
    check(!nt_lego_pda_sample(&pda, &thumbnail, 12, &cancel).count && cancel, "focus loss cancels delivered press");
    check(!nt_lego_pda_sample(&pda, &thumbnail, 13, &cancel).count && !cancel, "cancel is not repeated");

    nt_lego_pda_input(&pda, 14, true, 0.3f, 0.4f);
    nt_lego_pda_abort(&pda);
    check(!nt_lego_pda_sample(&pda, &thumbnail, 15, &cancel).count && !cancel, "cancel drops unread press");
    nt_lego_pda_input(&pda, 16, true, NAN, 0.2f);
    check(!nt_lego_pda_sample(&pda, &thumbnail, 17, &cancel).count, "invalid position is rejected");

    nt_lego_pda_input(&pda, 18, true, 0.3f, 0.4f);
    check(!nt_lego_pda_sample(&pda, &replacement, 19, &cancel).count && !cancel, "reopened PDA drops old input");
    nt_lego_pda_input(&pda, 20, true, 0.3f, 0.4f);
    check(!nt_lego_pda_sample(&pda, &replacement, 120000020, &cancel).count && !cancel, "expired input is discarded");
    nt_lego_pda_input(&pda, 120000021, true, 0.6f, 0.7f);
    check(nt_lego_pda_sample(&pda, &replacement, 120000022, &cancel).count == 1 && !cancel, "fresh click works after expiration");
    const uint64_t t = 120000030;
    nt_lego_pda_read(&pda, &thumbnail, t, true, &cancel);
    nt_lego_pda_input(&pda, t + 1, true, 0.6f, 0.4f);
    check(!nt_lego_pda_read(&pda, &thumbnail, t + 2, true, &cancel).count,
          "card press stays in the host until actual release");
    nt_lego_pda_abort(&pda);
    nt_lego_pda_input(&pda, t + 3, false, 0, 0);
    check(!nt_lego_pda_read(&pda, &thumbnail, t + 4, true, &cancel).count && !cancel,
          "cancelled card never receives a press or release");

    nt_lego_pda_input(&pda, t + 5, true, 0.6f, 0.4f);
    nt_lego_pda_input(&pda, t + 6, true, 0.8f, 0.4f);
    nt_lego_pda_input(&pda, t + 7, false, 0, 0);
    check(!nt_lego_pda_read(&pda, &thumbnail, t + 8, true, &cancel).count,
          "movement out of click range drops the card action");

    nt_lego_pda_input(&pda, t + 9, true, 0.6f, 0.4f);
    nt_lego_pda_input(&pda, t + 10, false, 0, 0);
    const NtLegoPdaSample card = nt_lego_pda_read(&pda, &thumbnail, t + 11, true, &cancel);
    check(card.count == 1 && card.x == 0.6f && card.y == 0.4f && !cancel,
          "a completed card click submits the original coordinates");
    check(!nt_lego_pda_read(&pda, &thumbnail, t + 12, true, &cancel).count && !cancel,
          "a completed card click gets exactly one press then release");
    nt_lego_pda_input(&pda, t + 13, true, 0.6f, 0.4f);
    nt_lego_pda_input(&pda, t + 14, false, 0, 0);
    nt_lego_pda_abort(&pda);
    check(!nt_lego_pda_read(&pda, &thumbnail, t + 15, true, &cancel).count && !cancel,
          "opening a modal clears a click that was queued before the modal");

    nt_lego_pda_input(&pda, t + 16, true, 0.6f, 0.4f);
    nt_lego_pda_input(&pda, t + 17, false, 0, 0);
    check(nt_lego_pda_read(&pda, &thumbnail, t + 18, true, &cancel).count == 1 && !cancel,
          "fresh click works after the queued click was cancelled");
    puts("LEGO PDA: 19 checks passed");
    return 0;
}
