/* uses: o1_timer.c
 * Host or board test of src/o1_timer.c (the profiling timer): 1e6 reads never go backwards, a 10 ms sleep measures
 * 10..60 ms, and the smallest non-zero step between two reads is reported (Linux: ns; macOS CLOCK_MONOTONIC: 1 us).
 * Build: cc -std=gnu11 -Wall -Wextra -I ../../toolbox/src timer_check.c ../../toolbox/src/o1_timer.c
 * Run: ./a.out (an argument is accepted and ignored). Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license. */
#include "o1_timer.h"
#include <stdio.h>
#include <time.h>

int main(int argc, char **argv)
{
    unsigned long long prev, now, step_min = 0, t0, t1;
    struct timespec ten_ms = {0, 10000000L};
    long i, backwards = 0;
    (void)argc;
    (void)argv;

    prev = o1_timer_ns();
    if (prev == 0ULL) {
        printf("FAIL: clock_gettime(CLOCK_MONOTONIC) failed\n");
        return 1;
    }
    for (i = 0; i < 1000000L; i++) {
        now = o1_timer_ns();
        if (now < prev) {
            backwards++;
        } else if (now > prev && (step_min == 0 || now - prev < step_min)) {
            step_min = now - prev;
        }
        prev = now;
    }
    t0 = o1_timer_ns();
    nanosleep(&ten_ms, NULL);
    t1 = o1_timer_ns();
    printf("o1_timer_ns: 1e6 reads, %ld backwards, smallest step %llu ns, 10 ms sleep measured %.3f ms\n",
           backwards, step_min, (double)(t1 - t0) * 1e-6);
    if (backwards != 0 || step_min == 0 || t1 - t0 < 10000000ULL || t1 - t0 > 60000000ULL) {
        printf("FAIL\n");
        return 1;
    }
    return 0;
}
