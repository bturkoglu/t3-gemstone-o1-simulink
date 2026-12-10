/*
 * tidl_check.c - board test of toolbox/src/o1_tidl.c without Simulink. Run as root after tests/py/tidl_reference.py:
 *   gcc -O2 -Wall -I ../../toolbox/src -I /usr/include/arm-tidl/rt/inc tidl_check.c ../../toolbox/src/o1_tidl.c \
 *       -lvx_tidl_rt -lm -o tidl_check && sudo ./tidl_check MODEL_ARTIFACTS_DIR REF_DIR N
 * Runs each in_K.u8 (uint8 1x3x224x224) through o1_tidl and compares the 1000 outputs with ep_K.f32 (TI's
 * onnxruntime TIDL provider, same compiled network): largest difference and top-1; also top-1 against cpu_K.f32
 * (float model on the CPU). Prints the time per run. MIT license.
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#include "o1_tidl.h"

#define IN_BYTES (3 * 224 * 224)
#define OUT_N 1000

static int load(const char *dir, const char *fmt, int k, void *buf, size_t bytes)
{
    char path[512], name[64];
    snprintf(name, sizeof name, fmt, k);
    snprintf(path, sizeof path, "%s/%s", dir, name);
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    size_t r = fread(buf, 1, bytes, f);
    fclose(f);
    return r == bytes ? 0 : -1;
}

static int argmax(const float *v, int n)
{
    int b = 0;
    for (int i = 1; i < n; i++)
        if (v[i] > v[b]) b = i;
    return b;
}

int main(int argc, char **argv)
{
    if (argc < 4) {
        fprintf(stderr, "usage: %s ARTIFACTS_DIR REF_DIR N\n", argv[0]);
        return 2;
    }
    int n = atoi(argv[3]), same_ep = 0, same_cpu = 0, ok = 1;
    static unsigned char in[IN_BYTES];
    static float out[OUT_N], ep[OUT_N], cpu[OUT_N];
    double worst = 0, tsum = 0, tmax = 0;

    int h = o1_tidl_open(argv[1], O1_TIDL_UINT8, 1, 3, 224, 224, O1_TIDL_FLOAT32, OUT_N, 0);
    printf("open: %d\n", h);
    if (h < 0) return 1;
    for (int k = 0; k < n; k++) {
        if (load(argv[2], "in_%d.u8", k, in, sizeof in) || load(argv[2], "ep_%d.f32", k, ep, sizeof ep) ||
            load(argv[2], "cpu_%d.f32", k, cpu, sizeof cpu)) {
            printf("missing reference files for %d\n", k);
            ok = 0;
            break;
        }
        int rc = o1_tidl_run(h, in, out);
        double ms = o1_tidl_last_ms(h);
        if (rc != 0) {
            printf("run %d failed: %d\n", k, rc);
            ok = 0;
            continue;
        }
        double d = 0;
        for (int i = 0; i < OUT_N; i++) d = fmax(d, fabs((double)out[i] - (double)ep[i]));
        worst = fmax(worst, d);
        tsum += ms;
        tmax = fmax(tmax, ms);
        int a = argmax(out, OUT_N), b = argmax(ep, OUT_N), c = argmax(cpu, OUT_N);
        same_ep += a == b;
        same_cpu += a == c;
        printf("image %d: block top-1 %d, TIDL EP top-1 %d, CPU top-1 %d, max |block - EP| %.3g, %.2f ms\n", k, a, b,
               c, d, ms);
    }
    /* timing over repeated runs of the last input */
    double rmax = 0, rsum = 0;
    for (int r = 0; r < 100; r++) {
        o1_tidl_run(h, in, out);
        double ms = o1_tidl_last_ms(h);
        rsum += ms;
        rmax = fmax(rmax, ms);
    }
    o1_tidl_close(h);
    printf("top-1 equal to TIDL EP: %d/%d, to CPU float: %d/%d, largest |block - EP| %.3g\n", same_ep, n, same_cpu, n,
           worst);
    printf("100 repeated runs: mean %.2f ms, max %.2f ms\n", rsum / 100, rmax);
    ok &= same_ep == n && worst < 1e-3;
    printf(ok ? "TIDL DRIVER CHECK PASSED\n" : "TIDL DRIVER CHECK FAILED\n");
    return ok ? 0 : 1;
}
