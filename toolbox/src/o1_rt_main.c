/*
 * o1_rt_main.c - timer-driven main for Simulink (Embedded Coder, ert.tlc) models on the T3 Gemstone O1.
 *
 * The base step runs on an absolute monotonic clock (clock_nanosleep with TIMER_ABSTIME) in a SCHED_FIFO thread
 * with locked memory, so the model runs in real time instead of as fast as possible. Supports XCP external mode
 * (live monitoring and tuning from Simulink) when the model is built with it.
 *
 * Rates: a single-tasking model (one rate, or several rates run inside one step function) is stepped by the base
 * thread alone. A multitasking model ("treat each discrete rate as a separate task"; Embedded Coder then writes
 * MODEL_step0, MODEL_step1, ... and o1_postcodegen defines O1_NUM_TASKS) gets one thread per slower rate, rate-
 * monotonic: task i runs at SCHED_FIFO priority O1_RT_PRIORITY - i, released by the base thread right after
 * MODEL_step0 of every base step whose number is a multiple of the task's counter limit (the order Rate Transition
 * blocks expect). A task that is still busy when it is due again misses that release and counts an overrun.
 * Sample time offsets are not supported.
 *
 * Build-time definitions (o1_prepare_model.m sets them):
 *   MODEL          model name (set by Embedded Coder)          EXT_MODE       1 when external mode is on
 *   O1_STEP_NS     base step in nanoseconds (required)         O1_STOP_TICKS  stop after this many steps (optional)
 *   O1_RT_PRIORITY SCHED_FIFO priority, default 80             O1_CPU         pin to this CPU (optional)
 *   O1_NEEDS_ROOT  the model uses a block that needs root (TIDL: /dev/mem, DMA heaps); a program started as
 *                  another user execs `sudo -n` on itself: sudo keeps the PID Simulink knows and forwards SIGTERM
 *                  and SIGINT to the program, so a stop from Simulink still ends it cleanly
 *   O1_FIRST_STEP_IS_SETUP  (o1_codegen) the first step call is setup: the schedule restarts after it and it is not
 *                  counted as an overrun or in the largest step time
 *
 * External mode: the model's step function itself calls extmodeEvent for single-tasking models with combined
 * output/update functions (o1_postcodegen then defines O1_MODEL_CALLS_EXTMODE_EVENT); otherwise this main calls it
 * after each step. extmodeBackgroundRun (network traffic) runs in its own normal-priority thread, never in the
 * real-time loop (ext_mode.h: "Do not invoke the function in a thread with real-time constraints").
 *
 * At exit it prints: steps run, overruns (a step that ended after the next one was due), the largest wake-up
 * lateness and the largest step execution time (on stderr; when Simulink starts the program on the board, the start
 * command sends stdout and stderr to "<executable>.log").
 *
 * On a non-Linux host (used only to test this file on the development computer) it falls back to relative
 * nanosleep and no real-time scheduling; timing numbers from such a run say nothing about the board.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE). Written from scratch; it calls the public
 * Embedded Coder model interface (MODEL_initialize/_step/_terminate) and the documented ext_mode.h API.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sched.h>
#include <pthread.h>
#include <sys/mman.h>
#include <unistd.h>

#define O1_STR2(x) #x
#define O1_STR(x) O1_STR2(x)
#define O1_CAT2(a, b) a##b
#define O1_CAT(a, b) O1_CAT2(a, b)

#include O1_STR(MODEL.h)
#if defined(O1_HAS_SAFE)
#include "o1_safe.h"
#endif

#if defined(O1_NUM_TASKS) && O1_NUM_TASKS > 1
#define O1_MT 1
#define O1_NSUB (O1_NUM_TASKS - 1)
void O1_CAT(MODEL, _step)(int tid); /* dispatcher written by Embedded Coder in rtmodel.c */
#else
#define O1_MT 0
#endif

#if defined(EXT_MODE) && EXT_MODE
#include "ext_mode.h"
#define O1_EXT_MODE 1
#else
#define O1_EXT_MODE 0
#endif

#ifndef O1_STEP_NS
#error "O1_STEP_NS (base step in nanoseconds) is not defined; prepare the model with o1_prepare_model"
#endif
#ifndef O1_RT_PRIORITY
#define O1_RT_PRIORITY 80
#endif
#ifndef O1_EXT_BG_PERIOD_NS
#define O1_EXT_BG_PERIOD_NS 200000 /* external mode background thread: pause between runs, 0.2 ms */
#endif

#define MODEL_INITIALIZE O1_CAT(MODEL, _initialize)
#define MODEL_STEP O1_CAT(MODEL, _step)
#define MODEL_TERMINATE O1_CAT(MODEL, _terminate)
#define MODEL_RTM O1_CAT(MODEL, _M)

/* these macros exist only when the model needs them */
#ifdef rtmGetErrorStatus
#define O1_MODEL_ERROR() rtmGetErrorStatus(MODEL_RTM)
#else
#define O1_MODEL_ERROR() ((const char *)0)
#endif
#ifdef rtmGetStopRequested
#define O1_MODEL_STOP() rtmGetStopRequested(MODEL_RTM)
#else
#define O1_MODEL_STOP() 0
#endif

static void o1_note(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
}

static volatile sig_atomic_t o1_stop = 0;
static void o1_on_signal(int sig)
{
    (void)sig;
    if (o1_stop) {
        _exit(2); /* second signal: leave at once */
    }
    o1_stop = 1;
}

static void o1_install_signals(void)
{
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = o1_on_signal;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0; /* no SA_RESTART: blocking calls return EINTR so the stop flag is seen */
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
}

static int64_t o1_now_ns(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000000000LL + t.tv_nsec;
}

static void o1_sleep_until(int64_t due_ns)
{
#if defined(__linux__)
    struct timespec t;
    t.tv_sec = (time_t)(due_ns / 1000000000LL);
    t.tv_nsec = (long)(due_ns % 1000000000LL);
    while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &t, NULL) == EINTR && !o1_stop) {
    }
#else
    int64_t left = due_ns - o1_now_ns();
    if (left > 0) {
        struct timespec t;
        t.tv_sec = (time_t)(left / 1000000000LL);
        t.tv_nsec = (long)(left % 1000000000LL);
        nanosleep(&t, NULL);
    }
#endif
}

/* Run-time statistics per rate for the Task Statistics block (src/o1_taskstats.c reads them through o1_rt_stats,
 * defined further down). Record 0 is the base rate, record i the slower rate i of a multitasking model. Each field
 * has one writing thread; relaxed atomic stores and loads, so a reader in another thread sees whole values (two
 * neighboring updates may be mixed). Nothing here changes how the model is run or what is printed at exit. */
#if defined(O1_NUM_TASKS) && O1_NUM_TASKS > 1
#define O1_ST_RATES O1_NUM_TASKS
#else
#define O1_ST_RATES 1
#endif
typedef struct {
    int64_t steps, overruns, resyncs, last_late, max_late, last_exec, max_exec, busy;
} o1_st_t;
static o1_st_t o1_st[O1_ST_RATES];
static int64_t o1_st_t0 = 0;       /* start of the timed loop, 0 before it */
static __thread int o1_st_tid = 0; /* rate run by the calling thread (0 for the base thread and all others) */
#define O1_ST_PUT(f, x) __atomic_store_n(&(f), (int64_t)(x), __ATOMIC_RELAXED)
#define O1_ST_GET(f) __atomic_load_n(&(f), __ATOMIC_RELAXED)

/* a step of rate tid starts `late` ns after it was due */
static void o1_st_started(int tid, int64_t late)
{
    o1_st_t *s = &o1_st[tid];
    O1_ST_PUT(s->last_late, late);
    if (late > O1_ST_GET(s->max_late)) {
        O1_ST_PUT(s->max_late, late);
    }
}

/* the n-th step of rate tid has ended; it took `exec` ns */
static void o1_st_ended(int tid, uint64_t n, int64_t exec)
{
    o1_st_t *s = &o1_st[tid];
    O1_ST_PUT(s->steps, n);
    O1_ST_PUT(s->last_exec, exec);
    if (exec > O1_ST_GET(s->max_exec)) {
        O1_ST_PUT(s->max_exec, exec);
    }
    O1_ST_PUT(s->busy, O1_ST_GET(s->busy) + exec);
}

#if O1_EXT_MODE
static volatile int o1_bg_running = 1;
static volatile unsigned long o1_bg_errors = 0;

static void *o1_ext_background(void *arg)
{
    (void)arg;
    while (o1_bg_running) {
        extmodeErrorCode_T e = extmodeBackgroundRun();
        if (e != EXTMODE_SUCCESS && e != EXTMODE_EMPTY) {
            o1_bg_errors++;
        }
        struct timespec t;
        t.tv_sec = 0;
        t.tv_nsec = O1_EXT_BG_PERIOD_NS;
        nanosleep(&t, NULL);
    }
    return NULL;
}

/* normal (SCHED_OTHER) priority, set explicitly so that it never inherits the real-time policy */
static int o1_start_background(pthread_t *th)
{
    pthread_attr_t a;
    int rc;
    pthread_attr_init(&a);
#if defined(__linux__)
    {
        struct sched_param sp;
        memset(&sp, 0, sizeof sp);
        pthread_attr_setinheritsched(&a, PTHREAD_EXPLICIT_SCHED);
        pthread_attr_setschedpolicy(&a, SCHED_OTHER);
        pthread_attr_setschedparam(&a, &sp);
    }
#endif
    rc = pthread_create(th, &a, o1_ext_background, NULL);
    pthread_attr_destroy(&a);
    return rc;
}
#endif

#if O1_MT
/* one slower rate of a multitasking model */
typedef struct {
    int tid;
    uint32_t limit;           /* runs every `limit` base steps */
    pthread_t th;
    int started;
    pthread_mutex_t m;
    pthread_cond_t c;
    int pending, busy;        /* released and not yet taken / running */
    uint64_t release_tick;    /* base step number of the pending release */
    uint64_t runs, overruns;
    int64_t max_exec;
    unsigned long event_errors;
} o1_task_t;

static o1_task_t o1_tasks[O1_NSUB];
static volatile int o1_tasks_quit = 0;
static int64_t o1_st_due = 0;              /* statistics: due time of the current base step (base thread only) */
static int64_t o1_st_rel_due[O1_NSUB];     /* statistics: due time of the base step of each pending release */

static void *o1_task_main(void *arg)
{
    o1_task_t *t = (o1_task_t *)arg;
    o1_st_tid = t->tid;
    for (;;) {
        uint64_t tick;
        int64_t rel_due;
        pthread_mutex_lock(&t->m);
        while (!t->pending && !o1_tasks_quit) {
            pthread_cond_wait(&t->c, &t->m);
        }
        if (o1_tasks_quit) {
            pthread_mutex_unlock(&t->m);
            break;
        }
        t->pending = 0;
        t->busy = 1;
        tick = t->release_tick;
        rel_due = o1_st_rel_due[t->tid - 1];
        pthread_mutex_unlock(&t->m);

        int64_t t0 = o1_now_ns();
        o1_st_started(t->tid, t0 - rel_due);
        O1_CAT(MODEL, _step)(t->tid);
#if O1_EXT_MODE
        if (extmodeEvent((extmodeEventId_T)t->tid, (extmodeSimulationTime_T)tick) != EXTMODE_SUCCESS) {
            t->event_errors++;
        }
#else
        (void)tick;
#endif
        int64_t dt = o1_now_ns() - t0;
        if (dt > t->max_exec) {
            t->max_exec = dt;
        }
        t->runs++;
        o1_st_ended(t->tid, t->runs, dt);
        pthread_mutex_lock(&t->m);
        t->busy = 0;
        pthread_mutex_unlock(&t->m);
    }
    return NULL;
}

/* starts the task threads; real-time priorities when allowed, else normal ones */
static int o1_tasks_start(void)
{
    int i;
    for (i = 0; i < O1_NSUB; i++) {
        o1_task_t *t = &o1_tasks[i];
        pthread_mutexattr_t ma;
        pthread_attr_t a;
        memset(t, 0, sizeof *t);
        t->tid = i + 1;
        t->limit = (uint32_t)MODEL_RTM->Timing.TaskCounters.cLimit[i + 1];
        if (t->limit < 1) {
            o1_note("o1_rt_main: task %d has no counter limit\n", t->tid);
            return -1;
        }
        pthread_mutexattr_init(&ma);
#if defined(__linux__)
        pthread_mutexattr_setprotocol(&ma, PTHREAD_PRIO_INHERIT);
#endif
        pthread_mutex_init(&t->m, &ma);
        pthread_mutexattr_destroy(&ma);
        pthread_cond_init(&t->c, NULL);
        pthread_attr_init(&a);
#if defined(__linux__)
        {
            struct sched_param sp;
            memset(&sp, 0, sizeof sp);
            sp.sched_priority = O1_RT_PRIORITY - t->tid;
            pthread_attr_setinheritsched(&a, PTHREAD_EXPLICIT_SCHED);
            pthread_attr_setschedpolicy(&a, SCHED_FIFO);
            pthread_attr_setschedparam(&a, &sp);
        }
#endif
        if (pthread_create(&t->th, &a, o1_task_main, t) != 0) {
            pthread_attr_destroy(&a);
            pthread_attr_init(&a); /* no permission for SCHED_FIFO: normal priority */
            if (pthread_create(&t->th, &a, o1_task_main, t) != 0) {
                pthread_attr_destroy(&a);
                o1_note("o1_rt_main: could not start the thread of task %d\n", t->tid);
                return -1;
            }
            o1_note("o1_rt_main: task %d runs with normal priority\n", t->tid);
        }
        pthread_attr_destroy(&a);
#if defined(__linux__) && defined(O1_CPU)
        {
            cpu_set_t set;
            CPU_ZERO(&set);
            CPU_SET(O1_CPU, &set);
            pthread_setaffinity_np(t->th, sizeof set, &set);
        }
#endif
        t->started = 1;
    }
    return 0;
}

/* called by the base thread after MODEL_step0 of base step `tick` */
static void o1_tasks_release(uint64_t tick)
{
    int i;
    for (i = 0; i < O1_NSUB; i++) {
        o1_task_t *t = &o1_tasks[i];
        if (tick % t->limit != 0) {
            continue;
        }
        pthread_mutex_lock(&t->m);
        if (t->pending || t->busy) {
            t->overruns++;
            O1_ST_PUT(o1_st[i + 1].overruns, t->overruns);
        } else {
            t->pending = 1;
            t->release_tick = tick;
            o1_st_rel_due[i] = o1_st_due;
            pthread_cond_signal(&t->c);
        }
        pthread_mutex_unlock(&t->m);
    }
}

static void o1_tasks_stop(void)
{
    int i;
    o1_tasks_quit = 1;
    for (i = 0; i < O1_NSUB; i++) {
        o1_task_t *t = &o1_tasks[i];
        if (!t->started) {
            continue;
        }
        pthread_mutex_lock(&t->m);
        pthread_cond_broadcast(&t->c);
        pthread_mutex_unlock(&t->m);
        pthread_join(t->th, NULL); /* a task in the middle of its step finishes it first */
    }
}
#endif

/* o1_rt_stats - run-time statistics of one rate, for the Task Statistics block (src/o1_taskstats.c).
 * tid: 0 = base rate, i = slower rate i of a multitasking model, -1 = the rate of the calling thread.
 * Writes up to n of these values into v, as of the call (all times in ns):
 *   v[0] steps completed       v[1] overruns              v[2] resyncs (base rate only)
 *   v[3] start lateness of the current (or last) step     v[4] largest start lateness
 *   v[5] execution time of the last completed step        v[6] largest execution time
 *   v[7] sum of all execution times                       v[8] time since the timed loop started (0 before)
 *   v[9] period of the rate
 * Lateness: base rate = wake-up time minus due time; slower rate = start of its step minus the due time of the
 * base step that released it. Returns the number of values written, or -1 when the model has no such rate. */
int o1_rt_stats(int tid, int64_t *v, int n);
int o1_rt_stats(int tid, int64_t *v, int n)
{
    int64_t all[10];
    const o1_st_t *s;
    int64_t t0;
    int i;
    if (tid < 0) {
        tid = o1_st_tid;
    }
    if (tid >= O1_ST_RATES || v == NULL || n < 0) {
        return -1;
    }
    s = &o1_st[tid];
    t0 = O1_ST_GET(o1_st_t0);
    all[0] = O1_ST_GET(s->steps);
    all[1] = O1_ST_GET(s->overruns);
    all[2] = O1_ST_GET(s->resyncs);
    all[3] = O1_ST_GET(s->last_late);
    all[4] = O1_ST_GET(s->max_late);
    all[5] = O1_ST_GET(s->last_exec);
    all[6] = O1_ST_GET(s->max_exec);
    all[7] = O1_ST_GET(s->busy);
    all[8] = t0 != 0 ? o1_now_ns() - t0 : 0;
    all[9] = (int64_t)(O1_STEP_NS);
#if O1_MT
    if (tid > 0) {
        all[9] *= (int64_t)o1_tasks[tid - 1].limit;
    }
#endif
    for (i = 0; i < n && i < 10; i++) {
        v[i] = all[i];
    }
    return i;
}

static void o1_realtime_setup(void)
{
#if defined(__linux__)
    struct sched_param sp;
    memset(&sp, 0, sizeof sp);
    sp.sched_priority = O1_RT_PRIORITY;
    if (mlockall(MCL_CURRENT | MCL_FUTURE) != 0) {
        o1_note("o1_rt_main: mlockall failed (%s); page faults may add latency\n", strerror(errno));
    }
    if (pthread_setschedparam(pthread_self(), SCHED_FIFO, &sp) != 0) {
        o1_note("o1_rt_main: SCHED_FIFO %d not granted (run as root or give CAP_SYS_NICE); "
                "running with normal priority\n", O1_RT_PRIORITY);
    } else {
        o1_note("o1_rt_main: real-time priority SCHED_FIFO %d\n", O1_RT_PRIORITY);
    }
#ifdef O1_CPU
    {
        cpu_set_t set;
        CPU_ZERO(&set);
        CPU_SET(O1_CPU, &set);
        if (pthread_setaffinity_np(pthread_self(), sizeof set, &set) != 0) {
            o1_note("o1_rt_main: could not pin to CPU %d\n", O1_CPU);
        }
    }
#endif
#else
    o1_note("o1_rt_main: non-Linux host, no real-time scheduling (test build only)\n");
#endif
}

#if defined(__linux__) && defined(O1_NEEDS_ROOT)
/* exec `sudo -n /usr/bin/env O1_ROOT_RESTART=1 <this program> <args>`; sudo keeps this PID and forwards signals */
static void o1_become_root(int argc, char *argv[])
{
    char self[4096];
    char **args;
    ssize_t n;
    int i;

    if (geteuid() == 0) {
        return;
    }
    if (getenv("O1_ROOT_RESTART") != NULL) {
        o1_note("o1_rt_main: restarted through sudo but still not root\n");
        exit(1);
    }
    n = readlink("/proc/self/exe", self, sizeof self - 1);
    args = (char **)calloc((size_t)argc + 5, sizeof(char *));
    if (n <= 0 || args == NULL) {
        o1_note("o1_rt_main: cannot restart as root\n");
        exit(1);
    }
    self[n] = 0;
    args[0] = "sudo";
    args[1] = "-n";
    args[2] = "/usr/bin/env";
    args[3] = "O1_ROOT_RESTART=1";
    args[4] = self;
    for (i = 1; i < argc; i++) {
        args[4 + i] = argv[i];
    }
    o1_note("o1_rt_main: this model needs root (TIDL); restarting through sudo -n\n");
    fflush(NULL);
    execvp("sudo", args);
    o1_note("o1_rt_main: sudo failed (%s); allow passwordless sudo for this program or start it as root\n",
            strerror(errno));
    exit(1);
}
#endif

int main(int argc, char *argv[])
{
    const int64_t period = (int64_t)(O1_STEP_NS);
    uint64_t steps = 0, overruns = 0, resyncs = 0;
#if O1_EXT_MODE
    pthread_t bg;
    int bg_started = 0;
#if !defined(O1_MODEL_CALLS_EXTMODE_EVENT)
    unsigned long event_errors = 0;
#endif
#endif
    int64_t max_late = 0, max_exec = 0;
    int rc = 0;

#if defined(__linux__) && defined(O1_NEEDS_ROOT)
    o1_become_root(argc, argv);
#endif
#if defined(O1_HAS_SAFE)
    /* guardian for the outputs (PWM, GPIO), started before any thread so that it forks from a single thread */
    if (o1_safe_start() != 0) {
        o1_note("o1_rt_main: cannot start the safe-stop guardian\n");
        return 1;
    }
#endif
    o1_install_signals();

#if O1_EXT_MODE
    if (extmodeParseArgs(argc, (const char **)argv) != EXTMODE_SUCCESS) {
        o1_note("o1_rt_main: bad external mode arguments\n");
        return 1;
    }
#else
    (void)argc;
    (void)argv;
#endif

    MODEL_INITIALIZE();

#if O1_EXT_MODE
#if defined(XCP_EXTMODE_SIMULATION_TIME_IN_TICKS)
    if (extmodeInit(MODEL_RTM->extModeInfo,
                    (extmodeSimulationTime_T *)rteiGetPtrTFinalTicks(MODEL_RTM->extModeInfo)) != EXTMODE_SUCCESS) {
#else
    if (extmodeInit(MODEL_RTM->extModeInfo, &rtmGetTFinal(MODEL_RTM)) != EXTMODE_SUCCESS) {
#endif
        o1_note("o1_rt_main: external mode initialization failed\n");
        MODEL_TERMINATE();
        return 1;
    }
    /* Builds made by Simulink define ON_TARGET_WAIT_FOR_START=1: the model waits here until Simulink sends "start"
     * (so data from t = 0 reaches the host). Wait in 100 ms slices so that SIGINT/SIGTERM still end the program. */
    o1_note("o1_rt_main: external mode ready, waiting for Simulink\n");
    while (!o1_stop && extmodeWaitForHostRequest(100000) == EXTMODE_TIMEOUT_ERROR) {
    }
    if (extmodeStopRequested()) {
        o1_stop = 1;
    }
    if (o1_start_background(&bg) == 0) {
        bg_started = 1;
    } else {
        o1_note("o1_rt_main: could not start the external mode thread\n");
        o1_stop = 1;
        rc = 1;
    }
#endif

    o1_realtime_setup();
    o1_note("o1_rt_main: running %s, step %.6f s\n", O1_STR(MODEL), (double)period * 1e-9);
#if O1_MT
    if (MODEL_RTM->Timing.TaskCounters.cLimit[0] != 1) {
        o1_note("o1_rt_main: the fastest task does not run at the base step; not supported\n");
        o1_stop = 1;
        rc = 1;
    } else if (o1_tasks_start() != 0) {
        o1_stop = 1;
        rc = 1;
    } else {
        o1_note("o1_rt_main: multitasking, %d slower rate(s)\n", O1_NSUB);
    }
#endif

    const int64_t t_start = o1_now_ns();
    O1_ST_PUT(o1_st_t0, t_start);
    int64_t due = t_start + period;
    while (!o1_stop && O1_MODEL_ERROR() == NULL && !O1_MODEL_STOP()) {
#if O1_EXT_MODE
        if (extmodeSimulationComplete() || extmodeStopRequested()) {
            break;
        }
#endif
#ifdef O1_STOP_TICKS
        if (steps >= (uint64_t)(O1_STOP_TICKS)) {
            break;
        }
#endif
        o1_sleep_until(due);
        int64_t woke = o1_now_ns();
        if (woke - due > max_late) {
            max_late = woke - due;
        }
        o1_st_started(0, woke - due);

#if O1_EXT_MODE && !defined(O1_MODEL_CALLS_EXTMODE_EVENT)
#if defined(XCP_EXTMODE_SIMULATION_TIME_IN_TICKS)
        extmodeSimulationTime_T t_ext = (extmodeSimulationTime_T)steps;   /* base-rate ticks since start */
#else
        extmodeSimulationTime_T t_ext = (extmodeSimulationTime_T)((double)steps * (double)period * 1e-9);
#endif
#endif
#if O1_MT
        MODEL_STEP(0);
#else
        MODEL_STEP();
#endif
#if O1_EXT_MODE && !defined(O1_MODEL_CALLS_EXTMODE_EVENT)
        if (extmodeEvent((extmodeEventId_T)0, t_ext) != EXTMODE_SUCCESS) {
            event_errors++;
        }
#endif
#if O1_MT
        o1_st_due = due;
        o1_tasks_release(steps);
#endif
        steps++;

        int64_t done = o1_now_ns();
#ifdef O1_FIRST_STEP_IS_SETUP
        /* MATLAB Coder: the function's first call also creates its persistent objects, which open their devices
         * (the job MODEL_initialize does for a Simulink model). That call is setup, not a late step: the schedule
         * restarts after it and it does not count as an overrun or in the largest step time. */
        if (steps == 1) {
            due = done + period;
            o1_st_ended(0, steps, done - woke);
            continue;
        }
#endif
        if (done - woke > max_exec) {
            max_exec = done - woke;
        }
        due += period;
        if (done > due) {
            overruns++;
            if (done - due > 10 * period) { /* far behind: restart the schedule instead of bursting */
                due = done + period;
                resyncs++;
            }
        }
        o1_st_ended(0, steps, done - woke);
        O1_ST_PUT(o1_st[0].overruns, overruns);
        O1_ST_PUT(o1_st[0].resyncs, resyncs);
    }

    const int64_t t_end = o1_now_ns(); /* loop time only, without the shutdown below */
#if O1_MT
    o1_tasks_stop();
#endif

    if (O1_MODEL_ERROR() != NULL) {
        o1_note("o1_rt_main: model error: %s\n", O1_MODEL_ERROR());
        rc = 1;
    }
#if O1_EXT_MODE
    if (bg_started) {
        o1_bg_running = 0;
        pthread_join(bg, NULL);
    }
#endif
#if defined(rt_logging_h) && defined(rtmGetRTWLogInfo)
    /* MAT-file logging: the model logs in its step functions; the file <model>.mat is written here, in the folder the
     * program was started from, as MathWorks' mains do. rt_logging.h makes this a no-op when MAT_FILE is 0. */
    rt_StopDataLogging(O1_STR(MODEL) ".mat", rtmGetRTWLogInfo(MODEL_RTM));
#endif
    MODEL_TERMINATE();
#if O1_EXT_MODE
    extmodeReset();
#if !defined(O1_MODEL_CALLS_EXTMODE_EVENT)
    if (event_errors > 0) {
        o1_note("o1_rt_main: extmodeEvent failed %lu times (samples not sent)\n", event_errors);
    }
#endif
    if (o1_bg_errors > 0) {
        o1_note("o1_rt_main: external mode background run reported %lu errors\n", (unsigned long)o1_bg_errors);
    }
#endif
#if O1_MT
    for (int i = 0; i < O1_NSUB; i++) {
        o1_task_t *t = &o1_tasks[i];
        o1_note("o1_rt_main: task %d (every %lu steps): runs %llu, overruns %llu, max step time %.3f ms\n", t->tid,
                (unsigned long)t->limit, (unsigned long long)t->runs, (unsigned long long)t->overruns,
                (double)t->max_exec * 1e-6);
#if O1_EXT_MODE
        if (t->event_errors > 0) {
            o1_note("o1_rt_main: task %d: extmodeEvent failed %lu times\n", t->tid, t->event_errors);
        }
#endif
    }
#endif
    o1_note("o1_rt_main: steps %llu, overruns %llu, resyncs %llu, max wake-up lateness %.3f ms, "
            "max step time %.3f ms, run time %.3f s\n",
            (unsigned long long)steps, (unsigned long long)overruns, (unsigned long long)resyncs,
            (double)max_late * 1e-6, (double)max_exec * 1e-6, (double)(t_end - t_start) * 1e-9);
    return rc;
}
