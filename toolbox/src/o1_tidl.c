/*
 * o1_tidl.c - run a TIDL-compiled network on the C7x/MMA of the T3 Gemstone O1 through TI's TIDL-RT C API.
 *
 * Calls the public TIDL-RT interface from the board's own header (itidl_rt.h, package arm-tidl) and library
 * (libvx_tidl_rt.so); nothing of TI's is copied here. Input and output use Linux user-space buffers; TIDL-RT copies
 * them to and from its shared memory.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#include "o1_tidl.h"

#if defined(__linux__) && defined(__aarch64__)

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <arm-tidl/rt/inc/itidl_rt.h> /* board package arm-tidl, under /usr/include */

#define O1_TIDL_MAX 4

typedef struct {
    void *rt;
    void *net;
    void *io;
    sTIDLRT_Tensor_t in, out;
    double last_ms;
} o1_tidl_t;

static o1_tidl_t *o1_tidls[O1_TIDL_MAX];

static int o1_tidl_bytes(int32_t type)
{
    switch (type) {
    case O1_TIDL_UINT8:
    case O1_TIDL_INT8: return 1;
    case O1_TIDL_UINT16:
    case O1_TIDL_INT16: return 2;
    case O1_TIDL_FLOAT32: return 4;
    default: return 0;
    }
}

static void *o1_tidl_read_file(const char *dir, const char *name, int32_t *size)
{
    char path[1024];
    FILE *f;
    long n;
    void *buf = NULL;
    snprintf(path, sizeof path, "%s/%s", dir, name);
    f = fopen(path, "rb");
    if (f == NULL) {
        fprintf(stderr, "o1_tidl: cannot open %s (%s)\n", path, strerror(errno));
        return NULL;
    }
    if (fseek(f, 0, SEEK_END) == 0 && (n = ftell(f)) > 0 && fseek(f, 0, SEEK_SET) == 0) {
        buf = malloc((size_t)n);
        if (buf != NULL && fread(buf, 1, (size_t)n, f) != (size_t)n) {
            free(buf);
            buf = NULL;
        }
        *size = (int32_t)n;
    }
    fclose(f);
    if (buf == NULL) {
        fprintf(stderr, "o1_tidl: cannot read %s\n", path);
    }
    return buf;
}

static void o1_tidl_tensor(sTIDLRT_Tensor_t *t, int32_t type, int32_t n, int32_t c, int32_t h, int32_t w)
{
    TIDLRT_setTensorDefault(t);
    t->elementType = type;
    t->numDim = 4;
    t->dimValues[TIDLRT_DIM_BATCH] = n;
    t->dimValues[TIDLRT_DIM_NUMCH] = c;
    t->dimValues[TIDLRT_DIM_HEIGHT] = h;
    t->dimValues[TIDLRT_DIM_WIDTH] = w;
    t->layout = TIDLRT_LT_NCHW;
    t->memType = TIDLRT_MEM_USER_SPACE;
    t->bufferSize = n * c * h * w;
}

int32_t o1_tidl_open(const char *artifacts_dir, int32_t in_type, int32_t in_n, int32_t in_c, int32_t in_h,
                     int32_t in_w, int32_t out_type, int32_t out_count, int32_t core)
{
    sTIDLRT_Params_t prms;
    o1_tidl_t *s;
    int h, rc;

    if (o1_tidl_bytes(in_type) == 0 || o1_tidl_bytes(out_type) == 0 || in_n < 1 || in_c < 1 || in_h < 1 ||
        in_w < 1 || out_count < 1) {
        fprintf(stderr, "o1_tidl: invalid tensor settings\n");
        return -EINVAL;
    }
    for (h = 0; h < O1_TIDL_MAX && o1_tidls[h] != NULL; h++) {
    }
    if (h == O1_TIDL_MAX) {
        return -ENOSPC;
    }
    s = (o1_tidl_t *)calloc(1, sizeof *s);
    if (s == NULL) {
        return -ENOMEM;
    }
    rc = TIDLRT_setParamsDefault(&prms);
    if (rc != 0) {
        free(s);
        return -EIO;
    }
    s->net = o1_tidl_read_file(artifacts_dir, "subgraph_0_tidl_net.bin", &prms.net_capacity);
    s->io = o1_tidl_read_file(artifacts_dir, "subgraph_0_tidl_io_1.bin", &prms.io_capacity);
    if (s->net == NULL || s->io == NULL) {
        free(s->net);
        free(s->io);
        free(s);
        return -ENOENT;
    }
    prms.netPtr = s->net;
    prms.ioBufDescPtr = s->io;
    if (core > 0) {
        prms.coreNum = (uint32_t)core;
    }
    rc = TIDLRT_create(&prms, &s->rt);
    if (rc != 0 || s->rt == NULL) {
        /* the first word of the network file is its TIDL network version; the C7x firmware accepts only its own
         * (O1 image v2026.3, firmware 11.0.1: 0x20250429; TI's public 11_00_xx packages carry newer versions) */
        fprintf(stderr,
                "o1_tidl: TIDLRT_create failed (%d) for %s (network version 0x%08x; it must match the board's C7x "
                "firmware, and the program must run as root)\n",
                rc, artifacts_dir, prms.net_capacity >= 4 ? (unsigned)*(const uint32_t *)s->net : 0u);
        free(s->net);
        free(s->io);
        free(s);
        return -EIO;
    }
    o1_tidl_tensor(&s->in, in_type, in_n, in_c, in_h, in_w);
    o1_tidl_tensor(&s->out, out_type, 1, 1, 1, out_count);
    o1_tidls[h] = s;
    return h;
}

int32_t o1_tidl_run(int32_t handle, const void *in, void *out)
{
    o1_tidl_t *s;
    sTIDLRT_Tensor_t *ins[1], *outs[1];
    struct timespec t0, t1;
    int rc;

    if (handle < 0 || handle >= O1_TIDL_MAX || o1_tidls[handle] == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    s = o1_tidls[handle];
    s->in.ptr = (void *)in;
    s->out.ptr = out;
    ins[0] = &s->in;
    outs[0] = &s->out;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    rc = TIDLRT_invoke(s->rt, ins, outs);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    s->last_ms = (double)(t1.tv_sec - t0.tv_sec) * 1e3 + (double)(t1.tv_nsec - t0.tv_nsec) * 1e-6;
    return rc == 0 ? 0 : -EIO;
}

double o1_tidl_last_ms(int32_t handle)
{
    if (handle < 0 || handle >= O1_TIDL_MAX || o1_tidls[handle] == NULL) {
        return -1.0;
    }
    return o1_tidls[handle]->last_ms;
}

void o1_tidl_close(int32_t handle)
{
    o1_tidl_t *s;
    if (handle < 0 || handle >= O1_TIDL_MAX || o1_tidls[handle] == NULL) {
        return;
    }
    s = o1_tidls[handle];
    TIDLRT_deactivate(s->rt);
    TIDLRT_delete(s->rt);
    free(s->net);
    free(s->io);
    free(s);
    o1_tidls[handle] = NULL;
}

#else /* not the board: host test builds only */

int32_t o1_tidl_open(const char *artifacts_dir, int32_t in_type, int32_t in_n, int32_t in_c, int32_t in_h,
                     int32_t in_w, int32_t out_type, int32_t out_count, int32_t core)
{
    (void)artifacts_dir; (void)in_type; (void)in_n; (void)in_c; (void)in_h; (void)in_w; (void)out_type;
    (void)out_count; (void)core;
    return -1;
}

int32_t o1_tidl_run(int32_t handle, const void *in, void *out)
{
    (void)in; (void)out;
    return handle < 0 ? handle : -1;
}

double o1_tidl_last_ms(int32_t handle)
{
    (void)handle;
    return -1.0;
}

void o1_tidl_close(int32_t handle)
{
    (void)handle;
}

#endif
