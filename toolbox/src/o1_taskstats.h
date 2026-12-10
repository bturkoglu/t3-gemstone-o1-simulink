/*
 * o1_taskstats.h - run-time statistics of the model's rates for the Task Statistics block (o1.TaskStatistics).
 * The numbers come from the O1 main program (o1_rt_main.c, function o1_rt_stats), so they are the same counters it
 * prints at exit. Works in board builds and in host test builds.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_TASKSTATS_H
#define O1_TASKSTATS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Number of values o1_taskstats_read writes. */
#define O1_TASKSTATS_N 6

/* rate: -1 = the rate the block runs in, 0 = base rate, i = slower rate i of a multitasking model.
 * window_s: length of the window over which the load is measured (seconds, > 0).
 * Returns a handle (>= 0) or a negative error code. */
int32_t o1_taskstats_open(int32_t rate, double window_s);

/* Writes, as of the call:
 *   out[0] steps of the rate completed before this one     out[1] overruns among them
 *   out[2] largest start lateness (s)                      out[3] execution time of the last completed step (s)
 *   out[4] largest execution time (s)                      out[5] load: time in the rate's step / elapsed time,
 *                                                          over the last full window (since the start before that)
 * Returns 0, or -1 when no statistics are available (program not built with the O1 main, or no such rate); then
 * every value is -1. */
int32_t o1_taskstats_read(int32_t handle, double *out);

void o1_taskstats_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
