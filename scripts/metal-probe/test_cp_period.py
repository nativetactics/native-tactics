"""Compile the selected host's CPU profiler gate and check the existing switches and frame selection."""
from pathlib import Path
import tempfile, subprocess, sys
source = (Path(sys.argv[1]) / 'dm/gfx/nvn/nvn_mtl.m').read_text()
a = source.index('static _Thread_local uint64_t g_cp_every;')
b = source.index('static cp_stamp cp_begin(void)', a)
program = '''#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
static _Atomic uint64_t g_cur_frame;
''' + source[a:b] + r'''
int main(void) {
    const uint64_t frames[] = {0, 1, 2, 3, 10, 11, 12, 192, 193, UINT64_MAX};
    for (size_t i = 0; i < sizeof frames / sizeof frames[0]; i++) {
        atomic_store(&g_cur_frame, frames[i]);
        printf("%d%d", cp_on(), cp_on());
    }
    puts("");
}
'''
frames=[0,1,2,3,10,11,12,192,193,2**64-1]
cases={None:0, '0':0, '1':-1, '2':-1, 'every:':0, 'every:0':0, 'every:-1':0, 'every: 2':0,
       'every:2x':0, 'every:1':1, 'every:2':2, 'every:3':3, 'every:0012':12,
       'every:18446744073709551615':2**64-1, 'every:18446744073709551616':0}
with tempfile.TemporaryDirectory() as work:
    exe = Path(work)/'check'
    subprocess.run(['clang','-std=c11','-Wall','-Werror','-x','c','-o',exe,'-'],
                   text=True,input=program,check=True)
    for value,period in cases.items():
        env={'DM_NVN_GPUPROF':'every:3'}
        if value is not None: env['DM_NVN_CPUPROF']=value
        row=subprocess.check_output([exe],env=env,text=True,timeout=5).strip()
        expected=''.join('11' if period<0 or (period and f and f % period==0) else '00' for f in frames)
        if row != expected: raise AssertionError((value,row,expected))
print(f'PASS {len(cases)} CPU settings x {len(frames)} frame IDs, two calls each, independent GPU profile')
