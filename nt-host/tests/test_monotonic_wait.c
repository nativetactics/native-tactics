// Simulate wall jumps while exercising the host's actual block() retry loop.
#include "dm.h"
#include <assert.h>
#include <time.h>
#include <errno.h>
#include <stdio.h>
static int wall_calls, calls, jump;
static long long mono_ns, wall_ns;
static int simulated_gettime(clockid_t clock, struct timespec *value) {
    long long t = mono_ns;
    if (clock == CLOCK_REALTIME) { wall_calls++; t = wall_ns; }
    *value = (struct timespec){t/1000000000, t%1000000000};
    return 0;
}
static int simulate_wait(pthread_cond_t *c, pthread_mutex_t *mu, const struct timespec *delay) {
    (void)c; (void)mu;
    long long ns = delay->tv_sec*1000000000LL + delay->tv_nsec;
    assert(ns == 20000000 - calls*5000000);
    calls++;
    wall_ns += jump * 3600LL * 1000000000;
    mono_ns += 5000000;
    return calls == 4 ? ETIMEDOUT : 0;
}
#define clock_gettime simulated_gettime
#define pthread_cond_timedwait_relative_np simulate_wait
#include "hle_thread.c"
#undef clock_gettime
#undef pthread_cond_timedwait_relative_np
int main(void) {
    for (jump=-1; jump<=1; ++jump) {
        thr_t t = {0};
        calls=wall_calls=0; mono_ns=990000000; wall_ns=1000000000000000LL;
        g_lock();
        assert(block(&t, 1, 20000000) == R_TIMEOUT);
        assert(calls==4 && !wall_calls && g_wait==NULL && mono_ns==1010000000LL);
        assert(block(&t, 1, 0) == R_TIMEOUT && g_wait==NULL);
        struct timespec expired = {1, 9999999};
        assert(g_cond_wait(&t.cv,&expired) == ETIMEDOUT && calls==4);
        g_unlock();
    }
    puts("PASS monotonic deadlines with zero, forward and backward wall jumps, 3 early wakes, second boundary and expiry");
    return 0;
}
