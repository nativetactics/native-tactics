// Counts on the replay thread only. Count four timer APIs across the entire
// submission, and separately inside each target/dispatch command stream.
#include <time.h>
#include <mach/mach_time.h>
#include <QuartzCore/QuartzCore.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

enum { FRAME, TARGET, DISPATCH, CHANNELS };
static _Thread_local int active, clocks[CHANNELS], phase[CHANNELS], bp[CHANNELS], residency[CHANNELS];
static inline void measured(const char *fn) {
    ++clocks[FRAME];
    if (!active) return;
    ++clocks[active];
    if (!strcmp(fn, "cp_begin") || !strcmp(fn, "cp_end") || !strcmp(fn, "cp_report")) ++phase[active];
    else if (!strcmp(fn,"bp_now")) ++bp[active];
    else if (!strcmp(fn,"commit_now")) ++residency[active];
}
#define clock_gettime_nsec_np(id) (measured(__func__), clock_gettime_nsec_np(id))
#define clock_gettime(id,ts) (measured(__func__), clock_gettime(id,ts))
#define mach_absolute_time() (measured(__func__), mach_absolute_time())
#define CACurrentMediaTime() (measured(__func__), CACurrentMediaTime())
#include "nvn_mtl.m"
#undef CACurrentMediaTime
#undef mach_absolute_time
#undef clock_gettime
#undef clock_gettime_nsec_np
#include "helpers.h"

static void command(int op, const void *value, size_t n, int idx){
    uint8_t bytes[2048] __attribute__((aligned(8)))={};
    size_t size=(n+15)&~7ull; op_hdr h={op,(uint32_t)size},end={OP_END,8};
    memcpy(bytes,&h,8); memcpy(bytes+8,value,n); memcpy(bytes+size,&end,8);
    active=idx; mtl_exec(bytes); active=0;
}
static void clocks_test(void){
    fix_t *a=make(NVN_TEXTURE_TARGET_2D,NVN_FORMAT_RGBA8,32,32,1,1,0);
    fix_t *b=make(NVN_TEXTURE_TARGET_2D,NVN_FORMAT_RGBA8,32,32,1,1,0);
    mtl_tex_init(&a->t); mtl_tex_init(&b->t);
    NSError *error=nil;
    id<MTLLibrary> lib=[g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "struct Args { device atomic_uint *out [[id(0)]]; };\n"
        "kernel void write_value(constant Args &a [[buffer(0)]]) { atomic_fetch_add_explicit(a.out, 1u, memory_order_relaxed); }\n" options:nil error:&error];
    id<MTLFunction> fn=[lib newFunctionWithName:@"write_value"];
    if(!fn) { fprintf(stderr,"Metal unavailable\n"); exit(2); }
    int lookup=!!getenv("TEST_LOOKUP");
    if(lookup) fn=fn4_note(fn,lib,@"write_value",nil);
    NvProg *program=[NvProg new]; prog_t pg={.serial=960011}; serial_put(pg.serial,program);
    program->sh[5]=shader(fn,"1111111111111111");
    size_t page=getpagesize(); void *mem=NULL; if(posix_memalign(&mem,page,page))abort();
    memset(mem,0,page); mtl_pool_add(mem,page);
    p_dispatch one={.x=1,.y=1,.z=1};
    // Counts come from the GPU. An accidentally skipped command must fail this test.
    enum {n=24};
    uint8_t bytes[4096] __attribute__((aligned(8)))={};
    size_t size=(sizeof(one)+15)&~7ull;
    op_hdr h={OP_DISPATCH,(uint32_t)size},end={OP_END,8};
    CHECK(size*n+8<=sizeof(bytes),"stream fits");
    for(int k=0;k<n;k++){
        memcpy(bytes+k*size,&h,8);
        memcpy(bytes+k*size+8,&one,sizeof(one));
    }
    memcpy(bytes+n*size,&end,8);
    // First build, empty buffer, warm dispatch, same-target reference,
    // alternating render targets, then another empty and warm reference.
    enum { COLD, EMPTY, WARM, SAME, SWITCH, EMPTY2, WARM2, SAME2, SWITCH2, SAMPLE_EVEN, SAMPLE_ODD, END };
    const char *profile=getenv("DM_NVN_CPUPROF");
    const int periodic=profile && !strcmp(profile,"every:2");
    int frames[END]={};
    for (int i=0; i<(periodic?END:SAMPLE_EVEN); ++i) {
        const int pair=i>=SAMPLE_EVEN;
        const int change=(i==SWITCH || i==SWITCH2 || pair);
        // Jump from 14 to 192 to distinguish frame selection from alternating submissions.
        // For every:2 keep the second empty, warm, repeated and changed target
        // controls on four distinct skipped frames (11, 13, 15, 17).
        int frame=pair ? 192+(i-SAMPLE_EVEN) : 6+i;
        if(periodic && !pair && i>=WARM2) frame=13+2*(i-WARM2);
        if(periodic && i==COLD && getenv("TEST_COLD_SKIP")) frame=5;
        const int no_work = (i==EMPTY || i==EMPTY2);
        memset(mem,0,4);
        memset(clocks,0,sizeof clocks); memset(phase,0,sizeof phase);
        memset(bp,0,sizeof bp); memset(residency,0,sizeof residency);
        mtl_set_frame(frame);
        const int expected=periodic ? frame%2==0 : cp_on();
        mtl_sub_begin(); state_reset(); memset(&R,0,sizeof R);
        S.cprog=&pg; S.ssbo[5][0]=(p_bind_buf){.addr=(uint64_t)mem,.size=page};
        R.has_rt=1; R.rt.n=1; R.rt.color[0]=&a->t;
        CHECK(rp_begin_ex_ref(0),"first pass");
        uint64_t pipeline_time=g_bp_pso_ns, build=g_cps_build_ns, res=g_rs_commit_ns;
        if (i==SAME || i==SAME2 || change) {
            for(int j=0;j<n;j++){
                p_set_rt rt={.n=1}; rt.color[0]=(i==SAME || i==SAME2 || (j&1))?&a->t:&b->t;
                command(OP_SET_RT,&rt,sizeof rt,TARGET);
                CHECK(R.rt.color[0]==rt.color[0],"target matches");
                if(change) CHECK(!g_enc,"target changed");
                if(!g_enc) CHECK(rp_begin_ex_ref(0),"reopen");
            }
        }
        active=DISPATCH;
        mtl_exec(bytes+(no_work?n*size:0));
        active=FRAME;
        uint64_t fence=mtl_sub_commit();
        frames[i]=clocks[FRAME];  // wait loop and asynchronous completion excluded
        CHECK(mtl_wait(fence,5000000000ull),"submission completes");
        CHECK(!mtl_last_commit_error(),"GPU submission error");
        mtl_drain();
        const unsigned result=*(unsigned*)mem;
        printf("cp=%d enc=%d iteration=%d changes=%d gpu=%u frame=%d target=%d dispatch=%d profile=%d/%d pipeline=%d residency=%d\n",
            cp_on(),rec_on(),i,change?n:0,result,frames[i],clocks[TARGET],clocks[DISPATCH],
            phase[TARGET],phase[DISPATCH],bp[DISPATCH],residency[DISPATCH]);
        CHECK(result==(no_work?0:n),"actual compute writes");
        if (!expected) CHECK(phase[TARGET]==0 && phase[DISPATCH]==0,"disabled profiler read clock");
        CHECK(clocks[TARGET]==phase[TARGET],"extra target clock");
        CHECK(clocks[DISPATCH]==phase[DISPATCH]+bp[DISPATCH]+residency[DISPATCH],"unattributed dispatch clock");
        if (i==COLD) {
            CHECK(expected || (clocks[DISPATCH]==bp[DISPATCH]+residency[DISPATCH]
                               && !clocks[TARGET]), "extra cold replay clock");
            CHECK(bp[DISPATCH]==(lookup?6:4) && residency[DISPATCH]==2,"first build and residency");
            CHECK(g_bp_pso_ns>pipeline_time && g_cps_build_ns>build && g_rs_commit_ns>res,"independent timings");
        } else {
            CHECK(clocks[DISPATCH]==phase[DISPATCH],"no other clocks in warmed dispatch");
            if (expected) {
                if (!no_work) CHECK(phase[DISPATCH]>=n*2,"positive control: dispatch");
                if (i==SWITCH || pair) CHECK(phase[TARGET]>=n*2,"positive control: target");
            } else {
                CHECK(!clocks[DISPATCH] && !clocks[TARGET],"zero raw warmed clocks");
            }
        }
        if (pair) {
            CHECK(atomic_load(&g_cur_frame)==frame,"active guest frame");
            printf("sample frame=%d enc=%d lookup=%d changes=%d gpu=%u target=%d dispatch=%d profile=%d/%d\n",
                   frame,rec_on(),lookup,n,result,clocks[TARGET],clocks[DISPATCH],phase[TARGET],phase[DISPATCH]);
            if (i==SAMPLE_EVEN) {
                CHECK(phase[TARGET]>=n*2 && phase[DISPATCH]>=n*2,"every:2 missing sampled frame 192");
            } else {
                CHECK(!clocks[TARGET] && !clocks[DISPATCH],"every:2 clocks on skipped frame 193");
            }
        }
    }
    if (periodic) {
        // The initial PSO build is not a replay control. Compare warm
        // submissions against like-for-like skipped frames (S2Arm t_nvn_tm).
        printf("skipped empty=%d compute=%d steady=%d switches=%d\n",
               frames[EMPTY2],frames[WARM2],frames[SAME2],frames[SWITCH2]);
        CHECK(frames[WARM2]<=frames[EMPTY2]+2,"every:2 extra dispatch timers");
        CHECK(frames[SWITCH2]<=frames[SAME2]+2,"every:2 extra target timers");
        CHECK(frames[SAMPLE_EVEN]>=frames[SAMPLE_ODD]+n*4,"every:2 expected full-frame timing difference");
        CHECK(frames[SAMPLE_ODD]<=frames[SAME2]+2,"every:2 unexpected skipped-frame timing cost");
    } else if (!cp_on()) {
        // The raw command checks above require zero. The full submission also
        // includes unrelated housekeeping. Match the upper bound in S2Arm's
        // t_nvn_tm regression. A more expensive empty submission is valid too.
        CHECK(frames[WARM] <= frames[EMPTY]+2, "extra dispatch timers on first replay");
        CHECK(frames[WARM2] <= frames[EMPTY2]+2, "extra dispatch timers on repeat");
        // SWITCH uploads the second texture. Only SWITCH2 measures pure changes.
        CHECK(frames[SWITCH2] <= frames[SAME2]+2, "extra target timers on repeat");
    } else {
        CHECK(frames[WARM2]-frames[EMPTY2] >= n*2,"positive control: frame dispatch");
        CHECK(frames[SWITCH2]-frames[SAME2] >= n*4,"positive control: frame targets");
    }
    printf("delta compute=%d repeat=%d switches=%d\n",frames[WARM]-frames[EMPTY],
            frames[WARM2]-frames[EMPTY2],frames[SWITCH2]-frames[SAME2]);
}
int main(void){ @autoreleasepool {
    mtl_init(); clocks_test();
    printf("checks=%d failed=%d\n",checks,failed); return failed!=0;
} }
