"""Compile the precise replacement from 99h against deterministic and real Darwin clocks."""
import json,sys,subprocess,tempfile
from pathlib import Path
here=Path(__file__).resolve().parent
patch=here.parent/'patches'/'99h_host_clock.json'
if not patch.exists():patch=here/'99h_host_clock.json'
mode='old' if '--before' in sys.argv else 'new'
body=json.loads(patch.read_text())['replacements'][0][mode]
def main():
    src=r'''
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <time.h>
#include <pthread.h>
#include <sched.h>
#include <assert.h>
static _Thread_local uint64_t tick;
static uint32_t num,den;
static _Atomic int start,ready,bad;
static int query(mach_timebase_info_data_t *out) {
    out->numer=num;
    sched_yield();
    out->denom=den;
    return 0;
}
#define mach_timebase_info query
#define mach_absolute_time() tick
''' + body + r'''
#undef mach_timebase_info
#undef mach_absolute_time
#define now_ns real_now_ns
#define nt_clock_scale real_clock_scale
''' + body + r'''
#undef now_ns
static void *run(void *arg) {
    atomic_fetch_add(&ready,1);
    while (!atomic_load(&start)) sched_yield();
    uint64_t values[]={0,1,7,UINT64_MAX/num,UINT64_MAX/num+1,UINT64_MAX/2,UINT64_MAX};
    for (unsigned i=0;i<5000;i++) {
        tick=i<7?values[i]:UINT64_C(11400714819323198485)*(i+(uintptr_t)arg);
        __uint128_t ref=(__uint128_t)tick*num/den;
        uint64_t low=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        uint64_t got=real_now_ns();
        uint64_t high=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (now_ns()!=(ref>UINT64_MAX?UINT64_MAX:(uint64_t)ref) || got<low || got>high)
            atomic_fetch_add(&bad,1);
    }
    return NULL;
}
int main(int argc,char **argv){
    num=(uint32_t)strtoul(argv[1],0,10);den=(uint32_t)strtoul(argv[2],0,10);
    pthread_t workers[12];
    for(uintptr_t i=0;i<12;i++) assert(!pthread_create(&workers[i],NULL,run,(void*)i));
    while(atomic_load(&ready)!=12) sched_yield();
    atomic_store(&start,1);
    for (int i=0;i<12;i++) assert(!pthread_join(workers[i],NULL));
    printf("ratio=%u/%u threads=12 checks=60000 errors=%d\n",num,den,atomic_load(&bad));
    return bad!=0;
}
'''
    with tempfile.TemporaryDirectory() as d:
     exe=Path(d)/'clock'
     flags=['-fsanitize=thread'] if '--tsan' in sys.argv else ['-fsanitize=undefined']
     subprocess.run(['clang','-x','c','-std=c11','-O2','-Wall','-Werror','-pthread',*flags,'-','-o',str(exe)],input=src,text=True,check=True)
     failed=False
     for a,b in [(125,3),(1,1),(3,7),(4294967295,4294967294)]:
      rc=subprocess.run([str(exe),str(a),str(b)],timeout=30).returncode
      failed|=rc!=0
     sys.exit(int(failed))

if __name__ == '__main__':
    main()
