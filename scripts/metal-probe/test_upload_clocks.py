"""Check 400-event logging, not total upload time. Pass the derived host root."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def fixture(src):
    # Compile the actual caller, its enable check and the beginning of the logger.
    # Stand in for the Metal upload and log formatting only.
    start = src.index('// Diagnostic DM_NVN_REUPLOADS=1:')
    head = src[start:src.index('    uintptr_t first = 0;', start)]
    start = src.index('// serials that took it over (cpu_unc_drop) still draw it')
    start = src.index('\n', start)
    end = src.index('            if (nt) { id<MTLTexture> old', start)
    call = src[start:end].replace('id<MTLTexture>', 'int')
    if call.count('pkg_upload(')!=1 or call.count('reup_note(')!=1:
        raise ValueError('expected one upload and one diagnostic per texture')
    return r"""
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdatomic.h>
typedef struct { int unused; } NvPkg, tex_t;
static uint64_t g_bp_up_bytes, g_up_cpu_count, ticks, emitted, uploads;
static _Atomic uint64_t g_up_lost_gen;
static uint64_t bp_now(void) { return ++ticks; }
static uint64_t nvn_sparse_gen(void) { return 7; }
#define pkg_upload(t,st,reuse,usage,previous,span,stamp,taken) upload(st,taken)
static int upload(uint64_t *st, unsigned *taken) {
    ++uploads;
    *st = 9;
    *taken = 3;
    g_bp_up_bytes += 8;
    ++g_up_cpu_count;
    return 1;
}
""" + head + r"""
    if (taken!=3 || bytes!=8 || ns!=1 || !used_cpu) exit(4);
    ++emitted;
}
static void transfer(void) {
    NvPkg *pk = NULL;
    tex_t *t = NULL;
""" + call + r"""
    if (!nt || st!=9 || vg!=7 || lg || taken!=3) exit(5);
}
int main(void) {
    int on = getenv("DM_NVN_REUPLOADS") != NULL;
    for (unsigned i=1;i<=405;++i) {
        transfer();
        uint64_t expected = !on ? 0 : (i<400 ? i : 400);
        if (emitted != expected || ticks != 2*expected || uploads != i) {
            fprintf(stderr,"event %u: emitted=%llu ticks=%llu expected=%llu/%llu\n",
                    i,(unsigned long long)emitted,(unsigned long long)ticks,
                    (unsigned long long)expected,(unsigned long long)(2*expected));
            return 1;
        }
    }
    return 0;
}
"""


def main():
    source = Path(sys.argv[1])
    if source.is_dir():
        source /= 'dm/gfx/nvn/nvn_mtl.m'
    with tempfile.TemporaryDirectory() as temp:
        probe = Path(temp) / 'probe'
        subprocess.run(['cc','-std=c11','-x','c','-','-o',probe],
                       input=fixture(source.read_text()),text=True,check=True)
        failures = []
        for value in (None, '', '0', '1'):
            env = os.environ.copy()
            env.pop('DM_NVN_REUPLOADS',None)
            if value is not None:
                env['DM_NVN_REUPLOADS'] = value
            if subprocess.run([probe],env=env,timeout=10).returncode:
                failures.append(value)
        if failures:
            raise SystemExit(f'failed with DM_NVN_REUPLOADS values {failures}')
    print('PASS 4 settings x 405 uploads, zero logging clocks when disabled or capped')


if __name__ == '__main__':
    main()
