/*
 * o1_timer.c - CLOCK_MONOTONIC time stamps in nanoseconds for code execution profiling (see o1_timer.h).
 * Wall-clock time, not CPU time: a task that is preempted is charged for the time it waited. The same file builds on
 * the development computer (macOS also has CLOCK_MONOTONIC), so host PIL tests use the same timer.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#if defined(__linux__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "o1_timer.h"

#include <time.h>

unsigned long long o1_timer_ns(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0ULL;
    }
    return (unsigned long long)ts.tv_sec * 1000000000ULL + (unsigned long long)ts.tv_nsec;
}
