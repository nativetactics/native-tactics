"""Check the opt-in timer on the exact derived host code with deterministic time."""
from pathlib import Path
import subprocess
import sys
import tempfile

FIXTURE=r"""
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int calls, frozen;
static int host_cap;
static int fps_step_cap(void) { return host_cap; }
static uint64_t counter, last_deadline;
static uint64_t now_ns(void) { return counter; }
static void sleep_until_ns(uint64_t deadline) {
    assert(deadline >= last_deadline);
    last_deadline = deadline;
    ++calls;
    if (!frozen) counter = deadline;
}
@IMPL@
static int pace(uint64_t deadline, int *waited) {
    @BODY@
    return 1;
}
static void reset(void) {
    counter = g_det_last = 1000000000;
    calls = frozen = 0;
    last_deadline = 0;
    g_det_pace = -1;
}
int main(void) {
    const uint64_t step = 16666667;
    const uint64_t end = 1000000000 + step;
    const char *flags[] = { NULL, "0", "1", "10", "no" };
    for (int i=0; i<5; ++i) for (int mode=0; mode<4; ++mode) {
        reset();
        if (flags[i]) setenv("NT_BENCH_PRECISE", flags[i], 1); else unsetenv("NT_BENCH_PRECISE");
        setenv("DM_DETCLOCK_PACE", (mode&1) ? "1" : "0", 1);
        setenv("DM_DETCLOCK", (mode&2) ? "16666667" : "0", 1);
        int waited=0;
        assert(pace(UINT64_MAX,&waited)==1);
        if (mode!=3) {
            assert(!waited && calls==0 && !g_nt_precise);
            continue;
        }
        assert(waited && last_deadline==end && g_det_last==end);
        if (i==2) assert(calls>1 && calls<=7); else assert(calls==1);
        counter=end+step*3;
        calls=waited=0;
        assert(pace(UINT64_MAX,&waited) && !calls && !waited);
        assert(g_det_last==counter);
        uint64_t fresh=counter+step;
        assert(pace(UINT64_MAX,&waited) && last_deadline==fresh);
        reset();
        waited=0;
        assert(!pace(end-1,&waited) && waited && calls==1);
        assert(g_det_last==1000000000 && last_deadline==end-1);
    }
    // The host can hold more than one 60 Hz tick per presented frame.
    const int caps[] = { -1, 0, 24, 30, 40, 60, 120 };
    for (unsigned j=0; j<sizeof(caps)/sizeof(caps[0]); ++j) {
        host_cap=caps[j];
        setenv("DM_DETCLOCK_PACE","1",1);
        setenv("DM_DETCLOCK","16666667",1);
        reset();
        int waited=0;
        uint64_t delta = host_cap == 24 ? 41666667 :
                         host_cap == 30 ? 33333334 :
                         host_cap == 40 ? 25000000 : step;
        assert(pace(UINT64_MAX,&waited) && waited && g_det_last==1000000000+delta);
        assert(last_deadline==g_det_last);
    }
    reset(); frozen=1; nt_det_wait(end,1);
    assert(calls==7 && last_deadline==end);
    reset(); nt_det_wait(counter,1); assert(!calls);
    nt_det_wait(counter+1,1); assert(calls==1);
    puts("PASS 20 configurations, timeout, late frame, no catch-up, bounded sleeps");
}
"""

def main():
    source=(Path(sys.argv[1])/'dm/gfx/nvn/hle_nvn.c').read_text()
    start=source.index('static void nt_det_wait(')
    impl=source[start:source.index('static void nvn_acq_ref(',start)]
    start=source.index('det_pace_init();',source.index('// DM_DETCLOCK_PACE=1'))
    end=source.index('g_det_last = now_ns();',start)
    body=source[start:source.index('}',end)+1]
    with tempfile.TemporaryDirectory() as work:
        source=FIXTURE.replace('@IMPL@',impl).replace('@BODY@',body)
        subprocess.run(['clang','-std=gnu11','-Werror','-Wall','-O1','-xc','-','-o','check'],
                       input=source,cwd=work,text=True,check=True)
        subprocess.run([Path(work)/'check'],cwd=work,timeout=10,check=True)

if __name__=='__main__':
    main()
