#!/usr/bin/env python3
"""CPU-only regression on a prepared host. python3 test_overlay_fps.py /path/to/derived"""
from pathlib import Path
import subprocess
import sys
import tempfile

def extract(src: str, a: str, b: str) -> str:
    if src.count(a) != 1:
        raise ValueError(f"expected a unique {a}")
    start = src.index(a)
    return src[start:src.index(b, start)]

def main(root: Path) -> None:
    nvn = root/"dm/gfx/nvn"
    mtl = (nvn/"nvn_mtl.m").read_text()
    mac = (root/"dm/host/front_mac.m").read_text()
    if "nt_overlay_note_present();" in mtl or "nvn_present_history_put(&g_present_history, pn, tt > 0 ? tt : NVN_PRESENT_UNTIMED);" not in mtl:
        raise ValueError("the counter must use the existing drawable history")
    if '#define dm_gfx_fps_now nt_front_display_fps\n#include "nt_overlay.h"' not in mac:
        raise ValueError("missing overlay accessor")
    body = extract(mtl, "static nvn_present_history g_present_history = NVN_PRESENT_HISTORY_INIT;",
                   "// Get the actual presentation time of the nth present")
    reader = extract(mac, "static inline int nt_front_display_fps(int *gen)", "#define dm_gfx_fps_now")
    test = r"""
#include <assert.h>
#include <stdio.h>
#include <stdatomic.h>
#include <stdint.h>
#include "nvn_present_history.h"
static _Atomic int g_present_suspended;
static double test_now;
static double CACurrentMediaTime(void) { return test_now; }
""" + body + reader + r"""
static int checks;
#define CHECK(cond) do { checks++; if (!(cond)) { fprintf(stderr,"FAIL line %d: %s\n",__LINE__,#cond); return 1; } } while (0)
static void put(uint64_t n, double t) {
    nvn_present_history_put(&g_present_history,n,t);
}
static int read_at(double t) {
    test_now = t;
    int gen = 1;
    int result = nt_front_display_fps(&gen);
    assert(gen == 0 && result == nt_front_display_fps(NULL));
    return result;
}
int main(void) {
    CHECK(read_at(1.0) == -1);
    put(1,NVN_PRESENT_UNTIMED); put(2,-1);
    CHECK(read_at(2.0) == -1);
    uint64_t n = 2;
    for (int fps=30; fps<=60; fps+=30) {
        double base = 100.0 + fps;
        // First complete window has N+1 timestamps and N intervals.
        for (int i=0; i<=fps/2; i++) put(++n,base+(double)i/fps);
        CHECK(read_at(base+.5) == fps);
        CHECK(read_at(base+.999) == fps);
        CHECK(read_at(base+1.) == 0);
        atomic_store(&g_present_suspended,1);
        CHECK(read_at(base+2.) == fps);
        atomic_store(&g_present_suspended,0);
        CHECK(read_at(base+2.) == 0);
        put(++n,base+3.);
        CHECK(read_at(base+3.) == 0);
        for (int i=1;i<=fps/2;i++) put(++n,base+3.+(double)i/fps);
        CHECK(read_at(base+3.5) == fps);
    }
    // A 60 Hz producer with alternate dropped tickets shows exactly 30 fps.
    double origin=200.;
    for (unsigned i=0;i<=120;i++) {
        put(++n, (i&1) ? -1 : origin+i/60.);
        if (i>=30 && !(i&1)) CHECK(read_at(origin+i/60.) == 30);
    }
    // Zero timestamps and repeated receipts cannot inflate the count.
    put(n,202.);
    put(++n,NVN_PRESENT_UNTIMED);
    put(++n,202.);
    CHECK(read_at(202.) == 30);
    CHECK(read_at(202.5) == 0);
    // Fractional rates, late reports and ring wrap.
    for (unsigned i=0; i<=2*NVN_PRESENT_HISTORY_CAP; i++) {
        double t=300.+i/59.94;
        put(++n,t);
        if (i>=NVN_PRESENT_HISTORY_CAP) put(n-NVN_PRESENT_HISTORY_CAP,t+1.);
        if (i>=30) CHECK(read_at(t) == 60);
    }
    // Deliberate gap between separate presentations must not create one false low window.
    double next=400.;
    put(++n,next);
    CHECK(read_at(next) == 0);
    for (int i=1;i<=15;i++) put(++n,next+(double)i/30);
    CHECK(read_at(next+.5) == 30);
    printf("overlay history: %d checks passed\n",checks);
    return 0;
}
"""
    with tempfile.TemporaryDirectory() as tmp:
        path=Path(tmp)/"test_overlay_fps.c"
        path.write_text(test)
        exe=path.with_suffix("")
        subprocess.run(["clang","-std=c11","-O1","-Wall","-Werror","-Wno-pointer-bool-conversion",
                        "-fsanitize=address,undefined","-pthread","-I",str(nvn),str(path),"-o",str(exe)],check=True)
        subprocess.run([str(exe)],check=True)

if __name__ == "__main__":
    main(Path(sys.argv[1]))
