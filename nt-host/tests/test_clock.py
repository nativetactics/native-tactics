"""Compile upstream now_ns() from dm/host/hle_os.c against deterministic and real Darwin clocks."""
import re, sys, subprocess, tempfile
from pathlib import Path

here = Path(__file__).resolve().parent


def extract_now_ns(hle_os: Path) -> str:
    text = hle_os.read_text(encoding="utf-8")
    m = re.search(
        r"(static _Atomic int g_tb_mode[\s\S]*?uint64_t now_ns\(void\) \{[\s\S]*?\n\})",
        text,
    )
    if not m:
        raise RuntimeError(f"now_ns block not found in {hle_os}")
    return m.group(1)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if not args:
        print("usage: test_clock.py <nxnative-tree> [--tsan]", file=sys.stderr)
        sys.exit(2)
    hle_os = Path(args[0]) / "dm/host/hle_os.c"
    body = extract_now_ns(hle_os)
    src = (
        r'''
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <time.h>
#include <pthread.h>
#include <sched.h>
#include <assert.h>
'''
        + body
        + r'''
static _Atomic int start, ready, bad;
static void *run(void *arg) {
    (void)arg;
    atomic_fetch_add(&ready, 1);
    while (!atomic_load(&start)) sched_yield();
    uint64_t prev = now_ns();
    for (unsigned i = 0; i < 25000; i++) {
        uint64_t low = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        uint64_t got = now_ns();
        uint64_t high = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (got < prev || got + 5000000 < low || got > high + 5000000)
            atomic_fetch_add(&bad, 1);
        prev = got;
    }
    return NULL;
}
int main(void) {
    pthread_t workers[12];
    for (uintptr_t i = 0; i < 12; i++) assert(!pthread_create(&workers[i], NULL, run, (void *)i));
    while (atomic_load(&ready) != 12) sched_yield();
    atomic_store(&start, 1);
    for (int i = 0; i < 12; i++) assert(!pthread_join(workers[i], NULL));
    for (uint64_t t = 0; t < 1000000; t++) {
        uint64_t ref = (uint64_t)((__uint128_t)t * 125u / 3u);
        if (ticks_to_ns(t, 2) != ref) atomic_fetch_add(&bad, 1);
    }
    printf("upstream now_ns threads=12 checks=300000+1000000 errors=%d\n", atomic_load(&bad));
    return atomic_load(&bad) != 0;
}
'''
    )
    with tempfile.TemporaryDirectory() as d:
        exe = Path(d) / "clock"
        flags = ["-fsanitize=thread"] if "--tsan" in sys.argv else ["-fsanitize=undefined"]
        subprocess.run(
            ["clang", "-x", "c", "-std=c11", "-O2", "-Wall", "-Werror", "-pthread", *flags, "-", "-o", str(exe)],
            input=src,
            text=True,
            check=True,
        )
        rc = subprocess.run([str(exe)], timeout=30).returncode
        sys.exit(rc)


if __name__ == "__main__":
    main()
