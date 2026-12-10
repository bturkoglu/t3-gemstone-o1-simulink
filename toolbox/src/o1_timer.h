/*
 * o1_timer.h - time source for code execution profiling on the T3 Gemstone O1 (target.Timer of the processor
 * 'AM67A Cortex-A53' in o1_target_definition.m). Used by "Measure task execution time" / "Measure function
 * execution times" in PIL and in external mode (XCP).
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#ifndef O1_TIMER_H
#define O1_TIMER_H

#ifdef __cplusplus
extern "C" {
#endif

/* Nanoseconds on CLOCK_MONOTONIC (one clock for all cores, not changed by NTP steps); the target.Timer has
 * Frequency 1e9. Returns 0 if the clock cannot be read. */
unsigned long long o1_timer_ns(void);

#ifdef __cplusplus
}
#endif

#endif /* O1_TIMER_H */
