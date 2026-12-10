/*
 * o1_taskstats.c - Task Statistics block (see o1_taskstats.h).
 *
 * Reads the counters of the O1 main program through o1_rt_stats (o1_rt_main.c) and turns them into seconds and a
 * load figure. Plain C without system calls of its own, so the same code serves board and host builds. A program
 * linked with another main gets the weak fallback below: no statistics, every output -1.
 *
 * Load: the share of wall time the rate spends in its step function, from the main's sum of step execution times.
 * The block keeps the sum and the elapsed time at the start of each window; when a window of window_s has passed
 * it computes the load over that window and holds it until the next one ends. Before the first window ends the
 * load is taken since the start of the timed loop. For the base rate of a single-tasking model the step holds
 * every rate, so its load is the load of the whole model.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#include "o1_taskstats.h"

#include <errno.h>
#include <stddef.h>

int o1_rt_stats(int tid, int64_t *v, int n);

#if defined(__GNUC__) || defined(__clang__)
/* replaced at link time by the definition in o1_rt_main.c */
__attribute__((weak)) int o1_rt_stats(int tid, int64_t *v, int n)
{
    (void)tid;
    (void)v;
    (void)n;
    return -1;
}
#endif

#define O1_TS_MAX 16
#define O1_TS_NRAW 10

typedef struct {
    int used;
    int rate;
    int64_t window_ns;
    int have_window;    /* at least one full window measured */
    int64_t busy0, el0; /* sum of step times and elapsed time at the window start (0, 0: start of the loop) */
    double load;
} o1_ts_t;

static o1_ts_t o1_ts[O1_TS_MAX];

int32_t o1_taskstats_open(int32_t rate, double window_s)
{
    int h;
    if (rate < -1 || !(window_s > 0.0)) {
        return -EINVAL;
    }
    for (h = 0; h < O1_TS_MAX && o1_ts[h].used; h++) {
    }
    if (h == O1_TS_MAX) {
        return -ENOSPC;
    }
    o1_ts[h].used = 1;
    o1_ts[h].rate = rate;
    o1_ts[h].window_ns = (int64_t)(window_s * 1e9 + 0.5);
    o1_ts[h].have_window = 0;
    o1_ts[h].busy0 = 0;
    o1_ts[h].el0 = 0;
    o1_ts[h].load = 0.0;
    return h;
}

int32_t o1_taskstats_read(int32_t handle, double *out)
{
    int64_t v[O1_TS_NRAW];
    o1_ts_t *s;
    int k;

    if (handle < 0 || handle >= O1_TS_MAX || !o1_ts[handle].used ||
        o1_rt_stats(o1_ts[handle].rate, v, O1_TS_NRAW) < O1_TS_NRAW) {
        for (k = 0; k < O1_TASKSTATS_N; k++) {
            out[k] = -1.0;
        }
        return -1;
    }
    s = &o1_ts[handle];
    if (v[8] > 0) {
        if (v[8] - s->el0 >= s->window_ns) {
            s->load = (double)(v[7] - s->busy0) / (double)(v[8] - s->el0);
            s->busy0 = v[7];
            s->el0 = v[8];
            s->have_window = 1;
        } else if (!s->have_window) {
            s->load = (double)v[7] / (double)v[8];
        }
    }
    out[0] = (double)v[0];
    out[1] = (double)v[1];
    out[2] = (double)v[4] * 1e-9;
    out[3] = (double)v[5] * 1e-9;
    out[4] = (double)v[6] * 1e-9;
    out[5] = s->load;
    return 0;
}

void o1_taskstats_close(int32_t handle)
{
    if (handle >= 0 && handle < O1_TS_MAX) {
        o1_ts[handle].used = 0;
    }
}
